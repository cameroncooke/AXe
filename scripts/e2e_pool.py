"""The pool: every check the harness can run, and the order each kind of target runs its stages in.

A check says which targets it runs on, which stage of a target's run it belongs to, and its tier. SMOKE
checks are one pass per command and run in every tier; E2E checks go deeper and run only in the full run,
so a smoke run is always a subset of the full one. The Swift suites of the simulator matrix are E2E checks
too; they are listed in scripts/playground-suite-counts.json and run by the harness's `matrix`.

`scripts/e2e.py --list` prints the pool."""
import hashlib, json, os, re, signal, socket, subprocess, threading, time, uuid
from pathlib import Path

from e2e_harness import (CACHE, E2E, FUNDAMENTALS, PASTEBOARD, ROOT, Fail, check, element, expect, must, run, spawn, value,
                         walk, CHILDREN, CHILDREN_LOCK, Runner)

SIMULATORS = ('iphone', 'ipad', 'duo', 'older')
NEWEST = ('iphone', 'ipad', 'duo')
DEVICE = ('device',)
EVERY = SIMULATORS + DEVICE

# MARK: Fundamentals. Each needs the one before, and nothing else can pass without all of them.

SIMULATOR_FUNDAMENTALS = ['the simulator is booted and reports its screens', 'the Playground installs and starts',
                          'describe-ui reads the Playground', "the Playground's own record can be read"]
DEVICE_FUNDAMENTALS = ['doctor says the device is ready', 'the Playground installs and starts',
                       'describe-ui reads the Playground', "the Playground's own record can be read"]


def end_stale_helpers(t):
    stale = run(['pgrep', '-u', str(os.getuid()), '-f', rf'axe .*(broker|slider-read-worker).*{t.udid}']).stdout.split()
    for pid in stale:
        run(['kill', pid])


@check('the simulator is booted and reports its screens', 'displays', SIMULATORS, FUNDAMENTALS, setup=True)
def booted(t):
    end_stale_helpers(t)
    if t.simulator_state() != 'Booted':
        t.say('booting')
        run(['xcrun', 'simctl', 'boot', t.udid])
        must(['xcrun', 'simctl', 'bootstatus', t.udid, '-b'], 300)
    deadline = time.time() + 120
    while t.axe('displays').returncode:
        expect(time.time() < deadline, 'axe displays did not answer within 120 s of the boot')
        time.sleep(2)
    # The keyboard checks need the software keyboard, which shows only with hardware keyboard input off.
    t.ok('settings', 'set', '--hardware-keyboard', 'off')


@check('doctor says the device is ready', 'doctor', DEVICE, FUNDAMENTALS, setup=True)
def device_ready(t):
    end_stale_helpers(t)
    data, error, reply = t.json('doctor', '--restart-device-service')
    report = data.get('result', data)
    # A locked phone fails every check; say so once instead.
    expect(not error, f'{report.get("name", t.udid)} is not ready: ' + (reply.get('error') or {}).get('message', ''))
    expect(report.get('ready') is True, f'not ready: {json.dumps(report)[:240]}')
    return report.get('name')


@check('the Playground installs and starts', 'describe-ui', EVERY, FUNDAMENTALS, setup=True)
def installs(t):
    if t.device:
        must(['xcrun', 'devicectl', 'device', 'install', 'app', '--device', t.udid, t.app], 300)
    else:
        must(['xcrun', 'simctl', 'install', t.udid, t.app], 180)
    t.start()


@check('describe-ui reads the Playground', 'describe-ui', EVERY, FUNDAMENTALS, setup=True)
def reads_tree(t):
    t.shown('feature.tap', seconds=30)
    screen = t.result('displays')['activeScreen']
    return f'{screen.get("role") or "the"} screen, {screen["width"]:g}x{screen["height"]:g} {screen.get("orientation")}'


@check("the Playground's own record can be read", 'describe-ui', EVERY, FUNDAMENTALS, setup=True)
def reads_record(t):
    expect('counts' in t.state(), 'the record has no counts')


# MARK: The input sweep, one row per input, in every layout

@check('input sweep, plain', 'tap', EVERY, ('full', 'outer', 'inner', 'split-left', 'split-right'), rows=True)
def sweep_plain(t):
    t.sweep('plain', pid=t.stage.startswith('split'))


@check('input sweep, agent mode', 'tap', EVERY, ('full', 'outer', 'inner', 'split-right'), rows=True)
def sweep_agent(t):
    t.sweep('agent', pid=t.stage.startswith('split'))


# MARK: Every command that is not input, one pass each

@check('displays reads the active screen', 'displays', EVERY, 'commands')
def displays(t):
    screen = t.result('displays')['activeScreen']
    expect(screen['width'] > 0 and screen['height'] > 0, 'no active screen size')


@check('doctor says ready', 'doctor', EVERY, 'commands')
def doctor(t):
    expect(t.result('doctor')['ready'], 'not ready')


@check('describe-ui prints the Playground tree', 'describe-ui', EVERY, 'commands')
def describe(t):
    expect('feature.tap' in json.dumps(t.roots()), 'no feature.tap in the tree')


@check('screenshot saves a full-screen PNG', 'screenshot', EVERY, 'commands')
def screenshot(t):
    path = t.folder / 'screenshot.png'
    t.ok('screenshot', '--output', path)
    head = path.read_bytes()[:32]
    width, height = int.from_bytes(head[16:20], 'big'), int.from_bytes(head[20:24], 'big')
    expect(head[:8] == b'\x89PNG\r\n\x1a\n' and width >= 100 and height >= 100, f'not a full-screen PNG ({width}x{height})')


