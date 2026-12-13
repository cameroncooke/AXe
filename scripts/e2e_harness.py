"""The one harness behind `make smoke`, `make e2e` and `make e2e-devices`.

Every check lives in one pool (scripts/e2e_pool.py) and names the tier it belongs to: `smoke` checks run
in every tier, `e2e` checks only in the full run. The same code drives simulators and physical devices,
records every check the same way and writes one summary. This file is the machinery: running commands,
one simulator or device, builds, the Swift suites, AXe Mirror and the report."""
import hashlib, http.server, json, os, re, shutil, signal, subprocess, sys, threading, time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import e2e_cleanup

ROOT = Path(__file__).resolve().parent.parent
BUNDLE = 'com.cameroncooke.AxePlayground'
SWEEP = ROOT / 'scripts/verification/input-sweep.py'
MATRIX = ROOT / 'scripts/test-playground-matrix.py'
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
SMOKE, E2E = 'smoke', 'e2e'
FUNDAMENTALS = 'fundamentals'

# Failures already tracked, so a run that shows only these still passes: (target, check text, error text) ->
# why. All three must match, so a different failure of the same check is still a failure.
KNOWN = {
    ('duo', 'coordinate taps land exactly', 'one point high'):
        'On the iPhone Duo simulator (iOS 27.3) with the inner screen at rotation 0, the app records every tap '
        'one point above where it was sent; exact at 90, 180 and 270. v2.2.0 does the same. Cause not established.',
}
PASTEBOARD = threading.Lock()


class Fail(Exception):
    pass


def expect(condition, message):
    if not condition:
        raise Fail(message)


class LeftOut(Exception):
    """Raised by a check that cannot be made on this target as it stands, for a reason only its owner
    can change (a phone that is folded, or propped up so that it will not turn). The check is reported
    as not run, with what to do, and is neither a pass nor a failure."""


class Stopped(BaseException):
    """The run was told to stop. Not an Exception, so no check records it as its own failure."""


FAILURES = (Fail, subprocess.TimeoutExpired, KeyError, ValueError, OSError, StopIteration)
STOP = threading.Event()
FIRST_FAILURE = threading.Event()   # --fail-fast stopped the run; not an interruption
CHILDREN = set()
CHILDREN_LOCK = threading.Lock()
LOG = dict(file=None, lock=threading.Lock())


def log_command(command, **fields):
    """One line per command in <results>/commands.log: what ran, how it ended and the end of what it said."""
    if LOG['file']:
        with LOG['lock']:
            LOG['file'].write(json.dumps(dict(at=round(time.time(), 2), command=[str(c) for c in command], **fields)) + '\n')
            LOG['file'].flush()


def spawn(command, **options):
    """Starts a child the run can end when it is stopped. Nothing starts once the run is stopping."""
    if STOP.is_set():
        raise Stopped()
    process = subprocess.Popen([str(part) for part in command], **options)
    with CHILDREN_LOCK:
        CHILDREN.add(process)
    return process


def run(command, timeout=120, input=None, **options):
    started = time.time()
    process = spawn(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                    stdin=subprocess.PIPE if input is not None else subprocess.DEVNULL, text=True, **options)
    try:
        try:
            out, err = process.communicate(input, timeout=timeout)
        except subprocess.TimeoutExpired as late:
            process.kill()
            late.stdout, late.stderr = process.communicate()
            log_command(command, timedOut=timeout)
            raise
    finally:
        with CHILDREN_LOCK:
            CHILDREN.discard(process)
    log_command(command, rc=process.returncode, seconds=round(time.time() - started, 2),
                stdout=out[-1500:], stderr=err[-1500:])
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
    """How much of the Mac's processors sat idle over one second, in percent. While five simulators boot
    together `top` itself can take over 30 s to answer; a sample that does not arrive counts as no idle time."""
    try:
        found = re.findall(r'([\d.]+)% idle', run(['top', '-l', '2', '-n', '0', '-s', '1'], 30).stdout)
    except subprocess.TimeoutExpired:
        return 0.0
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


