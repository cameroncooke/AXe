#!/usr/bin/env python3
"""Build the tracked Playground once and run the selected checks in series on existing simulators."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import stat
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as ET

from playground_results import read_suite_result


ROOT = Path(__file__).resolve().parent.parent
HEADER_FOLDERS = ['', 'AccessibilityPlatformTranslation', 'AXRuntime', 'CoreSimDeviceIO',
                  'CoreSimulator', 'CoreSimulatorUtilities', 'SimulatorKit']


def digest(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()


def payload_manifest(folder):
    files, links = {}, {}
    for file in sorted(folder.rglob('*')):
        name = str(file.relative_to(folder))
        if file.is_symlink():
            links[name] = os.readlink(file)
        elif file.is_file():
            files[name] = digest(file)
    return dict(files=files, links=links)


def selected_suites(kind, suite, config):
    if suite == 'core':
        return ['PlaygroundCoreTests']
    if suite == 'agent':
        return config['agentProfiles'][kind]
    if suite == 'lifecycle':
        return config['runLast']
    if suite == 'duo':
        return config['profiles']['duo']
    if suite in config['groups']:
        return config['groups'][suite][kind]
    return config['profiles'][kind] + (config['runLast'] if kind == 'duo' else [])


def planned_suites(kind, args, config):
    suites = selected_suites(kind, args.suite, config)
    return [suite for suite in suites if suite in args.group] if args.group else suites


BOOT_READY_SECONDS = 180
PLAYGROUND_BUNDLE = 'com.cameroncooke.AxePlayground'


def wait_for_displays(run, name, axe, identifier):
    # bootstatus returns before CoreDevice publishes the display state: for about 12 seconds
    # afterwards the Duo reports no active panel, and AXe correctly refuses to choose one. Wait
    # until AXe reads the displays, within the boot readiness budget. No input is sent.
    deadline = time.monotonic() + BOOT_READY_SECONDS
    attempts = 0
    while True:
        attempts += 1
        try:
            run(name + '-displays-ready-' + str(attempts), [str(axe), 'displays', '--verbose', '--udid', identifier], timeout=60)
            return attempts
        except RuntimeError:
            if time.monotonic() >= deadline:
                raise RuntimeError('AXe could not read the displays after boot: ' + identifier)


def wait_for_launch(run, name, identifier):
    # For about two seconds after a boot reports ready, `simctl launch` fails at once ("did not return
    # a process handle") where a moment earlier it would have waited: a suite that starts its app then
    # fails in half a second (3 of 3 second tries on 6 Dec). One launch that succeeds ends that: every
    # launch after it works. The app is stopped again, so the suite starts it as it always does.
    deadline = time.monotonic() + BOOT_READY_SECONDS
    attempts = 0
    while True:
        attempts += 1
        try:
            run(name + '-launch-ready-' + str(attempts), ['xcrun', 'simctl', 'launch', identifier, PLAYGROUND_BUNDLE], timeout=60)
            break
        except RuntimeError:
            if time.monotonic() >= deadline:
                raise RuntimeError('The Playground could not be started after boot: ' + identifier)
            time.sleep(0.5)
    run(name + '-launch-ready-stop', ['xcrun', 'simctl', 'terminate', identifier, PLAYGROUND_BUNDLE], timeout=60)
    return attempts


def reboot(run, name, axe, identifier, while_shut_down=None):
    # A long run slows the Duo's CoreDevice services until hinge reads time out and guest barriers
    # go unanswered; a reboot clears it. A fresh boot per group gives every group the same start.
    # The caller checks the input quarantine first, so a reboot never clears a recorded failure.
    started = time.time()
    try:
        run(name + '-shutdown', ['xcrun', 'simctl', 'shutdown', identifier], timeout=60)
    except RuntimeError:
        pass    # simctl refuses a simulator that is shut down already; the state read below decides
    inventory = json.loads(run(name + '-shutdown-state', ['xcrun', 'simctl', 'list', 'devices', '-j']))
    rows = [row for rows in inventory['devices'].values() for row in rows if row['udid'] == identifier]
    if len(rows) != 1 or rows[0]['state'] != 'Shutdown':
        raise RuntimeError('The simulator did not shut down before its fresh boot: ' + identifier)
    if while_shut_down:
        while_shut_down()
    run(name + '-boot', ['xcrun', 'simctl', 'boot', identifier])
    run(name + '-boot-ready', ['xcrun', 'simctl', 'bootstatus', identifier, '-b'], timeout=BOOT_READY_SECONDS)
    attempts = wait_for_displays(run, name, axe, identifier)
    launches = wait_for_launch(run, name, identifier)
    return dict(shutdownObserved=True, bootObserved=True, displayReadAttempts=attempts, launchAttempts=launches,
                seconds=round(time.time() - started, 2))


def hid_socket_path(filename):
    # Mirror HIDBroker.endpointLocation: the per-user temporary directory (with Foundation's
    # /private prefix removed) while the socket fits sun_path, otherwise /tmp (issue #83).
    preferred = str(Path(tempfile.gettempdir()).resolve())
    if preferred.startswith(('/private/var/', '/private/tmp/')):
        preferred = preferred[len('/private'):]
    for base in (preferred, '/tmp'):
        path = Path(base) / ('axe-hid-' + str(os.getuid())) / filename
        if len(str(path).encode()) < 104:
            return path
    raise RuntimeError('No AXe input socket path fits sun_path for ' + filename)


def quarantine_record(identifier):
    # The simulator's input quarantine record, or None. Mirrors the stable, per-device endpoint in
    # HIDInputQuarantine.fileURL.
    def identity(value):
        result = 14_695_981_039_346_656_037
        for byte in value.encode('utf-8'):
            result = ((result ^ byte) * 1_099_511_628_211) & ((1 << 64) - 1)
        return format(result, 'x')
    socket = hid_socket_path(identity(identifier) + '-' + identity('/candidate-device-input') + '-v3.sock')
    directory = socket.parent
    try:
        info = directory.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise RuntimeError('Cannot inspect the private input quarantine directory: ' + str(directory))
    record = Path(str(socket) + '.quarantine.json')
    return record if os.path.lexists(record) else None


def require_input_clear(identifier):
    # Inspect only: a quarantine that was there before this run's suite is a prior failure, and it,
    # a malformed record or a symlink must remain in place.
    record = quarantine_record(identifier)
    if record:
        raise RuntimeError('Device input quarantine is present. No input or recovery was attempted: ' + str(record))


def clear_quarantine(run, name, axe, identifier, record, output):
    # A quarantine the suite that just ran left behind. It is a failure of the run and stays one. So
    # that the suites after it still run, the record is kept with the results and the simulator is
    # shut down, which lifts every touch and key; then the record goes and the simulator boots afresh.
    # Anything but an ordinary file is left where it is, and stops this simulator as before.
    if record.is_symlink() or not record.is_file():
        raise RuntimeError('Device input quarantine is present and is not an ordinary record: ' + str(record))
    kept = output / (name + '-quarantine.json')
    shutil.copyfile(record, kept)
    try:
        diagnostic = json.loads(kept.read_text()).get('diagnostic')
    except (ValueError, AttributeError):
        diagnostic = None
    fresh = reboot(run, name + '-quarantine', axe, identifier, while_shut_down=record.unlink)
    return dict(record=str(kept), diagnostic=diagnostic, freshBoot=fresh)


def suite_with_retry(label, attempt, reboot_fresh, say):
    """One suite, and once more on a fresh boot if it failed, as smoke gives a failed check a second try:
    a simulator that has slowed, or a busy moment, fails a suite that passes when run again. The second
    result stands and carries the first (`retried`, `firstTry`). `attempt(label)` runs the suite and
    returns its result; a result with `stop` ends the work on this simulator."""
    result = attempt(label)
    if result['status'] == 'PASS' or 'stop' in result:
        return result
    first = {key: result[key] for key in ('status', 'executed', 'failed', 'error', 'commandError',
                                           'artifactDirectory', 'quarantine') if key in result}
    first['failedChecks'] = [check['name'] for check in result.get('checks', []) if check['status'] != 'PASS']
    say(result.get('error', result.get('commandError', 'Failed'))[-2000:] + '\nTrying it once more on a fresh boot.')
    try:
        # A quarantine has booted the simulator afresh already.
        fresh = result.get('quarantine', {}).get('freshBoot') or reboot_fresh(label + '-retry')
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        result['stop'] = 'No fresh boot for a second try: ' + str(error)
        return result
    result = attempt(label + '-retry')
    result.update(retried=True, firstTry=first, freshBoot=fresh)
    say('passed on a second try, on a fresh boot.' if result['status'] == 'PASS' else
        'failed again. ' + result.get('error', result.get('commandError', 'Failed'))[-2000:])
    return result


class ResourceSamples:
    def __init__(self, probe, output):
        self.lock = threading.Lock()
        self.probe, self.output = probe, output
        self.previous, self.measured_at = {}, None
        self.started = self.next_sample = time.monotonic()
        self.count, self.last = 0, None

    def sample(self, force=False):
        with self.lock:
            self._sample(force)

    def _sample(self, force):
        if not force and time.monotonic() < self.next_sample:
            return
        try:
            result = subprocess.run([str(self.probe)], capture_output=True, text=True, timeout=5, check=True)
            payload = json.loads(result.stdout)
            rows = payload['rows']
        except (OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
            raise RuntimeError('Resource sampling failed: ' + str(error)) from error
        measured = time.monotonic()
        if payload.get('source') != 'publicLibproc' or not rows:
            raise RuntimeError('The resource probe returned no public process counters')
        interval = measured - self.measured_at if self.measured_at is not None else 0
        for row in rows:
            before = self.previous.get(row['pid'])
            row['cpuPercent'] = round(max(0, row['cpuTimeNs'] - before['cpuTimeNs']) / 1e9 / interval * 100, 1) \
                if before and before['start'] == row['start'] and interval > 0 else 0
        selected = [row for row in rows if row['name'] in ('Codex', 'ChatGPT', 'launchd_sim')
                    or any(name in row['name'] for name in ('DeviceHub', 'SimulatorTramp', 'CoreSimulator', 'simdiskimaged'))]
        self.last = dict(elapsedSeconds=round(measured - self.started, 2), source='publicLibproc',
                         processes=selected, largestProcesses=sorted(rows, key=lambda row: row['footprintBytes'], reverse=True)[:5],
                         highestCPUProcesses=sorted(rows, key=lambda row: row['cpuPercent'], reverse=True)[:5])
        with (self.output / 'resources.jsonl').open('a') as stream:
            stream.write(json.dumps(self.last) + '\n')
        self.previous, self.measured_at = {row['pid']: row for row in rows}, measured
        self.next_sample, self.count = measured + 15, self.count + 1


class RunInterrupted(Exception):
    pass


def group_exists(group):
    try:
        os.killpg(group, 0)
        return True
    except ProcessLookupError:
        return False


class OwnedCommands:
    def __init__(self, output, environment, report):
        self.output, self.environment, self.report = output, environment, report
        self.children = []
        self.interrupted_by = self.interrupted_at = self.shutdown_child = None
        self.resources = None
        # Simulators can run side by side (--parallel), each on its own thread.
        self.lock = threading.RLock()

    def save(self):
        with self.lock:
            text = json.dumps(self.report, indent=2) + '\n'
            (self.output / 'result.json').write_text(text)

    def interrupt(self, number, _frame):
        if self.interrupted_by is None:
            self.interrupted_by = signal.Signals(number).name
            self.interrupted_at = time.monotonic()

    def check_interruption(self):
        if self.interrupted_by is not None:
            raise RunInterrupted('Interrupted by ' + self.interrupted_by)

    def start(self, name, command, extra_env=None, cleanup_only=False):
        if not cleanup_only:
            self.check_interruption()
        entry = dict(name=name, argv=[str(value) for value in command], startedAt=time.time(),
                     startedMonotonic=time.monotonic(), signals=[], cleanupOnly=cleanup_only)
        with self.lock:
            self.report['commands'].append(entry)
            self.save()
        with (self.output / (name + '.log')).open('xb') as log:
            if not cleanup_only:
                self.check_interruption()
            process = subprocess.Popen(entry['argv'], cwd=ROOT, env=self.environment | (extra_env or {}),
                                       stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        entry.update(pid=process.pid, processGroup=process.pid)
        self.children.append((process, entry))
        self.save()
        return process, entry

    def remaining(self, children):
        for process, _ in children:
            process.poll()
        return [(process, entry) for process, entry in children if group_exists(process.pid)]

    def stop_groups(self, children):
        started = time.monotonic()
        for sig, deadline in [(signal.SIGTERM, started + 1), (signal.SIGKILL, started + 3)]:
            self.check_interruption()
            for process, entry in self.remaining(children):
                try:
                    os.killpg(process.pid, sig)
                    entry['signals'].append(sig.name)
                except ProcessLookupError:
                    pass
            while self.remaining(children) and time.monotonic() < deadline:
                self.check_interruption()
                time.sleep(.025)
        pending = self.remaining(children)
        for process, entry in children:
            entry.update(exitCode=process.poll(), reaped=process.poll() is not None,
                         groupStopped=not group_exists(process.pid))
        if pending:
            raise RuntimeError('Owned process groups did not stop within three seconds')

    def run(self, name, command, timeout=120, extra_env=None, shutdown=False):
        print(name, flush=True)
        process, entry = self.start(name, command, extra_env)
        if shutdown:
            self.shutdown_child = process
        try:
            deadline = time.monotonic() + timeout
            while process.poll() is None:
                self.check_interruption()
                if self.resources is not None:
                    self.resources.sample()
                if time.monotonic() >= deadline:
                    self.stop_groups([(process, entry)])
                    raise subprocess.TimeoutExpired(entry['argv'], timeout)
                time.sleep(.05)
            self.check_interruption()
            # The leader can exit while its child or grandchild still owns this group.
            self.stop_groups([(process, entry)])
            if self.resources is not None:
                self.resources.sample()
            output = (self.output / (name + '.log')).read_text(errors='replace')
            if process.returncode:
                raise RuntimeError(f'{name} failed ({process.returncode}):\n{output[-6000:]}')
            return output
        except BaseException:
            if self.interrupted_by is None:
                self.stop_groups([(process, entry)])
            raise
        finally:
            entry.update(exitCode=process.poll(), elapsedSeconds=round(time.monotonic() - entry['startedMonotonic'], 2))
            self.save()

    def cancel_cleanup(self, shutdown_command):
        # Only owned-device shutdown can start after cancellation. It runs alongside group cleanup.
        for process, entry in self.remaining(self.children):
            if process is self.shutdown_child:
                continue
            try:
                os.killpg(process.pid, signal.SIGINT)
                entry['signals'].append('SIGINT')
            except ProcessLookupError:
                pass
        if shutdown_command is not None and self.shutdown_child is None:
            try:
                self.shutdown_child, _ = self.start('cancel-owned-shutdown', shutdown_command, cleanup_only=True)
            except OSError as error:
                self.report['cancelShutdownError'] = repr(error)
        kill_at, finish_at = self.interrupted_at + 3.3, self.interrupted_at + 4.4
        while self.remaining(self.children) and time.monotonic() < finish_at:
            if time.monotonic() >= kill_at:
                for process, entry in self.remaining(self.children):
                    try:
                        os.killpg(process.pid, signal.SIGKILL)
                        if 'SIGKILL' not in entry['signals']:
                            entry['signals'].append('SIGKILL')
                    except ProcessLookupError:
                        pass
            time.sleep(.025)
        pending = self.remaining(self.children)
        for process, entry in self.children:
            entry.update(exitCode=process.poll(), reaped=process.poll() is not None,
                         groupStopped=not group_exists(process.pid))
        self.report['cancelCleanup'] = dict(boundSeconds=4.4,
            elapsedSinceSignal=round(time.monotonic() - self.interrupted_at, 3),
            allGroupsStopped=not pending, remainingGroups=[process.pid for process, _ in pending],
            shutdownExitCode=self.shutdown_child.poll() if self.shutdown_child else None,
            shutdownStateReadback='Not queried after cancellation; inspect shutdown exit code')
        self.report.update(status='INTERRUPTED', interruptedBy=self.interrupted_by)
        self.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--axe', type=Path, required=True, help='Built AXe CLI with its runtime frameworks.')
    parser.add_argument('--iphone', type=uuid.UUID, required=True, help='Dedicated ordinary iPhone simulator UUID.')
    parser.add_argument('--duo', type=uuid.UUID, required=True, help='Dedicated Duo simulator UUID.')
    parser.add_argument('--ipad', type=uuid.UUID, help='Existing ordinary iPad simulator UUID; required for the full matrix.')
    parser.add_argument('--only', choices=['iphone', 'ipad', 'duo'], help='Run one device while fixing a failure.')
    parser.add_argument('--suite', choices=['core', 'agent', 'duo', 'lifecycle', 'all', 'core-controls', 'agent-controls', 'keyboard-hardware', 'media', 'hinge'], default='all')
    parser.add_argument('--developer-dir', default=os.environ.get('DEVELOPER_DIR'))
    parser.add_argument('--group', action='append', default=[], help='Run only this test group of the selected suite (repeatable) while fixing a failure.')
    parser.add_argument('--output', type=Path, required=True, help='New result directory; existing results are never replaced.')
    parser.add_argument('--parallel', action='store_true', help='Run the simulators side by side, one thread each.')
    args = parser.parse_args()
    for wiped in ('build_products', 'build_derived_data'):
        if (ROOT / wiped) in [args.output.resolve(), *args.output.resolve().parents]:
            parser.error('--output must not be inside ' + wiped + '/: scripts/build.sh deletes it on a clean '
                         'or framework rebuild. Write results under e2e-results/ instead.')
    if args.suite in ('duo', 'lifecycle') and args.only != 'duo':
        parser.error('--suite duo or lifecycle requires --only duo')
    if args.only == 'ipad' and args.ipad is None:
        parser.error('--only ipad requires --ipad')
    if args.suite == 'all' and args.only is None and args.ipad is None:
        parser.error('Full acceptance requires --ipad for the existing ordinary iPad profile')
    args.axe = args.axe.resolve(strict=True)
    if not os.access(args.axe, os.X_OK):
        parser.error('--axe must be executable')
    identifiers = [args.iphone, args.duo] + ([args.ipad] if args.ipad else [])
    if len(set(identifiers)) != len(identifiers):
        parser.error('Each simulator profile requires a different existing device')
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=False)
    env = dict(os.environ)
    host_override = env.get('AXE_TEST_HOST_DEVELOPER_DIR')
    idb_override = env.get('AXE_TEST_IDB_SOURCE')
    for key in list(env):
        if key.startswith(('AXE_', 'DYLD_')):
            del env[key]
    env.update(AXE_ENV_FILE='/dev/null', AXE_E2E='1', AXE_LANDSCAPE_E2E='0', AXE_BIN_PATH=str(args.axe),
               FBSIMULATORCONTROL_LOG_HID_DETAILS='1')
    if args.developer_dir:
        env['DEVELOPER_DIR'] = args.developer_dir
    report = dict(status='RUNNING', requestedSuite=args.suite, requestedGroups=args.group, requestedDevices=args.only or 'iphone,duo,ipad',
                  cli=str(args.axe), cliSHA256=digest(args.axe), payloadBefore=payload_manifest(args.axe.parent),
                  sourceHashes={}, runnerSHA256=digest(Path(__file__)), commands=[], devices=[], startedAt=time.time())
    owned = set()
    commands = OwnedCommands(args.output, env, report)
    run, save = commands.run, commands.save
    signal.signal(signal.SIGINT, commands.interrupt)
    signal.signal(signal.SIGTERM, commands.interrupt)

    try:
        counts_file = ROOT / 'scripts/playground-suite-counts.json'
        config_file = ROOT / 'scripts/playground-acceptance.json'
        expected_counts = json.loads(counts_file.read_text())
        config = json.loads(config_file.read_text())
        if config.get('schemaVersion') != 1:
            raise RuntimeError('Unsupported Playground acceptance configuration')
        if args.suite == 'all' and config.get('pendingManifests'):
            raise RuntimeError('Full acceptance configuration is incomplete: ' + '; '.join(config['pendingManifests']))
        report['suiteExpectedCounts'] = expected_counts
        report['sourceHashes']['scripts/playground_results.py'] = digest(ROOT / 'scripts/playground_results.py')
        report['sourceHashes']['scripts/playground-suite-counts.json'] = digest(counts_file)
        report['sourceHashes']['scripts/playground-acceptance.json'] = digest(config_file)
        # Finish Duo's shutdown check before booting the existing iPad.
        requested = [('iphone', str(args.iphone).upper()), ('duo', str(args.duo).upper())]
        if args.ipad is not None:
            requested.append(('ipad', str(args.ipad).upper()))
        if args.only:
            requested = [(kind, identifier) for kind, identifier in requested if kind == args.only]
        requested = [(kind, identifier) for kind, identifier in requested if planned_suites(kind, args, config)]
        report['resolvedDevices'] = [dict(kind=kind, udid=identifier) for kind, identifier in requested]
        report['plannedSuites'] = [dict(kind=kind, name=suite, expected=expected_counts.get(suite))
            for kind, _ in requested for suite in planned_suites(kind, args, config)]
        missing = [item['name'] for item in report['plannedSuites']
                   if type(item['expected']) is not int or item['expected'] <= 0]
        if missing:
            raise RuntimeError('Finalize exact executed counts before running: ' + ', '.join(sorted(set(missing))))
        if not report['plannedSuites']:
            raise RuntimeError('The selected group has no checks for the requested device profile')
        planned = [(item['kind'], item['name']) for item in report['plannedSuites']]
        if len(planned) != len(set(planned)):
            raise RuntimeError('The acceptance plan contains duplicate suites for one device')
        source_names = config['sourceFiles']
        if len(source_names) != len(set(source_names)):
            raise RuntimeError('The acceptance configuration contains duplicate test source files')
        for name in source_names:
            if Path(name).name != name or not (ROOT / 'Tests' / name).is_file():
                raise RuntimeError('Missing tracked acceptance source: Tests/' + name)
        for item in report['plannedSuites']:
            source = config['suiteSources'].get(item['name'])
            if source not in source_names or not re.search(r'\bstruct\s+' + re.escape(item['name']) + r'\b',
                                                          (ROOT / 'Tests' / source).read_text()):
                raise RuntimeError('Missing source declaration for planned suite: ' + item['name'])
            item['source'] = 'Tests/' + source
        for source in ['Sources/AXe/Utilities/HIDBroker.swift', 'Sources/AXe/Utilities/HIDInputQuarantine.swift']:
            report['sourceHashes'][source] = digest(ROOT / source)
        developer = run('selected-xcode', ['xcode-select', '-p']).strip()
        developer = env.get('DEVELOPER_DIR', developer)
        env['DEVELOPER_DIR'] = developer
        report['developerDirectory'] = developer
        report['xcode'] = run('xcode-version', ['xcodebuild', '-version']).strip()
        probe_source = ROOT / 'scripts/duo-resource-probe.c'
        probe = args.output / 'resource-probe'
        report['sourceHashes']['scripts/duo-resource-probe.c'] = digest(probe_source)
        run('build-resource-probe', ['xcrun', 'clang', '-O2', str(probe_source), '-o', str(probe)])
        env['AXE_E2E_RESOURCE_PROBE_PATH'] = str(probe)
        commands.resources = ResourceSamples(probe, args.output)
        commands.resources.sample(force=True)
        inventory = json.loads(run('device-inventory', ['xcrun', 'simctl', 'list', 'devices', 'available', '-j']))
        devices = {row['udid']: row | {'runtime': runtime}
                   for runtime, rows in inventory['devices'].items() for row in rows}
        for kind, identifier in requested:
            device = devices.get(identifier)
            if not device or not device.get('isAvailable'):
                raise RuntimeError(f'{kind} simulator is unavailable: {identifier}')
            device_type = device.get('deviceTypeIdentifier', '')
            valid_type = 'iPad' in device_type if kind == 'ipad' else ('iPhone' in device_type and ('iPhone-Duo' in device_type) == (kind == 'duo'))
            if not valid_type:
                raise RuntimeError(f'{kind} has wrong device type: {device_type}')
            if device['state'] not in ('Shutdown', 'Booted'):
                raise RuntimeError(f'{kind} is not ready to boot or use: {device["state"]}')
        required_tools = {name for item in report['plannedSuites']
                          for name in config['suiteRequirements'].get(item['name'], [])}
        native_tools = [item for item in config['nativeTools'] if item['environment'] in required_tools]
        if native_tools:
            host = Path(host_override or developer).resolve(strict=True)
            idb = Path(idb_override or ROOT / 'Packages/IDBKit').resolve(strict=True)
            headers = idb / 'PrivateHeaders'
            frameworks = args.axe.parent / 'Frameworks'
            if not host.is_dir() or not headers.is_dir():
                raise RuntimeError('The selected host Xcode or IDB PrivateHeaders directory is missing')
            for name in ['FBSimulatorControl', 'FBControlCore']:
                if not (frameworks / (name + '.framework') / name).is_file():
                    raise RuntimeError('The supplied payload is missing Frameworks/' + name + '.framework/' + name)
            report['nativeTools'] = dict(hostDeveloperDirectory=str(host), idbSource=str(idb), frameworks=str(frameworks),
                hostOverride=host_override, idbOverride=idb_override, privateHeaders=payload_manifest(headers), tools=[])
            host_env = {'DEVELOPER_DIR': str(host)}
            report['nativeTools']['xcode'] = run('native-tools-xcode', ['xcrun', 'xcodebuild', '-version'], extra_env=host_env).strip()
            sdk = run('native-tools-sdk', ['xcrun', '--sdk', 'macosx', '--show-sdk-path'], extra_env=host_env).strip()
            for item in native_tools:
                original = ROOT / item['source']
                report['sourceHashes'][item['source']] = digest(original)
                source = args.output / original.name
                shutil.copyfile(original, source)
                binary = args.output / item['binary']
                run('build-' + item['binary'], ['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '5', '-j', '1',
                    '-sdk', sdk, '-module-cache-path', str(args.output / 'operator-module-cache'),
                    '-F', str(frameworks), '-framework', 'FBSimulatorControl', '-framework', 'FBControlCore',
                    '-Xlinker', '-rpath', '-Xlinker', str(frameworks),
                    *['-I' + str(headers / folder) for folder in HEADER_FOLDERS], str(source), '-o', str(binary)],
                    timeout=180, extra_env=host_env)
                run('sign-' + item['binary'], ['codesign', '--force', '--sign', '-', str(binary)])
                run('verify-' + item['binary'], ['codesign', '--verify', '--strict', str(binary)])
                if digest(source) != report['sourceHashes'][item['source']]:
                    raise RuntimeError('A native helper source changed during its build')
                report['nativeTools']['tools'].append(dict(environment=item['environment'], source=str(source),
                    sourceSHA256=digest(source), binary=str(binary), binarySHA256=digest(binary), macOSSDK=sdk))
                env[item['environment']] = str(binary)
            if payload_manifest(headers) != report['nativeTools']['privateHeaders']:
                raise RuntimeError('The native helper headers changed during their builds')
        drivers = [item for item in config['driverFiles'] if item['environment'] in required_tools]
        if drivers:
            directory = args.output / 'verification-drivers'
            directory.mkdir()
            for item in config['driverFiles']:
                source = ROOT / item['source']
                report['sourceHashes'][item['source']] = digest(source)
                destination = directory / source.name
                shutil.copyfile(source, destination)
                env[item['environment']] = str(destination)
            report['verificationDrivers'] = payload_manifest(directory)
        for item in report['plannedSuites']:
            for name in config['suiteRequirements'].get(item['name'], []):
                if name not in env or not Path(env[name]).is_file():
                    raise RuntimeError(item['name'] + ' is missing required helper ' + name)
        xcodegen = shutil.which('xcodegen')
        if not xcodegen:
            raise RuntimeError('XcodeGen is required. Install it, then rerun.')
        generated = args.output / 'project'
        generated.mkdir()
        report['sourceHashes']['AxePlaygroundApp/project.yml'] = digest(ROOT / 'AxePlaygroundApp/project.yml')
        for file in sorted((ROOT / 'AxePlaygroundApp/AxePlayground').rglob('*')):
            if file.is_file():
                report['sourceHashes'][str(file.relative_to(ROOT))] = digest(file)
        run('generate-project', [xcodegen, 'generate', '--spec', str(ROOT / 'AxePlaygroundApp/project.yml'), '--project', str(generated)])
        derived = args.output / 'derived'
        run('build-playground', ['xcodebuild', 'build', '-project', str(generated / 'AxePlayground.xcodeproj'),
                               '-scheme', 'AxePlayground', '-configuration', 'Debug', '-sdk', 'iphonesimulator',
                               '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', str(derived),
                               '-jobs', '1', 'CODE_SIGNING_ALLOWED=NO'], timeout=600)
        app = derived / 'Build/Products/Debug-iphonesimulator/AxePlayground.app'
        if not app.is_dir():
            raise RuntimeError('Built playground app is missing')
        report['playgroundPayload'] = payload_manifest(app)
        package = args.output / 'checks'
        sources = package / 'Tests'
        sources.mkdir(parents=True)
        (package / 'Package.swift').write_text('''// swift-tools-version: 5.10
import PackageDescription
let package = Package(name: "PlaygroundChecks", platforms: [.macOS(.v14)],
    targets: [.testTarget(name: "PlaygroundChecks", path: "Tests")])
''')
        copied_sources = {'Package.swift': digest(package / 'Package.swift')}
        origins = {}
        for name in source_names:
            file = ROOT / 'Tests' / name
            relative = 'Tests/' + name
            expected = digest(file)
            report['sourceHashes'][relative] = expected
            shutil.copyfile(file, sources / name)
            if digest(sources / name) != expected:
                raise RuntimeError('A check source changed while it was copied: ' + relative)
            copied_sources[relative] = expected
            origins[relative] = dict(source=str(file), sha256=expected)
        # OutputSchemaValidator.swift finds the published schemas beside its Tests directory.
        (package / 'schemas').mkdir()
        for file in sorted((ROOT / 'schemas').glob('*.schema.json')):
            relative = 'schemas/' + file.name
            expected = digest(file)
            report['sourceHashes'][relative] = expected
            shutil.copyfile(file, package / relative)
            if digest(package / relative) != expected:
                raise RuntimeError('A schema changed while it was copied: ' + relative)
            copied_sources[relative] = expected
            origins[relative] = dict(source=str(file), sha256=expected)
        package_inputs = dict(schemaVersion=1, status='COPIED_SOURCE_INPUTS_NOT_BUILD_OR_TEST_RESULTS',
                              files=copied_sources)
        (package / 'source-pins.json').write_text(json.dumps(package_inputs, indent=2, sort_keys=True) + '\n')
        origin_inputs = dict(schemaVersion=1, status='CURRENT_SOURCE_BINDING_NOT_BUILD_OR_TEST_RESULTS',
            repositoryRoot=str(ROOT), sources=origins,
            runner=dict(path=str(Path(__file__)), sha256=report['runnerSHA256']),
            acceptanceConfiguration=dict(path=str(config_file), sha256=digest(config_file)),
            suiteCounts=dict(path=str(counts_file), sha256=digest(counts_file)),
            resultParser=dict(path=str(ROOT / 'scripts/playground_results.py'),
                              sha256=report['sourceHashes']['scripts/playground_results.py']))
        (package / 'proposal-source-pins.json').write_text(json.dumps(origin_inputs, indent=2, sort_keys=True) + '\n')
        report['checksPackageInputs'] = dict(package=str(package),
            sourcePinsSHA256=digest(package / 'source-pins.json'),
            proposalSourcePinsSHA256=digest(package / 'proposal-source-pins.json'))
        save()
        run('build-checks', ['xcrun', 'swift', 'build', '--package-path', str(package), '--build-tests', '--jobs', '1'], timeout=300)
        hub = Path(developer).parent / 'Applications/DeviceHub.app'
        if hub.is_dir():
            run('start-device-hub', ['open', '-g', str(hub)])
        fresh_boot_minutes = config.get('freshBootAfterMinutes', {})

        def run_device(kind, identifier):
            device = devices[identifier]
            case = dict(kind=kind, udid=identifier, runtime=device['runtime'], name=device['name'], initialState=device['state'], status='RUNNING')
            with commands.lock:
                report['devices'].append(case)
            if device['state'] == 'Shutdown':
                owned.add(identifier)
            try:
                require_input_clear(identifier)
                if device['state'] == 'Shutdown':
                    run(kind + '-boot', ['xcrun', 'simctl', 'boot', identifier])
                run(kind + '-boot-ready', ['xcrun', 'simctl', 'bootstatus', identifier, '-b'], timeout=BOOT_READY_SECONDS)
                booted_at = time.monotonic() if device['state'] == 'Shutdown' else None
                case['bootObserved'] = True
                case['displayReadAttempts'] = wait_for_displays(run, kind, args.axe, identifier)
                run(kind + '-install', ['xcrun', 'simctl', 'install', identifier, str(app)])
                suites = planned_suites(kind, args, config)
                case['suites'] = []
                for suite in suites:
                    require_input_clear(identifier)
                    fresh_boot = None
                    # A device that slows after long input (the Duo: hinge reads time out, guest barriers go
                    # unanswered) starts fresh, and boots again once it has been up for the configured time.
                    # Its first suite starts fresh unless this run booted it.
                    limit = fresh_boot_minutes.get(kind)
                    if limit is not None and (booted_at is None or time.monotonic() - booted_at > limit * 60):
                        fresh_boot = reboot(run, kind + '-' + suite, args.axe, identifier)
                        booted_at = time.monotonic()
                    expected = expected_counts[suite]

                    def attempt(label):
                        xml = args.output / (label + '.xml')
                        events = args.output / (label + '-events.jsonl')
                        artifacts = args.output / (label + '-artifacts')
                        failure = None
                        try:
                            artifacts.mkdir()
                            suite_env = {'SIMULATOR_UDID': identifier, 'AXE_DUO_E2E': '1' if kind == 'duo' else '0',
                                         'AXE_E2E_ARTIFACT_DIR': str(artifacts)}
                            run(label, ['xcrun', 'swift', 'test', '--package-path', str(package), '--skip-build',
                                        '--no-parallel', '--filter', r'^PlaygroundChecks\.' + re.escape(suite) + '/', '--xunit-output', str(xml),
                                        '--event-stream-output-path', str(events), '--event-stream-version', '0'],
                                timeout=max(900, expected * 60), extra_env=suite_env)
                        except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired, ET.ParseError) as error:
                            failure = str(error)
                        try:
                            result = read_suite_result(xml.with_name(xml.stem + '-swift-testing.xml'), events, suite, expected)
                        except (OSError, ValueError, ET.ParseError) as error:
                            result = dict(name=suite, status='FAIL', expected=expected, executed=0, skipped=0, failed=0,
                                          checks=[], error='No complete Swift Testing result: ' + str(error))
                        if failure:
                            result.update(status='FAIL', commandError=failure)
                        result['artifactDirectory'] = str(artifacts)
                        # A quarantine fails the suite and the run. The simulator boots afresh so the rest can run.
                        record = quarantine_record(identifier)
                        if record:
                            try:
                                quarantine = clear_quarantine(run, label, args.axe, identifier, record, args.output)
                            except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
                                result.update(status='FAIL', stop=str(error))
                                return result
                            result.update(status='FAIL', quarantine=quarantine)
                            with commands.lock:
                                case.setdefault('quarantines', []).append(dict(suite=suite, **quarantine))
                            print(f'{kind}/{suite}: input was quarantined; the simulator was booted afresh and the run '
                                  'goes on, failed. ' + (quarantine['diagnostic'] or ''), file=sys.stderr)
                        return result

                    result = suite_with_retry(kind + '-' + suite, attempt,
                                              lambda name: reboot(run, name, args.axe, identifier),
                                              lambda text: print(f'{kind}/{suite}: {text}', file=sys.stderr))
                    if fresh_boot and not result.get('retried'):
                        result['freshBoot'] = fresh_boot
                    if result.get('retried') or 'quarantine' in result:
                        booted_at = time.monotonic()
                    with commands.lock:
                        case['suites'].append(result)
                    save()
                    if 'stop' in result:
                        raise RuntimeError(result['stop'])
                # A quarantine fails the device even where its suite then passed on a second try.
                case['status'] = ('PASS' if all(item['status'] == 'PASS' for item in case['suites'])
                                  and not case.get('quarantines') else 'FAIL')
            except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired, ET.ParseError, RunInterrupted) as error:
                case.update(status='FAIL', error=str(error))
                print(str(error), file=sys.stderr)
            finally:
                if commands.interrupted_by is None:
                    try:
                        final_inventory = json.loads(run(kind + '-final-state', ['xcrun', 'simctl', 'list', 'devices', '-j']))
                    except (RuntimeError, ValueError, subprocess.TimeoutExpired, RunInterrupted) as error:
                        case.update(status='FAIL', finalStateError='Could not read the final state: ' + str(error))
                    else:
                        final_rows = [row for rows in final_inventory['devices'].values() for row in rows
                                      if row['udid'] == identifier]
                        case['leftBooted'] = len(final_rows) == 1 and final_rows[0]['state'] == 'Booted'
                        lifecycle_passed = any(item['name'] in config['runLast'] and item['status'] == 'PASS' for item in case.get('suites', []))
                        expected_state = 'Shutdown' if lifecycle_passed else 'Booted' if case.get('bootObserved') else case['initialState']
                        case['expectedFinalState'] = expected_state
                        if len(final_rows) != 1 or final_rows[0]['state'] != expected_state:
                            case.update(status='FAIL', finalStateError='Unexpected simulator state; expected ' + expected_state)
                        owned.discard(identifier)
                save()

        if args.parallel:
            # Each simulator on its own thread; a suite's own steps stay in order.
            threads = [threading.Thread(target=run_device, args=device, name=device[0]) for device in requested]
            for thread in threads:
                thread.start()
            for thread in threads:
                while thread.is_alive():
                    thread.join(0.2)
        else:
            for kind, identifier in requested:
                run_device(kind, identifier)
        commands.check_interruption()
        report['status'] = 'PASS' if all(item['status'] == 'PASS' for item in report['devices']) else 'FAIL'
    except (RunInterrupted, KeyboardInterrupt) as error:
        report.update(status='INTERRUPTED', error=str(error))
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired, ET.ParseError) as error:
        report.update(status='FAIL', error=str(error))
        print(str(error), file=sys.stderr)
    finally:
        try:
            if commands.interrupted_by is None:
                for identifier in sorted(owned):
                    run('cleanup-shutdown-' + identifier, ['xcrun', 'simctl', 'shutdown', identifier], timeout=45, shutdown=True)
                commands.stop_groups(commands.children)
                report['allOwnedGroupsStopped'] = not commands.remaining(commands.children)
        except RunInterrupted:
            pass
        except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
            report.update(status='FAIL', cleanupError=str(error))
        finally:
            if commands.interrupted_by is not None:
                commands.cancel_cleanup(['/bin/sh', '-c', '; '.join('xcrun simctl shutdown ' + identifier for identifier in sorted(owned))]
                                        if owned else None)
        try:
            suites = [suite for device in report['devices'] for suite in device.get('suites', [])]
            report['retried'] = [device['kind'] + '/' + suite['name'] for device in report['devices']
                                 for suite in device.get('suites', []) if suite.get('retried')]
            if report['retried']:
                print('Ran a second time, on a fresh boot: ' + ', '.join(report['retried']), file=sys.stderr)
            report['checks'] = {key: sum(suite.get(key, 0) for suite in suites)
                                for key in ('executed', 'started', 'skipped', 'failed', 'cancelled', 'issues')}
            report['checks']['expected'] = sum(suite['expected'] for suite in report.get('plannedSuites', []))
            report['checks']['casesWithoutCompletedResults'] = max(0, report['checks']['expected'] - report['checks']['executed'])
            report['checks']['definition'] = 'Completed case instances come from the structured Swift Testing event stream. Missing completed results do not mean native input never started.'
            report['sourceChanged'] = [name for name, expected in report['sourceHashes'].items()
                                       if not (ROOT / name).is_file() or digest(ROOT / name) != expected]
            if report['sourceChanged']:
                report.update(status='FAIL', sourceError='Source inputs changed during the run')
            report['payloadUnchanged'] = payload_manifest(args.axe.parent) == report['payloadBefore']
            if not report['payloadUnchanged']:
                report.update(status='FAIL', payloadError='The supplied AXe payload changed during the run')
            if commands.resources is not None:
                commands.resources.sample(force=True)
                report['resources'] = dict(sampleCount=commands.resources.count, intervalSeconds=15,
                                           log='resources.jsonl', last=commands.resources.last)
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            report.update(status='FAIL', evidenceError=str(error))
        report['elapsedSeconds'] = round(time.time() - report['startedAt'], 2)
        save()
    return 0 if report['status'] == 'PASS' else 1


if __name__ == '__main__':
    raise SystemExit(main())
