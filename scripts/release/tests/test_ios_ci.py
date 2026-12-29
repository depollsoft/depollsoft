"""Regression cases for stalled hosted runners. Never invoke real Xcode tools."""
from contextlib import redirect_stdout
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

CI = Path(__file__).resolve().parents[2] / 'ci'
sys.path.insert(0, str(CI))
import ios_run
import ios_simulator
import ios_test_results

HOSTED = {'GITHUB_ACTIONS': 'true', 'RUNNER_ENVIRONMENT': 'github-hosted'}
DEVICE = '12345678-1234-1234-1234-123456789ABC'


class JobDeadlineTests(unittest.TestCase):
    def run_suites(self, seconds, stall):
        # Use a separate process so a real timer cannot affect the test runner.
        code = """
import os, sys, time
from unittest.mock import patch
import ios_suites
deadline, stall = sys.argv[1:]
sys.argv = ['ios_suites.py', 'run', 'tagmaster', 'platform=iOS Simulator,id=fake']
def attempt(*args, **kwargs):
    print('attempt', flush=True)
    if stall == 'first' or run.call_count == 2:
        time.sleep(2)
    return ios_suites.ios_run.NEVER_STARTED
def shutdown(*args, **kwargs):
    if stall == 'restart':
        time.sleep(2)
with patch('ios_suites.command', return_value=['fake']), patch('ios_suites.shutil.rmtree'):
    with patch('ios_suites.ios_simulator.shutdown', side_effect=shutdown), patch('ios_suites.ios_run.run', side_effect=attempt) as run:
        os.environ['IOS_NATIVE_DEADLINE'] = str(time.time() + float(deadline))
        raise SystemExit(ios_suites.main())
"""
        return subprocess.run([sys.executable, '-B', '-c', code, str(seconds), stall],
                              cwd=CI, capture_output=True, text=True, timeout=6)

    def test_expired_job_never_starts_xcode(self):
        result = self.run_suites(-1, 'none')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('native test deadline', result.stderr)
        self.assertNotIn('attempt', result.stdout)

    def test_one_deadline_covers_initial_launch_restart_and_retry(self):
        for stall, attempts in [('first', 1), ('restart', 1), ('second', 2)]:
            with self.subTest(stall=stall):
                result = self.run_suites(.2, stall)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('native test deadline', result.stderr)
                self.assertEqual(result.stdout.count('attempt'), attempts)


