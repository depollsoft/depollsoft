from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

CI = Path(__file__).resolve().parents[2] / 'ci'


class NativeRunnerTests(unittest.TestCase):
    def test_exited_xcode_helper_permission_does_not_block_cleanup(self):
        sys.path.insert(0, str(CI))
        import ios_run
        child = Mock(pid=42)
        with patch('ios_run.os.killpg', side_effect=PermissionError):
            child.poll.return_value = 1
            ios_run.signal_command(child, 15)
            child.send_signal.assert_not_called()
            child.poll.return_value = None
            ios_run.signal_command(child, 15)
            child.send_signal.assert_called_once_with(15)

    def test_stack_capture_only_samples_apps_on_its_own_device(self):
        sys.path.insert(0, str(CI))
        import ios_run
        processes = ('12 /CoreSimulator/Devices/owned/data/Containers/Bundle/Application/A/App.app/App\n'
                     '13 /CoreSimulator/Devices/other/data/Containers/Bundle/Application/B/App.app/App\n'
                     '14 /usr/bin/something\n')
        with patch('ios_run.Path.open'), \
             patch('ios_run.subprocess.check_output', return_value=processes), \
             patch('ios_run.subprocess.run') as sample:
            ios_run.sample_simulator_apps('owned')
        self.assertEqual(sample.call_count, 5)
        self.assertEqual(sample.call_args.args[0][:4], ['sample', '12', '1', '10'])
        self.assertEqual(sample.call_args.kwargs['timeout'], 30)

    def launch(self, marker, *, wait=False, status=0):
        child = ('from pathlib import Path; import time; '
                 f'Path({str(marker)!r}).touch(); '
                 f'time.sleep({60 if wait else 0}); raise SystemExit({status})')
        code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                'from ios_run import run; from pathlib import Path; '
                f'raise SystemExit(run([sys.executable, "-c", {child!r}]))')
        process = subprocess.Popen([sys.executable, '-c', code], stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        self.addCleanup(self.stop, process)
        return process

    @staticmethod
    def stop(process):
        if process.poll() is None:
            process.terminate()
        process.wait(timeout=15)

    def wait_for(self, marker):
        deadline = time.monotonic() + 5
        while not marker.exists() and time.monotonic() < deadline:
            time.sleep(.01)
        self.assertTrue(marker.exists())

    def test_independent_commands_run_concurrently_and_cancel_independently(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = self.launch(root / 'first', wait=True)
            self.wait_for(root / 'first')
            second = self.launch(root / 'second', wait=True)
            self.wait_for(root / 'second')
            self.assertIsNone(first.poll())
            self.assertIsNone(second.poll())
            self.stop(first)
            self.assertIsNone(second.poll())
            self.stop(second)

    def test_first_failed_case_stops_command_before_more_tests(self):
        with tempfile.TemporaryDirectory() as directory:
            marker = Path(directory) / 'should-not-run'
            child = ("import time; from pathlib import Path; "
                     "print(\"Test Case '-[Example testFailure]' failed (0.01 seconds).\", flush=True); "
                     f'time.sleep(60); Path({str(marker)!r}).touch()')
            code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                    'from ios_run import run; from pathlib import Path; '
                    f'raise SystemExit(run([sys.executable, "-c", {child!r}], fail_fast=True))')
            result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                    text=True, timeout=5)
            self.assertEqual(result.returncode, 1)
            self.assertIn('Stopping after the first failed test', result.stdout)
            self.assertFalse(marker.exists())

    def test_startup_and_individual_test_timeouts(self):
        # Only a run that never began a test reports 75, which allows one retry.
        for output, launch, expected, status in [
                ('', .2, 'did not start testing', 75),
                ('Testing started', 60, 'did not start a test', 75),
                ("Test Case '-[Example testHang]' started.", 60, 'test budget', 1)]:
            with self.subTest(output=output), tempfile.TemporaryDirectory() as directory:
                child = f'import time; print({output!r}, flush=True); time.sleep(60)'
                code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                        'from ios_run import run; from pathlib import Path; '
                        f'raise SystemExit(run([sys.executable, "-c", {child!r}], '
                        f'fail_fast=True, launch_timeout={launch}, '
                        'startup_timeout=.2, test_timeout=.2, shutdown_timeout=.2))')
                result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                        text=True, timeout=5)
                self.assertEqual(result.returncode, status)
                self.assertIn(expected, result.stdout)

    def test_xcodebuild_giving_up_counts_as_never_started_only_before_the_first_test(self):
        sys.path.insert(0, str(CI))
        import ios_run
        case = "Test Case '-[Example testPass]' started."
        for line, status, expected in [('Unable to find a device', 70, 75), (case, 70, 70), ('', 65, 65)]:
            with self.subTest(line=line, status=status):
                self.assertEqual(ios_run.run(
                    [sys.executable, '-c', f'print({line!r}, flush=True); raise SystemExit({status})'],
                    fail_fast=True), expected)

    def test_a_slow_xcodebuild_start_does_not_spend_the_startup_budget(self):
        # Silent for longer than the startup budget before "Testing started", as
        # xcodebuild is on a runner still settling after the simulator's first boot.
        child = ('import time; time.sleep(.6); print("Testing started", flush=True); '
                 'print("Test Case \'-[Example testPass]\' started.", flush=True); '
                 'print("Test Case \'-[Example testPass]\' passed (0.01 seconds).", flush=True)')
        code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                'from ios_run import run; from pathlib import Path; '
                f'raise SystemExit(run([sys.executable, "-c", {child!r}], '
                'fail_fast=True, launch_timeout=5, '
                'startup_timeout=.2, test_timeout=.2, shutdown_timeout=.2))')
        result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_unresponsive_command_is_killed_after_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            child = ('import signal, time; signal.signal(signal.SIGINT, signal.SIG_IGN); '
                     'print("Test Case \'-[Example testFailure]\' failed (0.01 seconds).", flush=True); '
                     'time.sleep(60)')
            code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                    'from ios_run import run; from pathlib import Path; '
                    f'raise SystemExit(run([sys.executable, "-c", {child!r}], '
                    'fail_fast=True, shutdown_timeout=.2))')
            result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                    text=True, timeout=5)
            self.assertEqual(result.returncode, 1)
            self.assertIn('Stopping after the first failed test', result.stdout)

    def test_inherited_output_pipe_cannot_keep_finished_command_running(self):
        with tempfile.TemporaryDirectory() as directory:
            child = ('import subprocess, sys; '
                     'subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"]); '
                     'print("Parent finished", flush=True)')
            code = (f'import sys; sys.path.insert(0, {str(CI)!r}); '
                    'from ios_run import run; from pathlib import Path; '
                    f'raise SystemExit(run([sys.executable, "-c", {child!r}]))')
            result = subprocess.run([sys.executable, '-c', code], capture_output=True,
                                    text=True, timeout=5)
            self.assertEqual(result.returncode, 0)
            self.assertIn('Parent finished', result.stdout)

    def test_diagnostics_start_only_after_a_test_failure(self):
        sys.path.insert(0, str(CI))
        import ios_run
        udid = '12345678-1234-1234-1234-123456789ABC'
        for outcome in ['passed', 'failed']:
            with self.subTest(outcome=outcome), \
                 patch('ios_run.ios_simulator.boot'), \
                 patch('ios_run.ios_simulator.shutdown'), \
                 patch('ios_run.threading.Thread') as diagnostics:
                line = f"Test Case '-[Example testResult]' {outcome} (0.01 seconds)."
                status = ios_run.run([sys.executable, '-c', f'print({line!r}, flush=True)',
                                      f'platform=iOS Simulator,id={udid}'], fail_fast=True)
            self.assertEqual(status, int(outcome == 'failed'))
            self.assertEqual(diagnostics.call_count, int(outcome == 'failed'))
            if outcome == 'failed':
                self.assertEqual(diagnostics.call_args.kwargs['args'][0], udid)
                diagnostics.return_value.start.assert_called_once()

    def test_owned_simulator_stops_on_command_failure(self):
        sys.path.insert(0, str(CI))
        import ios_run
        udid = '12345678-1234-1234-1234-123456789ABC'
        with patch('ios_run.ios_simulator.boot') as boot, \
             patch('ios_run.ios_simulator.shutdown') as shutdown:
            status = ios_run.run([sys.executable, '-c', 'raise SystemExit(7)',
                                  f'platform=iOS Simulator,id={udid}'])
        self.assertEqual(status, 7)
        boot.assert_called_once_with(udid)
        shutdown.assert_called_once_with(udid)

    def test_signal_failure_still_shuts_down_owned_simulator(self):
        sys.path.insert(0, str(CI))
        import ios_run
        udid = '12345678-1234-1234-1234-123456789ABC'
        with patch('ios_run.ios_simulator.boot'), \
             patch('ios_run.ios_simulator.shutdown') as shutdown, \
             patch('ios_run.signal_command', side_effect=PermissionError):
            with self.assertRaises(PermissionError):
                ios_run.run([sys.executable, '-c', 'raise SystemExit(0)',
                             f'platform=iOS Simulator,id={udid}'])
        shutdown.assert_called_once_with(udid)

    def test_job_managed_simulator_stays_booted_between_targets(self):
        sys.path.insert(0, str(CI))
        import ios_run
        udid = '12345678-1234-1234-1234-123456789ABC'
        with patch.dict('os.environ', {'GITHUB_ACTIONS': ''}), \
             patch('ios_run.ios_simulator.boot') as boot, \
             patch('ios_run.ios_simulator.shutdown') as shutdown:
            for expected in [0, 7]:
                status = ios_run.run([sys.executable, '-c', f'raise SystemExit({expected})',
                                      f'platform=iOS Simulator,id={udid}'], keep_simulator_booted=True)
                self.assertEqual(status, expected)
        self.assertEqual(boot.call_count, 2)
        shutdown.assert_not_called()

    def test_startup_stall_probe_runs_once_during_silent_launch(self):
        sys.path.insert(0, str(CI))
        import ios_run
        udid = '12345678-1234-1234-1234-123456789ABC'
        child = (
            'import time; time.sleep(.35); '
            'print("Testing started", flush=True); '
            'print("Test Case \'-[Example testPass]\' passed (0.01 seconds).", flush=True)'
        )
        with patch('ios_run.ios_simulator.boot'), \
             patch('ios_run.ios_simulator.shutdown'), \
             patch('ios_run.sample_startup_stall') as probe:
            status = ios_run.run(
                [sys.executable, '-c', child, f'platform=iOS Simulator,id={udid}'],
                fail_fast=True,
                launch_timeout=5,
                startup_timeout=5,
                startup_probe_seconds=.15,
            )
        self.assertEqual(status, 0)
        probe.assert_called_once()
        self.assertEqual(probe.call_args.args[0], udid)
