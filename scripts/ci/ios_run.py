#!/usr/bin/env python3
"""Stream native test logs and bound startup and test hangs."""
import codecs
import os
import re
import selectors
import signal
import subprocess
import sys
import time
import threading
from pathlib import Path

import ios_simulator

CASE_PREFIX = re.compile(r"^\s*Test [Cc]ase\b")
CASE_STARTED = re.compile(r"^Test [Cc]ase '(.+)' started")
CASE_FINISHED = re.compile(r"^Test [Cc]ase '(.+)' (passed|failed|skipped)(?: on| \()")
TESTING_STARTED = re.compile(r"^Testing started")
# XCTest never began a test, so the run says nothing about the tests themselves
# (EX_TEMPFAIL).
NEVER_STARTED = 75
# xcodebuild's status when it cannot run the tests at all: for one, a starved VM's
# simulator service not answering in time ("Unable to find a device"). Failing
# tests give 65.
CANNOT_RUN = 70


def _summarize_sample(sample_text, max_lines=30):
    """Extract the top of a macOS `sample` Call graph for concise CI logs."""
    lines = sample_text.splitlines()
    for index, line in enumerate(lines):
        if line.startswith('Call graph:'):
            return '\n'.join(lines[index:index + max_lines])
    return '\n'.join(lines[:max_lines])


def sample_startup_stall(simulator, command_pid, elapsed):
    """Capture a lightweight 1s snapshot when xcodebuild stays silent before Testing started."""
    try:
        stamp = time.time_ns()
        print(f'Startup stall probe at {elapsed:.0f}s (xcodebuild pid={command_pid}):', flush=True)
        ps_out = subprocess.check_output(
            ['ps', '-axo', 'pid=,ppid=,%cpu=,stat=,etime=,comm='],
            text=True, timeout=5,
        )
        rows = []
        child_pids = []
        interesting_tokens = (
            'xcodebuild', 'CoreSimulator', 'simctl', 'xctest',
            'SpringBoard', 'datamigrator', 'backboardd', 'launchd_sim',
            'DTServiceHub', 'testmanagerd', 'installd', 'lsd',
        )
        for line in ps_out.splitlines():
            fields = line.strip().split(None, 5)
            if len(fields) < 6:
                continue
            pid, ppid, cpu, stat, etime, comm = fields
            if ppid == str(command_pid):
                child_pids.append((pid, comm))
            try:
                cpu_val = float(cpu)
            except ValueError:
                cpu_val = 0.0
            if (pid == str(command_pid) or ppid == str(command_pid)
                    or cpu_val >= 5.0
                    or any(tok in comm for tok in interesting_tokens)):
                rows.append((cpu_val, f'  pid={pid} ppid={ppid} cpu={cpu}% stat={stat} etime={etime} {comm}'))
        rows.sort(key=lambda item: item[0], reverse=True)
        for _, row in rows[:20]:
            print(row, flush=True)

        targets = [str(command_pid)] + [pid for pid, _ in child_pids[:2]]
        for pid in targets:
            destination = Path(f'simulator-{simulator}-{stamp}-startup-{pid}.sample.txt')
            result = subprocess.run(
                ['sample', pid, '1', '10', '-mayDie', '-file', str(destination)],
                capture_output=True, text=True, timeout=15,
            )
            if result.returncode == 0 and destination.exists():
                snippet = _summarize_sample(destination.read_text(errors='replace'))
                print(f'--- sample pid={pid} ({destination.name}) ---\n{snippet}', flush=True)
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Startup stall probe unavailable: {error}', flush=True)


def sample_simulator_apps(simulator, command_pid=None):
    """Collect stacks from this device only, without delaying the watchdog."""
    try:
        stamp = time.time_ns()
        with Path(f'simulator-{simulator}-{stamp}-resources.txt').open('w') as resources:
            for command in [['uptime'], ['vm_stat'], ['sysctl', 'vm.swapusage'],
                            ['ps', '-axo', 'pid=,ppid=,%cpu=,%mem=,rss=,stat=,comm=']]:
                subprocess.run(command, stdout=resources, stderr=resources, timeout=5)
        processes = subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True, timeout=2)
        pids = [str(command_pid)] if command_pid else []
        for line in processes.splitlines():
            fields = line.strip().split(None, 1)
            if len(fields) != 2:
                continue
            pid, executable = fields
            if f'/Devices/{simulator}/data/Containers/Bundle/Application/' not in executable:
                continue
            pids.append(pid)
        for pid in pids:
            destination = Path(f'simulator-{simulator}-{stamp}-{pid}.sample.txt')
            subprocess.run(['sample', pid, '1', '10', '-mayDie', '-file', str(destination)],
                           capture_output=True, timeout=30, check=True)
            print(f'Captured slow-test stack: {destination}', flush=True)
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Slow-test stack capture unavailable: {error}', flush=True)


