#!/usr/bin/python3
"""Another Mac to try the AXe app's viewer window against, on this Mac alone.

One command starts a second AXe Server with a home folder of its own, named "Studio Mac", and a
second copy of the AXe app with preferences of its own, pairs the two and opens the window that
shows the other Mac. The simulators it lists are this Mac's. A few made-up builds are published
on it, so the Builds part of the window has something in it.

The AXe app already running, its server, its pairings and its preferences are not touched: the
copy started here has its own of each, in a folder under ~/Library/Caches that is removed again
at the end. There are two AXe icons in the menu bar while this runs; the second is the copy.

    Tools/stand-in-mac.py [--app <AXe.app>] [--no-builds] [--dark]

Control-C, or quitting the copy of the app, stops everything this started.
"""

import argparse, hashlib, json, os, shutil, signal, subprocess, sys, time, uuid

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_APP = os.path.join(HERE, '..', '.build', 'app', 'AXe.app')
ROOM = os.path.expanduser('~/Library/Caches/axe-stand-in-mac')


def events(path, name):
    found = []
    if os.path.exists(path):
        for line in open(path).read().splitlines():
            try:
                event = json.loads(line)
            except ValueError:
                continue
            if event.get('event') == name:
                found.append(event)
    return found


def state(work):
    try:
        return json.load(open(os.path.join(work, 'app.json')))
    except (OSError, ValueError):
        return {}


def wait(what, met, seconds=90):
    deadline = time.time() + seconds
    while not met():
        if time.time() > deadline:
            raise RuntimeError('timed out waiting for ' + what)
        time.sleep(.3)


def publish(store, ipa, digest, bundle, name, version, number, size, age_hours, notes, group=None, about=None):
    """A build as `axe remote build` leaves one in the store. The file is noise: it lists, and does not install."""
    ident = hashlib.md5(f'{bundle}{version}{number}'.encode()).hexdigest()
    folder = os.path.join(store, bundle, ident)
    os.makedirs(folder)
    os.link(ipa, os.path.join(folder, 'app.ipa'))
    stamp = lambda t: time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(t))
    fields = {'schema_version': 1, 'build_id': ident, 'bundle_id': bundle, 'name': name, 'version': version,
              'build_number': str(number), 'minimum_os': '17.5', 'expires_at': stamp(time.time() + 86400 * 300),
              'device_count': 12, 'sha256': digest, 'published_at': stamp(time.time() - age_hours * 3600),
              'size_bytes': size, 'installed_size_bytes': int(size * 2.6), 'notes': notes}
    if group:
        fields['group'] = group
    if about:
        fields['group_description'] = about
    json.dump(fields, open(os.path.join(folder, 'metadata.json'), 'w'))


def sample_builds(work):
    store = os.path.join(work, 'builds')
    os.makedirs(store)
    ipa = os.path.join(work, 'sample.ipa')
    data = os.urandom(600_000)
    open(ipa, 'wb').write(data)
    digest = hashlib.sha256(data).hexdigest()
    for i in range(6):
        publish(store, ipa, digest, 'com.example.fieldnotes', 'Field Notes', '3.2', 412 - i, 48_300_000 + i * 90_000, 1.5 + i * 7,
                'Offline maps keep their place when the app is closed.' if i == 0 else f'Nightly build {412 - i}.',
                'Release Candidates', 'What ships next, signed off by QA.')
    for i in range(4):
        publish(store, ipa, digest, 'com.example.fieldnotes', 'Field Notes', '3.3', 530 - i, 49_100_000, 4 + i * 9,
                f'Resumable downloads, take {4 - i}.', 'Downloads', 'Resumable downloads, with cancel.')
    for i in range(3):
        publish(store, ipa, digest, 'com.example.tides', 'Tide Tables', '1.4', 88 - i, 21_400_000, 3 + i * 20,
                'Tide times for the whole week on one screen.' if i == 0 else f'Build {88 - i}.', 'Beta')
    publish(store, ipa, digest, 'com.example.ledger', 'Ledger', '0.9', 14, 12_900_000, 50, 'First build with receipts.')
    return store


