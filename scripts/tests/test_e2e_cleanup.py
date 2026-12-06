#!/usr/bin/env python3
"""`make cleanup` removes only what the test scripts made, and every simulator they name is classified."""
import json
from pathlib import Path
import re
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS))
import e2e_cleanup as cleanup

BOOTED = '33E4EEF5-58EC-4844-911E-8F0AE1DD31C0'
SHUT = '11522664-2102-46BE-9D1B-BF430812AAA5'


def device(name, udid=SHUT, state='Shutdown', available=True):
    return dict(name=name, udid=udid, state=state, available=available)


class SimulatorTests(unittest.TestCase):
    def test_only_temporary_and_runtime_less_test_simulators_are_orphans(self):
        devices = [device('AXe E2E Mirror Scratch'), device('AXe E2E Mirror Late'),
                   device('AXe E2E iPhone iOS 27.2', available=False),
                   device('AXe E2E iPhone iOS 27.3'), device('AXe E2E Mirror Viewer 2'),
                   device('iPhone 18 Pro'), device('Trips Demo', available=False)]
        self.assertEqual([d['name'] for d in cleanup.orphaned(devices)],
                         ['AXe E2E Mirror Scratch', 'AXe E2E Mirror Late', 'AXe E2E iPhone iOS 27.2'])

    def test_the_dedicated_simulators_are_the_ones_all_adds_and_nothing_else(self):
        devices = [device('AXe E2E Mirror Scratch'), device('AXe E2E iPhone iOS 27.3'), device('AXe E2E Duo iOS 27.3'),
                   device('AXe E2E Mirror Viewer 2'), device('AXe Mirror Duo'), device('iPhone 18 Pro'),
                   device('SimMirror 120Hz'), device('Trips Demo')]
        self.assertEqual([d['name'] for d in cleanup.standing(devices)],
                         ['AXe E2E iPhone iOS 27.3', 'AXe E2E Duo iOS 27.3', 'AXe E2E Mirror Viewer 2'])

    def test_every_simulator_the_scripts_name_is_standing_or_temporary(self):
        named = set()
        for script in list(SCRIPTS.glob('*.py')) + list(SCRIPTS.glob('*.sh')):
            if script.name != 'e2e_cleanup.py':
                named |= set(re.findall(r'["\'](AXe E2E [A-Za-z0-9 ]+?)["\']', script.read_text()))
        self.assertTrue(named)
        unknown = [name for name in sorted(named) if name not in cleanup.TEMPORARY
                   and not any(name.startswith(kept) for kept in cleanup.STANDING)]
        self.assertEqual(unknown, [], 'add these to STANDING or TEMPORARY in scripts/e2e_cleanup.py')


class QuarantineTests(unittest.TestCase):
    def test_a_record_counts_on_a_test_simulator_or_a_deleted_one_only(self):
        folder = Path(tempfile.mkdtemp())
        for name, udid in [('a', BOOTED), ('b', SHUT), ('c', 'GONE')]:
            (folder / f'{name}.sock.quarantine.json').write_text(json.dumps(dict(simulatorUDID=udid)))
        (folder / 'd.sock.quarantine.json').write_text('not json')
        devices = [device('AXe E2E iPhone iOS 27.3', BOOTED, 'Booted'), device('My iPhone', SHUT)]
        found = cleanup.quarantines(devices, [str(folder)])
        self.assertEqual([(Path(path).name[0], d and d['name']) for path, d in found],
                         [('a', 'AXe E2E iPhone iOS 27.3'), ('c', None)])


class ProcessTests(unittest.TestCase):
    def test_leftover_processes(self):
        rows = [dict(pid=1, ppid=1, command=f'/x/axe hid-broker --udid {SHUT}'),
                dict(pid=2, ppid=1, command=f'/x/axe hid-broker --udid {BOOTED}'),
                dict(pid=3, ppid=1, command='/x/axe hid-broker --udid 00008160-001844641E280036'),
                dict(pid=4, ppid=1, command='/x/axe remote --builds /var/T/axe-mirror-e2e.abc/builds --key-file k'),
                dict(pid=5, ppid=900, command='/x/axe remote --builds /var/T/axe-mirror-e2e.abc/builds'),
                dict(pid=6, ppid=1, command='/x/axe remote mirror --udid ' + BOOTED)]
        self.assertEqual([row['pid'] for row in cleanup.leftover(rows, {BOOTED})], [1, 4])

    def test_a_temporary_folder_in_use_stays(self):
        root = Path(tempfile.mkdtemp())
        for name in ['axe-mirror-e2e.used', 'axe-mirror-e2e.free', 'axe-mirror-duo-e2e.free', 'other']:
            (root / name).mkdir()
        rows = [dict(pid=5, ppid=900, command=f'/x/axe remote --builds {root}/axe-mirror-e2e.used/builds')]
        self.assertEqual([Path(path).name for path in cleanup.folders(rows, str(root))],
                         ['axe-mirror-e2e.free', 'axe-mirror-duo-e2e.free'])


if __name__ == '__main__':
    unittest.main()
