#!/usr/bin/env python3
"""The e2e harness: its TypeSafe stand-in, its report, how it stops, and what a run takes from the pool."""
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
import sys
sys.path.insert(0, str(SCRIPTS))
import e2e_harness as smoke
import e2e_pool as pool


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
                                    known={('duo', 'scroll-up --inside-id', 'missed'): 'tracked'})
        self.assertEqual(code, 0)
        self.assertIn('(known: tracked)', summary)

    def test_a_known_check_that_fails_another_way_fails_the_run(self):
        code, summary = self.report(['plain: gesture scroll-up --inside-id (list)'],
                                    known={('duo', 'scroll-up --inside-id', 'one point high'): 'tracked'})
        self.assertEqual(code, 1)
        self.assertNotIn('(known: tracked)', summary)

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

    def test_wait_counts_as_a_command_only_when_a_wait_check_ran(self):
        def not_exercised(summary):
            line = next(line for line in summary.splitlines() if line.startswith('Not exercised: '))
            return line[len('Not exercised: '):].split(', ')

        _, without = self.report([])
        self.assertIn('wait', not_exercised(without))
        results = smoke.Results(Path(tempfile.mkdtemp()))
        with mock.patch('builtins.print'):
            results.add('iphone', 'commands', 'wait sees a delayed button appear, and one that is gone', 'wait', True)
            smoke.report(results, {}, 1)
        self.assertNotIn('wait', not_exercised((results.out / 'summary.md').read_text()))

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

    def test_cpu_idle_counts_a_sample_top_never_gave_as_busy(self):
        with mock.patch.object(smoke, 'run', side_effect=subprocess.TimeoutExpired(['top'], 30)):
            self.assertEqual(smoke.cpu_idle(), 0.0)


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
        stopped = smoke.Check('tap --id', 'tap', ('iphone',), ('full',), smoke.SMOKE, lambda t: smoke.run(['/usr/bin/true']), False, False)
        with self.assertRaises(smoke.Stopped):
            target.record(stopped)
        self.assertEqual(results.rows, [])

    def test_stopping_ends_a_command_still_running(self):
        child = smoke.spawn(['/bin/sleep', '30'])
        smoke.stop_children(nudge=True)
        self.assertEqual(child.wait(5), -signal.SIGINT)


def made(name, body, tier=smoke.SMOKE, on=('iphone',), stage='commands', setup=False):
    return smoke.Check(name, 'tap', on, (stage,), tier, body, setup, False)


class Recorder(smoke.Target):
    """A target whose failures keep no screenshot and whose app needs no closing."""

    def failed_check(self, check):
        pass

    def close(self):
        pass


class PoolTests(unittest.TestCase):
    def setUp(self):
        self.addCleanup(smoke.STOP.clear)
        self.addCleanup(smoke.FIRST_FAILURE.clear)
        quiet = mock.patch('builtins.print')
        quiet.start()
        self.addCleanup(quiet.stop)

    def target(self, selection, checks):
        results = smoke.Results(Path(tempfile.mkdtemp()), selection)
        patch = mock.patch.dict(smoke.POOL, {c.name: c for c in checks}, clear=True)
        patch.start()
        self.addCleanup(patch.stop)
        return Recorder(results, '/usr/bin/true', 'iphone', 'UDID', 'iphone')

    def ran(self, target):
        return [(row['check'], row['passed']) for row in target.results.rows]

    def test_smoke_takes_only_smoke_checks_and_e2e_takes_them_all(self):
        checks = [made('one pass', lambda t: None), made('in depth', lambda t: None, tier=smoke.E2E)]
        for tier, expected in ((smoke.SMOKE, ['one pass']), (smoke.E2E, ['one pass', 'in depth'])):
            target = self.target(smoke.Selection(tier), checks)
            target.checks('commands')
            self.assertEqual([name for name, _ in self.ran(target)], expected)

    def test_every_smoke_check_in_the_real_pool_is_in_the_e2e_tier(self):
        smoke_run, full_run = smoke.Selection(smoke.SMOKE), smoke.Selection(smoke.E2E)
        self.assertTrue(all(full_run.takes(c) for c in smoke.POOL.values() if smoke_run.takes(c)))
        self.assertTrue(any(not smoke_run.takes(c) for c in smoke.POOL.values()))

    def test_every_kind_of_target_has_a_plan_and_its_fundamentals(self):
        for kind in ('iphone', 'ipad', 'duo', 'older', 'device'):
            self.assertIn(kind, pool.PLANS)
            for name in pool.fundamentals(kind):
                self.assertIn(kind, smoke.POOL[name].on)

    def test_check_and_skip_pick_by_text_in_the_name(self):
        checks = [made('rotate left', lambda t: None), made('rotate right', lambda t: None), made('tap', lambda t: None)]
        target = self.target(smoke.Selection(wanted=['Rotate'], skipped=['right']), checks)
        target.checks('commands')
        self.assertEqual(self.ran(target), [('rotate left', True)])

    def test_a_failure_is_recorded_and_the_next_check_still_runs(self):
        def broken(t):
            raise smoke.Fail('missed')
        target = self.target(smoke.Selection(), [made('first', broken), made('second', lambda t: 'fine')])
        target.checks('commands')
        self.assertEqual(self.ran(target), [('first', False), ('second', True)])
        self.assertEqual(target.results.rows[1]['detail'], 'fine')
        self.assertFalse(smoke.STOP.is_set())

    def test_fail_fast_stops_the_run_at_the_first_failure(self):
        def broken(t):
            raise smoke.Fail('missed')
        target = self.target(smoke.Selection(fail_fast=True), [made('first', broken), made('second', lambda t: smoke.run(['/usr/bin/true']))])
        with self.assertRaises(smoke.Stopped):
            target.checks('commands')
        self.assertEqual(self.ran(target), [('first', False)])
        self.assertTrue(smoke.FIRST_FAILURE.is_set())
        code = smoke.report(target.results, {}, 1, stopped_early=True)
        self.assertEqual(code, 1)
        self.assertIn('stopped at its first failure', (target.results.out / 'summary.md').read_text())

    def test_a_failed_fundamental_stops_that_target_and_nothing_else_is_tried(self):
        def no_tree(t):
            raise smoke.Fail('The device did not send a complete accessibility tree')
        plan = mock.Mock()
        checks = [made('ready', lambda t: None, stage=smoke.FUNDAMENTALS, setup=True),
                  made('reads the tree', no_tree, stage=smoke.FUNDAMENTALS, setup=True),
                  made('reads the record', lambda t: None, stage=smoke.FUNDAMENTALS, setup=True)]
        target = self.target(smoke.Selection(), checks)
        target.go(plan, ['ready', 'reads the tree', 'reads the record'])
        self.assertEqual(self.ran(target), [('ready', True), ('reads the tree', False)])
        plan.assert_not_called()
        self.assertFalse(target.ready)
        self.assertFalse(smoke.STOP.is_set())
        smoke.report(target.results, {}, 1)
        self.assertIn('Stopped at a fundamental', (target.results.out / 'summary.md').read_text())

    def test_fundamentals_run_whatever_was_selected(self):
        plan = mock.Mock()
        target = self.target(smoke.Selection(wanted=['rotate']), [made('ready', lambda t: None, stage=smoke.FUNDAMENTALS, setup=True)])
        target.go(plan, ['ready'])
        self.assertEqual(self.ran(target), [('ready', True)])
        plan.assert_called_once_with(target)


if __name__ == '__main__':
    unittest.main()
