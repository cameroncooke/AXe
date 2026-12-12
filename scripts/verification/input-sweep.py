#!/usr/bin/env python3
"""Run every AXe input command, plain or in agent mode, against the Playground's Controls page on
a simulator or a physical device, and check each against the app's own record (Documents/state.json).

Usage: sweep.py --udid <UDID> --mode plain|agent --label <name> [--device] [--pid] [--axe <path>] [--out <dir>]
--device reads the record with devicectl; --pid names the Playground's process in every agent capture,
as the right half of split view needs."""
import argparse, json, os, subprocess, sys, tempfile, time

parser = argparse.ArgumentParser()
parser.add_argument('--udid', required=True)
parser.add_argument('--mode', choices=['plain', 'agent'], required=True)
parser.add_argument('--label', required=True)
parser.add_argument('--device', action='store_true')
parser.add_argument('--pid', action='store_true')
parser.add_argument('--axe', default='/Volumes/Developer/AXe/build_products/axe')
parser.add_argument('--out', default=os.path.dirname(os.path.abspath(__file__)) + '/results')
parser.add_argument('--only', default='')
options = parser.parse_args()
udid, AXE = options.udid, options.axe
BUNDLE = 'com.cameroncooke.AxePlayground'
results = []
scratch = tempfile.mkdtemp()

if not options.device:
    container = subprocess.run(['xcrun', 'simctl', 'get_app_container', udid, BUNDLE, 'data'],
                               capture_output=True, text=True).stdout.strip()


def run(*arguments, timeout=120):
    return subprocess.run([AXE, *arguments, '--udid', udid], capture_output=True, text=True, timeout=timeout)