def signal_command(child, signum):
    # The command owns a separate process group. Never signal another job's tools.
    try:
        os.killpg(child.pid, signum)
    except ProcessLookupError:
        pass
    except PermissionError:
        # macOS may reject the group signal when it contains protected helpers.
        # Signal our command directly if it is still alive; never target another
        # process group or escalate permissions to reach a system helper.
        if child.poll() is None:
            child.send_signal(signum)


def start_diagnostics(simulator, pid):
    # Give the sampler and its tools their own process group. A stuck child must
    # not be left competing with result extraction after the watchdog returns.
    try:
        return subprocess.Popen([sys.executable, '-B', __file__, '--sample-simulator', simulator, str(pid)],
                                start_new_session=True)
    except OSError as error:
        print(f'Cannot start diagnostic sampler: {error}', flush=True)
        return None


def wait_for_exit(process, timeout, kill_timeout):
    try:
        try:
            process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            signal_command(process, signal.SIGKILL)
            process.wait(timeout=kill_timeout)
    except (SystemExit, KeyboardInterrupt):
        # A deadline or cancellation can interrupt either wait. A surviving
        # process group would keep the workflow's log pipe open.
        signal_command(process, signal.SIGKILL)
        try:
            process.wait(timeout=kill_timeout)
        except subprocess.TimeoutExpired:
            print('[ios_run] Interrupted process did not exit promptly', flush=True)
        raise


def finish_diagnostics(worker):
    try:
        wait_for_exit(worker, timeout=5, kill_timeout=2)
    except subprocess.TimeoutExpired:
        print('[ios_run] Diagnostic sampler did not exit promptly', flush=True)


def settle_hosted_runner():
    # bootstatus can finish while the VM is still heavily oversubscribed.
    # Read the kernel's load average directly: even spawning ps can stall.
    cores = os.cpu_count() or 1
    started = time.monotonic()
    while True:
        try:
            load = os.getloadavg()[0]
        except OSError as error:
            print(f'[ios_run] Host load unavailable: {error}', flush=True)
            return
        elapsed = time.monotonic() - started
        remaining = 30 - elapsed
        print(f'[ios_run] {elapsed:.0f}s after boot, host load {load:.1f} on {cores} CPUs', flush=True)
        if load < 2 * cores or remaining <= 0:
            return
        time.sleep(min(5, remaining))


