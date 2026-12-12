#!/usr/bin/env python3
"""Remove what a smoke or E2E run leaves behind when it is stopped or dies: `make cleanup`.

It removes only what the test scripts made:
  - simulators a test creates for one check and deletes itself (the names in TEMPORARY), and any
    "AXe E2E" simulator whose runtime is no longer installed;
  - an input quarantine on an "AXe E2E" simulator: the simulator is shut down, which lifts every touch,
    and the record is deleted;
  - an input broker left for a simulator that is not booted, and a Mirror host a stopped test left running;
  - the temporary folders of the Mirror tests.
The dedicated simulators in STANDING stay, booted or not: every run uses them again, and making one costs
a first boot of a minute or two. --all deletes those too (`make cleanup ALL=1`); the next smoke or E2E run
creates the ones it needs. No other simulator is ever touched. --dry-run lists without removing."""
import argparse, glob, json, os, re, shutil, subprocess, sys, tempfile

PREFIX = 'AXe E2E '
# Kept between runs. "AXe E2E iPhone/iPad/Duo iOS <version>" are matched by their start.
STANDING = ['AXe E2E iPhone', 'AXe E2E iPad', 'AXe E2E Duo', 'AXe E2E Mirror Host', 'AXe E2E Mirror Viewer',
            'AXe E2E Mirror Viewer 2']
# Made for one check and deleted by the test that made them.
TEMPORARY = ['AXe E2E Mirror Scratch', 'AXe E2E Mirror Created', 'AXe E2E Mirror Gone', 'AXe E2E Mirror Late',
             'AXe E2E Mirror Frozen', 'AXe E2E Mirror Service', 'AXe E2E Mirror Duo Host', 'AXe E2E Mirror Duo Viewer',
             'AXe E2E Mirror Builds Viewer']
FOLDERS = ['axe-mirror-e2e.', 'axe-mirror-duo-e2e.', 'axe-mirror-frozen-e2e.', 'axe-mirror-builds-e2e.']


def run(command, timeout=120):
    return subprocess.run(command, capture_output=True, text=True, timeout=timeout)


def simulators():
    listed = json.loads(run(['xcrun', 'simctl', 'list', '-j', 'devices']).stdout or '{}').get('devices', {})
    return [dict(name=d['name'], udid=d['udid'], state=d['state'], available=d.get('isAvailable', True))
            for rows in listed.values() for d in rows]


def orphaned(devices):
    """Simulators to delete: a test's own temporary ones, and dedicated ones whose runtime has gone."""
    return [d for d in devices if d['name'] in TEMPORARY or (d['name'].startswith(PREFIX) and not d['available'])]


def standing(devices):
    """The dedicated simulators that are kept between runs."""
    return [d for d in devices if d['name'] not in TEMPORARY and any(d['name'].startswith(name) for name in STANDING)]


def hid_folders():
    uid = os.getuid()
    return [os.path.join(os.path.realpath(tempfile.gettempdir()), f'axe-hid-{uid}'), f'/tmp/axe-hid-{uid}']


def quarantines(devices, folders=None):
    """(record path, simulator or None) for each record on a test simulator, or on one that no longer exists."""
    by_udid = {d['udid']: d for d in devices}
    found = []
    for folder in folders or hid_folders():
        for path in sorted(glob.glob(os.path.join(folder, '*.quarantine.json'))):
            try:
                with open(path) as record:
                    udid = json.load(record).get('simulatorUDID')
            except (OSError, ValueError, AttributeError):
                continue
            device = by_udid.get(udid)
            if device is None or device['name'].startswith(PREFIX):
                found.append((path, device))
    return found


def processes():
    rows = []
    for line in run(['ps', '-axo', 'pid=,ppid=,command=']).stdout.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3:
            rows.append(dict(pid=int(parts[0]), ppid=int(parts[1]), command=parts[2]))
    return rows


def leftover(rows, booted):
    """Processes to stop: a broker whose simulator is not booted, and a Mirror host that a test started in
    one of its temporary folders and that has lost its parent."""
    found = []
    for row in rows:
        broker = re.search(r'/axe hid-broker\b.*--udid (\S+)', row['command'])
        if broker and re.fullmatch(r'[0-9A-F]{8}-[0-9A-F-]{27}', broker.group(1)) and broker.group(1) not in booted:
            found.append(row)
        elif row['ppid'] == 1 and re.search(r'/axe remote\b', row['command']) and any(f'/{f}' in row['command'] for f in FOLDERS):
            found.append(row)
    return found


def folders(rows, root=None):
    root = root or os.path.realpath(tempfile.gettempdir())
    commands = ' '.join(row['command'] for row in rows)
    return [path for prefix in FOLDERS for path in sorted(glob.glob(os.path.join(root, prefix + '*')))
            if os.path.isdir(path) and path not in commands]


def clean(dry_run=False, say=print, everything=False):
    """Does the clean-up and returns how many things it removed (or would remove)."""
    devices = simulators()
    count = 0
    for path, device in quarantines(devices):
        count += 1
        name = device['name'] if device else 'a simulator that no longer exists'
        say(f'Input quarantine on {name}: ' + ('would shut it down and delete the record' if dry_run
                                                 else 'shut down, record deleted'))
        if not dry_run:
            if device and device['state'] != 'Shutdown':
                run(['xcrun', 'simctl', 'shutdown', device['udid']])
            os.remove(path)
    gone = orphaned(devices)
    for device in gone + ([d for d in standing(devices) if d not in gone] if everything else []):
        count += 1
        say(('Would delete' if dry_run else 'Deleted') + f' simulator "{device["name"]}" ({device["udid"]})')
        if not dry_run:
            run(['xcrun', 'simctl', 'shutdown', device['udid']])
            run(['xcrun', 'simctl', 'delete', device['udid']])
    booted = {d['udid'] for d in simulators() if d['state'] == 'Booted'}
    rows = processes()
    for row in leftover(rows, booted):
        count += 1
        say(('Would stop' if dry_run else 'Stopped') + f' process {row["pid"]}: {row["command"][:110]}')
        if not dry_run:
            run(['kill', str(row['pid'])])
    for path in folders(rows if dry_run else processes()):
        count += 1
        say(('Would remove ' if dry_run else 'Removed ') + path)
        if not dry_run:
            shutil.rmtree(path, ignore_errors=True)
    return count


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--dry-run', action='store_true', help='list what would be removed')
    parser.add_argument('--all', action='store_true', help='also delete the dedicated "AXe E2E" simulators')
    args = parser.parse_args()
    if not clean(args.dry_run, everything=args.all):
        print('Nothing to clean up.')
    kept = standing(simulators())
    if kept and not args.all:
        print('Kept for the next run: ' + ', '.join(f'{d["name"]} ({d["state"].lower()})' for d in kept)
              + '. `make cleanup ALL=1` deletes these too.')


if __name__ == '__main__':
    sys.exit(main())
