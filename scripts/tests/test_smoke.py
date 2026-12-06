#!/usr/bin/env python3
"""The smoke run's TypeSafe stand-in answers like TypeSafe, and its report fails only on new failures."""
import http.server
import importlib.util
import json
from pathlib import Path
import signal
import subprocess
import tempfile
import threading
import unittest
from unittest import mock
import urllib.request

SCRIPTS = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('smoke', SCRIPTS / 'smoke.py')
smoke = importlib.util.module_from_spec(spec)
spec.loader.exec_module(smoke)


class StubTests(unittest.TestCase):
    def setUp(self):
        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), smoke.Stub)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def ask(self, actions_done):
        body = dict(model='jev-latest', state=dict(recent_actions=[{}] * actions_done), questions=dict(
            operation=dict(type='choice', criteria={'TAP': 'Tap', 'SCROLL_DOWN': 'Scroll', 'DONE': 'Done'}),
            tap_target=dict(type='choice', criteria={'r1': 'switch | Switch control', 'r2': 'button | Tap counter'})))
        request = urllib.request.Request(f'http://127.0.0.1:{self.server.server_address[1]}/v1/systemone',
                                         data=json.dumps(body).encode(), headers={'Content-Type': 'application/json'})
        return json.loads(urllib.request.urlopen(request, timeout=10).read())

    def test_taps_the_counter_then_finishes(self):
        first = self.ask(0)['answers']
        self.assertEqual(first['operation']['choice'], 'TAP')
        self.assertEqual(first['tap_target']['choice'], 'r2')
        self.assertEqual(self.ask(1)['answers']['operation']['choice'], 'DONE')

    def test_probabilities_name_exactly_the_offered_choices(self):
        for name, answer in self.ask(0)['answers'].items():
            offered = {'operation': {'TAP', 'SCROLL_DOWN', 'DONE'}, 'tap_target': {'r1', 'r2'}}[name]
            self.assertEqual(set(answer['probabilities']), offered)
            self.assertAlmostEqual(sum(answer['probabilities'].values()), 1.0)


class ReportTests(unittest.TestCase):
    def report(self, failures, known=None):
        results = smoke.Results(Path(tempfile.mkdtemp()))
        with mock.patch.object(smoke, 'KNOWN', known or {}), mock.patch('builtins.print'):
            results.add('iphone', 'full', 'plain: tap --id', 'tap', True)
            for check in failures:
                results.add('duo-inner' if 'scroll' in check else 'iphone', 'full', check, 'gesture', False, 0, 'missed')
            code = smoke.report(results, {}, 1)
        return code, (results.out / 'summary.md').read_text()

    def test_a_new_failure_fails_the_run(self):
        code, summary = self.report(['plain: gesture pinch'])
        self.assertEqual(code, 1)
        self.assertIn('# AXe smoke: FAIL', summary)

    def test_a_known_failure_alone_passes(self):
        code, summary = self.report(['plain: gesture scroll-up --inside-id (list)'],
                                    known={('duo', 'scroll-up --inside-id'): 'tracked'})
        self.assertEqual(code, 0)
        self.assertIn('(known: tracked)', summary)

    def test_a_check_that_passed_on_a_second_try_is_listed_but_passes(self):
        results = smoke.Results(Path(tempfile.mkdtemp()))
        with mock.patch('builtins.print'):
            results.add('duo', 'inner', 'plain: slider --id --value 75', 'slider', True, 9, 'Input stopped.', retried=True)
            code = smoke.report(results, {}, 1)
        summary = (results.out / 'summary.md').read_text()
        self.assertEqual(code, 0)
        self.assertIn('(1 on a second try)', summary)
        self.assertIn('## Passed on a second try', summary)

    def test_unexercised_commands_are_named(self):
        _, summary = self.report([])
        self.assertIn('Not exercised: ', summary)
        self.assertIn('record-video', summary)

    def test_a_stopped_run_writes_what_had_finished_and_exits_130(self):
        results = smoke.Results(Path(tempfile.mkdtemp()))
        with mock.patch('builtins.print'):
            results.add('iphone', 'full', 'plain: tap --id', 'tap', True)
            code = smoke.report(results, {}, 1, interrupted=True)
        self.assertEqual(code, 130)
        self.assertIn('# AXe smoke: INTERRUPTED', (results.out / 'summary.md').read_text())
        self.assertTrue(json.loads((results.out / 'results.json').read_text())['interrupted'])


