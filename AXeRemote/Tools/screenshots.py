#!/usr/bin/python3
"""Takes a picture of every screen of the AXe app, in every state the menu can be in.

The app is the real one, started once for each picture with `AXE_REMOTE_SHOW`, and it draws the
picture of its own window (so no screen recording permission is needed). What it shows comes
from the stand-in axe the core tests use (Core/Tests/RemoteCoreTests/Fixtures/fake-axe), so each
state is exact and nothing on this Mac is started or changed. Preferences go to a throwaway suite.

    Tools/screenshots.py <AXe.app> <output folder> [name ...]
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
FAKE = HERE.parent / 'Core/Tests/RemoteCoreTests/Fixtures/fake-axe'


def ago(minutes):
    return time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time() - minutes * 60))


DUO = {'id': 'aa11', 'name': 'iPhone Duo', 'paired': '2026-12-12T10:00:00Z', 'vpnDeviceID': 'bb22',
       'app': {'product': 'AXe Mirror', 'version': '1.3', 'features': ['buildOffers', 'developerVPN']}}
# Paired from an app older than 1.3, which does not say what it is.
IPAD = {'id': 'cc33', 'name': 'iPad Pro', 'paired': '2026-11-21T10:00:00Z'}
# What axe says, as axe says it: the app shows the bridge's title, tone, sentences and
# check-list as given, so each stand-in carries them.
def steps(*lines):
    return [{'text': text, 'done': done} for text, done in lines]


PAIRED_STEPS = (('Paired with AXe Mirror', True), ('Developer VPN is set up in AXe Mirror', True))
SETUP = {'available': True, 'paired': [{'id': 'aa11', 'name': 'iPhone Duo', 'bridgeID': 'bb22'}],
         'phone': {'id': 'aa11', 'name': 'iPhone Duo', 'bridgeID': 'bb22'},
         'xcodeDevices': [{'name': 'iPhone Duo', 'udid': '00008160-000000000000001E'}],
         'xcodeDevice': {'name': 'iPhone Duo', 'udid': '00008160-000000000000001E'}, 'seen': True, 'interface': 'en0',
         'summary': "Found in Xcode's devices",
         'steps': steps(*PAIRED_STEPS, ('Trusted by Xcode on this Mac', True), ('Seen on this Wi-Fi', True))}
# Xcode has never met the device: it is found over its VPN, and paired from its Settings.
SETUP_VPN = {'available': True, 'paired': SETUP['paired'], 'phone': SETUP['phone'], 'xcodeDevices': [],
             'seen': False, 'overVPN': True, 'interface': 'en0', 'summary': 'New to Xcode on this Mac',
             'steps': steps(*PAIRED_STEPS, ('Pairs with Xcode from its own Settings when the VPN connects', True),
                            ('Found through its Developer VPN, on any network', True))}
NOT_PAIRED = {'available': True, 'paired': [], 'xcodeDevices': [], 'seen': False,
              'summary': 'Pair an iPhone with AXe Mirror first',
              'steps': steps(('Paired with AXe Mirror', False), ('Developer VPN is set up in AXe Mirror', False),
                             ('Trusted by Xcode on this Mac', False), ('Seen on this Wi-Fi', False)),
              'problem': {'code': 'notPaired', 'message': 'Pair an iPhone with AXe Mirror to use the bridge.',
                          'setUp': True, 'clearedByLooking': False}}
NOT_SEEN = dict(SETUP, seen=False,
                steps=steps(*PAIRED_STEPS, ('Trusted by Xcode on this Mac', True), ('Seen on this Wi-Fi', False)),
                problem={'code': 'notSeen', 'message': "Unlock iPhone Duo on this Mac's Wi-Fi once, so the bridge learns where to find it.",
                         'setUp': True, 'clearedByLooking': True})
BRIDGE_READY = {'state': 'ready', 'pid': 2, 'devices': [{'id': 'aa11', 'name': 'iPhone Duo'}], 'title': 'Connected', 'tone': 'good',
                'detail': 'Xcode is connected to iPhone Duo through Developer VPN.'}
READY = {'server': {'state': 'ready', 'pid': 1, 'activity': [{'at': ago(22), 'text': 'iPhone Duo disconnected'}, {'at': ago(41), 'text': 'iPhone Duo installed Weather 1.4 (12)'}]},
         'bridge': dict(BRIDGE_READY, activity=[{'at': ago(35), 'text': 'Xcode connected to iPhone Duo'}])}

# The other Macs this one is paired with, as the viewer keeps them.
STUDIO = {'id': 'd1' * 32, 'name': 'Mac Studio', 'paired': '2026-12-19T10:00:00Z', 'relays': [], 'homeRelay': ''}
OFFICE = {'id': 'e2' * 32, 'name': 'Office MacBook Pro', 'paired': '2026-12-02T10:00:00Z', 'relays': [], 'homeRelay': ''}
ASKED = dict(READY, server=dict(READY['server'], pairRequest={'name': "Sam's iPhone", 'at': ago(-0.05)}))

# No valid Xcode is selected: xcode-select names one an update has replaced, or the Command Line Tools.
NEEDS_XCODE = {'xcodeSelected': False}

# name: (screen, state.json, script.json, setup.json, devices, preferences[, other Macs])
ON = {'startServerOnOpen': True, 'startBridgeOnOpen': True, 'welcomed': True}
SHOTS = {
    'menu-ready': ('menu', READY, {}, SETUP, [DUO, IPAD], ON),
    'menu-working': ('menu', {
        'server': {'state': 'connected', 'pid': 1, 'busy': True,
                   'devices': [{'id': 'aa11', 'name': 'iPhone Duo', 'simulator': 'iPhone 17 Pro', 'path': 'direct'}],
                   'activity': [{'at': ago(0.2), 'text': 'iPhone Duo opened iPhone 17 Pro'}, {'at': ago(3), 'text': 'iPhone Duo connected'}]},
        'bridge': dict(BRIDGE_READY, busy=True, title='In use', tone='busy', detail='Xcode is using iPhone Duo.',
                       activity=[{'at': ago(1.5), 'text': 'Xcode is using iPhone Duo'}])}, {}, SETUP, [DUO, IPAD], ON),
    'menu-off': ('menu', {}, {}, SETUP, [DUO, IPAD], {'welcomed': True}),
    'menu-quiet': ('menu', {'server': {'state': 'ready', 'pid': 1}}, {}, SETUP, [DUO], {'startServerOnOpen': True, 'welcomed': True}),
    'menu-reconnecting': ('menu', {
        'server': {'state': 'offline', 'pid': 1, 'detail': 'This Mac is offline. It reconnects by itself.',
                   'activity': [{'at': ago(2), 'text': 'This Mac went offline'}, {'at': ago(23), 'text': 'iPhone Duo installed Weather 1.4 (12)'}]},
        'bridge': {'state': 'waiting', 'pid': 2, 'step': 'developerVPN', 'title': 'Waiting for iPhone', 'tone': 'warn',
                   'detail': 'Developer VPN is off on iPhone Duo. Turn it on in AXe Mirror.',
                   'activity': [{'at': ago(2), 'text': 'Xcode link to iPhone Duo dropped'}]}}, {}, SETUP, [DUO, IPAD], ON),
    'menu-restarting': ('menu', {'server': {'state': 'failed', 'detail': 'It stopped unexpectedly (9).'}},
                        {'start': {'server': 'fail:It stopped unexpectedly (9).'}}, SETUP, [DUO],
                        {'startServerOnOpen': True, 'welcomed': True}),
    'menu-attention': ('menu', {}, {'start': {'server': 'fail:It stopped unexpectedly (9).'}}, NOT_PAIRED, [],
                       {'startServerOnOpen': True, 'welcomed': True}),
    'menu-needs-xcode': ('menu', NEEDS_XCODE, {}, SETUP, [DUO], {'startServerOnOpen': True, 'welcomed': True}),
    'welcome-2-server-xcode': ('welcome:1', NEEDS_XCODE, {}, NOT_PAIRED, [], {}),
    'welcome-1': ('welcome:0', {}, {}, NOT_PAIRED, [], {}),
    'welcome-2-server': ('welcome:1', {}, {}, NOT_PAIRED, [], {}),
    'welcome-3-bridge': ('welcome:2', {}, {}, NOT_PAIRED, [], {}),
    'welcome-4-get-mirror': ('welcome:7', {}, {}, NOT_PAIRED, [], {}),
    'welcome-4-pair': ('welcome:3', {}, {}, NOT_PAIRED, [], {}),
    'welcome-5-bridge-setup': ('welcome:4', {}, {}, NOT_SEEN, [DUO], {'startBridgeOnOpen': True}),
    'welcome-6-done': ('welcome:5', {}, {}, NOT_PAIRED, [], {}),
    'settings-general': ('settings:general', READY, {}, SETUP, [DUO, IPAD], ON),
    'settings-devices': ('settings:devices', READY, {}, SETUP, [DUO, IPAD], ON),
    'settings-updates': ('settings:updates', READY, {}, SETUP, [DUO, IPAD], ON),
    'settings-signing': ('settings:signing', READY, {}, SETUP, [DUO, IPAD], ON),
    'settings-signing-key': ('settings:signing', READY, {}, SETUP, [DUO, IPAD], ON),
    'settings-advanced': ('settings:advanced', READY, {}, SETUP, [DUO, IPAD], ON),
    'about': ('about', READY, {}, SETUP, [DUO, IPAD], ON),
    'pair': ('pair', READY, {}, SETUP, [DUO], ON),
    'bridge-setup': ('bridge', {}, {}, NOT_SEEN, [DUO], {'welcomed': True}),
    'welcome-7-other-macs': ('welcome:6', {}, {}, NOT_PAIRED, [], {}),
    'menu-other-macs': ('menu', READY, {}, SETUP, [DUO, IPAD], ON, [STUDIO, OFFICE]),
    'settings-other-macs': ('settings:macs', READY, {}, SETUP, [DUO, IPAD], ON, [STUDIO, OFFICE]),
    'connect': ('connect', READY, {}, SETUP, [DUO], ON),
    'pair-asked': ('pair', ASKED, {}, SETUP, [DUO], ON),
    # Xcode on this Mac has never met the device: it is paired from the device's own Settings.
    'menu-pair-xcode': ('menu', dict(READY, bridge={
        'state': 'waiting', 'pid': 2, 'step': 'pairXcode', 'forDevice': {'id': 'aa11', 'name': 'iPhone Duo'},
        'title': 'Pair in Settings', 'tone': 'warn',
        'detail': 'Xcode on this Mac does not know iPhone Duo yet. On iPhone Duo, open Settings › Privacy & Security › Developer Mode and tap this Mac under Other Devices.'}),
        {}, SETUP_VPN, [DUO, IPAD], ON),
    'menu-pair-code': ('menu', dict(READY, bridge={
        'state': 'waiting', 'pid': 2, 'step': 'pairXcode', 'forDevice': {'id': 'aa11', 'name': 'iPhone Duo'},
        'title': 'Enter the code', 'tone': 'warn',
        'xcodePairing': {'code': '012345', 'shown': '012 345', 'prompt': 'Type it on iPhone Duo to pair it with Xcode.'},
        'detail': 'Pairing code: 012 345. Type it on iPhone Duo.'}), {}, SETUP_VPN, [DUO, IPAD], ON),
}


# The signing key the stand-in axe says it keeps, for the pictures that show one.
SIGNING = {'settings-signing-key': {'kept': {'keyID': '2X9R4HXF34', 'issuerID': '57246542-96fe-1a63-e053-0824d011072a',
                                             'added': '2029-12-28T10:00:00Z', 'shown': '2X9R••••34', 'place': 'your Keychain'}}}

# The moment of its loop each welcome picture is held at, in seconds: the one that says the most.
MOMENTS = {'welcome-2-server': 1.7, 'welcome-3-bridge': 6.8, 'welcome-6-done': 3, 'welcome-7-other-macs': 3.6}


def shoot(app, out, name, settle):
    screen, state, script, setup, devices, preferences, *macs = SHOTS[name]
    folder = Path(tempfile.mkdtemp(prefix='axe-remote-shot-'))
    # The app's own records, which is where the Macs it is paired with are kept.
    (folder / 'home/viewer').mkdir(parents=True)
    (folder / 'home/viewer/hosts.json').write_text(json.dumps(macs[0] if macs else []))
    suite = 'axe-remote-shot-' + uuid.uuid4().hex[:8]
    for file, value in (('state.json', state), ('script.json', script), ('setup.json', setup), ('devices.json', {'viewers': devices}),
                        ('signing.json', SIGNING.get(name, {}))):
        (folder / file).write_text(json.dumps(value))
    for key, value in preferences.items():
        subprocess.run(['defaults', 'write', suite, key, '-bool', 'YES' if value else 'NO'], check=True)
    env = dict(os.environ, AXE_REMOTE_AXE=str(FAKE), FAKE_AXE_DIR=str(folder), AXE_REMOTE_DEFAULTS=suite,
               AXE_REMOTE_SHOW=screen, AXE_REMOTE_SNAPSHOT=str(out / f'{name}.png'), AXE_REMOTE_SETTLE=str(settle),
               AXE_REMOTE_STATE_FILE=str(folder / 'app.json'), AXE_REMOTE_HOME=str(folder / 'home'))
    if name in MOMENTS:
        env.setdefault('AXE_REMOTE_PICTURE_TIME', str(MOMENTS[name]))
    process = subprocess.Popen([str(Path(app) / 'Contents/MacOS/AXe')], env=env, stdout=subprocess.PIPE, text=True)
    try:
        if process.stdout.readline().strip() != 'shown':
            sys.exit(f'{name}: the app did not show its screen')
    finally:
        process.terminate()
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            process.kill()
        subprocess.run(['defaults', 'delete', suite], capture_output=True)
        # `defaults delete` empties the suite and leaves its file.
        (Path.home() / 'Library/Preferences' / f'{suite}.plist').unlink(missing_ok=True)
        shutil.rmtree(folder, ignore_errors=True)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    app, out = sys.argv[1], Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    for name in sys.argv[3:] or SHOTS:
        # A service is only left off after its third failure, which the waits between tries put some 14 seconds in.
        shoot(app, out, name, 16 if name == 'menu-attention' else 2 if name.startswith('pair') else 1)
        print(name, flush=True)


if __name__ == '__main__':
    main()