# MARK: The pool and what a run takes from it

class Check:
    def __init__(self, name, command, on, stages, tier, body, setup, rows):
        self.name, self.command, self.on, self.stages, self.tier = name, command, on, stages, tier
        self.body, self.setup, self.rows = body, setup, rows


POOL = {}


def check(name, command, on, stage, tier=SMOKE, setup=False, rows=False):
    """Adds a check to the pool. `on` names the kinds of target it runs on and `stage` the part (or parts)
    of a target's run it belongs to. `tier` is SMOKE for a check every run makes and E2E for one only the
    full run makes. A `setup` check also arranges the stage (folds the Duo, splits the screen), so it runs
    whenever its stage does. A `rows` check records its own rows, one per thing it tried."""
    def register(body):
        expect(name not in POOL, f'two checks are named {name!r}')
        POOL[name] = Check(name, command, tuple(on), (stage,) if isinstance(stage, str) else tuple(stage), tier,
                           body, setup, rows)
        return body
    return register


class Selection:
    """Which of the pool one run takes: a tier, and optionally only the checks whose names hold one of the
    wanted texts, less those that hold a skipped one."""

    def __init__(self, tier=SMOKE, wanted=(), skipped=(), fail_fast=False):
        self.tier, self.fail_fast = tier, fail_fast
        self.wanted, self.skipped = [w.lower() for w in wanted], [s.lower() for s in skipped]

    def named(self, name):
        name = name.lower()
        return (not self.wanted or any(w in name for w in self.wanted)) and not any(s in name for s in self.skipped)

    def takes(self, check):
        return (self.tier == E2E or check.tier == SMOKE) and self.named(check.name)

    def sweep_rows(self):
        """The input-sweep rows asked for as `sweep:<text>`, which the sweep matches itself."""
        return [w[6:] for w in self.wanted if w.startswith('sweep:')]


class Results:
    def __init__(self, out, selection=None):
        self.out, self.rows, self.lock, self.started = out, [], threading.Lock(), time.time()
        self.selection = selection or Selection()
        self.left_out = []          # (target, what, why): not run for a reason that is not a failure
        self.posture_wait = 120

    def leave_out(self, target, what, why):
        with self.lock:
            self.left_out.append((target, what, why))
        self.say(target, f'NOT RUN  {what}: {why}')

    def say(self, target, text):
        with self.lock:
            print(f'{time.time() - self.started:6.0f}s  [{target}] {text}', flush=True)

    def add(self, target, stage, check, command, passed, seconds=0, error=None, retried=False, tier=SMOKE, detail=None):
        known = next((why for (who, text, said), why in KNOWN.items()
                      if target.startswith(who) and text in check and said in (error or '')), None)
        row = dict(target=target, stage=stage, check=check, command=command, tier=tier, passed=passed, seconds=seconds,
                   error=error, detail=detail, known=known if not passed else None, retried=retried)
        with self.lock:
            self.rows.append(row)
        if not passed or retried:
            tag = 'RETRY ' if passed else 'KNOWN ' if known else 'FAIL  '
            self.say(target, tag + f'{stage}: {check}   {(error or "")[:220]}')
        elif detail or stage == FUNDAMENTALS:
            self.say(target, f'pass  {stage}: {check}' + (f'   {detail[:160]}' if detail else ''))
        if not passed and not known and self.selection.fail_fast and not STOP.is_set():
            self.say(target, 'Stopping the run at this first failure (--fail-fast).')
            FIRST_FAILURE.set()
            STOP.set()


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


# MARK: Reading a tree

def walk(node):
    if isinstance(node, list):
        for item in node:
            yield from walk(item)
    elif isinstance(node, dict):
        yield node
        yield from walk(node.get('children') or [])


def element(tree, identifier):
    return next((node for node in walk(tree) if node.get('AXUniqueId') == identifier), None)


def value(tree, identifier):
    node = element(tree, identifier)
    expect(node is not None, f'{identifier} is not in the tree')
    return str(node.get('AXValue'))


# MARK: One simulator or device