class SettleTests(unittest.TestCase):
    def test_it_waits_for_three_calm_readings_in_a_row(self):
        readings = iter([10, 80, 80, 20, 60, 70, 90, 5])
        self.assertTrue(smoke.wait_settled(idle=lambda: next(readings), limit=30, pause=0))
        self.assertEqual(next(readings), 5)

    def test_it_gives_up_at_the_limit(self):
        self.assertFalse(smoke.wait_settled(idle=lambda: 3, limit=0.2, pause=0.05))

    def test_cpu_idle_reads_the_last_sample_top_prints(self):
        output = 'CPU usage: 80.0% user, 15.0% sys, 5.0% idle \nCPU usage: 20.5% user, 9.25% sys, 70.25% idle \n'
        with mock.patch.object(smoke, 'run', return_value=subprocess.CompletedProcess([], 0, output, '')):
            self.assertEqual(smoke.cpu_idle(), 70.25)


class BootTests(unittest.TestCase):
    LISTED = json.dumps(dict(devices={'runtime': [dict(udid='A', name='One', state='Shutdown'),
                                                  dict(udid='B', name='Two', state='Shutdown'),
                                                  dict(udid='C', name='Three', state='Booted')]}))

    def boot(self, wedged):
        calls = []

        def run(command, timeout=120, **options):
            calls.append([str(part) for part in command])
            return subprocess.CompletedProcess(command, 0, '', '')

        class Booting:
            def wait(self, timeout=None):
                return 0

        with mock.patch.object(smoke, 'must', return_value=self.LISTED), mock.patch.object(smoke, 'run', run), \
                mock.patch.object(smoke, 'spawn', lambda command, **options: calls.append(command) or Booting()), \
                mock.patch.object(smoke, 'wait_settled', return_value=True), \
                mock.patch.object(smoke, 'answers', lambda axe, udid, seconds: udid not in wedged or seconds > 60), \
                mock.patch('builtins.print'):
            smoke.boot_together('axe', ['A', 'B', 'C'])
        return calls

    def test_only_the_simulators_that_are_shut_down_are_booted(self):
        self.assertEqual(self.boot(wedged=[]), [['xcrun', 'simctl', 'bootstatus', 'A', '-b'],
                                                ['xcrun', 'simctl', 'bootstatus', 'B', '-b']])

    def test_a_simulator_that_cannot_report_its_screens_is_booted_again(self):
        self.assertEqual(self.boot(wedged=['B'])[2:], [['xcrun', 'simctl', 'shutdown', 'B'],
                                                       ['xcrun', 'simctl', 'bootstatus', 'B', '-b']])


class StopTests(unittest.TestCase):
    def tearDown(self):
        smoke.STOP.clear()

    def test_a_command_runs_and_returns_its_output(self):
        done = smoke.run(['/bin/sh', '-c', 'cat; echo err >&2; exit 3'], input='in')
        self.assertEqual((done.returncode, done.stdout, done.stderr), (3, 'in', 'err\n'))
        self.assertFalse(smoke.CHILDREN)

    def test_a_command_past_its_time_is_killed(self):
        with self.assertRaises(subprocess.TimeoutExpired):
            smoke.run(['/bin/sleep', '30'], timeout=0.2)
        self.assertFalse(smoke.CHILDREN)

    def test_nothing_starts_once_the_run_is_stopping(self):
        smoke.STOP.set()
        with self.assertRaises(smoke.Stopped):
            smoke.run(['/usr/bin/true'])

    def test_a_check_does_not_record_the_stop_as_its_own_failure(self):
        results = smoke.Results(Path(tempfile.mkdtemp()))
        target = smoke.Target(results, '/usr/bin/true', 'iphone', 'UDID', 'iphone')
        smoke.STOP.set()
        with self.assertRaises(smoke.Stopped):
            target.check('tap --id', 'tap', lambda: smoke.run(['/usr/bin/true']))
        self.assertEqual(results.rows, [])

    def test_stopping_ends_a_command_still_running(self):
        child = smoke.spawn(['/bin/sleep', '30'])
        smoke.stop_children(nudge=True)
        self.assertEqual(child.wait(5), -signal.SIGINT)


if __name__ == '__main__':
    unittest.main()
