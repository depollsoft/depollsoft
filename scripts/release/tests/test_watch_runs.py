from contextlib import redirect_stderr, redirect_stdout
from io import StringIO
import json
import unittest
from unittest.mock import patch

from scripts.ci import watch_runs


def response(status='in_progress', conclusion='', step='Testing', attempt=1):
    return json.dumps({
        'attempt': attempt, 'status': status, 'conclusion': conclusion,
        'jobs': [{'name': 'iOS', 'databaseId': 42, 'status': status, 'conclusion': conclusion,
                  'steps': [{'name': step, 'status': status, 'conclusion': conclusion}]}],
    })


class WatchRunsTests(unittest.TestCase):
    def test_queued_jobs_can_lack_steps(self):
        run = json.loads(response('queued'))
        del run['jobs'][0]['steps']
        self.assertIn('iOS [42] queued', watch_runs.snapshot(run))
        run['jobs'] = None
        self.assertEqual(watch_runs.snapshot(run), 'attempt 1 queued')

    def test_reports_changes_and_remembers_failure_while_other_runs_finish(self):
        responses = [response(), response('completed', 'failure'), response(),
                     response(step='Uploading'), response('completed', 'success')]
        with patch.object(watch_runs.subprocess, 'check_output', side_effect=responses) as gh, \
                patch.object(watch_runs.time, 'sleep') as sleep, redirect_stdout(StringIO()) as out:
            self.assertEqual(watch_runs.watch([1, 2, 1], 30, 300), 1)
        self.assertEqual([call.args[0][3] for call in gh.call_args_list], ['1', '2', '1', '1', '1'])
        self.assertEqual(sleep.call_count, 3)
        self.assertEqual(out.getvalue().count('Run 1 '), 3)
        self.assertIn('iOS [42] failure / Testing', out.getvalue())
        self.assertIn('Uploading', out.getvalue())
        self.assertIn('completed success', out.getvalue())

    def test_waits_for_run_conclusion_even_when_jobs_are_done(self):
        first = json.loads(response('completed', 'success'))
        first.update(status='in_progress', conclusion='')
        for conclusion, expected in [('success', 0), ('cancelled', 1), ('', 1)]:
            with self.subTest(conclusion=conclusion), patch.object(watch_runs.time, 'sleep'), \
                    redirect_stdout(StringIO()), patch.object(watch_runs.subprocess, 'check_output',
                    side_effect=[json.dumps(first), response('completed', conclusion)]):
                self.assertEqual(watch_runs.watch([1], 30, 300), expected)

    def test_timeout_bounds_sleep_and_gh(self):
        with patch.object(watch_runs.time, 'monotonic', side_effect=[0, 0, 1, 5]), \
                patch.object(watch_runs.subprocess, 'check_output', return_value=response()) as gh, \
                patch.object(watch_runs.time, 'sleep') as sleep, \
                redirect_stdout(StringIO()), redirect_stderr(StringIO()):
            self.assertEqual(watch_runs.watch([1], 30, 5), 124)
        sleep.assert_called_once_with(4)
        self.assertEqual(gh.call_args.kwargs['timeout'], 5)

    def test_unreadable_run_cannot_pass(self):
        with patch('sys.argv', ['watch_runs.py', '1']), redirect_stderr(StringIO()), \
                patch.object(watch_runs.subprocess, 'check_output', return_value='{}'):
            self.assertEqual(watch_runs.main(), 2)

    def test_failed_read_reports_the_cli_error(self):
        error = watch_runs.subprocess.CalledProcessError(1, 'gh', stderr='no access')
        with patch.object(watch_runs.subprocess, 'check_output', side_effect=error) as gh, \
                redirect_stderr(StringIO()) as err:
            self.assertEqual(watch_runs.watch([42], 30, 60), 2)
        self.assertEqual(gh.call_args.kwargs['stderr'], watch_runs.subprocess.PIPE)
        self.assertIn('run 42: no access', err.getvalue())

    def test_hung_read_fails_with_timeout(self):
        with patch.object(watch_runs.subprocess, 'check_output',
                          side_effect=watch_runs.subprocess.TimeoutExpired('gh', 60)), \
                redirect_stderr(StringIO()):
            self.assertEqual(watch_runs.watch([1], 30, 300), 124)
