#!/usr/bin/env python3
"""The Playground matrix refuses result folders that scripts/build.sh deletes, tries a failed suite once more
on a fresh boot, and carries on after an input quarantine with the run failed."""
import contextlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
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


class RetryTests(unittest.TestCase):
    def run_suite(self, results, reboot=lambda name: dict(seconds=1)):
        labels, said = [], []

        def attempt(label):
            labels.append(label)
            return dict(results.pop(0))
        return matrix.suite_with_retry('duo-Suite', attempt, reboot, said.append), labels, said

    def test_a_suite_that_passes_runs_once(self):
        result, labels, _ = self.run_suite([dict(status='PASS')])
        self.assertEqual((result, labels), (dict(status='PASS'), ['duo-Suite']))

    def test_a_failed_suite_runs_once_more_on_a_fresh_boot_and_the_result_lists_it(self):
        failed = dict(status='FAIL', executed=3, failed=1, checks=[dict(name='taps', status='PASS'), dict(name='folds', status='FAIL')])
        result, labels, said = self.run_suite([failed, dict(status='PASS')])
        self.assertEqual(labels, ['duo-Suite', 'duo-Suite-retry'])
        self.assertEqual(result['status'], 'PASS')
        self.assertTrue(result['retried'])
        self.assertEqual(result['firstTry'], dict(status='FAIL', executed=3, failed=1, failedChecks=['folds']))
        self.assertEqual(result['freshBoot'], dict(seconds=1))
        self.assertIn('second try', said[-1])

    def test_a_suite_that_fails_twice_fails(self):
        result, labels, said = self.run_suite([dict(status='FAIL', error='first'), dict(status='FAIL', error='second')])
        self.assertEqual((result['status'], result['error'], result['firstTry']['error']), ('FAIL', 'second', 'first'))
        self.assertIn('failed again', said[-1])

    def test_a_quarantine_has_booted_the_simulator_already(self):
        def reboot(name):
            raise AssertionError('booted twice')
        quarantined = dict(status='FAIL', quarantine=dict(freshBoot=dict(seconds=9), diagnostic='why'))
        result, _, _ = self.run_suite([quarantined, dict(status='PASS')], reboot)
        self.assertEqual(result['freshBoot'], dict(seconds=9))
        self.assertEqual(result['firstTry']['quarantine']['diagnostic'], 'why')

    def test_no_second_try_when_the_simulator_will_not_boot(self):
        def reboot(name):
            raise RuntimeError('did not shut down')
        result, labels, _ = self.run_suite([dict(status='FAIL')], reboot)
        self.assertEqual(labels, ['duo-Suite'])
        self.assertIn('did not shut down', result['stop'])


class QuarantineTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(tempfile.mkdtemp())
        self.record = self.folder / 'input.sock.quarantine.json'
        self.record.write_text(json.dumps(dict(simulatorUDID='A', diagnostic='the release was not confirmed')))

    def test_the_record_is_kept_with_the_results_and_removed_while_the_simulator_is_shut_down(self):
        steps = []

        def reboot(run, name, axe, identifier, while_shut_down=None):
            steps.append(('shut down', self.record.exists()))
            while_shut_down()
            steps.append(('boot', self.record.exists()))
            return dict(seconds=2)
        with mock.patch.object(matrix, 'reboot', reboot):
            found = matrix.clear_quarantine(None, 'duo-Suite', 'axe', 'A', self.record, self.folder)
        self.assertEqual(steps, [('shut down', True), ('boot', False)])
        self.assertEqual(found['diagnostic'], 'the release was not confirmed')
        self.assertEqual(json.loads(Path(found['record']).read_text())['simulatorUDID'], 'A')
        self.assertEqual(found['freshBoot'], dict(seconds=2))

    def test_a_record_that_is_a_link_stays_and_stops_the_simulator(self):
        link = self.folder / 'link.quarantine.json'
        link.symlink_to(self.record)
        with self.assertRaises(RuntimeError):
            matrix.clear_quarantine(None, 'duo-Suite', 'axe', 'A', link, self.folder)
        self.assertTrue(link.is_symlink())

    def test_a_quarantine_before_a_suite_still_stops_the_simulator(self):
        with mock.patch.object(matrix, 'quarantine_record', return_value=self.record):
            with self.assertRaises(RuntimeError):
                matrix.require_input_clear('A')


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