def run(command, *,
        fail_fast=False, startup_timeout=300, launch_timeout=900, test_timeout=30, shutdown_timeout=15,
        keep_simulator_booted=False, startup_probe_seconds=0):
    # xcodebuild's own start (reading the test run, installing the host on a simulator
    # still settling after its first boot) has `launch_timeout` to say "Testing started";
    # from there XCTest has `startup_timeout` to start a test.
    child = None
    # Only explicit iOS Simulator destinations belong to this invocation.
    simulator = next((match[1] for value in command
                      if (match := re.search(r'platform=iOS Simulator,id=([A-Fa-f0-9-]{36})', value))), None)

    def interrupted(_signum, _frame):
        raise KeyboardInterrupt

    signal.signal(signal.SIGINT, interrupted)
    signal.signal(signal.SIGTERM, interrupted)
    hosted = (keep_simulator_booted and os.environ.get('GITHUB_ACTIONS') == 'true'
              and os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted')
    diagnostics = None
    try:
        if simulator:
            ios_simulator.boot(simulator)
            if hosted:
                settle_hosted_runner()
        child = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                 start_new_session=True,
                                 env=dict(os.environ, NSUnbufferedIO='YES'))
        started = last_output = last_notice = time.monotonic()
        testing_started = None
        first_test_seen = False
        startup_probed = False
        active_case = None
        case_started = None
        stopping = None
        never_started = False
        buffered = ''
        decoder = codecs.getincrementaldecoder('utf-8')(errors='replace')

        def stop(reason):
            nonlocal stopping, diagnostics
            if stopping is None:
                print('::error::' + reason, flush=True)
                stopping = time.monotonic()
                signal_command(child, signal.SIGINT)
                if simulator:
                    if hosted:
                        # Leave evidence in the test log even if sampling fails.
                        try:
                            load = f'{os.getloadavg()[0]:.1f}'
                        except OSError:
                            load = 'unknown'
                        print(f'[ios_run] pid={child.pid} elapsed={stopping - started:.1f}s '
                              f'first_test_seen={first_test_seen} host_load={load}', flush=True)
                        diagnostics = start_diagnostics(simulator, child.pid)
                    else:
                        threading.Thread(target=sample_simulator_apps, args=(simulator, child.pid)).start()

        # Reading a line directly can block forever when XCTest or an inherited
        # output pipe hangs. Poll both the pipe and the process instead.
        with selectors.DefaultSelector() as selector:
            selector.register(child.stdout, selectors.EVENT_READ)
            while True:
                now = time.monotonic()
                chunk = os.read(child.stdout.fileno(), 65536) if selector.select(timeout=.1) else None
                if chunk:
                    last_output = now
                    decoded = decoder.decode(chunk)
                    print(decoded, end='', flush=True)
                    buffered += decoded
                    while '\n' in buffered:
                        line, buffered = buffered.split('\n', 1)
                        if testing_started is None and TESTING_STARTED.match(line):
                            testing_started = now
                            print(f'[ios_run] Testing started after {now - started:.1f}s', flush=True)
                        begin = CASE_STARTED.match(line)
                        end = CASE_FINISHED.match(line)
                        if begin:
                            if not first_test_seen:
                                delta = f' (+{now - testing_started:.1f}s after Testing started)' if testing_started else ''
                                print(f'[ios_run] First test started after {now - started:.1f}s{delta}', flush=True)
                            first_test_seen = True
                            active_case = begin[1]
                            case_started = now
                        elif CASE_PREFIX.match(line):
                            first_test_seen = True
                        if end:
                            active_case = None
                            if fail_fast and end[2] == 'failed':
                                stop('Stopping after the first failed test: ' + line)
                    # Xcode can stop mid-line, before the name or verdict.
                    # Even a partial test case rules out a startup retry.
                    if CASE_PREFIX.match(buffered):
                        first_test_seen = True
                elif chunk == b'' or child.poll() is not None:
                    # Only the wrapper may signal a retry. wait() caches the
                    # child's exit status for the final classification below.
                    if stopping is None and child.wait(timeout=shutdown_timeout) == NEVER_STARTED:
                        return 1
                    break
                if stopping is not None:
                    if now - stopping >= shutdown_timeout:
                        signal_command(child, signal.SIGKILL)
                        break
                elif fail_fast:
                    launching = testing_started is None and not first_test_seen
                    quiet_limit = launch_timeout if launching else startup_timeout
                    if (startup_probe_seconds > 0 and not startup_probed
                            and launching and now - started >= startup_probe_seconds):
                        startup_probed = True
                        threading.Thread(
                            target=sample_startup_stall,
                            args=(simulator or 'none', child.pid, now - started),
                            daemon=True,
                        ).start()
                    if launching and now - started >= launch_timeout:
                        never_started = True
                        stop(f'xcodebuild did not start testing within {launch_timeout:g}s. See the raw log above.')
                    elif not first_test_seen and not launching and now - testing_started >= startup_timeout:
                        never_started = True
                        stop(f'XCTest did not start a test within {startup_timeout:g}s of "Testing started". '
                             'See the raw log above.')
                    elif active_case and now - case_started >= test_timeout:
                        stop(f'{active_case} exceeded the {test_timeout:g}s test budget.')
                    elif now - last_output >= quiet_limit:
                        stop(f'XCTest produced no output for {quiet_limit:g}s.')
                    elif not first_test_seen and now - last_notice >= 30:
                        phase = 'pre-Testing-started' if testing_started is None else 'post-Testing-started'
                        print(f'Waiting for XCTest to start its first test ({now - started:.0f}s elapsed, {phase})', flush=True)
                        last_notice = now
        if stopping is not None:
            # A test that began while the command was being stopped still counts.
            return NEVER_STARTED if never_started and not first_test_seen else 1
        status = child.wait(timeout=shutdown_timeout)
        return NEVER_STARTED if status == CANNOT_RUN and not first_test_seen else status
    finally:
        try:
            if child is not None:
                try:
                    signal_command(child, signal.SIGTERM)
                    wait_for_exit(child, timeout=shutdown_timeout, kill_timeout=5)
                finally:
                    child.stdout.close()
                    if diagnostics is not None:
                        finish_diagnostics(diagnostics)
        finally:
            if simulator and not keep_simulator_booted:
                # A process-signal failure must not skip our device's cleanup.
                # Jobs keeping the device between targets own its final deletion.
                ios_simulator.shutdown(simulator)



if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == '--sample-simulator':
        sample_simulator_apps(sys.argv[2], int(sys.argv[3]))
        raise SystemExit(0)
    if len(sys.argv) < 2:
        raise SystemExit('Provide a command to run')
    try:
        # Scheduled UI jobs build before testing; regular CI reuses its build.
        startup = 900 if 'test' in sys.argv[1:] else 300
        status = run(sys.argv[1:], fail_fast=True, startup_timeout=startup,
                     keep_simulator_booted=os.environ.get("IOS_KEEP_SIMULATOR_BOOTED") == "true",
                     startup_probe_seconds=float(os.environ.get("IOS_STARTUP_PROBE_SECONDS", "0")))
    except KeyboardInterrupt:
        status = 130
    raise SystemExit(status if status >= 0 else 128 - status)
