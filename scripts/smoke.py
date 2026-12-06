#!/usr/bin/env python3
"""Fast regression check: every AXe command, plain and in agent mode, on every kind of simulator at once.

One pass per command on each target, judged by the Playground's own record of what it received
(Documents/state.json) or by what the command reports. The targets run in parallel on simulators that
stay booted between runs, so a run takes minutes, not hours. It is the check to run after a change;
the full `make e2e` still runs before a release, for depth: interruptions, races, long text and every
position-by-action combination.

Targets, by default all of them:
  iphone        "AXe E2E iPhone iOS <newest>"        input sweep, every other command, shutdown last
  ipad          "AXe E2E iPad iOS <newest>"          input sweep full screen and in split view
  duo           "AXe E2E Duo iOS <newest>"           input sweep on the outer screen, the inner screen
                                                     and both halves of split view; hinge, split-view
  commands      the newest iPhone without its sweep: every command that is not input, shutdown last
  iphone-<v>    "AXe E2E iPhone iOS <v>" on the newest older iOS runtime, created if missing
  mirror        scripts/e2e-mirror.py: pairing, streaming, taps through the AXe Mirror app, remote builds
Physical devices run only when named, because the devices to hand are personal ones:
  --device <UDID>   (repeatable) input sweep and the read-only commands; settings are never changed

Usage:
  scripts/smoke.py                                  build AXe and the Playground, then run every target
  scripts/smoke.py --only iphone,duo                some targets
  scripts/smoke.py --only older,mirror              the older runtime and Mirror, which make e2e adds to its matrix
  scripts/smoke.py --only commands --no-mirror      the commands the matrix never calls, which make e2e runs last
  scripts/smoke.py --device 00008160-001844641E280036
  scripts/smoke.py --axe e2e-results/<run>/payload/axe --no-mirror

Environment: DEVELOPER_DIR picks the Xcode, as for make e2e; AXE_E2E_IPHONE_UDID, AXE_E2E_IPAD_UDID and
AXE_E2E_DUO_UDID pick other simulators. Results go to e2e-results/smoke-<time>/ (summary.md, results.json,
one log per target). Exits 1 on any failure not listed in KNOWN.

Ctrl-C stops the run once: the commands in flight end, what the run left behind is removed as `make cleanup`
removes it, the summary is written from the checks that had finished, and the exit code is 130."""
import argparse, hashlib, http.server, json, os, re, shutil, signal, subprocess, sys, threading, time, uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e2e_cleanup

ROOT = Path(__file__).resolve().parent.parent
BUNDLE = 'com.cameroncooke.AxePlayground'
SWEEP = ROOT / 'scripts/verification/input-sweep.py'
CACHE = ROOT / 'e2e-results/smoke-cache'
# The device type for each kind, newest first: iOS 26 has no iPhone 18 Pro.
TYPES = dict(iphone=['com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro', 'com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro'],
             ipad=['com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4'],
             duo=['com.apple.CoreSimulator.SimDeviceType.iPhone-Duo'])
NAMES = dict(iphone='AXe E2E iPhone', ipad='AXe E2E iPad', duo='AXe E2E Duo')
COMMANDS = ['describe-ui', 'list-simulators', 'displays', 'settings', 'list-devices', 'doctor', 'device-port',
            'shutdown', 'clipboard', 'init', 'agent', 'tap', 'slider', 'hinge', 'rotate', 'split-view', 'type',
            'swipe', 'drag', 'draw', 'button', 'key', 'key-sequence', 'key-combo', 'touch', 'gesture',
            'stream-video', 'record-video', 'screenshot', 'batch', 'serve', 'remote']

# Failures already tracked, so a run that shows only these still passes: (target, check text) -> why.
KNOWN = {}
PASTEBOARD = threading.Lock()


class Fail(Exception):
    pass


def expect(condition, message):
    if not condition:
        raise Fail(message)


class Stopped(BaseException):
    """The run was told to stop. Not an Exception, so no check records it as its own failure."""


STOP = threading.Event()
CHILDREN = set()
CHILDREN_LOCK = threading.Lock()


def spawn(command, **options):
    """Starts a child the run can end when it is stopped. Nothing starts once the run is stopping."""
    if STOP.is_set():
        raise Stopped()
    process = subprocess.Popen([str(part) for part in command], **options)
    with CHILDREN_LOCK:
        CHILDREN.add(process)
    return process


def run(command, timeout=120, input=None, **options):
    process = spawn(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                    stdin=subprocess.PIPE if input is not None else None, text=True, **options)
    try:
        try:
            out, err = process.communicate(input, timeout=timeout)
        except subprocess.TimeoutExpired as late:
            process.kill()
            late.stdout, late.stderr = process.communicate()
            raise
    finally:
        with CHILDREN_LOCK:
            CHILDREN.discard(process)
    if STOP.is_set():
        raise Stopped()
    return subprocess.CompletedProcess(process.args, process.returncode, out, err)