class Runner:
    """What runs checks from the pool: a simulator, a device, or the Mac itself."""
    name = kind = stage = None
    device = False

    def say(self, text):
        self.results.say(self.name, text)

    def failed_check(self, check):
        """A hook for what to keep when a check fails."""

    def record(self, check):
        """Runs one check and records it. True when it passed."""
        started = time.time()
        try:
            detail = check.body(self)
            if not check.rows:
                self.results.add(self.name, self.stage, check.name, check.command, True, round(time.time() - started, 2),
                                 tier=check.tier, detail=detail if isinstance(detail, str) else None)
            return True
        except LeftOut as reason:
            self.say(f'{check.name}: not run. {reason}')
            self.results.leave_out(self.name, check.name, str(reason))
            return True
        except FAILURES as failure:
            self.results.add(self.name, self.stage, check.name, check.command, False, round(time.time() - started, 2),
                             str(failure) or type(failure).__name__, tier=check.tier)
            self.failed_check(check)
            return False

    def do(self, name):
        """Runs the named check whatever the run selected: it arranges a stage, or is a fundamental."""
        return self.record(POOL[name])

    def selected(self, stage):
        return [c for c in POOL.values() if not c.setup and stage in c.stages and self.kind in c.on
                and self.results.selection.takes(c)]

    def checks(self, stage):
        """Runs every selected check of the stage, in the order the pool lists them."""
        self.stage = stage
        for check in self.selected(stage):
            self.record(check)