class StandIn:
    def __init__(self, app, builds, dark):
        self.app = os.path.realpath(app)
        self.axe = os.path.join(self.app, 'Contents/Resources/axe/axe')
        self.builds = builds
        self.dark = dark
        self.work = os.path.join(ROOM, time.strftime('%H%M%S-') + uuid.uuid4().hex[:6])
        self.other = os.path.join(self.work, 'other-mac')
        self.suite = 'axe-stand-in-mac-' + uuid.uuid4().hex[:8]
        self.processes = []
        self.stopped = False

    def tell(self, line):
        open(os.path.join(self.work, 'commands'), 'a').write(line + '\n')

    def start(self):
        if not os.path.exists(self.axe):
            raise RuntimeError(f'no AXe app at {self.app}. Build one with AXeRemote/build-app.sh, or pass --app.')
        os.makedirs(self.other)
        open(os.path.join(self.work, 'commands'), 'w').close()
        subprocess.run(['defaults', 'write', self.suite, 'welcomed', '-bool', 'YES'], check=True)
        env = dict(os.environ, AXE_REMOTE_HOME=self.work, AXE_REMOTE_DEFAULTS=self.suite,
                   AXE_REMOTE_STATE_FILE=os.path.join(self.work, 'app.json'), AXE_REMOTE_COMMANDS=os.path.join(self.work, 'commands'))
        if self.dark:
            env['AXE_REMOTE_APPEARANCE'] = 'dark'
        other_env = dict(os.environ, AXE_REMOTE_HOME=self.other)

        print('Starting a copy of the AXe app…', flush=True)
        log = open(os.path.join(self.work, 'app.log'), 'w')
        self.copy = subprocess.Popen([os.path.join(self.app, 'Contents/MacOS/AXe')], env=env, stdout=log, stderr=log, start_new_session=True)
        self.processes.append(self.copy)
        wait('the app', lambda: state(self.work).get('summary') not in (None, 'Checking', 'Unavailable'))

        print('Pairing it with “Studio Mac”…', flush=True)
        pair_log = os.path.join(self.other, 'pair.log')
        pairing = subprocess.Popen([self.axe, 'remote', 'pair', '--json', '--name', 'Studio Mac'], env=other_env,
                                   stdout=open(pair_log, 'w'), stderr=subprocess.DEVNULL)
        try:
            wait('a pairing code', lambda: events(pair_log, 'code'))
            self.tell('pair ' + events(pair_log, 'code')[0]['code'])
            wait('pairing', lambda: (state(self.work).get('viewer') or {}).get('pairing', '').startswith(('paired', 'failed')))
        finally:
            pairing.terminate()
        result = state(self.work)['viewer']['pairing']
        if not result.startswith('paired'):
            raise RuntimeError('pairing failed: ' + result)

        print('Starting Studio Mac’s AXe Server…', flush=True)
        store = ['--builds', sample_builds(self.work)] if self.builds else ['--no-builds']
        host = subprocess.Popen([self.axe, 'remote', *store, '--no-nearby'], env=other_env,
                                stdout=open(os.path.join(self.other, 'host.log'), 'w'),
                                stderr=open(os.path.join(self.other, 'host.err'), 'w'), start_new_session=True)
        self.processes.append(host)
        self.host = host
        wait('Studio Mac', lambda: events(os.path.join(self.other, 'host.log'), 'ready'))
        self.tell('show viewer')
        wait('its simulators', lambda: ((state(self.work).get('viewer') or {}).get('session') or {}).get('simulators'))

    def stop(self):
        if self.stopped:
            return
        self.stopped = True
        for process in self.processes:
            if process.poll() is None:
                process.terminate()
        for process in self.processes:
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
        # The copy of the app started a server of its own, in its own home.
        if os.path.exists(self.axe):
            subprocess.run([self.axe, 'remote', 'service', 'stop', 'server'], env=dict(os.environ, AXE_REMOTE_HOME=self.work), capture_output=True)
        subprocess.run(['defaults', 'delete', self.suite], capture_output=True)
        plist = os.path.expanduser(f'~/Library/Preferences/{self.suite}.plist')
        if os.path.exists(plist):
            os.unlink(plist)
        shutil.rmtree(self.work, ignore_errors=True)
        try:
            os.rmdir(ROOM)
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser(description='Another Mac to try the AXe app against, on this Mac alone.')
    parser.add_argument('--app', default=DEFAULT_APP, help='the AXe.app to run a copy of (default: the one build-app.sh made)')
    parser.add_argument('--no-builds', action='store_true', help='publish no made-up builds on the stand-in')
    parser.add_argument('--dark', action='store_true', help='show the copy of the app in dark mode')
    options = parser.parse_args()

    stand_in = StandIn(options.app, not options.no_builds, options.dark)

    def interrupted(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupted)
    try:
        stand_in.start()
        print(f'\nStudio Mac is up, and its window is open. Its files are in {stand_in.work}')
        print('Control-C here, or quit the copy of the app, to stop it all.', flush=True)
        while stand_in.copy.poll() is None and stand_in.host.poll() is None:
            time.sleep(1)
        print('The copy of the app has quit.' if stand_in.copy.poll() is not None else 'Studio Mac’s server stopped.')
    except KeyboardInterrupt:
        print('\nStopping…')
    except RuntimeError as problem:
        print(f'Could not start: {problem}', file=sys.stderr)
        stand_in.stop()
        return 1
    stand_in.stop()
    print('Stopped, and its files are removed.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
