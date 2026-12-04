#!/usr/bin/env python3
"""The smoke run's TypeSafe stand-in answers like TypeSafe, and its report fails only on new failures."""
import http.server
import importlib.util
import json
from pathlib import Path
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


if __name__ == '__main__':
    unittest.main()