def stop_children(nudge):
    """Ends the commands in flight. Ctrl-C in a terminal has already interrupted them, and each gets time
    to release its input and delete what it made; `nudge` interrupts them first, for a stop that reached
    only this process. One that is still running after that is interrupted, then killed."""
    def wait(seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            with CHILDREN_LOCK:
                alive = [child for child in CHILDREN if child.poll() is None]
            if not alive:
                return []
            time.sleep(.2)
        return alive
    for step in ([signal.SIGINT, signal.SIGKILL] if nudge else [None, signal.SIGINT, signal.SIGKILL]):
        with CHILDREN_LOCK:
            alive = [child for child in CHILDREN if child.poll() is None]
        for child in alive if step else []:
            child.send_signal(step)
        if not wait(15):
            return


def must(command, timeout=120, **options):
    done = run(command, timeout, **options)
    if done.returncode:
        raise Fail(' '.join(str(c) for c in command[:4]) + ': ' + (done.stderr or done.stdout).strip()[-300:])
    return done.stdout


SWEEPS = threading.Condition()
SWEEPING = [0]


def quiet_mac(seconds=150):
    """Waits, up to a limit, until no other target is in a sweep and the Mac is less busy. Every target
    runs at once, and a slider set while the load average is 10 to 18 on this 18-core Mac can pass its
    15 s limit, where alone it takes 10 s; on 4 Dec two runs in a row failed it on retry while the other
    targets were still sweeping."""
    deadline = time.time() + seconds
    with SWEEPS:
        while SWEEPING[0] and time.time() < deadline and not STOP.is_set():
            SWEEPS.wait(1)
    while os.getloadavg()[0] > os.cpu_count() / 2 and time.time() < deadline and not STOP.is_set():
        time.sleep(3)


def cpu_idle():
    """How much of the Mac's processors sat idle over one second, in percent."""
    found = re.findall(r'([\d.]+)% idle', run(['top', '-l', '2', '-n', '0', '-s', '1'], 30).stdout)
    return float(found[-1]) if found else 100.0


def wait_settled(idle=cpu_idle, limit=300, pause=2):
    """Waits until the Mac has been at least half idle three times in a row; False when the limit passes
    first. The load average is no use here: it is still in the hundreds minutes after the work has ended."""
    deadline, calm = time.time() + limit, 0
    while calm < 3:
        if time.time() > deadline:
            return False
        calm = calm + 1 if idle() >= 50 else 0
        if calm < 3:
            time.sleep(pause)
    return True


def answers(axe, udid, seconds):
    """Whether `axe displays` succeeds on the simulator within the time: its screens can be read."""
    deadline = time.time() + seconds
    while True:
        if run([axe, 'displays', '--udid', udid], 60).returncode == 0:
            return True
        if time.time() > deadline:
            return False
        time.sleep(2)


def boot_together(axe, udids):
    """Boots every simulator of the run that is shut down, at once, and waits for the Mac to settle before
    any check starts. Six simulators booting together keep this 18-core Mac busy for about two and a half
    minutes (load average past 800), and a simulator that is still starting up answers slowly however idle
    the Mac was before: sliders that take 9 s took 13 to 27 s, and on 6 Dec a run started from shut-down
    simulators failed its sliders and quarantined the iPhone for that reason alone.

    One simulator in six or seven comes out of such a boot unable to report its screens, and stays so: the
    Mirror viewer still could not twelve minutes later, on a calm Mac, and every read on it took a minute
    to fail. Booted again by itself it answers, so each simulator is asked once and booted again if not."""
    listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices']))['devices']
    down = [d for rows in listed.values() for d in rows if d['udid'] in udids and d['state'] != 'Booted']
    if not down:
        return
    print(f'Booting {len(down)} simulators: ' + ', '.join(d['name'] for d in down), flush=True)
    started = time.time()
    boots = [spawn(['xcrun', 'simctl', 'bootstatus', d['udid'], '-b'], stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL) for d in down]
    for boot in boots:
        try:
            boot.wait(300)
        except subprocess.TimeoutExpired:
            boot.kill()
        with CHILDREN_LOCK:
            CHILDREN.discard(boot)
    settled = wait_settled()
    print(f'Booted, and the Mac {"is calm again" if settled else "is still busy"} after {time.time() - started:.0f} s',
          flush=True)
    for device in down:
        if not answers(axe, device['udid'], 20):
            print(f'{device["name"]} came up unable to report its screens; booting it again', flush=True)
            run(['xcrun', 'simctl', 'shutdown', device['udid']])
            run(['xcrun', 'simctl', 'bootstatus', device['udid'], '-b'], 300)
            if not answers(axe, device['udid'], 120):
                print(f'{device["name"]} still cannot report its screens; its checks will fail', flush=True)


def mirror_simulators():
    """The simulators scripts/e2e-mirror.py uses, where they exist already; it creates the missing ones."""
    names = {'AXe E2E Mirror Host': 'AXE_MIRROR_E2E_HOST_UDID', 'AXe E2E Mirror Viewer': 'AXE_MIRROR_E2E_VIEWER_UDID',
             'AXe E2E Mirror Viewer 2': 'AXE_MIRROR_E2E_VIEWER2_UDID'}
    listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices', 'available']))['devices']
    found = {d['name']: d['udid'] for rows in listed.values() for d in rows if d['name'] in names}
    return [os.environ.get(variable) or found.get(name) for name, variable in names.items()
            if os.environ.get(variable) or found.get(name)]


def tree_hash(folder, skip=()):
    digest = hashlib.sha256()
    for file in sorted(Path(folder).rglob('*')):
        relative = str(file.relative_to(folder))
        if file.is_file() and not any(part in relative for part in skip):
            digest.update(relative.encode() + file.read_bytes())
    return digest.hexdigest()[:16]


class Results:
    def __init__(self, out):
        self.out, self.rows, self.lock, self.started = out, [], threading.Lock(), time.time()

    def say(self, target, text):
        with self.lock:
            print(f'{time.time() - self.started:6.0f}s  [{target}] {text}', flush=True)

    def add(self, target, stage, check, command, passed, seconds=0, error=None, retried=False):
        known = next((why for (who, text), why in KNOWN.items() if target.startswith(who) and text in check), None)
        row = dict(target=target, stage=stage, check=check, command=command, passed=passed, seconds=seconds,
                   error=error, known=known if not passed else None, retried=retried)
        with self.lock:
            self.rows.append(row)
        if not passed or retried:
            tag = 'RETRY ' if passed else 'KNOWN ' if known else 'FAIL  '
            self.say(target, tag + f'{stage}: {check}   {(error or "")[:220]}')


# MARK: The TypeSafe stand-in for `axe agent`

class Stub(http.server.BaseHTTPRequestHandler):
    """Answers POST /v1/systemone like TypeSafe: tap the row that names the Tap counter, then finish.
    The step comes from the actions already done, never a request count: the loop discards a decision
    when the screen changes and asks again."""

    def do_HEAD(self):
        self.send_response(200)
        self.end_headers()

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        done = len(body['state'].get('recent_actions') or [])
        answers = {}
        for name, question in body['questions'].items():
            choices = list(question['criteria'])
            if name == 'operation':
                pick = 'TAP' if done == 0 and 'TAP' in choices else 'DONE' if 'DONE' in choices else choices[0]
            elif name == 'tap_target':
                pick = next((c for c in choices if 'Tap counter' in json.dumps(question['criteria'][c])), choices[0])
            else:
                pick = choices[0]
            rest = (0.01 / (len(choices) - 1)) if len(choices) > 1 else 0
            answers[name] = dict(type='choice', choice=pick, confidence=0.99,
                                 probabilities={c: 0.99 if c == pick else rest for c in choices})
        reply = json.dumps(dict(model=body['model'], answers=answers,
                                usage=dict(input_tokens=1, output_tokens=0))).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(reply)))
        self.end_headers()
        self.wfile.write(reply)

    def log_message(self, *arguments):
        pass


