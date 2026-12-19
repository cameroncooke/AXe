"""The pool: every check the harness can run, and the order each kind of target runs its stages in.

A check says which targets it runs on, which stage of a target's run it belongs to, and its tier. SMOKE
checks are one pass per command and run in every tier; E2E checks go deeper and run only in the full run,
so a smoke run is always a subset of the full one. The Swift suites of the simulator matrix are E2E checks
too; they are listed in scripts/playground-suite-counts.json and run by the harness's `matrix`.

`scripts/e2e.py --list` prints the pool."""
import json, os, re, signal, subprocess, threading, time, uuid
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


# MARK: AXe Remote, the Mac app, with the axe under test inside it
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
        must(['/bin/bash', ROOT / 'AXeRemote/build-app.sh', '--payload', os.path.dirname(m.axe_path), '--out', out, '--version', '0.0.1'],
             900, env=dict(os.environ, AXE_REMOTE_DERIVED_DATA=str(CACHE / 'remote-app')))
        REMOTE_APP['path'] = out / 'AXe Remote.app'
    return REMOTE_APP['path']


class RemoteApp:
    """One run of AXe Remote. Leaving the block quits it, stops what it started and removes its preferences."""

    def __init__(self, m, **preferences):
        self.app = remote_app(m)
        self.axe = self.app / 'Contents/Resources/axe/axe'
        self.home = m.results.out / f'remote-home-{uuid.uuid4().hex[:6]}'
        self.home.mkdir()
        self.suite = 'axe-remote-e2e-' + uuid.uuid4().hex[:8]
        self.env = dict(os.environ, AXE_REMOTE_HOME=str(self.home), AXE_REMOTE_DEFAULTS=self.suite,
                        AXE_REMOTE_STATE_FILE=str(self.home / 'app.json'))
        self.process = None
        self.set(**preferences)

    def set(self, **preferences):
        for key, value in preferences.items():
            must(['defaults', 'write', self.suite, key, '-bool', 'YES' if value else 'NO'])

    def launch(self, show=None):
        (self.home / 'app.json').unlink(missing_ok=True)
        self.process = spawn([self.app / 'Contents/MacOS/AXe Remote'], env=dict(self.env, AXE_REMOTE_SHOW=show) if show else self.env,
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


@check('AXe Remote opens to its welcome window and starts nothing until asked', 'remote', ('mac',), 'commands', tier=E2E)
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


@check('AXe Remote starts AXe Server when it opens and stops it when it quits', 'remote', ('mac',), 'commands', tier=E2E)
def remote_starts_and_stops(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        app.wait_up()
        shown = app.shown()
        expect(shown['windows'] == [], f'a window opened by itself: {shown["windows"]}')
        expect(shown['icon'] in ('on', 'attention') and not shown['bridge']['on'], f'the menu shows {json.dumps(shown)[:300]}')
        app.quit()
        expect(app.service()['state'] == 'stopped', f'AXe Server is {app.service()["state"]} after the app quit')


@check('AXe Remote starts AXe Server again when its host is killed', 'remote', ('mac',), 'commands', tier=E2E)
def remote_recovers(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        first = app.wait_up()
        os.kill(first, signal.SIGKILL)
        app.wait('a new host', lambda: app.service()['state'] in SERVICE_UP and app.service().get('pid') not in (None, first), 60)
        app.wait('the menu to say it restarted', lambda: 'AXe Server restarted' in app.shown()['activity'])
        expect('AXe Server stopped unexpectedly' in app.shown()['activity'], f'the activity is {app.shown()["activity"]}')
        expect(app.shown()['server']['on'], 'the switch went off')


@check('AXe Remote turns the switch off when AXe Server is stopped from Terminal', 'remote', ('mac',), 'commands', tier=E2E)
def remote_follows_terminal(m):
    with RemoteApp(m, welcomed=True, startServerOnOpen=True) as app:
        app.launch()
        app.wait_up()
        must([app.axe, 'remote', 'service', 'stop', 'server'], env=app.env)
        app.wait('the switch to go off', lambda: not app.shown()['server']['on'])
        time.sleep(5)
        expect(app.service()['state'] == 'stopped', 'the app started it again')
        expect(app.shown()['server']['detail'] == 'It was stopped from Terminal.', f'the menu says {app.shown()["server"]["detail"]!r}')


@check('AXe Remote leaves AXe Server running on quit when asked to, and takes it over when next opened', 'remote', ('mac',), 'commands', tier=E2E)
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


@check('AXe Remote leaves a bridge that is not set up off, and says what it needs', 'remote', ('mac',), 'commands', tier=E2E)
def remote_bridge_not_set_up(m):
    with RemoteApp(m, welcomed=True, startBridgeOnOpen=True) as app:
        app.launch()
        app.wait('the menu to say the bridge is not set up', lambda: app.shown()['bridge']['status'] == 'Not set up', 90)
        shown = app.shown()['bridge']
        expect(not shown['on'] and shown['detail'], f'the menu shows {shown}')
        expect(app.service('bridge')['state'] == 'stopped', f'the bridge is {app.service("bridge")["state"]}')


@check('AXe Remote pairs a device with the code it shows, and lists it', 'remote', ('mac',), 'commands', tier=E2E)
def remote_pairs(m):
    with RemoteApp(m, welcomed=True) as app:
        app.launch(show='pair')
        app.wait('a pairing code', lambda: app.shown().get('pairCode'), 60)
        must([app.axe, 'remote', 'test-pair', '--code', app.shown()['pairCode'], '--name', 'E2E iPhone', '--key-file', app.home / 'viewer.key'],
             120, env=app.env)
        app.wait('the device to be listed in the app', lambda: 'E2E iPhone' in app.shown()['paired'], 30)
        listed = json.loads(must([app.axe, 'remote', 'devices', '--json'], env=app.env))['viewers']
        expect('E2E iPhone' in [viewer['name'] for viewer in listed], f'axe lists {listed}')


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
              device=['full', 'outer', 'inner', 'commands', 'depth', 'split-right', 'split-left'], mac=['commands'])


def fundamentals(kind):
    return DEVICE_FUNDAMENTALS if kind == 'device' else SIMULATOR_FUNDAMENTALS