class Target(Runner):
    def __init__(self, results, axe, name, udid, kind, device=False, app=None, checker=None, stub_url=None):
        self.results, self.axe_path, self.name, self.udid, self.kind, self.device = results, axe, name, udid, kind, device
        self.app, self.checker, self.stub_url = app, checker, stub_url
        self.stage = FUNDAMENTALS
        self.container = None
        self.ready = False
        self.folder = results.out / name

    def axe(self, *arguments, timeout=120, **options):
        return run([self.axe_path, *arguments, '--udid', self.udid], timeout, **options)

    def ok(self, *arguments, timeout=120, **options):
        done = self.axe(*arguments, timeout=timeout, **options)
        if done.returncode:
            raise Fail(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
        return done.stdout

    def json(self, *arguments, timeout=120):
        """Runs a command with JSON output: (its data, its error code or None, the whole reply)."""
        done = run([self.axe_path, '--output', 'json', *arguments, '--udid', self.udid], timeout)
        try:
            reply = json.loads(done.stdout)
        except ValueError:
            raise Fail(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
        return reply.get('data') or {}, (reply['error']['code'] if reply.get('didError') else None), reply

    def data(self, *arguments, timeout=120):
        data, error, reply = self.json(*arguments, timeout=timeout)
        if error:
            raise Fail(' '.join(arguments) + ': ' + error + ' ' + reply['error']['message'][:240])
        return data

    def result(self, *arguments, timeout=120):
        data = self.data(*arguments, timeout=timeout)
        return data.get('result', data)

    def failed_check(self, check):
        folder = self.results.out / 'failures'
        folder.mkdir(exist_ok=True)
        self.axe('screenshot', '--output', folder / f'{self.name}-{self.stage}-{check.command}-{int(time.time())}.png', timeout=60)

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

    def tree(self, attempts=3):
        """The tree, asked for again when a read fails: a device now and then drops one."""
        last = ''
        for _ in range(attempts):
            done = self.axe('describe-ui', timeout=60)
            if done.returncode == 0:
                return json.loads(done.stdout)
            last = (done.stderr or done.stdout).strip()
            time.sleep(1)
        raise Fail(f'describe-ui failed {attempts} times: {last[-240:]}')

    def start(self, screen='controls'):
        """Starts the Playground afresh on one of its screens, without waiting for it."""
        if self.device:
            command = ['xcrun', 'devicectl', 'device', 'process', 'launch', '--terminate-existing', '--device', self.udid,
                       BUNDLE, '--launch-arg', f'screen={screen}']
            if run(command, 90).returncode:   # a launch right after another now and then fails once
                must(command, 90)
        else:
            must(['xcrun', 'simctl', 'launch', '--terminate-running-process', self.udid, BUNDLE,
                  '--launch-arg', f'screen={screen}'])

    def shown(self, marker, seconds=40):
        """The tree once it holds the element; reads fail while the app is still coming up."""
        deadline = time.time() + seconds
        last = 'no read succeeded'
        while True:
            done = self.axe('describe-ui', timeout=60)
            if done.returncode == 0:
                tree = json.loads(done.stdout)
                if element(tree, marker):
                    return tree
                last = f'the tree has no {marker}'
            else:
                last = (done.stderr or done.stdout).strip()[-240:]
            if time.time() > deadline:
                raise Fail(f'the Playground did not show {marker} within {seconds} s: {last}')
            time.sleep(.5)

    def launch(self, screen='controls', marker='feature.tap'):
        self.start(screen)
        tree = self.shown(marker)
        time.sleep(.5)
        return tree

    def wait_for(self, description, matches, timeout=10):
        deadline = time.time() + timeout
        while True:
            tree = self.tree()
            if matches(tree):
                return tree
            expect(time.time() < deadline, f'timed out waiting for {description}')
            time.sleep(.3)

    def close(self):
        """Ends the Playground, so a device back on its Home screen is one the run has finished with."""
        quiet = dict(stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=60)
        try:
            if not self.device:
                subprocess.run(['xcrun', 'simctl', 'terminate', self.udid, BUNDLE], **quiet)
                return
            listed = subprocess.run(['xcrun', 'devicectl', 'device', 'info', 'processes', '--device', self.udid], **quiet)
            for line in listed.stdout.splitlines():
                fields = line.split(None, 1)
                if len(fields) == 2 and fields[0].isdigit() and fields[1].strip().endswith('/AxePlayground.app/AxePlayground'):
                    subprocess.run(['xcrun', 'devicectl', 'device', 'process', 'terminate', '--device', self.udid,
                                    '--pid', fields[0]], **quiet)
        except (subprocess.TimeoutExpired, OSError):
            pass

    def markers(self, path):
        """What the marker checker reads in a picture or video of the Capture Markers screen."""
        done = run([self.checker, path], 300)
        expect(done.returncode == 0, f'the marker check failed on {Path(path).name}: {done.stderr.strip()[:200]}')
        return json.loads(done.stdout)

    def sweep(self, mode, pid=False):
        """The input sweep in one mode: tap, touch, gestures, swipe, drag, draw, slider, switches, scrolling,
        type, key, key-sequence, key-combo, batch --agent and describe-ui --agent. One row per input."""
        layout, started = self.stage, time.time()
        only = self.results.selection.sweep_rows()
        report, error = self.sweep_once(mode, f'{self.name}-{layout}', pid, only)
        if not report:
            raise Fail(error or 'the sweep wrote no report')
        # A few failures get one more try in the same layout, once the Mac is less busy: with every
        # simulator working at once a slow moment can stop a slider. Many failures mean something is
        # broken, and are not retried.
        failed = [row['check'] for row in report['results'] if not row['passed']]
        second = {}
        if 0 < len(failed) <= 4:
            quiet_mac()
            again, _ = self.sweep_once(mode, f'{self.name}-{layout}-retry', pid, only=failed)
            second = {row['check']: row for row in (again or {}).get('results', [])
                      if row['passed'] and row['check'] in failed}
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

    def simulator_state(self):
        listed = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices']))['devices']
        return next(d['state'] for rows in listed.values() for d in rows if d['udid'] == self.udid)

    def go(self, plan, fundamentals):
        """One target's whole run. The fundamentals come first, each needing the one before: a target that
        is not ready, cannot show the Playground, or gives no tree or no app record fails every check the
        same way, so it stops there and nothing else is tried on it."""
        started = time.time()
        self.folder.mkdir(exist_ok=True)
        try:
            for name in fundamentals:
                if not self.do(name):
                    self.say(f'Stopped: {name!r} failed, and no check can pass without it. Nothing else was tried here.')
                    return
            self.ready = True
            try:
                plan(self)
            except FAILURES as failure:
                self.results.add(self.name, self.stage, 'stage set-up', 'describe-ui', False, 0,
                                 str(failure) or type(failure).__name__)
        except Stopped:
            return
        finally:
            self.close()
            self.say(f'done in {time.time() - started:.0f} s')


class Mac(Runner):
    """The checks that need no simulator or device."""
    name = kind = 'mac'
    stage = 'commands'

    def __init__(self, results, axe, simulator_udids):
        self.results, self.axe_path, self.simulator_udids = results, axe, simulator_udids

    def go(self):
        try:
            self.checks('commands')
        except Stopped:
            pass


# MARK: Builds

def build_axe(tier, out):
    """The axe to test. The full run builds the release payload, whose frameworks the Swift suites' helpers
    link against, and keeps a copy the run owns; a smoke run takes the quicker SwiftPM debug build."""
    print('Building AXe', flush=True)
    log = CACHE / 'axe-build.log'
    arch = dict(os.environ, AXE_BUILD_ARCHS=os.uname().machine)
    steps = ([(['/bin/bash', 'scripts/build.sh', 'frameworks-if-needed'], None), (['/bin/bash', 'scripts/build.sh', 'executable'], arch)]
             if tier == E2E else [(['/bin/bash', 'scripts/build.sh', 'frameworks-if-needed'], None), (['swift', 'build'], None)])
    with open(log, 'w') as output:
        for command, env in steps:
            if subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT, env=env).returncode:
                sys.exit(f'The AXe build failed: {log}')
    if tier != E2E:
        return run(['swift', 'build', '--show-bin-path'], cwd=ROOT).stdout.strip() + '/axe'
    (out / 'payload').mkdir()
    for item in ('axe', 'Frameworks', 'AXe_AXe.bundle'):
        must(['ditto', ROOT / 'build_products' / item, out / 'payload' / item])
    return str(out / 'payload/axe')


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


def build_checker():
    """The program that reads the Capture Markers pattern out of a screenshot or video, kept in the cache."""
    source = ROOT / 'scripts/fixtures/MediaPatternCheck.swift'
    stamp = hashlib.sha256(source.read_bytes()).hexdigest()[:16]
    folder = CACHE / 'checker'
    binary = folder / 'MediaPatternCheck'
    if (folder / 'stamp').exists() and (folder / 'stamp').read_text() == stamp and binary.is_file():
        return binary
    print('Compiling the marker checker', flush=True)
    folder.mkdir(parents=True, exist_ok=True)
    done = run(['xcrun', 'swiftc', '-O', '-parse-as-library', '-o', binary, source], 600)
    (folder / 'build.log').write_text(done.stdout + done.stderr)
    if done.returncode:
        sys.exit(f'Could not compile the marker checker: {folder / "build.log"}')
    (folder / 'stamp').write_text(stamp)
    return binary


# MARK: Simulators and devices

def version(text):
    return [int(part) for part in text.split('.')]


def simulators(wanted=lambda name: True):
    """The dedicated e2e simulators the run asked for, created where missing: one of each kind on the
    newest runtime, and an iPhone on the newest older iOS runtime."""
    sdk = run(['xcrun', '--sdk', 'iphonesimulator', '--show-sdk-version']).stdout.strip()
    runtimes = [r for r in json.loads(must(['xcrun', 'simctl', 'list', '-j', 'runtimes', 'available']))['runtimes']
                if r.get('platform') == 'iOS' and version(r['version']) <= version(sdk)]
    runtimes.sort(key=lambda r: (version(r['version']), r['buildversion']))
    devices = json.loads(must(['xcrun', 'simctl', 'list', '-j', 'devices', 'available']))['devices']

    def find(kind, runtimes, label=None):
        fitting = [(r, t) for t in TYPES[kind] for r in runtimes
                   if any(s['identifier'] == t for s in r.get('supportedDeviceTypes', []))]
        if not fitting:
            return None, None
        runtime, device_type = max(fitting, key=lambda pair: (version(pair[0]['version']), -TYPES[kind].index(pair[1])))
        if not wanted(label(runtime['version']) if label else kind):
            return None, None
        name = f'{NAMES[kind]} iOS {runtime["version"]}'
        found = [d['udid'] for d in devices.get(runtime['identifier'], []) if d['name'] == name]
        if found:
            return found[0], runtime['version']
        print(f'Creating simulator "{name}"', flush=True)
        return must(['xcrun', 'simctl', 'create', name, device_type, runtime['identifier']]).strip(), runtime['version']

    chosen = {}
    for kind in ('iphone', 'ipad', 'duo'):
        override = os.environ.get(f'AXE_E2E_{kind.upper()}_UDID')
        udid = (override if wanted(kind) else None) if override else find(kind, runtimes)[0]
        if udid:
            chosen[kind] = udid
    newest = version(runtimes[-1]['version'])[0] if runtimes else 0
    older, older_version = find('iphone', [r for r in runtimes if version(r['version'])[0] < newest],
                                label=lambda found: 'iphone-' + found)
    if older:
        chosen['iphone-' + older_version] = older
    return chosen


def connected_devices(axe):
    """The physical devices to hand, AXE_E2E_DEVICES when set and otherwise every one AXe lists, sorted into
    those that can be tested now and those that cannot, each with why: (ready, {name: reason}). A device
    that is locked, asleep or out of reach is not a failed check; the run leaves it out and says so. Doctor
    restarts the Mac's CoreDeviceService when that has stopped answering, which once cost a whole device run."""
    named = os.environ.get('AXE_E2E_DEVICES', '').replace(',', ' ').split()
    listed = json.loads(must([axe, '--output', 'json', 'list-devices'], 120))['data']['result']['devices']
    names = {d['udid']: d.get('name') or d['udid'] for d in listed}
    ready, unavailable = [], {udid: 'not connected' for udid in named if udid not in names}
    for udid in [u for u in named if u in names] or ([] if named else list(names)):
        done = run([axe, '--output', 'json', 'doctor', '--udid', udid, '--restart-device-service'], 120)
        try:
            reply = json.loads(done.stdout)
        except ValueError:
            reply = dict(didError=True, error=dict(message=(done.stderr or done.stdout).strip()[-200:]))
        report = (reply.get('data') or {}).get('result') or {}
        if not reply.get('didError') and report.get('ready') is True:
            ready.append(udid)
        else:
            blocked = [c.get('message') or c['id'] for c in report.get('checks', []) if c.get('status') not in ('ready', 'unchecked')]
            unavailable[names[udid]] = (reply.get('error') or {}).get('message') or '; '.join(blocked) or 'not ready'
    return ready, unavailable


# MARK: The parts of a run that are programs of their own

def suite_names():
    """Every Swift suite of the simulator matrix. They are e2e-tier checks, run by scripts/test-playground-matrix.py."""
    return list(json.loads((ROOT / 'scripts/playground-suite-counts.json').read_text()))


def matrix(results, axe, chosen, out):
    """The Swift suites: 209 cases across the iPhone, iPad and Duo simulators, one row per suite per
    simulator. The matrix runs them one simulator at a time and reboots as it needs, so it runs after
    every other simulator check has finished."""
    selection = results.selection
    names = suite_names()
    picked = [name for name in names if selection.named(name)]
    kinds = [kind for kind in ('iphone', 'duo', 'ipad') if kind in chosen]
    if not picked or not kinds:
        return
    groups = [part for name in picked for part in ('--group', name)] if len(picked) < len(names) else []
    # The matrix wants three different simulators named even when it is told to run one of them.
    udid = {kind: chosen.get(kind, f'00000000-0000-0000-0000-00000000000{n}') for n, kind in enumerate(('iphone', 'duo', 'ipad'))}
    base = [sys.executable, MATRIX, '--axe', axe, '--developer-dir', os.environ['DEVELOPER_DIR'],
            '--iphone', udid['iphone'], '--duo', udid['duo'], '--ipad', udid['ipad'], '--suite', 'all', *groups]
    whole = len(kinds) == 3
    for label, extra in ([('matrix', [])] if whole else [(f'matrix-{kind}', ['--only', kind]) for kind in kinds]):
        folder, seen = out / label, set()
        results.say('suites', f'{len(picked)} Swift suites on ' + (', '.join(kinds) if whole else label[7:]))

        def collect():
            try:
                report = json.loads((folder / 'result.json').read_text())
            except (OSError, ValueError):
                return
            for device in report.get('devices', []):
                for suite in device.get('suites', []):
                    key = (device['kind'], suite['name'])
                    if key in seen or suite.get('status') not in ('PASS', 'FAIL'):
                        continue
                    seen.add(key)
                    bad = [c['name'] for c in suite.get('checks', []) if c.get('status') != 'PASS']
                    error = (f'{suite.get("executed")} of {suite.get("expected")} cases ran; ' + '; '.join(bad)[:200]
                             if suite['status'] == 'FAIL' else None)
                    results.add(device['kind'], 'suites', suite['name'], 'describe-ui', suite['status'] == 'PASS',
                                round(suite.get('seconds') or 0), error, retried=bool(suite.get('retried')) and
                                suite['status'] == 'PASS', tier=E2E)

        with open(out / f'{label}.log', 'w') as log:
            process = spawn([*base, *extra, '--output', folder], stdout=log, stderr=subprocess.STDOUT, cwd=ROOT)
            try:
                while process.poll() is None:
                    time.sleep(5)
                    collect()
                    if STOP.is_set():
                        process.send_signal(signal.SIGINT)
                        process.wait(60)
            except subprocess.TimeoutExpired:
                process.kill()
            finally:
                with CHILDREN_LOCK:
                    CHILDREN.discard(process)
        collect()
        if STOP.is_set():
            raise Stopped()
        ended = (out / f'{label}.log').read_text()[-600:]
        if 'has no checks for the requested device profile' in ended:
            continue    # none of the chosen suites runs on this simulator
        if process.returncode and not any(not r['passed'] for r in results.rows if r['stage'] == 'suites'):
            results.add('suites', 'suites', f'{label} finished', 'describe-ui', False, 0, ended[-300:], tier=E2E)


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


# MARK: The report

def report(results, targets, seconds, interrupted=False, stopped_early=False, tier=SMOKE, unavailable=None):
    rows = list(results.rows)
    failed = [r for r in rows if not r['passed'] and not r['known']]
    known = [r for r in rows if not r['passed'] and r['known']]
    retried = [r for r in rows if r.get('retried')]
    lines = [f'# AXe {tier}: {"INTERRUPTED" if interrupted else "PASS" if not failed else "FAIL"}', '']
    if interrupted:
        lines += ['The run was stopped before its end. These are the checks that had finished.', '']
    if stopped_early:
        lines += ['The run stopped at its first failure (--fail-fast). These are the checks that had finished.', '']
    stopped = [r for r in failed if r['stage'] == FUNDAMENTALS]
    if stopped:
        lines += ['Stopped at a fundamental, with nothing else tried there: '
                  + ', '.join(f'{r["target"]} ({r["check"]})' for r in stopped), '']
    if unavailable:
        lines += ['Devices left out because they could not be tested now, which is not a failure:', '']
        lines += [f'- {name}: {why}' for name, why in unavailable.items()] + ['']
    if results.left_out:
        lines += ['Not run, which is not a failure:', ''] + [f'- **{target}** {what}: {why}' for target, what, why in results.left_out] + ['']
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
    (results.out / 'results.json').write_text(json.dumps(dict(tier=tier, seconds=round(seconds), targets=targets, rows=rows,
                                                              interrupted=interrupted, stoppedAtFirstFailure=stopped_early,
                                                              unavailableDevices=unavailable or {},
                                                              notRun=[list(item) for item in results.left_out]),
                                                         indent=1))
    print('\n' + text + f'\nResults: {results.out}', flush=True)
    return 130 if interrupted else 1 if failed else 0