# MARK: One simulator or device

class Target:
    def __init__(self, results, axe, name, udid, kind, device=False):
        self.results, self.axe_path, self.name, self.udid, self.kind, self.device = results, axe, name, udid, kind, device
        self.stage = 'setup'
        self.container = None

    def say(self, text):
        self.results.say(self.name, text)

    def axe(self, *arguments, timeout=120, **options):
        return run([self.axe_path, *arguments, '--udid', self.udid], timeout, **options)

    def ok(self, *arguments, timeout=120, **options):
        done = self.axe(*arguments, timeout=timeout, **options)
        if done.returncode:
            raise Fail(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
        return done.stdout

    def result(self, *arguments, timeout=120):
        done = run([self.axe_path, '--output', 'json', *arguments, '--udid', self.udid], timeout)
        try:
            reply = json.loads(done.stdout)
        except ValueError:
            raise Fail(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
        if reply.get('didError'):
            raise Fail(' '.join(arguments) + ': ' + reply['error']['code'] + ' ' + reply['error']['message'][:240])
        return reply['data'].get('result', reply['data'])

    def check(self, check, command, body):
        started = time.time()
        try:
            body()
            self.results.add(self.name, self.stage, check, command, True, round(time.time() - started, 2))
        except (Fail, subprocess.TimeoutExpired, KeyError, ValueError, OSError) as failure:
            self.results.add(self.name, self.stage, check, command, False, round(time.time() - started, 2),
                             str(failure) or type(failure).__name__)
            folder = self.results.out / 'failures'
            folder.mkdir(exist_ok=True)
            self.axe('screenshot', '--output', folder / f'{self.name}-{self.stage}-{command}-{int(time.time())}.png', timeout=60)

    def state(self):
        for _ in range(20):
            try:
                if self.device:
                    path = self.results.out / f'{self.name}-state.json'
                    run(['xcrun', 'devicectl', 'device', 'copy', 'from', '--device', self.udid, '--domain-type',
                         'appDataContainer', '--domain-identifier', BUNDLE, '--source', 'Documents/state.json',
                         '--destination', path], 60)
                    return json.loads(path.read_text())
                if not self.container:
                    self.container = must(['xcrun', 'simctl', 'get_app_container', self.udid, BUNDLE, 'data']).strip()
                return json.loads(Path(self.container, 'Documents/state.json').read_text())
            except (OSError, ValueError, Fail):
                time.sleep(.2)
        raise Fail('the Playground wrote no state document')

    def taps(self):
        return self.state()['counts'].get('tap', 0)

    def wait_taps(self, expected, seconds=6):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if self.taps() == expected:
                return
            time.sleep(.2)
        raise Fail(f'the Playground counted {self.taps()} taps, expected {expected}')

    def roots(self):
        done = self.axe('describe-ui', timeout=60)
        return json.loads(done.stdout) if done.returncode == 0 else []

    def launch(self, screen='controls'):
        if self.device:
            must(['xcrun', 'devicectl', 'device', 'process', 'launch', '--terminate-existing', '--device', self.udid,
                  BUNDLE, '--launch-arg', f'screen={screen}'], 90)
        else:
            must(['xcrun', 'simctl', 'launch', '--terminate-running-process', self.udid, BUNDLE,
                  '--launch-arg', f'screen={screen}'])
        deadline = time.time() + 40
        while time.time() < deadline:
            if 'feature.tap' in json.dumps(self.roots()):
                time.sleep(.5)
                return
            time.sleep(.5)
        raise Fail('the Playground did not show its Controls page')

    def sweep(self, layout, pid=False, modes=('plain', 'agent')):
        """The input sweep, plain then agent mode: tap, touch, gestures, swipe, drag, draw, slider, switches,
        scrolling, type, key, key-sequence, key-combo, batch --agent and describe-ui --agent."""
        self.stage = layout
        for mode in modes:
            started = time.time()
            report, error = self.sweep_once(mode, f'{self.name}-{layout}', pid)
            if not report:
                self.results.add(self.name, layout, f'{mode} sweep', 'tap', False, 0, error)
                continue
            # A few failures get one more try in the same layout, once the Mac is less busy: with every
            # simulator working at once a slow moment can stop a slider. Many failures mean something is
            # broken, and are not retried.
            failed = [row['check'] for row in report['results'] if not row['passed']]
            second = {}
            if 0 < len(failed) <= 4:
                quiet_mac()
                again, _ = self.sweep_once(mode, f'{self.name}-{layout}-retry', pid, only=failed)
                second = {row['check']: row for row in (again or {}).get('results', []) if row['passed']}
            for row in report['results']:
                word = row['check'].split()[0]
                retried = not row['passed'] and row['check'] in second
                self.results.add(self.name, layout, f'{mode}: {row["check"]}', word if word in COMMANDS else 'describe-ui',
                                 row['passed'] or retried, row['seconds'], row['error'], retried=retried)
            self.say(f'{layout} {mode} sweep {report["passed"]}/{report["total"]}'
                     + (f', {len(second)} more on a second try' if second else '') + f' in {time.time() - started:.0f} s')

    def sweep_once(self, mode, label, pid, only=()):
        command = [sys.executable, SWEEP, '--udid', self.udid, '--mode', mode, '--label', label,
                   '--axe', self.axe_path, '--out', self.results.out / 'sweeps']
        command += ['--device'] if self.device else []
        command += ['--pid'] if pid and mode == 'agent' else []
        command += ['--only', ','.join(only)] if only else []
        with SWEEPS:
            SWEEPING[0] += 1
        try:
            done = run(command, 900)
        finally:
            with SWEEPS:
                SWEEPING[0] -= 1
                SWEEPS.notify_all()
        (self.results.out / 'logs').mkdir(exist_ok=True)
        (self.results.out / 'logs' / f'{label}-{mode}.log').write_text(done.stdout + done.stderr)
        try:
            return json.loads((self.results.out / 'sweeps' / f'{label}-{mode}.json').read_text()), None
        except (OSError, ValueError):
            return None, (done.stderr or done.stdout)[-300:]

    # MARK: Commands outside the input sweep

    def media(self):
        out = self.results.out / 'media'
        out.mkdir(exist_ok=True)

        def screenshot():
            path = out / f'{self.name}.png'
            self.ok('screenshot', '--output', path)
            head = path.read_bytes()[:32]
            width, height = int.from_bytes(head[16:20], 'big'), int.from_bytes(head[20:24], 'big')
            if head[:8] != b'\x89PNG\r\n\x1a\n' or width < 100 or height < 100:
                raise Fail(f'not a full-screen PNG ({width}x{height})')

        def record():
            path = out / f'{self.name}.mp4'
            process = spawn([self.axe_path, 'record-video', '--udid', self.udid, '--output', path],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                time.sleep(1.5)
                for _ in range(2):
                    self.ok('tap', '--id', 'feature.tap')
                    time.sleep(.4)
            finally:
                process.send_signal(signal.SIGINT)
            _, error = process.communicate(timeout=60)
            if process.returncode:
                raise Fail('record-video: ' + error.strip()[-300:])
            data = path.read_bytes()
            if b'ftyp' not in data[:16] or len(data) < 4000:
                raise Fail(f'not an MP4 with frames ({len(data)} bytes)')

        def stream():
            process = spawn([self.axe_path, 'stream-video', '--udid', self.udid, '--format', 'raw', '--fps', '5'],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            frames = []

            def read():
                while len(frames) < 3:
                    header = process.stdout.read(4)
                    if len(header) < 4:
                        return
                    frames.append(process.stdout.read(int.from_bytes(header, 'big')))
            reader = threading.Thread(target=read, daemon=True)
            reader.start()
            deadline = time.time() + 20
            while reader.is_alive() and time.time() < deadline:
                self.axe('tap', '--id', 'feature.tap')
                reader.join(1)
            process.terminate()
            try:
                process.wait(10)
            except subprocess.TimeoutExpired:
                process.kill()
            if len(frames) < 3 or not all(frame[:2] == b'\xff\xd8' for frame in frames):
                raise Fail(f'{len(frames)} JPEG frames arrived: ' + process.stderr.read().decode()[-200:])

        self.check('screenshot saves a full-screen PNG', 'screenshot', screenshot)
        self.check('record-video records an MP4 until SIGINT', 'record-video', record)
        self.check('stream-video streams JPEG frames', 'stream-video', stream)

    def readers(self):
        def displays():
            screen = self.result('displays')['activeScreen']
            if not (screen['width'] > 0 and screen['height'] > 0):
                raise Fail('no active screen size')
        self.check('displays reads the active screen', 'displays', displays)
        self.check('doctor says ready', 'doctor', lambda: expect(self.result('doctor')['ready'], 'not ready'))
        self.check('describe-ui prints the Playground tree', 'describe-ui',
                   lambda: expect('feature.tap' in json.dumps(self.roots()), 'no feature.tap in the tree'))

    def simulator_commands(self, stub_url):
        def settings():
            before = self.result('settings', 'show')['appearance']
            other = 'dark' if before == 'light' else 'light'
            try:
                if self.result('settings', 'set', '--appearance', other)['appearance'] != other:
                    raise Fail('the appearance did not change')
            finally:
                self.result('settings', 'set', '--appearance', before)
            if self.result('settings', 'show')['appearance'] != before:
                raise Fail('the appearance was not restored')

        def clipboard():
            text = 'AXe smoke ' + uuid.uuid4().hex[:8]
            # Simulators share the Mac's pasteboard, so a copy on another target between this copy and
            # its readback replaces it: the targets take turns.
            with PASTEBOARD:
                self.ok('clipboard', 'copy', '--stdin', input=text)
                pasted = must(['xcrun', 'simctl', 'pbpaste', self.udid])
            if pasted != text:
                raise Fail(f'the clipboard holds {pasted[:40]!r}')

        def serve():
            before = self.taps()
            done = run([self.axe_path, 'serve', '--udid', self.udid], 120,
                       input='ping\ndescribe-ui\ntap --id feature.tap\n')
            replies = [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
            answers = [r for r in replies if r.get('command') != 'serve']  # the first line says it is ready
            if done.returncode or len(answers) != 3 or any(r['didError'] for r in answers):
                raise Fail(f'serve answered {done.stdout[-300:]} {done.stderr[-200:]}')
            self.wait_taps(before + 1)

        def batch():
            before = self.taps()
            self.ok('batch', '--step', 'tap --id feature.tap', '--step', 'sleep 0.3', '--step', 'tap --id feature.tap')
            self.wait_taps(before + 2)

        def agent():
            before = self.taps()
            env = dict(os.environ, TYPESAFE_API_KEY='smoke')
            done = self.axe('agent', 'Tap the Tap counter once', '--base-url', stub_url, '--max-steps', '4', '--json',
                            timeout=180, env=env)
            if done.returncode:
                raise Fail('agent: ' + (done.stderr or done.stdout).strip()[-300:])
            self.wait_taps(before + 1)

        def rotate():
            before = self.result('displays')['activeScreen']['orientation']
            self.ok('rotate', 'left')
            turned = self.result('displays')['activeScreen']['orientation']
            self.ok('rotate', 'right')
            after = self.result('displays')['activeScreen']['orientation']
            if turned == before or after != before:
                raise Fail(f'orientation {before} -> {turned} -> {after}')

        self.check('settings set changes the appearance and back', 'settings', settings)
        self.check('clipboard copy reaches the simulator pasteboard', 'clipboard', clipboard)
        self.check('serve runs ping, describe-ui and a tap', 'serve', serve)
        self.check('batch runs two taps', 'batch', batch)
        self.check('agent taps the counter through the TypeSafe stand-in', 'agent', agent)
        self.check('rotate left then right', 'rotate', rotate)

    def home(self):
        def press():
            self.ok('button', 'home')
            deadline = time.time() + 10
            while any(r.get('AXLabel') == 'AxePlayground' for r in self.roots()):
                if time.time() > deadline:
                    raise Fail('the Playground stayed in front')
                time.sleep(.5)
        self.check('button home leaves the app', 'button', press)
        self.launch()

    # MARK: The run for each kind of target

    def prepare(self, app):
        stale = run(['pgrep', '-u', str(os.getuid()), '-f', rf'axe (hid-broker|slider-read-worker).*{self.udid}']).stdout.split()
        for pid in stale:
            run(['kill', pid])
        if self.device:
            # A locked phone fails every check; say so once instead.
            reply = json.loads(run([self.axe_path, '--output', 'json', 'doctor', '--udid', self.udid], 120).stdout or '{}')
            if reply.get('didError'):
                raise Fail(f'{reply["data"].get("result", {}).get("name", self.udid)} is not ready: '
                           + reply['error']['message'] + ' Then run again.')
            if app:
                must(['xcrun', 'devicectl', 'device', 'install', 'app', '--device', self.udid, app], 300)
            return
        listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices']))['devices']
        state = next(d['state'] for rows in listed.values() for d in rows if d['udid'] == self.udid)
        if state != 'Booted':
            self.say('booting')
            run(['xcrun', 'simctl', 'boot', self.udid])
            must(['xcrun', 'simctl', 'bootstatus', self.udid, '-b'], 300)
            deadline = time.time() + 120
            while self.axe('displays').returncode and time.time() < deadline:
                time.sleep(2)
        if shutil.which('flowdeck'):
            run(['flowdeck', 'simulator', 'keyboard', 'hardware', 'off', '--simulator', self.udid, '--json'], 60)
        must(['xcrun', 'simctl', 'install', self.udid, app], 180)

    def go(self, app, stub_url):
        started = time.time()
        try:
            self.prepare(app)
            getattr(self, 'run_' + self.kind)(stub_url)
        except Stopped:
            return
        except (Fail, subprocess.TimeoutExpired, KeyError, StopIteration, ValueError, OSError) as failure:
            self.results.add(self.name, self.stage, 'target set-up', 'describe-ui', False, 0, str(failure) or type(failure).__name__)
        self.say(f'done in {time.time() - started:.0f} s')

    def run_iphone(self, stub_url, sweep=True):
        self.upright()
        if sweep:
            self.sweep('full')
        self.stage = 'commands'
        self.launch()  # back to the top of the page, where the sweep's scrolling left the counter clipped
        self.readers()
        self.media()
        self.simulator_commands(stub_url)
        def refused():
            done = self.axe('device-port')
            expect(done.returncode == 1 and done.stderr.startswith('Error: '), f'exit {done.returncode}: {done.stderr[-200:]}')
        self.check('device-port refuses a simulator with a plain error', 'device-port', refused)
        self.home()

        def shutdown():
            self.ok('shutdown', timeout=120)
            listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices']))['devices']
            state = next(d['state'] for rows in listed.values() for d in rows if d['udid'] == self.udid)
            if state != 'Shutdown':
                raise Fail('simctl reports ' + state)
        self.check('shutdown stops the simulator', 'shutdown', shutdown)
        # Booted again, so the next run starts at once.
        run(['xcrun', 'simctl', 'boot', self.udid])
        run(['xcrun', 'simctl', 'bootstatus', self.udid, '-b'], 300)

    def run_commands(self, stub_url):
        # The matrix checks every input in depth but never calls settings, serve, agent, device-port or
        # shutdown; make e2e runs this after it so that one run proves every command.
        self.run_iphone(stub_url, sweep=False)

    def run_older(self, stub_url):
        self.upright()
        self.sweep('full')
        self.stage = 'commands'
        self.readers()
        self.check('screenshot saves a full-screen PNG', 'screenshot', lambda: self.ok('screenshot', '--output',
                   self.results.out / f'{self.name}.png'))

    def run_ipad(self, stub_url):
        if self.result('split-view', 'status').get('split'):
            run([self.axe_path, 'split-view', 'full', 'left', '--udid', self.udid])
        run(['xcrun', 'simctl', 'terminate', self.udid, 'com.apple.Preferences'])
        self.upright()
        self.sweep('full')
        self.stage = 'commands'
        self.launch()
        self.readers()
        self.media()
        self.simulator_commands(stub_url)
        self.home()
        self.split_stage()

    def run_duo(self, stub_url):
        if self.result('split-view', 'status').get('split'):
            run([self.axe_path, 'split-view', 'full', 'right', '--udid', self.udid])
        run(['xcrun', 'simctl', 'terminate', self.udid, 'com.apple.Preferences'])
        self.stage = 'outer'
        self.check('hinge set closed makes the outer screen active', 'hinge', lambda: self.posture('closed', 'outer'))
        self.upright()
        self.sweep('outer')
        self.stage = 'inner'
        self.check('hinge set open makes the inner screen active', 'hinge', lambda: self.posture('open', 'inner'))
        self.upright()
        self.sweep('inner')
        self.stage = 'commands'
        self.launch()
        self.readers()
        self.media()
        self.simulator_commands(stub_url)
        self.home()
        self.split_stage(landscape=True)

    def run_device(self, stub_url):
        self.launch()
        self.sweep('full')
        self.stage = 'commands'
        # Back to the top of the page: a device's tree holds only what is on screen, and the sweep's
        # scrolling leaves the counter above it.
        self.launch()
        self.readers()
        self.media()
        self.check('device-port prints the line that finds the port', 'device-port', lambda: self.ok('device-port'))
        self.device_split_stage()
        self.home()

    def portrait(self):
        """The sweeps expect the Playground upright: in landscape a short screen hides the slider and switch,
        and AXe rightly refuses an element that is off screen. A full e2e can leave a screen turned, and a
        folded Duo's outer screen keeps the orientation it had. The screen must still be upright a second
        after it turned, with the app in front."""
        for _ in range(6):
            screen = self.result('displays')['activeScreen']
            if screen['orientation'] == 'portrait':
                time.sleep(1)
                screen = self.result('displays')['activeScreen']
                if screen['orientation'] == 'portrait':
                    self.say(f'{self.stage}: {screen.get("role")} screen {screen["width"]}x{screen["height"]} upright')
                    return
            else:
                self.ok('rotate', 'left')
        raise Fail('the screen did not stay in portrait')

    def upright(self):
        self.launch()
        self.portrait()

    def posture(self, angle, role):
        reply = self.result('hinge', 'set', angle, timeout=60)
        screen = self.result('displays')['activeScreen']
        if screen.get('role') != role:
            raise Fail(f'hinge {json.dumps(reply)[:120]}; active screen {screen.get("role")}')

    def both(self):
        deadline = time.time() + 20
        while time.time() < deadline:
            if len([r for r in self.roots() if r.get('children')]) == 2:
                return
            time.sleep(.5)
        raise Fail('two applications did not appear side by side')

    def split_stage(self, landscape=False):
        """The Playground on the left, Settings beside it, swapped, and the sweep in the right half, which
        needs the app's process named. It ends as PlaygroundPadWindowTests ends: Settings on the left when
        the Playground fills the screen from the right, then closed. iPadOS keeps a closed app's window
        place, and Settings kept on the right comes back beside the Playground at its next tiling, where
        that suite expects the home screen (iPad Air simulator, iOS 27.3)."""
        self.stage = 'split'
        try:
            if landscape:
                self.ok('rotate', 'left')  # the Duo's inner screen splits only in landscape
            self.split(first='left')
            self.sweep('split-left', pid=True, modes=('plain',))
            self.check('split-view swap exchanges the halves', 'split-view', lambda: self.ok('split-view', 'swap'))
            self.both()
            self.sweep('split-right', pid=True)
        finally:
            run([self.axe_path, 'split-view', 'full', 'right', '--udid', self.udid])
            run(['xcrun', 'simctl', 'terminate', self.udid, 'com.apple.Preferences'])
            if landscape:
                self.portrait()

    def split(self, first):
        def arrange():
            self.ok('split-view', first)
            if self.device:
                must(['xcrun', 'devicectl', 'device', 'process', 'launch', '--device', self.udid, 'com.apple.Preferences'], 90)
            else:
                must(['xcrun', 'simctl', 'launch', self.udid, 'com.apple.Preferences'])
            time.sleep(2)
            if 'home screen' in self.ok('split-view', 'status'):
                self.ok('split-view', 'right' if first == 'left' else 'left')
            self.both()
            if not self.result('split-view', 'status').get('split'):
                raise Fail('split-view status does not report a split')
        self.check(f'split-view {first} puts two apps side by side', 'split-view', arrange)

    def device_split_stage(self):
        """Split view on a physical iPhone Duo, which is app layout and not a setting: the Playground and
        Settings side by side, the sweep in the right half (both modes) and the left half (plain), then the
        Playground on the whole screen again. It needs the inner screen in landscape. A folded phone is
        skipped, since nothing here can open it; a phone held upright is turned and turned back."""
        screen = self.result('displays')['activeScreen']
        if screen.get('role') != 'inner':
            self.say('split view skipped: the inner screen is not in use')
            return
        self.stage = 'split'
        upright = screen.get('orientation') == 'portrait'
        try:
            if upright:
                self.ok('rotate', 'left')
            self.launch()
            self.split(first='left')
            self.check('split-view swap exchanges the halves', 'split-view', lambda: self.swapped('right'))
            self.sweep('split-right', pid=True)
            self.check('split-view swap brings the Playground back to the left', 'split-view', lambda: self.swapped('left'))
            self.sweep('split-left', pid=True, modes=('plain',))
        finally:
            self.unsplit()
            if upright:
                run([self.axe_path, 'rotate', 'right', '--udid', self.udid])

    def swapped(self, side):
        self.ok('split-view', 'swap')
        status = self.result('split-view', 'status')
        if status.get(side) != 'AxePlayground' or not status.get('left') or not status.get('right'):
            raise Fail(f'after the swap: {json.dumps(status)}')

    def unsplit(self):
        """The Playground on the whole screen, from whichever half it is in."""
        done = run([self.axe_path, '--output', 'json', 'split-view', 'status', '--udid', self.udid], 60)
        try:
            status = json.loads(done.stdout)['data']
            status = status.get('result', status)
        except (ValueError, KeyError):
            return
        if status.get('split'):
            side = 'right' if status.get('right') == 'AxePlayground' else 'left'
            run([self.axe_path, 'split-view', 'full', side, '--udid', self.udid], 60)


# MARK: Builds

def build_axe(args):
    if args.axe:
        return str(Path(args.axe).resolve())
    print('Building AXe', flush=True)
    log = CACHE / 'axe-build.log'
    with open(log, 'w') as output:
        for command in (['/bin/bash', 'scripts/build.sh', 'frameworks-if-needed'], ['swift', 'build']):
            if subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT).returncode:
                sys.exit(f'The AXe build failed: {log}')
    return run(['swift', 'build', '--show-bin-path'], cwd=ROOT).stdout.strip() + '/axe'


def build_playground(platform, extra=()):
    """The Playground, built once per change to its sources and kept in the cache."""
    stamp = tree_hash(ROOT / 'AxePlaygroundApp', skip=('.xcodeproj',))
    folder = CACHE / f'playground-{platform}'
    product = 'Debug-iphonesimulator' if platform == 'simulator' else 'Debug-iphoneos'
    app = folder / 'derived/Build/Products' / product / 'AxePlayground.app'
    if (folder / 'stamp').exists() and (folder / 'stamp').read_text() == stamp and app.is_dir():
        return app
    print(f'Building the Playground for the {platform}', flush=True)
    (folder / 'project').mkdir(parents=True, exist_ok=True)
    must(['xcodegen', 'generate', '--spec', ROOT / 'AxePlaygroundApp/project.yml', '--project', folder / 'project'])
    destination = 'generic/platform=iOS Simulator' if platform == 'simulator' else 'generic/platform=iOS'
    command = ['xcodebuild', 'build', '-project', folder / 'project/AxePlayground.xcodeproj', '-scheme', 'AxePlayground',
               '-configuration', 'Debug', '-destination', destination, '-derivedDataPath', folder / 'derived', *extra]
    done = run(command, 1200)
    (folder / 'build.log').write_text(done.stdout + done.stderr)
    if done.returncode or not app.is_dir():
        sys.exit(f'The Playground build failed: {folder / "build.log"}')
    (folder / 'stamp').write_text(stamp)
    return app


def build_mirror_viewer():
    """The AXe Mirror app for the simulator, built as scripts/e2e-mirror.py builds it and kept in the cache."""
    stamp = tree_hash(ROOT / 'AXeMirror', skip=('.xcodeproj',))
    folder = CACHE / 'mirror'
    app = folder / 'derived/Build/Products/Debug-iphonesimulator/AXe Mirror.app'
    if (folder / 'stamp').exists() and (folder / 'stamp').read_text() == stamp and app.is_dir():
        return app
    print('Building the AXe Mirror app', flush=True)
    folder.mkdir(parents=True, exist_ok=True)
    must(['xcodegen', 'generate', '--spec', ROOT / 'AXeMirror/project.yml'])
    done = run(['xcodebuild', '-project', ROOT / 'AXeMirror/AXeMirror.xcodeproj', '-scheme', 'AXeMirror', '-configuration',
                'Debug', '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', folder / 'derived',
                'CODE_SIGNING_ALLOWED=NO', 'build'], 1800)
    (folder / 'build.log').write_text(done.stdout + done.stderr)
    if done.returncode or not app.is_dir():
        sys.exit(f'The AXe Mirror build failed: {folder / "build.log"}')
    (folder / 'stamp').write_text(stamp)
    return app


# MARK: Simulators

def version(text):
    return [int(part) for part in text.split('.')]


def simulators(args):
    """The dedicated e2e simulators, found as make e2e finds them; the older-runtime iPhone is created if missing."""
    sdk = run(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-version']).stdout.strip()
    runtimes = [r for r in json.loads(must(['xcrun', 'simctl', 'list', '-j', 'runtimes', 'available']))['runtimes']
                if r.get('platform') == 'iOS' and version(r['version']) <= version(sdk)]
    runtimes.sort(key=lambda r: (version(r['version']), r['buildversion']))
    devices = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices', 'available']))['devices']

    def find(kind, runtimes, create):
        fitting = [(r, t) for t in TYPES[kind] for r in runtimes
                   if any(s['identifier'] == t for s in r.get('supportedDeviceTypes', []))]
        if not fitting:
            return None, None
        runtime, device_type = max(fitting, key=lambda pair: (version(pair[0]['version']), -TYPES[kind].index(pair[1])))
        name = f'{NAMES[kind]} iOS {runtime["version"]}'
        found = [d['udid'] for d in devices.get(runtime['identifier'], []) if d['name'] == name]
        if found:
            return found[0], runtime['version']
        if not create:
            return None, None
        print(f'Creating simulator "{name}"', flush=True)
        return must(['xcrun', 'simctl', 'create', name, device_type, runtime['identifier']]).strip(), runtime['version']

    chosen = {}
    for kind in ('iphone', 'ipad', 'duo'):
        override = os.environ.get(f'AXE_E2E_{kind.upper()}_UDID')
        chosen[kind] = override or find(kind, runtimes, create=True)[0]
    newest = version(runtimes[-1]['version'])[0] if runtimes else 0
    older, older_version = find('iphone', [r for r in runtimes if version(r['version'])[0] < newest], create=True)
    if older:
        chosen['iphone-' + older_version] = older
    return chosen


# MARK: The run

def global_checks(results, axe, simulator_udids, out):
    def check(name, command, body):
        started = time.time()
        try:
            body()
            results.add('mac', 'commands', name, command, True, round(time.time() - started, 2))
        except (Fail, subprocess.TimeoutExpired, KeyError, ValueError, OSError) as failure:
            results.add('mac', 'commands', name, command, False, round(time.time() - started, 2), str(failure))

    def listed():
        rows = json.loads(must([axe, '--output', 'json', 'list-simulators']))['data']['result']['simulators']
        missing = [u for u in simulator_udids if u not in {r['udid'] for r in rows}]
        if missing:
            raise Fail('not listed: ' + ', '.join(missing))

    def skill():
        destination = out / 'skill'
        must([axe, 'init', '--dest', destination, '--client', 'claude'])
        if not list(destination.rglob('SKILL.md')):
            raise Fail('no SKILL.md installed')
        if 'axe' not in must([axe, 'init', '--print']):
            raise Fail('init --print printed no skill')

    check('--version', '--version', lambda: expect(must([axe, '--version']).strip(), 'no version'))
    check('list-simulators lists every target', 'list-simulators', listed)
    check('list-devices answers', 'list-devices', lambda: json.loads(must([axe, '--output', 'json', 'list-devices'], 120)))
    check('init installs and prints the skill', 'init', skill)
    check('remote devices --json lists the paired viewers', 'remote', lambda: json.loads(must([axe, 'remote', 'devices', '--json']))['viewers'])
    check('remote builds --json lists the builds on offer', 'remote', lambda: json.loads(must([axe, 'remote', 'builds', '--json']))['builds'])


def mirror(results, axe, playground, viewer):
    """The whole AXe Mirror e2e: about five minutes, alongside the other targets."""
    started = time.time()
    try:
        env = dict(os.environ, AXE_BIN_PATH=axe, AXE_MIRROR_E2E_PLAYGROUND_APP=str(playground),
                   AXE_MIRROR_E2E_VIEWER_APP=str(viewer))
        done = run([sys.executable, ROOT / 'scripts/e2e-mirror.py'], 1500, env=env, cwd=ROOT)
        (results.out / 'logs').mkdir(exist_ok=True)
        (results.out / 'logs/mirror.log').write_text(done.stdout + done.stderr)
        for line in done.stdout.splitlines():
            match = re.match(r'\s*(PASS|FAIL)\w*\s+(.*)', line)
            if match:
                results.add('mirror', 'mirror', match.group(2)[:160], 'remote', match.group(1) == 'PASS')
        summary = re.search(r'(\d+) passed, (\d+) failed', done.stdout)
        if not summary or done.returncode:
            results.add('mirror', 'mirror', 'e2e-mirror.py finished', 'remote', False, 0, (done.stdout + done.stderr)[-300:])
        results.say('mirror', (summary.group(0) if summary else 'no summary') + f' in {time.time() - started:.0f} s')
    except Stopped:
        return
    except (Fail, SystemExit, subprocess.TimeoutExpired) as failure:
        results.add('mirror', 'mirror', 'e2e-mirror.py ran', 'remote', False, 0, str(failure))


def report(results, targets, seconds, interrupted=False):
    rows = list(results.rows)
    failed = [r for r in rows if not r['passed'] and not r['known']]
    known = [r for r in rows if not r['passed'] and r['known']]
    retried = [r for r in rows if r.get('retried')]
    lines = [f'# AXe smoke: {"INTERRUPTED" if interrupted else "PASS" if not failed else "FAIL"}', '']
    if interrupted:
        lines += ['The run was stopped before its end. These are the checks that had finished.', '']
    lines += [f'{sum(r["passed"] for r in rows)} passed ({len(retried)} on a second try), {len(failed)} failed, '
              f'{len(known)} known, in {seconds:.0f} s', '',
              '| Target | Stage | Passed | Failed |', '|---|---|---|---|']
    order = []
    for r in rows:
        if (r['target'], r['stage']) not in order:
            order.append((r['target'], r['stage']))
    for target, stage in order:
        group = [r for r in rows if r['target'] == target and r['stage'] == stage]
        bad = [r for r in group if not r['passed']]
        lines.append(f'| {target} | {stage} | {len(group) - len(bad)}/{len(group)} | '
                     + ', '.join(('(known) ' if r['known'] else '') + r['check'] for r in bad) + ' |')
    used = {r['command'] for r in rows}
    broken = {r['command'] for r in failed}
    lines += ['', f'Commands exercised: {len(used & set(COMMANDS))} of {len(COMMANDS)}']
    if set(COMMANDS) - used:
        lines.append('Not exercised: ' + ', '.join(sorted(set(COMMANDS) - used)))
    if broken:
        lines.append('Commands with failures: ' + ', '.join(sorted(broken)))
    if failed or known:
        lines += ['', '## Failures', '']
        for r in failed + known:
            lines.append(f'- {"(known: " + r["known"] + ") " if r["known"] else ""}**{r["target"]} {r["stage"]}** '
                         f'{r["check"]}: {(r["error"] or "")[:300]}')
    if retried:
        lines += ['', '## Passed on a second try', '']
        lines += [f'- **{r["target"]} {r["stage"]}** {r["check"]}: first try {(r["error"] or "the app record did not change")[:200]}'
                  for r in retried]
    text = '\n'.join(lines) + '\n'
    (results.out / 'summary.md').write_text(text)
    (results.out / 'results.json').write_text(json.dumps(dict(seconds=round(seconds), targets=targets, rows=rows,
                                                              interrupted=interrupted), indent=1))
    print('\n' + text + f'\nResults: {results.out}', flush=True)
    return 130 if interrupted else 1 if failed else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--axe', help='the axe to test (default: build the SwiftPM debug build here)')
    parser.add_argument('--device', action='append', default=[], help='also check this physical device (repeatable)')
    parser.add_argument('--only', default='', help='comma-separated targets: iphone, ipad, duo, iphone-<version> (or older), commands, mirror, device')
    parser.add_argument('--no-mirror', action='store_true', help='skip the AXe Mirror e2e (it needs the internet)')
    parser.add_argument('--out', help='results folder (default: e2e-results/smoke-<time>)')
    args = parser.parse_args()
    wanted = [w for w in args.only.split(',') if w]

    def picked(name):
        return not wanted or any(name == w or (w == 'device' and name.startswith('device-'))
                                 or (w == 'older' and name.startswith('iphone-'))
                                 or (w == 'commands' and name == 'iphone') for w in wanted)

    def kind(name):
        if name.startswith('iphone-'):
            return 'older'
        # The newest iPhone skips its sweep when only its commands were asked for.
        return 'commands' if name == 'iphone' and 'commands' in wanted and 'iphone' not in wanted else name

    CACHE.mkdir(parents=True, exist_ok=True)
    out = Path(args.out or ROOT / 'e2e-results' / time.strftime('smoke-%Y%m%dT%H%M%S'))
    out.mkdir(parents=True, exist_ok=True)
    idle = cpu_idle()
    if idle < 50:
        print(f'Warning: the Mac is busy ({100 - idle:.0f}% of its processors in use); timing-sensitive checks '
              'may fail.', flush=True)
    os.environ['DEVELOPER_DIR'] = os.environ.get('DEVELOPER_DIR') or run(['xcode-select', '-p']).stdout.strip()
    chosen = {name: udid for name, udid in simulators(args).items() if udid and picked(name)}
    held = [device['name'] for _, device in e2e_cleanup.quarantines(e2e_cleanup.simulators())
            if device and device['udid'] in chosen.values()]
    if held:
        sys.exit('Input is quarantined on ' + ', '.join(held) + ' from an earlier run, so every input check '
                 'would be refused. Run `make cleanup`, then run this again.')
    hub = Path(os.environ['DEVELOPER_DIR']).parent / 'Applications/DeviceHub.app'
    if hub.is_dir():
        run(['open', '-g', hub])

    axe = build_axe(args)
    playground = build_playground('simulator', ['CODE_SIGNING_ALLOWED=NO'])
    device_app = None
    if args.device:
        extra = ['-allowProvisioningUpdates'] if os.environ.get('AXE_E2E_ALLOW_PROVISIONING_UPDATES') == '1' else []
        device_app = build_playground('device', extra)
    viewer = build_mirror_viewer() if not args.no_mirror and picked('mirror') else None
    results = Results(out)
    stub = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Stub)
    threading.Thread(target=stub.serve_forever, daemon=True).start()
    stub_url = f'http://127.0.0.1:{stub.server_address[1]}'

    targets = [Target(results, axe, name, udid, kind(name)) for name, udid in chosen.items()]
    targets += [Target(results, axe, 'device-' + udid[:8], udid, 'device', device=True)
                for udid in args.device if picked('device-' + udid[:8])]
    print(f'AXe {must([axe, "--version"]).strip()}  Xcode {os.environ["DEVELOPER_DIR"]}', flush=True)
    for target in targets:
        print(f'  {target.name:14} {target.udid}', flush=True)
    boot_together(axe, [t.udid for t in targets if not t.device]
                  + (mirror_simulators() if not args.no_mirror and picked('mirror') else []))
    started = time.time()
    # Daemon threads: a second Ctrl-C, during the tidy-up, leaves at once.
    threads = [threading.Thread(target=t.go, args=(device_app if t.device else playground, stub_url), daemon=True)
               for t in targets]
    if not args.no_mirror and picked('mirror'):
        threads.append(threading.Thread(target=mirror, args=(results, axe, playground, viewer), daemon=True))
    terminated = []

    def terminate(*_):
        terminated.append(True)
        raise KeyboardInterrupt

    signal.signal(signal.SIGTERM, terminate)
    interrupted = False
    try:
        for thread in threads:
            thread.start()
        global_checks(results, axe, [t.udid for t in targets if not t.device], out)
        for thread in threads:
            thread.join()
    except (KeyboardInterrupt, Stopped):
        interrupted = True
        STOP.set()
        print('\nStopping: ending the commands in flight and tidying up. Ctrl-C again leaves at once.', flush=True)
        stop_children(nudge=bool(terminated))
        for thread in threads:
            if thread.is_alive():
                thread.join(20)
        e2e_cleanup.clean()
    stub.shutdown()
    sys.exit(report(results, {t.name: t.udid for t in targets}, time.time() - started, interrupted))


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:       # stopped while building, before any check ran
        sys.exit(130)
