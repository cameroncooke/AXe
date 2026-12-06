#!/usr/bin/env python3
"""The Playground matrix refuses result folders that scripts/build.sh deletes."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import unittest
from unittest import mock
import uuid

SCRIPTS = Path(__file__).resolve().parent.parent
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))
spec = importlib.util.spec_from_file_location('playground_matrix', SCRIPTS / 'test-playground-matrix.py')
matrix = importlib.util.module_from_spec(spec)
spec.loader.exec_module(matrix)


class MatrixOutputTests(unittest.TestCase):
    def test_output_inside_wiped_build_folders_is_refused(self):
        for folder in ('build_products', 'build_derived_data'):
            output = ROOT / folder / ('matrix-check-' + uuid.uuid4().hex)
            argv = ['test-playground-matrix.py', '--axe', sys.executable, '--iphone', str(uuid.uuid4()),
                    '--duo', str(uuid.uuid4()), '--ipad', str(uuid.uuid4()), '--output', str(output)]
            stderr = io.StringIO()
            with self.subTest(folder=folder), contextlib.redirect_stderr(stderr), \
                    mock.patch.object(sys, 'argv', argv):
                with self.assertRaises(SystemExit) as raised:
                    matrix.main()
                self.assertEqual(raised.exception.code, 2)
                self.assertIn('must not be inside ' + folder, stderr.getvalue())
                self.assertFalse(output.exists())


class FreshBootTests(unittest.TestCase):
    def test_a_fresh_boot_ends_with_a_launch_that_worked_and_the_app_stopped_again(self):
        calls = []

        def run(name, command, timeout=120):
            calls.append(command[2] if command[0] == 'xcrun' else command[1])
            if command[:3] == ['xcrun', 'simctl', 'list']:
                return json.dumps(dict(devices=dict(runtime=[dict(udid='A', state='Shutdown')])))
            if command[:3] == ['xcrun', 'simctl', 'launch'] and calls.count('launch') < 3:
                raise RuntimeError('did not return a process handle')
            return ''
        with mock.patch.object(matrix.time, 'sleep'):
            fresh = matrix.reboot(run, 'iphone-Suite', 'axe', 'A')
        self.assertEqual(calls, ['shutdown', 'list', 'boot', 'bootstatus', 'displays', 'launch', 'launch', 'launch', 'terminate'])
        self.assertEqual(fresh['launchAttempts'], 3)

    def test_an_app_that_never_starts_stops_the_simulator(self):
        def run(name, command, timeout=120):
            raise RuntimeError('did not return a process handle')
        with mock.patch.object(matrix.time, 'sleep'), mock.patch.object(matrix.time, 'monotonic', side_effect=[0, 10, 500]):
            with self.assertRaises(RuntimeError) as raised:
                matrix.wait_for_launch(run, 'iphone-Suite', 'A')
        self.assertIn('could not be started after boot', str(raised.exception))


if __name__ == '__main__':
    unittest.main()