def axe(*arguments):
    done = run(*arguments)
    if done.returncode:
        raise RuntimeError(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
    return done


def state():
    for _ in range(20):
        try:
            if options.device:
                path = scratch + '/state.json'
                subprocess.run(['xcrun', 'devicectl', 'device', 'copy', 'from', '--device', udid, '--domain-type',
                                'appDataContainer', '--domain-identifier', BUNDLE, '--source', 'Documents/state.json',
                                '--destination', path], capture_output=True, text=True, timeout=60)
                return json.load(open(path))
            return json.load(open(container + '/Documents/state.json'))
        except (OSError, ValueError):
            time.sleep(.2)
    raise RuntimeError('no state document')


def tree():
    last = ''
    for _ in range(3):
        done = run('describe-ui')
        if done.returncode == 0:
            return json.loads(done.stdout)
        last = done.stderr.strip()[-200:]
        time.sleep(1)
    raise RuntimeError('describe-ui: ' + last)


def frames():
    found = {}

    def walk(element):
        identifier = element.get('AXUniqueId')
        if identifier and identifier not in found:
            found[identifier] = element['frame']
        for child in element.get('children') or []:
            walk(child)
    for root in tree():
        walk(root)
    return found


def centre(frame):
    return frame['x'] + frame['width'] / 2, frame['y'] + frame['height'] / 2


def check(name, command, passed, timeout=None):
    """Run the command, then poll the app's record until `passed(before, after)` holds."""
    if options.only and not any(part in name for part in options.only.split(',')):
        return
    timeout = timeout or (10 if options.device else 4)
    try:
        before = state()
    except RuntimeError as failure:
        results.append(dict(check=name, passed=False, seconds=0, error=str(failure)))
        print('FAIL  ' + name + '   ' + str(failure), flush=True)
        return
    started = time.time()
    error = None
    try:
        command()
    except (RuntimeError, StopIteration, KeyError, subprocess.TimeoutExpired) as failure:
        error = str(failure) or type(failure).__name__
    seconds = round(time.time() - started, 2)
    after, ok = before, False
    deadline = time.time() + timeout
    while error is None and time.time() < deadline:
        after = state()
        try:
            ok = bool(passed(before, after))
        except (KeyError, TypeError):
            ok = False
        if ok and after['activeWindowTouches'] == 0:
            break
        time.sleep(.15)
    if ok and after['activeWindowTouches'] != 0:
        # The effect arrived but a finger is still down: the input did not finish.
        ok, error = False, f'{after["activeWindowTouches"]} touch(es) still down after the check'
    results.append(dict(check=name, passed=ok, seconds=seconds, error=error))
    print(('PASS  ' if ok else 'FAIL  ') + f'{name}  ({seconds} s)' + ('' if ok else '   ' + (error or 'app record did not change as expected')),
          flush=True)


def count(name, by=1):
    return lambda before, after: after['counts'].get(name, 0) == before['counts'].get(name, 0) + by


def quiet(command):
    try:
        command()
    except (RuntimeError, StopIteration, KeyError) as failure:
        print('      (step failed: ' + str(failure)[:160] + ')', flush=True)


def plain():
    axe('tap', '--id', 'feature.reset')
    time.sleep(1)
    f = frames()
    tap, pad = f['feature.tap'], f['feature.pad']
    print(options.label, 'feature.tap', tap, 'feature.pad', pad, flush=True)
    tx, ty = centre(tap)
    px, py = centre(pad)
    check('tap --id', lambda: axe('tap', '--id', 'feature.tap'), count('tap'))
    check('tap --label', lambda: axe('tap', '--label', 'Tap counter'), count('tap'))
    check('tap -x -y', lambda: axe('tap', '-x', str(tx), '-y', str(ty)), count('tap'))
    check('touch --down --up (hold 0.7 s)', lambda: axe('touch', '-x', str(px), '-y', str(py), '--down', '--up', '--delay', '0.7'),
          count('longPress'))
    check('gesture double-tap', lambda: axe('gesture', 'double-tap', '-x', str(px), '-y', str(py)), count('doubleTap'))
    check('swipe', lambda: axe('swipe', '--start-x', str(px - 80), '--start-y', str(py), '--end-x', str(px + 80), '--end-y', str(py)),
          lambda b, a: count('pan')(b, a) and a['panX'] > 120 and abs(a['panY']) <= 3)
    check('drag', lambda: axe('drag', '--start-x', str(px - 80), '--start-y', str(py), '--end-x', str(px + 80), '--end-y', str(py)),
          lambda b, a: count('pan')(b, a) and a['panX'] > 120 and abs(a['panY']) <= 3)
    check('draw', lambda: axe('draw', f'{px - 80},{py - 30}', f'{px + 80},{py - 30}', f'{px + 80},{py + 30}'),
          lambda b, a: count('pan')(b, a) and a['panX'] > 120 and a['panY'] > 40)
    check('gesture pinch', lambda: axe('gesture', 'pinch', '-x', str(px), '-y', str(py), '--radius', '30', '--scale', '1.6'),
          lambda b, a: a['pinchScale'] > 1.2 and a['pinchScale'] != b['pinchScale'])
    check('gesture rotate', lambda: axe('gesture', 'rotate', '-x', str(px), '-y', str(py), '--radius', '40', '--degrees', '60'),
          lambda b, a: abs(a['rotationRadians']) > 0.5 and a['rotationRadians'] != b['rotationRadians'])
    check('gesture two-finger-tap', lambda: axe('gesture', 'two-finger-tap', '-x', str(px - 30), '-y', str(py), '--x2', str(px + 30), '--y2', str(py)),
          lambda b, a: len(a['windowTouchTrace']) > len(b['windowTouchTrace'])
          and max(c['activeTouches'] for c in a['windowTouchTrace'][len(b['windowTouchTrace']):]) == 2)
    check('slider --id --value 75', lambda: axe('slider', '--id', 'feature.slider', '--value', '75'),
          lambda b, a: abs(a['slider'] - 75) <= 2, timeout=12)
    check('tap --id on a switch', lambda: axe('tap', '--id', 'feature.switch'), lambda b, a: a['switchOn'] != b['switchOn'])
    check('tap --semantic-press --id on a switch', lambda: axe('tap', '--semantic-press', '--id', 'feature.switch'),
          lambda b, a: a['switchOn'] != b['switchOn'])
    if options.device:
        # A device's tree holds an app's accessibility elements and not the scroll views around them, so
        # the preset is laid out inside an element: the gesture pad, which records the stroke it gets.
        check('gesture scroll-up --inside-id (pad)', lambda: axe('gesture', 'scroll-up', '--inside-id', 'feature.pad', '--distance', '0.8'),
              lambda b, a: count('pan')(b, a) and a['panY'] < -40 and abs(a['panX']) <= 3)
        check('gesture scroll-down --inside-label (pad)', lambda: axe('gesture', 'scroll-down', '--inside-label', 'Gesture pad', '--distance', '0.8'),
              lambda b, a: count('pan')(b, a) and a['panY'] > 40 and abs(a['panX']) <= 3)
    else:
        # In a tall iPad window the whole page fits and cannot scroll: there the stroke itself is judged,
        # by the app's record of where the finger went down and came up.
        def stroke(b, a, up):
            moved = a['windowLastY'] - a['windowFirstY']
            return (len(a['windowTouchTrace']) > len(b['windowTouchTrace']) and abs(a['windowLastX'] - a['windowFirstX']) <= 3
                    and (moved < -60 if up else moved > 60))
        check('gesture scroll-up --inside (page)', lambda: axe('gesture', 'scroll-up', '--inside-id', 'feature.mainScroll', '--distance', '0.2'),
              lambda b, a: a['pageOffsetY'] > b['pageOffsetY'] + 20 or stroke(b, a, True))
        check('gesture scroll-down --inside (page)', lambda: axe('gesture', 'scroll-down', '--inside-id', 'feature.mainScroll', '--distance', '0.2'),
              lambda b, a: a['pageOffsetY'] < b['pageOffsetY'] - 20 or stroke(b, a, False))
    quiet(lambda: axe('tap', '--id', 'feature.showList')); time.sleep(.8)
    if not options.device:
        check('gesture scroll-up --inside-id (list)', lambda: axe('gesture', 'scroll-up', '--inside-id', 'feature.list', '--distance', '0.5'),
              lambda b, a: a['listOffsetY'] > b['listOffsetY'] + 20)
    quiet(lambda: axe('tap', '--id', 'feature.showText')); time.sleep(.8)
    check('tap --id on a text field', lambda: axe('tap', '--id', 'feature.text'), lambda b, a: a['textFocused'])
    check('type', lambda: axe('type', 'Duo split 27'), lambda b, a: a['text'] == 'Duo split 27')
    check('key (backspace, 42)', lambda: axe('key', '42'), lambda b, a: a['text'] == 'Duo split 2')
    check('key-sequence (a b c)', lambda: axe('key-sequence', '--keycodes', '4,5,6'), lambda b, a: a['text'] == 'Duo split 2abc')
    check('key-combo (cmd+a) then key', lambda: (axe('key-combo', '--modifiers', '227', '--key', '4'), axe('key', '27')),
          lambda b, a: a['text'] == 'x')
    check('tap --id after typing (dismiss keyboard)', lambda: axe('tap', '--id', 'feature.dismissKeyboard'), lambda b, a: not a['textFocused'])


def agent_mode():
    roots = tree()
    pid = next(r['pid'] for r in roots if r.get('AXLabel') == 'AxePlayground')
    owner = ['--expected-pid', str(pid)] if options.pid else []

    def agent(*arguments):
        done = run(*arguments, '--agent', *owner)
        try:
            reply = json.loads(done.stdout)
        except ValueError:
            raise RuntimeError(' '.join(arguments) + ': ' + (done.stderr or done.stdout).strip()[-300:])
        if reply.get('didError'):
            # The whole reply, with its receipts, for whoever has to find out why.
            os.makedirs(options.out, exist_ok=True)
            with open(f'{options.out}/{options.label}-agent-errors.jsonl', 'a') as errors:
                errors.write(json.dumps(dict(arguments=arguments, reply=reply)) + '\n')
            raise RuntimeError(' '.join(arguments) + ': ' + reply['error']['code'] + ' ' + reply['error']['message'][:200])
        return reply['data']

    def capture():
        data = agent('describe-ui')['capture']
        rows = list(data['rows'])
        page = data.get('page')
        while page and page.get('nextOffset') is not None and page['nextOffset'] < page['total']:
            more = agent('describe-ui', '--snapshot-id', data['snapshotID'], '--row-offset', str(page['nextOffset']))['capture']
            rows += more['rows']
            page = more.get('page')
        data['rows'] = rows
        return data

    def ref(shot, label, role=None, action=None):
        for row in shot['rows']:
            r, actions, kind, text = row.split('|')[:4]
            if text == label and (role is None or kind == role) and (action is None or action in actions.split(',')):
                return r
        raise RuntimeError(f'no row labelled {label!r}')

    def on(label, *command, role=None, action=None):
        def send():
            shot = capture()
            agent(*command, '--snapshot-id', shot['snapshotID'], '--ref', ref(shot, label, role, action))
        return send

    def swipe_ref(shot):
        """The page's scroll area: the Playground's own on a simulator; on a device, whose tree has no
        containers, the one area the capture gives the app."""
        try:
            return ref(shot, 'feature.mainScroll', action='swipe')
        except RuntimeError:
            for row in shot['rows']:
                if 'swipe' in row.split('|')[1].split(','):
                    return row.split('|')[0]
            raise RuntimeError('no row offers swipe')

    def swipe(*command):
        def send():
            shot = capture()
            agent('swipe', *command, '--snapshot-id', shot['snapshotID'], '--ref', swipe_ref(shot))
        return send

    try:
        shot = capture()
    except RuntimeError as failure:
        results.append(dict(check='describe-ui --agent captures the Playground', passed=False, seconds=0, error=str(failure)))
        print('FAIL  describe-ui --agent   ' + str(failure), flush=True)
        return
    print(options.label, 'pid', pid, 'captured pid', shot.get('pid'), 'rows', len(shot['rows']), flush=True)
    results.append(dict(check='describe-ui --agent captures the Playground', passed=shot.get('pid') == pid, seconds=0, error=None))
    menu = [r for r in shot['rows'] if r.split('|')[3].startswith('Controls, ')]
    if menu and not any(r.split('|')[3] == 'Reset' for r in shot['rows']):
        agent('tap', '--snapshot-id', shot['snapshotID'], '--ref', menu[0].split('|')[0])
        time.sleep(1)
    quiet(on('Reset', 'tap'))
    time.sleep(.5)

    check('tap --ref', on('Tap counter', 'tap'), count('tap'))
    check('tap --id (selector)', lambda: agent('tap', '--id', 'feature.tap'), count('tap'))

    def read_id():
        shot = capture()
        data = agent('describe-ui', '--snapshot-id', shot['snapshotID'], '--read-ref', ref(shot, 'Tap counter'), '--text-field', 'id')
        if 'feature.tap' not in json.dumps(data):
            raise RuntimeError('read-ref did not return feature.tap: ' + json.dumps(data)[:200])

    check('describe-ui --read-ref --text-field id', read_id, lambda b, a: True)
    check('batch --agent (two ref taps)', lambda: (lambda shot: agent('batch', '--steps-json', json.dumps(
        {'snapshotID': shot['snapshotID'], 'steps': [{'action': 'tap', 'ref': ref(shot, 'Tap counter')}] * 2})))(capture()),
          count('tap', 2))
    check('tap --ref on a switch', on('Switch control', 'tap', role='switch'), lambda b, a: a['switchOn'] != b['switchOn'])
    check('tap --semantic-press --id on a switch', lambda: agent('tap', '--semantic-press', '--id', 'feature.switch'),
          lambda b, a: a['switchOn'] != b['switchOn'])
    # Where the whole page fits (a tall iPad screen) it cannot scroll, and on a device, whose one scroll
    # area is the whole app, the stroke can start over the list or the canvas inside the page. There the
    # stroke itself is judged, by the app's record of where the finger went down and came up.
    def stroke(b, a, up):
        moved = a['windowLastY'] - a['windowFirstY']
        return (len(a['windowTouchTrace']) > len(b['windowTouchTrace']) and abs(a['windowLastX'] - a['windowFirstX']) <= 3
                and (moved < -60 if up else moved > 60))
    check('swipe --ref --direction up (page)', swipe('--direction', 'up', '--distance', '0.3'),
          lambda b, a: a['pageOffsetY'] > b['pageOffsetY'] + 20 or stroke(b, a, True))
    check('swipe --ref --direction down (page)', swipe('--direction', 'down', '--distance', '0.3'),
          lambda b, a: a['pageOffsetY'] < b['pageOffsetY'] - 20 or stroke(b, a, False))
    quiet(on('Show pad', 'tap')); time.sleep(.8)
    check('touch --ref --down --up --delay 0.7', on('Gesture pad', 'touch', '--down', '--up', '--delay', '0.7'), count('longPress'))
    check('gesture pinch --ref', on('Gesture pad', 'gesture', 'pinch', '--radius', '24', '--scale', '1.5'),
          lambda b, a: a['pinchScale'] > 1.2 and a['pinchScale'] != b['pinchScale'])
    quiet(on('Targets', 'tap')); time.sleep(.8)
    check('gesture double-tap --ref', on('Double-tap counter', 'gesture', 'double-tap'), count('buttonDoubleTap'))
    quiet(on('Show list', 'tap')); time.sleep(.8)

    def drag_list():
        shot = capture()
        f = frames()['feature.list']
        agent('drag', '--snapshot-id', shot['snapshotID'], '--ref', ref(shot, 'feature.list', action='swipe'),
              '--end-x', str(f['x'] + f['width'] / 2), '--end-y', str(f['y'] + f['height'] / 2 - 50), '--duration', '0.7', '--steps', '30')

    def drag_area():
        shot = capture()
        area = swipe_ref(shot)
        f = agent('describe-ui', '--snapshot-id', shot['snapshotID'], '--read-ref', area, '--text-field', 'label')['detail']['frame']
        # From the area's middle, which a drag by ref starts at, straight up inside the area.
        agent('drag', '--snapshot-id', shot['snapshotID'], '--ref', area, '--end-x', str(f['x'] + f['width'] / 2),
              '--end-y', str(f['y'] + max(10, f['height'] / 2 - 120)), '--duration', '0.7', '--steps', '30')

    def moved(b, a):
        # The page moves where it has room to; on a screen it already fits, the app's own record of the
        # touches it received shows the drag arrived, one finger from start to end.
        arrived = (a['counts'].get('windowTouchEnded', 0) > b['counts'].get('windowTouchEnded', 0)
                   and a['windowFirstY'] - a['windowLastY'] > 60 and abs(a['windowLastX'] - a['windowFirstX']) < 6)
        return (abs(a['pageOffsetY'] - b['pageOffsetY']) > 20 or abs(a['listOffsetY'] - b['listOffsetY']) > 20
                or a['counts'].get('pan', 0) > b['counts'].get('pan', 0) or arrived)

    if options.device:
        # A device's tree has no list container to drag; the app's one scroll area is dragged instead.
        check('drag --ref --end-x --end-y (scroll area)', drag_area, moved)
        quiet(on('Show pad', 'tap')); time.sleep(.8)
    else:
        check('drag --ref --end-x --end-y (list)', drag_list, lambda b, a: a['listOffsetY'] > b['listOffsetY'] + 20)
        quiet(on('Show pad', 'tap')); time.sleep(.8)
    check('slider --ref --endpoint maximum', on('Horizontal value', 'slider', '--endpoint', 'maximum', role='slider'),
          lambda b, a: a['slider'] >= 99, timeout=12)
    check('slider --ref --value 25', on('Horizontal value', 'slider', '--value', '25', role='slider'),
          lambda b, a: abs(a['slider'] - 25) <= 2, timeout=20)
    quiet(on('Show text', 'tap')); time.sleep(.8)
    check('type --focus --ref', on('Text entry', 'type', 'Duo agent 27', '--focus', role='text-field'),
          lambda b, a: a['text'] == 'Duo agent 27', timeout=12)

    def keys(*command):
        def send():
            shot = capture()
            row = next(r for r in shot['rows'] if 'typeText' in r.split('|')[1].split(','))
            agent(*command, '--snapshot-id', shot['snapshotID'], '--ref', row.split('|')[0])
        return send

    check('type --ref (focused field)', keys('type', 'x'), lambda b, a: a['text'] == 'Duo agent 27x')
    check('key --ref (backspace)', keys('key', '42'), lambda b, a: a['text'] == 'Duo agent 27')
    check('key-sequence --ref (a b c)', keys('key-sequence', '--keycodes', '4,5,6'), lambda b, a: a['text'] == 'Duo agent 27abc')
    check('key-combo --ref (shift+a)', keys('key-combo', '--modifiers', '225', '--key', '4'), lambda b, a: a['text'] == 'Duo agent 27abcA')
    check('tap --ref (dismiss keyboard)', on('Dismiss keyboard', 'tap'), lambda b, a: not a['textFocused'])


started = time.time()
try:
    plain() if options.mode == 'plain' else agent_mode()
except (RuntimeError, KeyError, StopIteration) as failure:
    results.append(dict(check='sweep set-up', passed=False, seconds=0, error=str(failure) or type(failure).__name__))
    print('FAIL  sweep set-up   ' + str(failure), flush=True)
passed = sum(1 for r in results if r['passed'])
print(f'{options.label} {options.mode}: {passed}/{len(results)} passed in {round(time.time() - started)} s')
os.makedirs(options.out, exist_ok=True)
json.dump(dict(label=options.label, mode=options.mode, device=options.device, namedPID=options.pid, axe=AXE,
               passed=passed, total=len(results), results=results),
          open(f'{options.out}/{options.label}-{options.mode}.json', 'w'), indent=1)