class HostedRunnerTests(unittest.TestCase):
    def run_fake(self, script, environment=HOSTED):
        output = io.StringIO()
        with patch.dict(os.environ, environment), patch.object(ios_simulator, 'boot'), \
                patch.object(ios_run.signal, 'signal'), redirect_stdout(output):
            status = ios_run.run([sys.executable, '-c', script, 'platform=iOS Simulator,id=' + DEVICE],
                                 fail_fast=True, keep_simulator_booted=True, startup_timeout=.2,
                                 shutdown_timeout=.2, test_timeout=.2)
        return status, output.getvalue()

    def test_busy_host_gets_a_bounded_chance_to_settle_before_launch(self):
        for loads, expected in [([1], 0), ([20, 1], 5), ([20] * 10, 30)]:
            with self.subTest(loads=loads), patch('os.cpu_count', return_value=3), \
                    patch('os.getloadavg', side_effect=[(value, 0, 0) for value in loads]), \
                    patch.object(ios_run, 'time') as clock:
                clock.monotonic.side_effect = lambda: clock.sleep.call_count * 5
                status, _ = self.run_fake('raise SystemExit(65)')
                self.assertEqual(status, 65)
                self.assertEqual(sum(call.args[0] for call in clock.sleep.call_args_list), expected)

    def test_unavailable_load_does_not_prevent_launch(self):
        with patch('os.getloadavg', side_effect=OSError('unavailable')):
            status, log = self.run_fake('print("launched")')
        self.assertEqual(status, 0)
        self.assertIn('launched', log)

    def test_persistent_runner_does_not_wait_for_host_load(self):
        with patch('os.getloadavg') as load:
            status, _ = self.run_fake('raise SystemExit(65)', {'RUNNER_ENVIRONMENT': 'self-hosted'})
            self.assertEqual(status, 65)
            load.assert_not_called()

    def test_no_first_case_and_real_test_timeout_stay_distinct_and_fail(self):
        for line, reason, seen in [('Testing started', 'did not start a test', False),
                                   ("Test Case '-[AdSubscriptionTests testPurchase]' started.", 'test budget', True)]:
            with self.subTest(line=line), patch('os.getloadavg', return_value=(1, 0, 0)), \
                    patch('ios_run.start_diagnostics') as diagnostic:
                status, log = self.run_fake(f'import time; print({line!r}, flush=True); time.sleep(5)')
                self.assertNotEqual(status, 0)
                self.assertIn(reason, log)
                self.assertIn(f'first_test_seen={seen} host_load=1.0', log)
                diagnostic.assert_called_once()
                self.assertEqual(diagnostic.call_args.args[0], DEVICE)
                diagnostic.return_value.wait.assert_called_once_with(timeout=5)

    def test_exit_codes_and_unterminated_test_output_cannot_trigger_a_retry(self):
        case = "Test Case '-[Example testPass]' started."
        failure = "Test Case '-[Example testFailure]' failed"
        for line, code in [(case, 75), (case, 70), ('', 75), (failure, 70), (failure + '\n', 70),
                           ('Test case ', 70), ("Test Case '-[Example", 70)]:
            with self.subTest(line=line, code=code), patch('os.getloadavg', return_value=(1, 0, 0)):
                status, _ = self.run_fake(f'print({line!r}, end=""); raise SystemExit({code})')
                self.assertNotIn(status, (0, 75))

    def test_slow_hosted_shutdown_has_time_to_finish_within_the_workflow_deadline(self):
        with tempfile.TemporaryDirectory() as d, patch.dict(os.environ, HOSTED), \
                patch.object(ios_simulator, 'REGISTRY', Path(d)), \
                patch.object(ios_simulator, 'shutdown') as stop:
            ios_simulator.cli(['--shutdown', DEVICE])
        stop.assert_called_once_with(DEVICE, timeout=90)

    def test_expired_diagnostics_stop_the_whole_sampler_group(self):
        with patch('ios_run.subprocess.Popen') as start, patch('ios_run.os.killpg') as kill:
            worker = ios_run.start_diagnostics(DEVICE, 1234)
            self.assertTrue(start.call_args.kwargs['start_new_session'])
            worker.wait.side_effect = [subprocess.TimeoutExpired('sample', 5), -9]
            ios_run.finish_diagnostics(worker)
            kill.assert_called_once_with(worker.pid, ios_run.signal.SIGKILL)
            self.assertEqual([c.kwargs['timeout'] for c in worker.wait.call_args_list], [5, 2])

    def test_deadline_during_diagnostics_reaps_the_sampler_and_still_fails(self):
        for error in (SystemExit('test deadline'), KeyboardInterrupt()):
            with self.subTest(error=type(error)), patch('ios_run.subprocess.Popen') as start, \
                    patch('ios_run.os.killpg') as kill:
                worker = ios_run.start_diagnostics(DEVICE, 1234)
                worker.wait.side_effect = [error, -9]
                with self.assertRaises(type(error)) as caught:
                    ios_run.finish_diagnostics(worker)
                self.assertIs(caught.exception, error)
                kill.assert_called_once_with(worker.pid, ios_run.signal.SIGKILL)
                self.assertEqual([c.kwargs['timeout'] for c in worker.wait.call_args_list], [5, 2])

    def test_shutdown_timeout_only_warns_on_disposable_runner(self):
        for actions, runner in [('true', 'github-hosted'), ('true', 'self-hosted'), ('', 'github-hosted')]:
            env = {'GITHUB_ACTIONS': actions, 'RUNNER_ENVIRONMENT': runner}
            with self.subTest(env=env), patch.dict(os.environ, env), tempfile.TemporaryDirectory() as d, \
                    patch.object(ios_simulator, 'REGISTRY', Path(d)), \
                    patch.object(ios_simulator, 'shutdown', side_effect=subprocess.TimeoutExpired('simctl', 30)), \
                    patch.object(ios_simulator, 'delete') as delete, redirect_stdout(io.StringIO()) as log:
                owner = Path(d, DEVICE + '.json')
                owner.touch()
                if env == HOSTED:
                    ios_simulator.cli(['--shutdown', DEVICE])
                    self.assertIn('::warning::', log.getvalue())
                else:
                    with self.assertRaises(subprocess.TimeoutExpired):
                        ios_simulator.cli(['--shutdown', DEVICE])
                self.assertTrue(owner.exists())
                delete.assert_not_called()


class ReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(directory.name)
        self.bundle = Path('pitchperfect-results.xcresult')
        self.bundle.mkdir()
        self.metadata = self.bundle / 'Info.plist'
        self.json = Path('pitchperfect-coverage.json')
        self.text = Path('pitchperfect-coverage.txt')

    def test_unfinished_bundle_fails_without_launching_report_tools(self):
        with patch('subprocess.check_output', return_value='{}') as read, redirect_stdout(io.StringIO()) as log:
            self.assertEqual(ios_test_results.main(['pitchperfect']), 1)
            read.assert_not_called()
            self.assertIn('Info.plist', log.getvalue())
            self.assertEqual(ios_test_results.main(['pitchperfect'], coverage=True), 1)
            read.assert_not_called()

    def test_hung_xcresulttool_fails_and_clears_stale_reports(self):
        self.metadata.touch()
        reports = [Path('pitchperfect-summary.json'), Path('pitchperfect-junit.xml')]
        for path in reports:
            path.touch()
        with patch('subprocess.check_output', side_effect=subprocess.TimeoutExpired('xcresulttool', 60)) as read, \
                redirect_stdout(io.StringIO()) as log:
            self.assertEqual(ios_test_results.main(['pitchperfect']), 1)
        self.assertIn('timed out', log.getvalue())
        self.assertEqual(read.call_args.kwargs['timeout'], 60)
        self.assertFalse(any(path.exists() for path in reports))

    def test_xccov_timeout_tool_failure_and_bad_json_leave_no_passing_coverage(self):
        self.metadata.touch()
        for failure in [subprocess.TimeoutExpired('xccov', 60), subprocess.CalledProcessError(1, 'xccov'),
                        'partial', '{}', '{"lineCoverage": null}', '{"lineCoverage": 0, "targets": []}',
                        '{"lineCoverage": 0.7, "targets": null}']:
            self.json.write_text('{"lineCoverage": 1}')
            self.text.write_text('100%')
            with self.subTest(failure=failure), redirect_stdout(io.StringIO()) as log, \
                    patch('subprocess.check_output', side_effect=[failure]) as read:
                self.assertEqual(ios_test_results.main(['pitchperfect'], coverage=True), 1)
                self.assertIn('::error::pitchperfect', log.getvalue())
                read.assert_called_once()
                self.assertFalse(self.json.exists())
                self.assertFalse(self.text.exists())

    def test_one_bounded_xccov_call_produces_both_reports(self):
        self.metadata.touch()
        raw = '{"lineCoverage": 0.5, "targets": [{"name": "App", "lineCoverage": 0.5}]}'
        with patch.dict(os.environ, {'XCRUN': 'fake'}), patch('subprocess.check_output', return_value=raw) as read:
            self.assertEqual(ios_test_results.main(['pitchperfect'], coverage=True), 0)
            read.assert_called_once_with(['fake', 'xccov', 'view', '--report', '--json', str(self.bundle)],
                                         text=True, timeout=60)
        self.assertEqual(self.json.read_text(), raw)
        self.assertIn('50.00%', self.text.read_text())