@check('record-video records an MP4 until SIGINT', 'record-video', NEWEST + DEVICE, 'commands')
def record(t):
    path = t.folder / 'record.mp4'
    process = spawn([t.axe_path, 'record-video', '--udid', t.udid, '--output', path],
                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        time.sleep(1.5)
        for _ in range(2):
            t.ok('tap', '--id', 'feature.tap')
            time.sleep(.4)
    finally:
        process.send_signal(signal.SIGINT)
    _, error = process.communicate(timeout=60)
    expect(not process.returncode, 'record-video: ' + error.strip()[-300:])
    data = path.read_bytes()
    expect(b'ftyp' in data[:16] and len(data) >= 4000, f'not an MP4 with frames ({len(data)} bytes)')


@check('stream-video streams JPEG frames', 'stream-video', NEWEST + DEVICE, 'commands')
def stream(t):
    process = spawn([t.axe_path, 'stream-video', '--udid', t.udid, '--format', 'raw', '--fps', '5'],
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
        t.axe('tap', '--id', 'feature.tap')
        reader.join(1)
    process.terminate()
    try:
        process.wait(10)
    except subprocess.TimeoutExpired:
        process.kill()
    expect(len(frames) >= 3 and all(frame[:2] == b'\xff\xd8' for frame in frames),
           f'{len(frames)} JPEG frames arrived: ' + process.stderr.read().decode()[-200:])


@check('settings set changes the appearance and back', 'settings', NEWEST, 'commands')
def settings(t):
    before = t.result('settings', 'show')['appearance']
    other = 'dark' if before == 'light' else 'light'
    try:
        expect(t.result('settings', 'set', '--appearance', other)['appearance'] == other, 'the appearance did not change')
    finally:
        t.result('settings', 'set', '--appearance', before)
    expect(t.result('settings', 'show')['appearance'] == before, 'the appearance was not restored')


@check('clipboard copy reaches the simulator pasteboard', 'clipboard', NEWEST, 'commands')
def clipboard(t):
    text = 'AXe smoke ' + uuid.uuid4().hex[:8]
    # Simulators share the Mac's pasteboard, so a copy on another target between this copy and
    # its readback replaces it: the targets take turns.
    with PASTEBOARD:
        t.ok('clipboard', 'copy', '--stdin', input=text)
        pasted = must(['xcrun', 'simctl', 'pbpaste', t.udid])
    expect(pasted == text, f'the clipboard holds {pasted[:40]!r}')


@check('wait sees a delayed button appear, and one that is gone', 'wait', NEWEST + DEVICE, 'commands')
def wait(t):
    def shows_target():
        # A device's tree keeps hidden views and marks them; the Playground has a hidden button of the same ID.
        def shown(nodes):
            for node in nodes:
                if node.get('hidden') is not True:
                    yield node
                    yield from shown(node.get('children') or [])
        return any(node.get('AXUniqueId') == 'wait.target' for node in shown(t.tree()))

    try:
        t.ok('tap', '--id', 'feature.showWaits')
        t.ok('tap', '--id', 'wait.hide', '--wait-timeout', '10')
        gone = t.result('wait', '--id', 'wait.target', '--state', 'absent', '--timeout', '5')
        expect(gone['state'] == 'absent' and not shows_target(), f'the hidden button: {json.dumps(gone)}')
        _, code, reply = t.json('wait', '--id', 'wait.target', '--timeout', '0')
        expect(code == 'timeout', f'a single read of the hidden button answered {json.dumps(reply)[:240]}')
        # The Playground shows the button three seconds after the tap. A device's tap and first read
        # can take that long, so only a simulator must have read more than once.
        t.ok('tap', '--id', 'wait.start3')
        found = t.result('wait', '--id', 'wait.target', '--element-type', 'Button', '--timeout', '15', timeout=60)
        expect(found['state'] == 'present' and shows_target(), f'the delayed button: {json.dumps(found)}')
        expect(t.device or found['reads'] >= 2, f'the button was there on the first read: {json.dumps(found)}')
        if t.device:
            return   # the capture --agent adds is describe-ui --agent's, which the agent sweep covers
        t.ok('tap', '--id', 'wait.start3')
        _, code, reply = t.json('wait', '--agent', '--label', 'Delayed target', '--timeout', '15', timeout=60)
        expect(code is None and 'Delayed target' in json.dumps(reply.get('data')),
               f'wait --agent returned no capture with the button: {json.dumps(reply)[:300]}')
    finally:
        t.launch()


@check('serve runs ping, describe-ui and a tap', 'serve', NEWEST, 'commands')
def serve(t):
    before = t.taps()
    done = run([t.axe_path, 'serve', '--udid', t.udid], 120, input='ping\ndescribe-ui\ntap --id feature.tap\n')
    replies = [json.loads(line) for line in done.stdout.splitlines() if line.strip()]
    answers = [r for r in replies if r.get('command') != 'serve']  # the first line says it is ready
    expect(not done.returncode and len(answers) == 3 and not any(r['didError'] for r in answers),
           f'serve answered {done.stdout[-300:]} {done.stderr[-200:]}')
    t.wait_taps(before + 1)


@check('batch runs two taps', 'batch', NEWEST, 'commands')
def batch(t):
    before = t.taps()
    t.ok('batch', '--step', 'tap --id feature.tap', '--step', 'sleep 0.3', '--step', 'tap --id feature.tap')
    t.wait_taps(before + 2)


@check('agent taps the counter through the TypeSafe stand-in', 'agent', NEWEST, 'commands')
def agent(t):
    before = t.taps()
    done = t.axe('agent', 'Tap the Tap counter once', '--base-url', t.stub_url, '--max-steps', '4', '--json',
                 timeout=180, env=dict(os.environ, TYPESAFE_API_KEY='smoke'))
    expect(not done.returncode, 'agent: ' + (done.stderr or done.stdout).strip()[-300:])
    t.wait_taps(before + 1)


@check('rotate left then right', 'rotate', NEWEST + DEVICE, 'commands')
def rotate(t):
    before = t.result('displays')['activeScreen']['orientation']
    turn, code, reply = t.json('rotate', 'left')
    expect(code is None, f'rotate left: {code} {reply.get("error", {}).get("message", "")[:200]}')
    turned = t.result('displays')['activeScreen']['orientation']
    t.ok('rotate', 'right')
    after = t.result('displays')['activeScreen']['orientation']
    expect(turned != before and after == before, f'orientation {before} -> {turned} -> {after}')


@check('device-port refuses a simulator with a plain error', 'device-port', ('iphone',), 'commands')
def port_refused(t):
    done = t.axe('device-port')
    expect(done.returncode == 1 and done.stderr.startswith('Error: '), f'exit {done.returncode}: {done.stderr[-200:]}')


@check('device-port prints the line that finds the port', 'device-port', DEVICE, 'commands')
def port(t):
    t.ok('device-port')


@check('button home leaves the app', 'button', NEWEST + DEVICE, 'commands')
def home(t):
    t.ok('button', 'home')
    deadline = time.time() + 10
    try:
        while any(r.get('AXLabel') == 'AxePlayground' for r in t.roots()):
            expect(time.time() < deadline, 'the Playground stayed in front')
            time.sleep(.5)
    finally:
        t.launch()


# MARK: Folding and split view, which also arrange the stage the sweeps then run in

def posture(t, angle, role):
    reply = t.result('hinge', 'set', angle, timeout=60)
    screen = t.result('displays')['activeScreen']
    expect(screen.get('role') == role, f'hinge {json.dumps(reply)[:120]}; active screen {screen.get("role")}')


@check('hinge set closed makes the outer screen active', 'hinge', ('duo',), 'outer', setup=True)
def fold(t):
    posture(t, 'closed', 'outer')


@check('hinge set open makes the inner screen active', 'hinge', ('duo',), 'inner', setup=True)
def unfold(t):
    posture(t, 'open', 'inner')


def both(t):
    deadline = time.time() + 20
    while time.time() < deadline:
        if len([r for r in t.roots() if r.get('children')]) == 2:
            return
        time.sleep(.5)
    raise Fail('two applications did not appear side by side')


@check('split-view left puts two apps side by side', 'split-view', ('ipad', 'duo', 'device'), 'split-left', setup=True)
def split(t):
    t.ok('split-view', 'left')
    if t.device:
        must(['xcrun', 'devicectl', 'device', 'process', 'launch', '--device', t.udid, 'com.apple.Preferences'], 90)
    else:
        must(['xcrun', 'simctl', 'launch', t.udid, 'com.apple.Preferences'])
    time.sleep(2)
    if 'home screen' in t.ok('split-view', 'status'):
        t.ok('split-view', 'right')
    both(t)
    expect(t.result('split-view', 'status').get('split'), 'split-view status does not report a split')


def swapped(t, side):
    t.ok('split-view', 'swap')
    both(t)
    status = t.result('split-view', 'status')
    expect(status.get(side) == 'AxePlayground' and status.get('left') and status.get('right'),
           f'after the swap: {json.dumps(status)}')


@check('split-view swap moves the Playground to the right half', 'split-view', ('ipad', 'duo', 'device'), 'split-right', setup=True)
def swap_right(t):
    swapped(t, 'right')


@check('split-view swap brings the Playground back to the left half', 'split-view', DEVICE, 'split-left', setup=True)
def swap_left(t):
    swapped(t, 'left')


@check('shutdown stops the simulator', 'shutdown', ('iphone',), 'power')
def shutdown(t):
    try:
        t.ok('shutdown', timeout=120)
        expect(t.simulator_state() == 'Shutdown', 'simctl reports ' + t.simulator_state())
    finally:
        # Booted again, so the next run starts at once.
        run(['xcrun', 'simctl', 'boot', t.udid])
        run(['xcrun', 'simctl', 'bootstatus', t.udid, '-b'], 300)


# MARK: The Mac, with no simulator or device

@check('--version', '--version', ('mac',), 'commands')
def axe_version(m):
    expect(must([m.axe_path, '--version']).strip(), 'no version')


@check('list-simulators lists every target', 'list-simulators', ('mac',), 'commands')
def listed(m):
    rows = json.loads(must([m.axe_path, '--output', 'json', 'list-simulators']))['data']['result']['simulators']
    missing = [u for u in m.simulator_udids if u not in {r['udid'] for r in rows}]
    expect(not missing, 'not listed: ' + ', '.join(missing))


@check('list-devices answers', 'list-devices', ('mac',), 'commands')
def devices_listed(m):
    json.loads(must([m.axe_path, '--output', 'json', 'list-devices'], 120))


@check('init installs and prints the skill', 'init', ('mac',), 'commands')
def skill(m):
    destination = m.results.out / 'skill'
    must([m.axe_path, 'init', '--dest', destination, '--client', 'claude'])
    expect(list(destination.rglob('SKILL.md')), 'no SKILL.md installed')
    expect('axe' in must([m.axe_path, 'init', '--print']), 'init --print printed no skill')


@check('remote devices --json lists the paired viewers', 'remote', ('mac',), 'commands')
def remote_devices(m):
    json.loads(must([m.axe_path, 'remote', 'devices', '--json']))['viewers']


@check('remote builds --json lists the builds on offer', 'remote', ('mac',), 'commands')
def remote_builds(m):
    json.loads(must([m.axe_path, 'remote', 'builds', '--json']))['builds']


# MARK: AXe for Mac, with the axe under test inside it
#
# The app is built once a run and started afresh for each check, with a records folder (AXE_REMOTE_HOME)
# and preferences of its own, so it never meets the hosts, viewers or settings of whoever runs this.
# What it does is read two ways: from `axe remote status`, which is what really runs, and from the file
# the app keeps of what its menu shows.

REMOTE_APP = {}
SERVICE_UP = ('starting', 'running', 'ready', 'connected', 'offline')


def remote_app(m):
    if 'path' not in REMOTE_APP:
        out = m.results.out / 'remote-app'
        must(['/bin/bash', ROOT / 'AXeRemote/build-app.sh', '--payload', os.path.dirname(m.axe_path), '--out', out],
             900, env=dict(os.environ, AXE_REMOTE_DERIVED_DATA=str(CACHE / 'remote-app')))
        REMOTE_APP['path'] = out / 'AXe.app'
    return REMOTE_APP['path']


class RemoteApp:
    """One run of the AXe app. Leaving the block quits it, stops what it started and removes its preferences."""

    def __init__(self, m, **preferences):
        self.app = remote_app(m)
        self.axe = self.app / 'Contents/Resources/axe/axe'
        self.home = m.results.out / f'remote-home-{uuid.uuid4().hex[:6]}'
        self.home.mkdir()
        self.suite = 'axe-remote-e2e-' + uuid.uuid4().hex[:8]
        self.env = dict(os.environ, AXE_REMOTE_HOME=str(self.home), AXE_REMOTE_DEFAULTS=self.suite,
                        AXE_REMOTE_STATE_FILE=str(self.home / 'app.json'), AXE_REMOTE_COMMANDS=str(self.home / 'commands'))
        self.process = None
        self.set(**preferences)

    def tell(self, line):
        """Has the app do something a person would do with the mouse or the keyboard (TestCommands.swift)."""
        with open(self.home / 'commands', 'a') as commands:
            commands.write(line + '\n')

    def viewer(self):
        """What the app says of the Macs it is paired with and the window that shows one."""
        return self.shown().get('viewer') or {}

    def session(self):
        return self.viewer().get('session') or {}

    def set(self, **preferences):
        for key, value in preferences.items():
            must(['defaults', 'write', self.suite, key, '-bool', 'YES' if value else 'NO'])

    def launch(self, show=None):
        (self.home / 'app.json').unlink(missing_ok=True)
        (self.home / 'commands').write_text('')
        self.process = spawn([self.app / 'Contents/MacOS/AXe'], env=dict(self.env, AXE_REMOTE_SHOW=show) if show else self.env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.wait('the app to read the status', lambda: self.shown().get('summary') not in (None, 'Checking', 'Unavailable'))

    def shown(self):
        """What the menu says now."""
        try:
            return json.loads((self.home / 'app.json').read_text())
        except (OSError, ValueError):
            return {}

    def service(self, name='server'):
        """What `axe remote status` says of a service."""
        return json.loads(must([self.axe, 'remote', 'status', '--json'], env=self.env))[name]

    def wait(self, what, met, seconds=45):
        deadline = time.time() + seconds
        while not met():
            expect(time.time() < deadline, f'timed out waiting for {what}; the menu shows {json.dumps(self.shown())[:400]}')
            time.sleep(.25)

    def wait_up(self):
        self.wait('AXe Server to be running', lambda: self.service()['state'] in SERVICE_UP and self.service().get('pid'))
        self.wait('the menu to show AXe Server on', lambda: self.shown()['server']['on'] and self.shown()['server']['status'] != 'Starting')
        return self.service()['pid']

    def quit(self):
        process, self.process = self.process, None
        if not process:
            return
        try:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(30)
                except subprocess.TimeoutExpired:
                    process.kill()
                    raise Fail('the app did not quit within 30 s of being asked to')
        finally:
            with CHILDREN_LOCK:
                CHILDREN.discard(process)

    def __enter__(self):
        return self

    def __exit__(self, *error):
        try:
            self.quit()
        finally:
            for name in ('server', 'bridge'):
                run([self.axe, 'remote', 'service', 'stop', name], env=self.env)
            run(['defaults', 'delete', self.suite])
            # `defaults delete` empties the suite and leaves its file.
            (Path.home() / 'Library/Preferences' / f'{self.suite}.plist').unlink(missing_ok=True)


@check('The AXe app opens to its welcome window and starts nothing until asked', 'remote', ('mac',), 'commands', tier=E2E)
def remote_first_run(m):
    with RemoteApp(m) as app:
        app.launch()
        shown = app.shown()
        expect(shown['windows'] == ['welcome'] and not shown['welcomed'], f'no welcome window on a first run: {shown["windows"]}')
        expect(shown['iconVisible'], 'the icon is not in the menu bar')
        expect(shown['summary'] == 'Both off' and not shown['server']['on'], f'the menu shows {shown["summary"]}')
        version = must([app.axe, '--version']).strip()
        expect(shown['axe'] and shown['axe'] in version, f'the app reads axe {shown["axe"]!r}, the one inside it is {version!r}')
        time.sleep(3)
        expect(app.service()['state'] == 'stopped' and app.service('bridge')['state'] == 'stopped', 'something was started before the welcome was finished')


@check('The AXe app starts AXe Server when it opens and stops it when it quits', 'remote', ('mac',), 'commands', tier=E2E)
def remote_starts_and_stops(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        app.wait_up()
        shown = app.shown()
        # On a Mac whose Menu Bar settings hide the icon, the app opens Settings to say so: that is not this check's business.
        allowed = [[], ['settings']] if shown.get('iconHiddenBySystem') else [[]]
        expect(shown['windows'] in allowed, f'a window opened by itself: {shown["windows"]}')
        expect(shown['icon'] in ('on', 'attention') and not shown['bridge']['on'], f'the menu shows {json.dumps(shown)[:300]}')
        app.quit()
        expect(app.service()['state'] == 'stopped', f'AXe Server is {app.service()["state"]} after the app quit')


@check('The AXe app starts AXe Server again when its host is killed', 'remote', ('mac',), 'commands', tier=E2E)
def remote_recovers(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        first = app.wait_up()
        os.kill(first, signal.SIGKILL)
        app.wait('a new host', lambda: app.service()['state'] in SERVICE_UP and app.service().get('pid') not in (None, first), 60)
        app.wait('the menu to say it restarted', lambda: 'AXe Server restarted' in app.shown()['activity'])
        expect('AXe Server stopped unexpectedly' in app.shown()['activity'], f'the activity is {app.shown()["activity"]}')
        expect(app.shown()['server']['on'], 'the switch went off')


@check('The AXe app turns the switch off when AXe Server is stopped from Terminal', 'remote', ('mac',), 'commands', tier=E2E)
def remote_follows_terminal(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        app.wait_up()
        must([app.axe, 'remote', 'service', 'stop', 'server'], env=app.env)
        app.wait('the switch to go off', lambda: not app.shown()['server']['on'])
        time.sleep(5)
        expect(app.service()['state'] == 'stopped', 'the app started it again')
        expect(app.shown()['server']['detail'] == 'It was stopped from Terminal.', f'the menu says {app.shown()["server"]["detail"]!r}')


@check('The AXe app leaves AXe Server running on quit when asked to, and takes it over when next opened', 'remote', ('mac',), 'commands', tier=E2E)
def remote_leaves_running(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True, stopOnQuit=False) as app:
        app.launch()
        host = app.wait_up()
        app.quit()
        time.sleep(2)
        expect(app.service()['state'] in SERVICE_UP and app.service().get('pid') == host, f'AXe Server is {app.service()} after the app quit')
        app.set(startServerOnOpen=False, stopOnQuit=True)
        app.launch()
        app.wait('the app to take the running server over', lambda: app.shown()['server']['on'])
        expect(app.service().get('pid') == host, 'the app started another host in place of the one running')
        app.quit()
        expect(app.service()['state'] == 'stopped', f'AXe Server is {app.service()["state"]} after the app quit')


@check('The AXe app leaves a bridge that is not set up off, and says what it needs', 'remote', ('mac',), 'commands', tier=E2E)
def remote_bridge_not_set_up(m):
    with RemoteApp(m, welcomed=True, startBridgeOnOpen=True) as app:
        app.launch()
        app.wait('the menu to say the bridge is not set up', lambda: app.shown()['bridge']['status'] == 'Not set up', 90)
        shown = app.shown()['bridge']
        expect(not shown['on'] and shown['detail'], f'the menu shows {shown}')
        expect(app.service('bridge')['state'] == 'stopped', f'the bridge is {app.service("bridge")["state"]}')


@check('The AXe app pairs a device with the code it shows, and lists it', 'remote', ('mac',), 'commands', tier=E2E)
def remote_pairs(m):
    with RemoteApp(m, welcomed=True) as app:
        app.launch(show='pair')
        app.wait('a pairing code', lambda: app.shown().get('pairCode'), 60)
        must([app.axe, 'remote', 'test-pair', '--code', app.shown()['pairCode'], '--name', 'E2E iPhone', '--key-file', app.home / 'viewer.key'],
             120, env=app.env)
        app.wait('the device to be listed in the app', lambda: 'E2E iPhone' in app.shown()['paired'], 30)
        listed = json.loads(must([app.axe, 'remote', 'devices', '--json'], env=app.env))['viewers']
        expect('E2E iPhone' in [viewer['name'] for viewer in listed], f'axe lists {listed}')


# MARK: A device nearby asks the Mac for a pairing code
#
# The device's part is played with the tools every Mac has: `dns-sd` looks for what is announced, and a
# socket asks. Those need no permission. A second copy of the app would need the person at the Mac to allow
# it onto the local network, so the app's own list of nearby Macs is proven where no permission is asked:
# MirrorKit's NearbyTests, which find a real announcement and ask it.

NEARBY = '_axe-remote._tcp'


def dns_sd(arguments, seconds):
    process = spawn(['dns-sd', *arguments], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        return process.communicate(timeout=seconds)[0]
    except subprocess.TimeoutExpired:
        process.kill()
        return process.communicate()[0]
    finally:
        with CHILDREN_LOCK:
            CHILDREN.discard(process)


def announced(seconds=3):
    """The names of the Macs announced on this network now."""
    out = dns_sd(['-B', NEARBY, 'local'], seconds)
    return sorted({line.split(NEARBY + '.')[-1].strip() for line in out.splitlines() if NEARBY + '.' in line and ' Add ' in line})


def knock(name, device):
    """Asks the Mac announced under a name for a pairing code, as a device does, and returns its answer."""
    found = re.search(r'can be reached at (\S+?):(\d+)', dns_sd(['-L', name, NEARBY, 'local'], 3))
    expect(found, f'{name} is announced, and the announcement leads nowhere')
    with socket.create_connection((found.group(1).rstrip('.'), int(found.group(2))), timeout=5) as link:
        link.sendall((json.dumps({'name': device}) + '\n').encode())
        return json.loads(link.makefile().readline() or '{}')


@check('The AXe app shows a pairing code when a device nearby asks for one, and pairs nothing by it', 'remote', ('mac',), 'commands', tier=E2E)
def remote_nearby(m):
    name = 'E2E Mac ' + uuid.uuid4().hex[:4]
    with RemoteApp(m, welcomed=True, startServerOnOpen=True, stopOnQuit=False) as app:
        app.env['AXE_REMOTE_NEARBY_NAME'] = name
        app.launch()
        app.wait_up()
        app.wait('the Mac to be announced on the network', lambda: name in announced(), 30)
        expect(announced().count(name) == 1, f'the Mac is announced more than once: {announced()}')
        # A name from the network is made fit to show: one line, nothing unprintable.
        answer = knock(name, 'E2E\niPad \x07 Two')
        expect(answer == {'shown': True}, f'with the app open the device was told {answer}')
        app.wait('the app to name the device in its pairing window',
                 lambda: app.shown().get('asking') == 'E2E iPad Two' and 'pair' in app.shown()['windows'], 20)
        app.wait('a pairing code', lambda: app.shown().get('pairCode'), 60)
        expect(app.shown()['paired'] == [], f'asking paired {app.shown()["paired"]}')
        # With the app closed there is nobody to show a code, and the device is told so.
        app.quit()
        time.sleep(5.5)     # the Mac answers a device that asks again within five seconds as it did before
        answer = knock(name, 'E2E iPad Two')
        expect(answer == {'shown': False}, f'with the app closed the device was told {answer}')


@check('The AXe app does not announce the Mac to the network when told not to', 'remote', ('mac',), 'commands', tier=E2E)
def remote_not_announced(m):
    name = 'E2E Mac ' + uuid.uuid4().hex[:4]
    with RemoteApp(m, welcomed=True, startServerOnOpen=True, showsToNearby=False) as app:
        app.env['AXE_REMOTE_NEARBY_NAME'] = name
        app.launch()
        app.wait_up()
        app.wait('AXe Server to be ready', lambda: app.service()['state'] in ('ready', 'connected'), 60)
        expect(name not in announced(6), 'the Mac is announced')


# MARK: AXe for Mac showing another Mac's simulators
#
# A second AXe Server on this Mac, with records of its own, plays the other Mac. The app pairs with it by
# its code and opens its window, and the checks work that window through the app's test commands
# (AXE_REMOTE_COMMANDS): a click, a drag and a key reach the window as the events a mouse and a keyboard
# make, so they take the path a person's do. What came of each is read from the Playground on the
# simulator, not from the app. These run when the simulators' own checks have finished (the Mac's `viewer`
# stage), so nothing else is using the simulators. One that was shut down is shut down again afterwards.

def lines(path, name):
    """The events of one kind an axe command has printed so far."""
    found = []
    for line in Path(path).read_text().splitlines() if Path(path).exists() else []:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get('event') == name:
            found.append(event)
    return found


def finish(process, seconds=15):
    """Ends a child of a check and forgets it."""
    try:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(seconds)
            except subprocess.TimeoutExpired:
                process.kill()
    finally:
        with CHILDREN_LOCK:
            CHILDREN.discard(process)


class Viewing:
    """The AXe app paired with another Mac and showing one of its simulators, with the Playground on it.
    Leaving the block goes back to the Mac's list, quits the app and stops the other Mac."""
    MAC = 'E2E Studio'

    def __init__(self, m, kind='iphone', builds=None):
        import e2e_harness as harness
        self.m, self.builds = m, builds
        self.udid = harness.simulators(lambda wanted: wanted == kind).get(kind)
        expect(self.udid, f'no {kind} simulator can be made on the installed runtimes')
        self.playground = harness.build_playground('simulator', ['CODE_SIGNING_ALLOWED=NO'])
        self.app, self.host, self.booted = RemoteApp(m, welcomed=True), None, False
        self.env = dict(os.environ, AXE_REMOTE_HOME=str(self.app.home / 'other-mac'))

    def __enter__(self):
        try:
            self.open()
        except BaseException:
            self.__exit__()
            raise
        return self

    def open(self):
        app, home = self.app, self.app.home / 'other-mac'
        home.mkdir()
        listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices']))['devices']
        state = next(d['state'] for rows in listed.values() for d in rows if d['udid'] == self.udid)
        if state != 'Booted':
            self.booted = True
            must(['xcrun', 'simctl', 'bootstatus', self.udid, '-b'], 300)
        must(['xcrun', 'simctl', 'install', self.udid, self.playground], 120)
        app.launch()
        # The other Mac shows a code, and the app pairs with it.
        with open(home / 'pair.log', 'w') as out:
            pairing = spawn([app.axe, 'remote', 'pair', '--json', '--name', self.MAC], env=self.env, stdout=out, stderr=subprocess.DEVNULL)
        try:
            app.wait("the other Mac's pairing code", lambda: lines(home / 'pair.log', 'code'), 60)
            app.tell('pair ' + lines(home / 'pair.log', 'code')[0]['code'])
            app.wait('the app to pair', lambda: app.viewer().get('pairing', '').startswith(('paired', 'failed')), 90)
            expect(app.viewer()['pairing'] == f'paired {self.MAC}', f'pairing came to {app.viewer()["pairing"]!r}')
        finally:
            finish(pairing)
        # Then it serves its simulators, quietly: it is not this run's business to be found on the network.
        with open(home / 'host.log', 'w') as out, open(home / 'host.err', 'w') as err:
            offered = ['--no-builds']
            if self.builds:
                # A store laid out as `axe remote publish` lays one out, with these builds in it.
                store = home / 'builds'
                self.builds(store)
                offered = ['--builds', str(store)]
            self.host = spawn([app.axe, 'remote', *offered, '--no-nearby'], env=self.env, stdout=out, stderr=err)
        app.wait('the other Mac to be ready', lambda: lines(home / 'host.log', 'ready'), 90)
        app.tell('show viewer')
        app.wait("the other Mac's simulators", lambda: self.udid in [s['udid'] for s in app.session().get('simulators', [])], 60)
        app.tell(f'open {self.udid}')
        app.wait('a picture of the simulator', lambda: app.session().get('picture') and app.session().get('udid') == self.udid, 90)
        time.sleep(1.5)     # the window takes the picture's shape

    def __exit__(self, *error):
        try:
            self.app.tell('leave')
            time.sleep(1)
        finally:
            try:
                self.app.__exit__()
            finally:
                if self.host:
                    finish(self.host)
                if self.booted:
                    run(['xcrun', 'simctl', 'shutdown', self.udid])

    def tell(self, line, pause=0):
        self.app.tell(line)
        time.sleep(pause)

    def launch(self, screen, identifier=None, label=None):
        """Starts the Playground afresh on a screen and waits for something of that screen to be there."""
        must(['xcrun', 'simctl', 'launch', '--terminate-running-process', self.udid, 'com.cameroncooke.AxePlayground',
              '--launch-arg', f'screen={screen}'])
        self.wait(f'the Playground to show {screen}', lambda: self.find(identifier, label), 40)
        time.sleep(1)

    def nodes(self):
        done = run([self.app.axe, 'describe-ui', '--udid', self.udid], 60)
        try:
            return [node for root in json.loads(done.stdout) for node in walk(root)] if done.returncode == 0 else []
        except ValueError:
            return []

    def find(self, identifier=None, label=None):
        for node in self.nodes():
            if identifier and node.get('AXUniqueId') == identifier:
                return node
            if label and (node.get('AXLabel') or '').startswith(label):
                return node
        return None

    def text(self, identifier):
        node = self.find(identifier) or {}
        return node.get('AXValue') or node.get('AXLabel') or ''

    def wait(self, what, met, seconds=15):
        deadline = time.time() + seconds
        while True:
            found = met()
            if found:
                return found
            expect(time.time() < deadline, f'timed out waiting for {what}; the window shows {json.dumps(self.app.session())[:400]}')
            time.sleep(.4)


@check("The AXe app shows a simulator of a Mac it is paired with, and a click lands where it was made", 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_click(m):
    with Viewing(m) as v:
        shown = v.app.session()
        expect(v.MAC in shown['title'] and shown['showing'] in shown['title'], f'the window is titled {shown["title"]!r}')
        video, picture = shown['video'], shown['pictureOnScreen']
        expect(min(video) > 0 and abs(picture[0] / picture[1] - video[0] / video[1]) < .02, f'a {video} picture is shown as {picture}')
        v.launch('tap-test', 'tap-test-screen')
        screen = next(node['frame'] for node in v.nodes() if node.get('type') == 'Application')
        v.tell('click 0.3 0.6')
        tapped = v.wait('the click to arrive', lambda: re.search(r'\((\d+), (\d+)\)', (v.find(label='Tap Location: (') or {}).get('AXLabel', '')))
        x, y = int(tapped.group(1)), int(tapped.group(2))
        expect(abs(x - .3 * screen['width']) <= 3 and abs(y - .6 * screen['height']) <= 3,
               f'a click 30% across and 60% down a {screen["width"]:.0f} by {screen["height"]:.0f} screen arrived at {x}, {y}')
        return f'{x}, {y} on {screen["width"]:.0f} x {screen["height"]:.0f}'


@check('The AXe app pops a simulator out into a window of its own, where a click still lands, and back into the whole window', 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_pop_out(m):
    with Viewing(m) as v:
        whole = v.app.session()
        expect(not whole['compact'] and whole['inspector'] and whole['frame'][0] >= 900, f'the window opened as {whole["frame"]}, compact {whole["compact"]}')
        v.tell('pop out', 2.5)
        popped = v.app.session()
        video, picture, frame = popped['video'], popped['pictureOnScreen'], popped['frame']
        expect(popped['compact'] and not popped['inspector'], 'the window is not the simulator alone')
        # The window is the picture's shape, with little round it.
        expect(abs(picture[0] / picture[1] - video[0] / video[1]) < .02, f'a {video} picture is shown as {picture}')
        expect(frame[0] < whole['frame'][0] / 2 and picture[1] > .8 * frame[1], f'a {picture} picture is in a {frame} window')
        v.launch('tap-test', 'tap-test-screen')
        screen = next(node['frame'] for node in v.nodes() if node.get('type') == 'Application')
        v.tell('click 0.7 0.4')
        tapped = v.wait('the click to arrive', lambda: re.search(r'\((\d+), (\d+)\)', (v.find(label='Tap Location: (') or {}).get('AXLabel', '')))
        x, y = int(tapped.group(1)), int(tapped.group(2))
        expect(abs(x - .7 * screen['width']) <= 3 and abs(y - .4 * screen['height']) <= 3,
               f'a click 70% across and 40% down a {screen["width"]:.0f} by {screen["height"]:.0f} screen arrived at {x}, {y}')
        v.tell('pop in', 2.5)
        back = v.app.session()
        expect(not back['compact'] and back['inspector'], 'the whole window did not come back')
        expect(back['frame'] == whole['frame'], f'the window came back as {back["frame"]}, not {whole["frame"]}')
        picture = back['pictureOnScreen']
        expect(back['picture'] and abs(picture[0] / picture[1] - video[0] / video[1]) < .02, f'back in the window a {video} picture is shown as {picture}')
        return f'{whole["frame"]} to {frame} and back'


def store_of_builds(store):
    """An app with builds in two groups and in none, and an app whose builds are all in one group."""
    package = store.parent / 'small.ipa'
    package.write_bytes(os.urandom(200_000))
    digest = hashlib.sha256(package.read_bytes()).hexdigest()

    def publish(bundle, name, number, age, group=None, description=None):
        folder = store / bundle / hashlib.md5(f'{bundle} {number}'.encode()).hexdigest()
        folder.mkdir(parents=True)
        os.link(package, folder / 'app.ipa')
        fields = {'schema_version': 1, 'build_id': folder.name, 'bundle_id': bundle, 'name': name, 'version': '1.0', 'build_number': str(number),
                  'minimum_os': '17.5', 'expires_at': '2099-01-01T00:00:00Z', 'device_count': 1, 'sha256': digest, 'size_bytes': 200_000,
                  'published_at': time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - age * 3600)), 'notes': f'Build {number}.'}
        if group:
            fields.update(group=group, group_description=description or '')
        (folder / 'metadata.json').write_text(json.dumps(fields))
        return folder.name

    for index in range(11):
        publish('com.example.grouped', 'Grouped', 100 - index, 1 + index, 'Release', 'What ships next.')
    for index in range(3):
        publish('com.example.grouped', 'Grouped', 50 - index, 30 + index, 'Downloads')
    publish('com.example.grouped', 'Grouped', 7, 90)
    for index in range(4):
        publish('com.example.single', 'Single', 20 - index, 5 + index, 'Beta')


@check("The AXe app lists another Mac's builds under their groups, the newest group open, and passes one on", 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_builds(m):
    with Viewing(m, builds=store_of_builds) as v:
        v.wait("the other Mac's builds", lambda: len(v.app.session().get('builds', [])) == 19, 30)
        v.tell('pick app com.example.grouped', 1.5)
        shown = v.app.session()
        expect(shown['place'] == 'app com.example.grouped' and 'Grouped' in shown['title'] and '15 builds in 3 groups' in shown['title'],
               f'the window shows {shown["place"]!r}, titled {shown["title"]!r}')
        # A row for each group, the one with the newest build open; a long group lists eight and keeps the rest behind a row.
        expect(shown['outline'] == [{'group': 'Release', 'open': True, 'listed': 8, 'waiting': 3},
                                    {'group': 'Downloads', 'open': False, 'listed': 3, 'waiting': 0},
                                    {'group': 'Other builds', 'open': False, 'listed': 1, 'waiting': 0}], f'the table lists {shown["outline"]}')
        # A group someone opened is still open in a window opened afterwards: it is kept for the Mac.
        v.tell('group Downloads open', 1)
        opened = [row['group'] for row in v.app.session()['outline'] if row['open']]
        expect(opened == ['Release', 'Downloads'], f'with Downloads opened, the open groups are {opened}')
        v.tell('close', 1.5)
        v.tell('show viewer')
        v.wait("the other Mac's builds in a new window", lambda: len(v.app.session().get('builds', [])) == 19, 30)
        v.tell('pick app com.example.grouped', 1.5)
        opened = [row['group'] for row in v.app.session()['outline'] if row['open']]
        expect(opened == ['Release', 'Downloads'], f'in a window opened afterwards, the open groups are {opened}')
        # Builds all in one group are the list itself: there is no group to open.
        v.tell('pick app com.example.single', 1.5)
        shown = v.app.session()
        expect(shown['outline'] == [{'group': '', 'open': True, 'listed': 4, 'waiting': 0}] and '4 builds' in shown['title'],
               f'an app in one group is listed as {shown["outline"]}, titled {shown["title"]!r}')
        # A Mac cannot install a build. It passes one on, and with no iPhone connected it is told so.
        newest = next(build['id'] for build in shown['builds'] if build['app'] == 'com.example.single')
        v.tell(f'send {newest}')
        v.wait('the other Mac to answer', lambda: v.app.session().get('sent', {}).get('id') == newest, 15)
        expect(v.app.session()['sent']['devices'] == [] and not v.app.session()['sent']['problem'], f'passing a build on came to {v.app.session()["sent"]}')
        v.wait('the other Mac to say it was asked', lambda: lines(v.app.home / 'other-mac' / 'host.log', 'buildPassedOn'), 10)
        # The simulator went on behind the builds, and is one click away.
        v.tell(f'pick simulator {v.udid}', 1.5)
        shown = v.app.session()
        expect(shown['picture'] and shown['place'] == f'simulator {v.udid}' and shown['showing'] in shown['title'], f'back on the simulator the window shows {json.dumps(shown)[:300]}')
        return '15 builds in 3 groups, 4 in one; an opened group kept'


@check("The AXe app types on the simulator what is typed on the Mac's keyboard", 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_typing(m):
    keys = {'h': 4, 'e': 14, 'l': 37, 'o': 31, ' ': 49, 'm': 46, 'a': 0, 'c': 8}       # Mac key codes
    with Viewing(m) as v:
        v.launch('text-input', 'text-input-field')
        screen = next(node['frame'] for node in v.nodes() if node.get('type') == 'Application')
        field = v.find('text-input-field')['frame']
        v.tell(f'click {(field["x"] + field["width"] / 2) / screen["width"]:.3f} {(field["y"] + field["height"] / 2) / screen["height"]:.3f}', 1.5)
        expect(v.app.session()['keyboard'], 'a click on the picture did not give it the keyboard')
        for letter in 'hello Mac':
            v.tell(f'key {keys[letter.lower()]}' + (' shift' if letter.isupper() else ''))
        v.wait('the typing to arrive', lambda: v.text('text-input-field') == 'hello Mac')
        # The toolbar's keyboard switch leaves the keys with this Mac: the picture gives the keyboard up and a click does not take it.
        click = f'click {(field["x"] + field["width"] / 2) / screen["width"]:.3f} {(field["y"] + field["height"] / 2) / screen["height"]:.3f}'
        v.tell('keyboard off', 1)
        expect(not v.app.session()['keyboard'], 'the picture kept the keyboard with the switch off')
        v.tell(click, 1.5)
        expect(not v.app.session()['keyboard'], 'a click gave the picture the keyboard with the switch off')
        v.tell('keyboard on', 1)
        v.tell(click, 1.5)
        expect(v.app.session()['keyboard'], 'a click did not give the picture the keyboard with the switch back on')


@check('The AXe app sends a drag as a swipe, an Option-drag as a pinch and the scroll wheel as a scroll', 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_gestures(m):
    with Viewing(m) as v:
        v.launch('swipe-test', 'swipe-count')
        v.tell('drag 0.5 0.7 0.5 0.35')
        v.wait('the swipe to arrive', lambda: 'Up' in v.text('last-swipe-direction'))
        expect(re.search(r'\b1\b', v.text('swipe-count')), f'one drag was counted as {v.text("swipe-count")!r}')
        # Option held, the second finger mirrors the pointer about the middle of the picture.
        v.launch('zoom', 'zoom.scale')
        v.tell('drag 0.55 0.55 0.8 0.75 option')
        scale = lambda: float(re.search(r'[\d.]+', v.text('zoom.scale') or '0').group())
        v.wait('the pinch to zoom in', lambda: scale() > 1.5)
        zoomed = scale()
        v.launch('long-scroll-test', label='Long Scroll Row')
        first = lambda: next((int(re.search(r'\d+', n['AXLabel']).group()) for n in v.nodes() if (n.get('AXLabel') or '').startswith('Long Scroll Row')), 0)
        expect(first() == 1, f'the list starts at row {first()}')
        v.tell('scroll 0.5 0.6 -260')
        v.wait('the wheel to scroll the list', lambda: first() > 5)
        return f'swipe up, zoom {zoomed:.2f}, list at row {first()}'


@check('The AXe app folds an iPhone Duo in 3D with the mouse: a click opens it flat like a book, a half dragged shut closes it', 'remote', ('mac',), 'viewer', tier=E2E)
def viewer_fold(m):
    import e2e_harness as harness
    if not harness.simulators(lambda wanted: wanted == 'duo').get('duo'):
        m.results.leave_out(m.name, 'the iPhone Duo in the AXe app', 'no iPhone Duo simulator can be made on the installed runtimes')
        return 'not run: no iPhone Duo simulator'
    with Viewing(m, 'duo') as v:
        at = lambda: (v.app.session().get('screen'), v.app.session().get('degrees'))
        started = at()

        def begin():
            # The Fold button does nothing for the moment the 3D Duo of the last fold is still giving way
            # to the picture, so it is pressed until it takes.
            deadline = time.time() + 12
            while not v.app.session()['folding']:
                expect(time.time() < deadline, 'the picture did not give way to the 3D Duo')
                v.tell('fold begin', 1)
            time.sleep(1.5)     # the halves take the picture over

        def fold(degrees):
            begin()
            v.tell(f'fold {degrees}')
            v.wait(f'the Duo at {degrees} degrees', lambda: abs(at()[1] - degrees) <= 5 and not v.app.session()['folding'], 20)

        try:
            if started != ('outer', 0):
                fold(0)
            outer = v.app.session()['video']
            # Closed, a click on it opens it flat, held as the 3D Duo is drawn: like a book, the inner screen wide.
            begin()
            v.tell('click 0.5 0.5')
            v.wait('the simulator to open flat', lambda: at() == ('inner', 180), 20)
            v.tell('fold end')
            v.wait('the flat picture to come back', lambda: not v.app.session()['folding'], 20)
            time.sleep(1)
            inner = v.app.session()['video']
            # The stream gives both screens about as many pixels, so it is their shapes that tell them apart.
            expect(outer[0] < outer[1] and inner[0] > inner[1], f'the outer screen was {outer} and the inner one, opened like a book, is {inner}')
            # A half dragged across the hinge shuts it; the simulator follows, and the outer screen comes on.
            begin()
            v.tell('drag 0.68 0.5 0.3 0.5')
            v.wait('the simulator to close', lambda: at() == ('outer', 0), 20)
            v.wait('the flat picture to come back', lambda: not v.app.session()['folding'], 20)
            return f'outer {outer[0]:.0f} x {outer[1]:.0f}, inner {inner[0]:.0f} x {inner[1]:.0f}'
        finally:
            if at() != started and started[1] >= 0:
                fold(0 if started[0] == 'outer' else started[1])


# MARK: In depth (E2E tier). Each starts the Playground afresh on the screen it needs and reads its result
# back from the tree, so one check cannot leave the app in a state that breaks the next.
#
# These run on simulators only, like the Swift suites. A physical device is there to prove that AXe reaches
# it and that each kind of input and capture works over that connection, which one pass per command does;
# what AXe then does with coordinates, layouts and timing is the same code, and is proven on simulators.
# The one check in depth a device keeps is the native H.264 stream, which only a device has.

def application_size(tree):
    app = next((node for node in walk(tree) if node.get('type') == 'Application'), None)
    expect(app and app.get('frame'), 'the tree has no application frame')
    return app['frame']['width'], app['frame']['height']


def tap_location(tree):
    node = next((n for n in walk(tree) if str(n.get('AXLabel', '')).startswith('Tap Location')), None)
    match = re.fullmatch(r'x:([\d,]+),y:([\d,]+)', str(node.get('AXValue'))) if node else None
    return (int(match.group(1).replace(',', '')), int(match.group(2).replace(',', ''))) if match else None


@check('coordinate taps land exactly', 'tap', SIMULATORS, 'depth', tier=E2E)
def exact_taps(t):
    width, height = application_size(t.launch('tap-test', 'tap-test-screen'))
    points = [(int(width * 0.3), int(height * 0.25)), (int(width * 0.7), int(height * 0.6))]
    for point in points:
        t.data('tap', '-x', str(point[0]), '-y', str(point[1]))
        location = tap_location(t.tree())
        high = location == (point[0], point[1] - 1) and t.result('displays')['activeScreen'].get('rotation') == 0
        expect(location == point, f'tap at {point} landed at {location}' + (', one point high at rotation 0' if high else ''))
    return f'{len(points)} taps exact in a {width:g}x{height:g} point screen'


@check('type and key change a text field exactly', 'type', SIMULATORS, 'depth', tier=E2E)
def typing(t):
    t.launch('text-input', 'text-input-field')
    t.wait_for('the text field to take focus', lambda tree: element(tree, 'typing-active-indicator'))
    t.data('type', 'axe e2e')
    typed = value(t.tree(), 'text-input-field')
    expect(typed == 'axe e2e', f'typed value is {typed!r}')
    t.data('key', '42')
    left = value(t.tree(), 'text-input-field')
    expect(left == 'axe e2', f'value after backspace is {left!r}')
    return 'typed "axe e2e" and deleted one character'


@check('type --paste inserts text no keyboard layout can type', 'type', SIMULATORS, 'depth', tier=E2E)
def pasting(t):
    t.launch('text-input', 'text-input-field')
    t.wait_for('the text field to take focus', lambda tree: element(tree, 'typing-active-indicator'))
    # Simulators share the Mac's pasteboard, so the targets take turns.
    with PASTEBOARD:
        t.data('type', '안녕하세요 👋', '--paste')
        t.data('type', ' 日本語', '--paste')
    pasted = value(t.tree(), 'text-input-field')
    expect(pasted == '안녕하세요 👋 日本語', f'pasted value is {pasted!r}')
    return 'pasted twice, the second after the first'


@check('draw closes a triangle within 2 points', 'draw', SIMULATORS, 'depth', tier=E2E)
def triangle(t):
    frame = element(t.launch('drawing', 'drawing.canvas'), 'drawing.canvas')['frame']
    corners = [(round(frame['x'] + frame['width'] * x), round(frame['y'] + frame['height'] * y))
               for x, y in [(0.5, 0.2), (0.8, 0.8), (0.2, 0.8)]]
    t.data('draw', *[f'{x},{y}' for x, y in corners], '--close')
    tree = t.wait_for('one completed stroke', lambda tree: value(tree, 'drawing.strokeCount') == '1'
                      and value(tree, 'drawing.active') == 'false')
    start = tuple(float(v) for v in value(tree, 'drawing.last.start').split(','))
    end = tuple(float(v) for v in value(tree, 'drawing.last.end').split(','))
    bounds = [float(v) for v in value(tree, 'drawing.last.bounds').split(',')]
    expected = [min(x for x, _ in corners), min(y for _, y in corners), max(x for x, _ in corners), max(y for _, y in corners)]
    near = lambda a, b: all(abs(p - q) <= 2 for p, q in zip(a, b))
    expect(near(start, corners[0]) and near(end, corners[0]), f'stroke went {start} to {end}, expected {corners[0]} both ways')
    expect(near(bounds, expected), f'stroke bounds {bounds}, expected {expected}')
    expect(value(tree, 'drawing.last.maxTouches') == '1' and value(tree, 'drawing.last.cancelled') == 'false',
           f'stroke had {value(tree, "drawing.last.maxTouches")} contacts, cancelled {value(tree, "drawing.last.cancelled")}')
    return f'triangle {corners}: bounds {bounds}, duration {value(tree, "drawing.last.duration")} s'


def stroke(t, count):
    """The Drawing screen's last stroke once it has recorded `count` completed strokes."""
    tree = t.wait_for(f'{count} completed strokes', lambda tree: value(tree, 'drawing.strokeCount') == str(count)
                      and value(tree, 'drawing.active') == 'false')
    return dict(duration=float(value(tree, 'drawing.last.duration')), length=float(value(tree, 'drawing.last.length')),
                touches=int(value(tree, 'drawing.last.maxTouches')))


@check('tap --hold, --count and --touches, and drag --hold', 'tap', SIMULATORS, 'depth', tier=E2E)
def touch_gestures(t):
    frame = element(t.launch('drawing', 'drawing.canvas'), 'drawing.canvas')['frame']
    x, top = round(frame['x'] + frame['width'] / 2), round(frame['y'] + frame['height'] * 0.3)
    t.data('tap', '--id', 'drawing.canvas', '--hold', '1')
    held = stroke(t, 1)
    expect(held['touches'] == 1 and 0.8 <= held['duration'] <= 1.6, f'long press recorded {held}')
    t.data('tap', '--id', 'drawing.canvas', '--count', '2')
    double = stroke(t, 3)
    expect(double['duration'] < 0.5, f'double tap recorded {double}')
    t.data('tap', '--id', 'drawing.canvas', '--touches', '2')
    two = stroke(t, 4)
    expect(two['touches'] == 2, f'two-finger tap recorded {two}')
    span = min(200, round(frame['height'] * 0.4))
    line = ['--start-x', str(x), '--start-y', str(top), '--end-x', str(x), '--end-y', str(top + span), '--duration', '0.5']
    t.data('drag', *line)
    plain = stroke(t, 5)
    t.data('drag', *line, '--hold', '0.7')
    rested = stroke(t, 6)
    expect(abs(rested['length'] - span) <= 6 and 0.45 <= rested['duration'] - plain['duration'] <= 1.1,
           f'drag of {span} points {plain}, with --hold 0.7 {rested}')
    return (f"hold {held['duration']} s, double tap, two fingers, "
            f"drag {plain['duration']} s and {rested['duration']} s with --hold 0.7")


@check('gesture scroll --distance moves that share of the screen', 'gesture', SIMULATORS, 'depth', tier=E2E)
def scroll_distance(t):
    t.launch('drawing', 'drawing.canvas')
    # The share is of the screen as it stands, which `displays` reports; the application's own frame in
    # the tree keeps its upright size on an iPhone Duo's inner screen held in landscape.
    height = t.result('displays')['activeScreen']['height']
    t.data('gesture', 'scroll-down', '--distance', '0.4')
    length = stroke(t, 1)['length']
    expect(abs(length - height * 0.4) <= 12, f'scroll of 0.4 moved {length} on a screen {height:g} points high')
    return f'0.4 of {height:g} points moved {length}'


@check('gesture scroll --until-id stops at the element', 'gesture', SIMULATORS, 'depth', tier=E2E)
def scroll_until(t):
    tree = t.launch('long-scroll-test', 'long-scroll-test-state')
    rows = [int(str(node.get('AXUniqueId')).rsplit('-', 1)[1]) for node in walk(tree)
            if str(node.get('AXUniqueId') or '').startswith('long-scroll-test-row-')]
    expect(rows, 'the long list shows no rows')
    target = f'long-scroll-test-row-{max(rows) + 12}'
    found = t.data('gesture', 'scroll-up', '--distance', '0.4', '--until-id', target, '--max-swipes', '20')
    expect(element(t.tree(), target) is not None, f'{target} is not in the tree after scrolling')
    again = t.data('gesture', 'scroll-up', '--until-id', target)
    expect('after 0 scrolls' in ' '.join(again.get('messages', [])), f'a second run scrolled: {again}')
    _, error, _ = t.json('gesture', 'scroll-down', '--until-id', 'no-such-element', '--max-swipes', '2')
    expect(error == 'elementNotFound', f'a missing element gave {error}')
    return ' '.join(found.get('messages', []))[-80:]


@check('gesture pinch zooms in and out', 'gesture', SIMULATORS, 'depth', tier=E2E)
def pinch(t):
    t.launch('zoom', 'zoom.surface')
    t.data('gesture', 'pinch', '--scale', '2')
    tree = t.wait_for('one zoom in', lambda tree: value(tree, 'zoom.events') == '1' and value(tree, 'zoom.last') == 'in')
    zoomed = float(value(tree, 'zoom.scale'))
    expect(zoomed > 1.3, f'pinch out to scale 2 zoomed only to {zoomed}')
    t.data('gesture', 'pinch', '--scale', '0.5')
    tree = t.wait_for('one zoom out', lambda tree: value(tree, 'zoom.events') == '2' and value(tree, 'zoom.last') == 'out')
    back = float(value(tree, 'zoom.scale'))
    expect(back < zoomed - 0.3, f'pinch in to scale 0.5 went from {zoomed} to {back}')
    return f'scale 1.00 -> {zoomed} -> {back}'


# The Capture Markers screen shows one of four colour arrangements, its phase; a tap on its button moves
# to the next. A capture is right when the checker reads in it the phase the app says it showed.

def phase(tree):
    node = element(tree, 'media-pattern-phase')
    expect(node and str(node.get('AXValue')).isdigit(), 'Capture Markers did not expose its phase')
    return int(node['AXValue'])


def markers_screen(t):
    return t.launch('media-pattern', 'media-pattern-next')


@check('describe-ui --point finds the element under a point', 'describe-ui', SIMULATORS, 'depth', tier=E2E)
def point_lookup(t):
    tree = markers_screen(t)
    frame = element(tree, 'media-pattern-next')['frame']
    centre = (int(frame['x'] + frame['width'] / 2), int(frame['y'] + frame['height'] / 2))
    hit = t.axe('describe-ui', '--point', f'{centre[0]},{centre[1]}')
    expect(hit.returncode == 0 and 'media-pattern-next' in hit.stdout, f'point lookup at {centre} missed the button')
    before = phase(tree)
    t.data('tap', '--id', 'media-pattern-next')
    after = phase(t.tree())
    expect(after == (before + 1) % 4, f'phase {before} became {after}')
    return f'phase {before} -> {after}'


@check('screenshot shows the screen upright, as the app drew it', 'screenshot', SIMULATORS, 'depth', tier=E2E)
def screenshot_markers(t):
    markers_screen(t)
    path = t.folder / 'markers.png'
    t.ok('screenshot', '--output', path)
    summary = t.markers(path)
    expect(summary['frames'] == 1 and summary['noPhase'] == 0 and summary['squareFailures'] == 0
           and summary['edgeFailures'] == 0, f'the screenshot failed the marker check: {summary}')
    expect(summary['rotations'] == [0], f'the screenshot was not upright: it needed {summary["rotations"]}° to read')
    current = phase(t.tree())
    expect(summary['phases'][0][0] == current, f'screenshot phase {summary["phases"]} but app phase {current}')
    return f'{summary["sizes"][0]} upright, phase {current}'


def check_video(summary, start, minimum_frames, label, rotation=0):
    """Frames decode, every frame shows the pattern after turning it `rotation` degrees clockwise,
    and the phase advances from start."""
    frames = summary['frames']
    expect(summary['rotations'] == [rotation], f'{label}: frames needed rotations {summary["rotations"]}, expected [{rotation}]')
    expect(frames >= minimum_frames, f'{label}: {frames} frames, expected at least {minimum_frames}')
    expect(summary['noPhase'] == 0 and summary['edgeFailures'] == 0,
           f'{label}: {summary["noPhase"]} frames without the pattern, {summary["edgeFailures"]} with wrong edges')
    # Notification banners can cover a square for a few frames.
    expect(summary['squareFailures'] <= max(2, frames // 20), f'{label}: {summary["squareFailures"]} frames failed the squares')
    expect(summary['decodeFailures'] <= max(2, frames // 50), f'{label}: {summary["decodeFailures"]} pictures failed to decode')
    order = [entry[0] for entry in summary['phases']]
    expected = [(start + offset) % 4 for offset in range(len(order))]
    expect(order == expected and len(order) >= 2, f'{label}: phases {order}, expected consecutive phases from {start}')
    return order


def stop(process):
    """Sends SIGINT and waits up to 40 seconds; kills the process and returns None when it does not stop.
    A capture left running would keep a device's only display stream from the next check."""
    if process.poll() is None:
        process.send_signal(signal.SIGINT)
    try:
        return process.wait(timeout=40)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        return None
    finally:
        with CHILDREN_LOCK:
            CHILDREN.discard(process)


def capture(t, command, path, taps, total, label):
    """Runs a capture command, taps the next marker at each offset, then stops it with SIGINT."""
    errors = t.folder / f'{label}.stderr'
    output = path if command[0] == 'stream-video' else t.folder / f'{label}.stdout'
    with open(errors, 'w') as log, open(output, 'wb') as out:
        process = spawn([t.axe_path, *command, '--udid', t.udid], stdout=out, stderr=log, stdin=subprocess.DEVNULL)
        stopping = time.time()
        try:
            started = time.time()
            for offset in taps:
                time.sleep(max(0, started + offset - time.time()))
                t.data('tap', '--id', 'media-pattern-next')
            time.sleep(max(0, started + total - time.time()))
            stopping = time.time()
        finally:
            rc = stop(process)
    expect(rc is not None, f'{label}: did not stop within 40 seconds of SIGINT')
    expect(rc == 0, f'{label}: exited {rc}: {errors.read_text().strip()[-200:]}')
    return round(time.time() - stopping, 2)


@check('stream-video --format raw shows each change of the screen', 'stream-video', SIMULATORS, 'depth', tier=E2E)
def raw_stream(t):
    start = phase(markers_screen(t))
    path = t.folder / 'stream.raw'
    stopped = capture(t, ['stream-video', '--format', 'raw', '--fps', '3', '--scale', '0.5'], path, [3], 11, 'raw')
    order = check_video(t.markers(path), start, 8, 'raw stream')
    return f'phases {order}, stopped in {stopped} s'


@check('record-video shows each change of the screen', 'record-video', SIMULATORS, 'depth', tier=E2E)
def recording(t):
    start = phase(markers_screen(t))
    path = t.folder / 'recording.mp4'
    stopped = capture(t, ['record-video', '--fps', '3', '--scale', '0.5', '--output', path], path, [3], 11, 'record')
    order = check_video(t.markers(path), start, 8, 'recording')
    return f'phases {order}, stopped in {stopped} s'


def announced_rotation(stderr_path):
    """The clockwise rotation AXe reports for native H.264 frames; 0 when they are upright."""
    match = re.search(r'Rotate them (\d+)° clockwise', stderr_path.read_text())
    return int(match.group(1)) if match else 0


@check('stream-video --format h264 keeps going past 20 seconds', 'stream-video', DEVICE, 'depth', tier=E2E)
def native(t):
    # The second change comes after the negotiated 20-second RTCP timeout.
    start = phase(markers_screen(t))
    path = t.folder / 'native.h264'
    stopped = capture(t, ['stream-video', '--format', 'h264'], path, [4, 28], 32, 'native')
    summary = t.markers(path)
    rotation = announced_rotation(t.folder / 'native.stderr')
    order = check_video(summary, start, 30, 'native H.264', rotation)
    expect(len(order) >= 3, f'native H.264 phases {order}: the stream stopped before the second change')
    return f'{summary["frames"]} frames {summary["sizes"]} turned {rotation}°, phases {order}, stopped in {stopped} s'


class Devices(Runner):
    """Every device that passed its fundamentals, for the check that uses them all at once."""
    name = kind = 'devices'
    stage = 'depth'

    def __init__(self, results, devices):
        self.results, self.devices = results, devices


@check('screenshots and native streams on every device at once', 'stream-video', ('devices',), 'depth', tier=E2E)
def together(d):
    starts = {t.name: phase(markers_screen(t)) for t in d.devices}
    shots = {t.name: spawn([t.axe_path, 'screenshot', '--udid', t.udid, '--output', t.folder / 'parallel.png'],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for t in d.devices}
    try:
        for name, process in shots.items():
            expect(process.wait(timeout=60) == 0, f'{name}: the parallel screenshot failed')
    finally:
        for process in shots.values():
            if process.poll() is None:
                process.kill()
            with CHILDREN_LOCK:
                CHILDREN.discard(process)
    for t in d.devices:
        summary = t.markers(t.folder / 'parallel.png')
        expect(summary['frames'] == 1 and summary['noPhase'] == 0 and summary['rotations'] == [0]
               and summary['phases'][0][0] == starts[t.name], f'{t.name}: the parallel screenshot failed the marker check')
    streams = {}
    try:
        for t in d.devices:
            out, log = open(t.folder / 'parallel.h264', 'wb'), open(t.folder / 'parallel.stderr', 'w')
            streams[t.name] = (spawn([t.axe_path, 'stream-video', '--format', 'h264', '--udid', t.udid], stdout=out,
                                     stderr=log, stdin=subprocess.DEVNULL), out, log)
        time.sleep(5)
        for t in d.devices:
            t.data('tap', '--id', 'media-pattern-next')
        time.sleep(5)
        for process, _, _ in streams.values():
            process.send_signal(signal.SIGINT)
        codes = {name: stop(process) for name, (process, _, _) in streams.items()}
    finally:
        for process, out, log in streams.values():
            stop(process)
            out.close()
            log.close()
    for t in d.devices:
        expect(codes[t.name] == 0, f'{t.name}: the parallel native stream exited {codes[t.name]}')
        check_video(t.markers(t.folder / 'parallel.h264'), starts[t.name], 30, f'{t.name} parallel native H.264',
                    announced_rotation(t.folder / 'parallel.stderr'))
    return f'{len(d.devices)} devices'


# MARK: The order of a target's stages

def upright(t):
    """The sweeps expect the Playground upright: in landscape a short screen hides the slider and switch,
    and AXe rightly refuses an element that is off screen. A full e2e can leave a screen turned, and a
    folded Duo's outer screen keeps the orientation it had. The screen must still be upright a second
    after it turned, with the app in front."""
    t.launch()
    portrait(t)


def portrait(t):
    for _ in range(6):
        screen = t.result('displays')['activeScreen']
        if screen['orientation'] == 'portrait':
            time.sleep(1)
            screen = t.result('displays')['activeScreen']
            if screen['orientation'] == 'portrait':
                t.say(f'{t.stage}: {screen.get("role")} screen {screen["width"]}x{screen["height"]} upright')
                return
        else:
            t.ok('rotate', 'left')
    raise Fail('the screen did not stay in portrait')


def wants(t, *stages):
    return any(t.selected(stage) for stage in stages)


def commands_and_depth(t):
    if wants(t, 'commands'):
        t.launch()  # back to the top of the page, where a sweep's scrolling leaves the counter clipped
        t.checks('commands')
    t.checks('depth')


def unsplit(t):
    """The Playground on the whole screen, from whichever half it is in, and Settings closed."""
    try:
        status = t.result('split-view', 'status', timeout=60)
    except Fail:
        return
    if status.get('split'):
        side = 'right' if status.get('right') == 'AxePlayground' else 'left'
        run([t.axe_path, 'split-view', 'full', side, '--udid', t.udid], 60)
    if not t.device:
        run(['xcrun', 'simctl', 'terminate', t.udid, 'com.apple.Preferences'])


def simulator_split(t, landscape=False):
    """The Playground on the left, Settings beside it, swapped, and the sweep in the right half, which
    needs the app's process named. It ends as PlaygroundPadWindowTests ends: Settings on the left when
    the Playground fills the screen from the right, then closed. iPadOS keeps a closed app's window
    place, and Settings kept on the right comes back beside the Playground at its next tiling, where
    that suite expects the home screen (iPad Air simulator, iOS 27.3)."""
    if not wants(t, 'split-left', 'split-right'):
        return
    t.stage = 'split-left'
    try:
        t.launch()  # the checks before this left the Playground on a screen of their own
        if landscape:
            t.ok('rotate', 'left')  # the Duo's inner screen splits only in landscape
        if t.do('split-view left puts two apps side by side'):
            t.checks('split-left')
            t.stage = 'split-right'
            if t.do('split-view swap moves the Playground to the right half'):
                t.checks('split-right')
    finally:
        run([t.axe_path, 'split-view', 'full', 'right', '--udid', t.udid])
        run(['xcrun', 'simctl', 'terminate', t.udid, 'com.apple.Preferences'])
        if landscape:
            portrait(t)


HOW = dict(inner='open the phone out flat, so its large inner screen is on',
           outer='fold the phone shut, so its small outer screen is on')


def duo_screen(t, role, purpose):
    """Whether a physical iPhone Duo is showing the screen a stage needs. Only its owner can fold or open
    it, so when the other screen is in use the run says what to do and waits; if the phone stays as it is,
    the stage is left out and reported as not run, which is not a failure."""
    wait = t.results.posture_wait
    active = lambda: t.result('displays')['activeScreen'].get('role')
    if active() == role:
        return True
    if wait:
        t.say(f'ACTION NEEDED for {purpose}: please {HOW[role]}, and keep it unlocked. Waiting up to {wait} s.')
        deadline = time.time() + wait
        while time.time() < deadline:
            time.sleep(2)
            if active() == role:
                time.sleep(2)   # the app moves to the other screen a moment after the fold
                t.say(f'the {role} screen is on; carrying on')
                return True
    t.results.leave_out(t.name, purpose, f'the {role} screen was not on. To include it, {HOW[role]} and run again.')
    return False


def device_split(t):
    """Split view on a physical iPhone Duo, which is app layout and not a setting: the Playground and
    Settings side by side, the sweep in the right half (both modes) and the left half (plain), then the
    Playground on the whole screen again. It needs the inner screen in landscape; a phone held upright is
    turned and turned back."""
    turned = t.result('displays')['activeScreen'].get('orientation') == 'portrait'
    t.stage = 'split-left'
    try:
        if turned:
            t.ok('rotate', 'left')
        t.launch()
        if t.do('split-view left puts two apps side by side'):
            t.stage = 'split-right'
            if t.do('split-view swap moves the Playground to the right half'):
                t.checks('split-right')
                t.stage = 'split-left'
                if t.do('split-view swap brings the Playground back to the left half'):
                    t.checks('split-left')
    finally:
        unsplit(t)
        if turned:
            run([t.axe_path, 'rotate', 'right', '--udid', t.udid])


def device_duo(t, role):
    """A physical iPhone Duo, on whichever of its screens is on. The full run adds split view, which needs
    the inner screen and asks for it."""
    if wants(t, role):
        t.launch()
        t.checks(role)
    t.stage = role
    commands_and_depth(t)
    if t.results.selection.tier == E2E and wants(t, 'split-left', 'split-right') and duo_screen(t, 'inner', 'split view'):
        device_split(t)


def iphone(t):
    if wants(t, 'full'):
        upright(t)
        t.checks('full')
    commands_and_depth(t)
    t.checks('power')


def older(t):
    if wants(t, 'full'):
        upright(t)
        t.checks('full')
    commands_and_depth(t)


def ipad(t):
    unsplit(t)
    if wants(t, 'full'):
        upright(t)
        t.checks('full')
    commands_and_depth(t)
    simulator_split(t)


def duo(t):
    unsplit(t)
    if wants(t, 'outer'):
        t.stage = 'outer'
        if t.do('hinge set closed makes the outer screen active'):
            upright(t)
            t.checks('outer')
    t.stage = 'inner'
    if t.do('hinge set open makes the inner screen active') and wants(t, 'inner'):
        upright(t)
        t.checks('inner')
    commands_and_depth(t)
    simulator_split(t, landscape=True)


MULTITASKING = 'com.apple.settings.multitaskingAndGestures'


def multitasking(t, wanted):
    """Puts a physical iPad in one of its multitasking modes, through Settings, and returns the mode it
    was in. A device has no command that reads or sets the mode; the chosen row carries the Selected trait."""
    must(['xcrun', 'devicectl', 'device', 'process', 'launch', '--terminate-existing', '--device', t.udid,
          'com.apple.Preferences'], 90)
    t.shown(MULTITASKING, 30)
    t.ok('tap', '--id', MULTITASKING)
    rows = {mode: f'{MULTITASKING}.{mode}' for mode in ('fullScreenApps', 'windowedApps', 'stageManager')}
    tree = t.shown(rows[wanted], 20)
    was = next((mode for mode, row in rows.items() if 'Selected' in (element(tree, row).get('traits') or [])), None)
    expect(was, 'Settings shows no chosen multitasking mode')
    if was != wanted:
        t.ok('tap', '--id', rows[wanted])
        t.wait_for(f'{wanted} to be chosen', lambda tree: 'Selected' in ((element(tree, rows[wanted]) or {}).get('traits') or []))
    return was


def device(t):
    role = t.result('displays')['activeScreen'].get('role')
    if role in ('inner', 'outer'):
        return device_duo(t, role)
    # In Windowed Apps the Playground is a small window: Home leaves it on screen, and a swipe across the
    # page starts over the list inside it. The run fills the screen and puts the owner's mode back after.
    listed = json.loads(must([t.axe_path, '--output', 'json', 'list-devices'], 120))['data']['result']['devices']
    ipad = any(d['udid'] == t.udid and 'iPad' in (d.get('model') or '') for d in listed)
    was = multitasking(t, 'fullScreenApps') if ipad else None
    if was and was != 'fullScreenApps':
        t.say(f'multitasking mode {was}; Full-Screen Apps for this run')
    try:
        if wants(t, 'full'):
            t.launch()
            t.checks('full')
        commands_and_depth(t)
    finally:
        if was and was != 'fullScreenApps':
            multitasking(t, was)
            t.say(f'multitasking mode back to {was}')


PLANS = dict(iphone=iphone, older=older, ipad=ipad, duo=duo, device=device)
STAGES = dict(iphone=['full', 'commands', 'depth', 'power'], older=['full', 'commands', 'depth'],
              ipad=['full', 'commands', 'depth', 'split-left', 'split-right'],
              duo=['outer', 'inner', 'commands', 'depth', 'split-left', 'split-right'],
              device=['full', 'outer', 'inner', 'commands', 'depth', 'split-right', 'split-left'], mac=['commands', 'viewer'])


def fundamentals(kind):
    return DEVICE_FUNDAMENTALS if kind == 'device' else SIMULATOR_FUNDAMENTALS
