#!/usr/bin/env python3
"""Follow one or more Actions runs, printing only job and step changes."""
import argparse
import json
import subprocess
import sys
import time


def snapshot(run):
    """Ignore timestamps and completed steps so unchanged polls stay quiet."""
    lines = [f"attempt {run['attempt']} {run['status']} {run['conclusion'] or ''}".rstrip()]
    for job in sorted(run['jobs'] or [], key=lambda job: job['databaseId']):
        steps = [step['name'] for step in (job.get('steps') or [])
                 if step['status'] == 'in_progress' or step['conclusion'] == 'failure']
        state = job['conclusion'] or job['status']
        lines.append(f"  {job['name']} [{job['databaseId']}] {state}" +
                     (' / ' + ', '.join(steps) if steps else ''))
    return '\n'.join(lines)


def watch(run_ids, interval, timeout):
    pending = dict.fromkeys(run_ids)
    deadline = time.monotonic() + timeout
    failed = False
    while pending:
        for run_id in list(pending):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                print('Timed out waiting for runs:', *pending, file=sys.stderr)
                return 124
            try:
                raw = subprocess.check_output(
                    ['gh', 'run', 'view', str(run_id), '--json', 'attempt,status,conclusion,jobs'],
                    # gh can print a usage hint to stderr on every successful poll.
                    stderr=subprocess.PIPE, text=True, timeout=min(remaining, 60))
            except subprocess.CalledProcessError as error:
                detail = (error.stderr or '').strip() or str(error)
                print(f'Cannot read run {run_id}: {detail}', file=sys.stderr)
                return 2
            except subprocess.TimeoutExpired:
                print(f'Timed out reading run {run_id}', file=sys.stderr)
                return 124
            run = json.loads(raw)
            current = snapshot(run)
            if current != pending[run_id]:
                print(f'Run {run_id} {current}', flush=True)
                pending[run_id] = current
            # A matrix can still be expanding even when every visible job has finished.
            if run['status'] == 'completed':
                failed |= run['conclusion'] != 'success'
                del pending[run_id]
        if pending:
            time.sleep(max(0, min(interval, deadline - time.monotonic())))
    return int(failed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('runs', nargs='+', type=int, help='Actions run IDs in the current repository')
    parser.add_argument('--interval', type=int, default=120, help='seconds between polls (default 120)')
    parser.add_argument('--timeout', type=int, default=3600, help='overall time limit in seconds (default 3600)')
    args = parser.parse_args()
    if min(*args.runs, args.interval, args.timeout) <= 0:
        parser.error('run IDs, interval and timeout must be positive')
    try:
        return watch(args.runs, args.interval, args.timeout)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError) as error:
        print(f'Cannot read run status: {error}', file=sys.stderr)
        return 2


if __name__ == '__main__':
    sys.exit(main())
