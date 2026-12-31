#!/usr/bin/env python3
"""Partition native tests across runners and verify all expected results."""
import argparse
import json
import os
import plistlib
import shutil
import subprocess
from pathlib import Path
import xml.etree.ElementTree as ET

import ios_run
import ios_simulator
from ios_test_results import check_durations, validate

# Unit suites run on every PR. Pitch Perfect's scheme runs both pitchperfectTests
# and pitchperfectlibTests in one xcodebuild invocation; Tag Master's scheme runs
# tagmasterTests while tagmasterUITests lives in its own scheme (mirroring
# pitchperfectUITests). The `-ui` suites are the XCUITest residue that still
# needs a real app launch (launch metrics, software keyboard, rotation hit
# targets, system sheets, store screenshot capture); they run only with
# --extended (weekly schedule and workflow_dispatch).
SUITES = {
    'pitchperfect': ('pitchperfect', ['pitchperfectTests', 'pitchperfectlibTests'], []),
    'tagmaster': ('tagmaster', ['tagmasterTests'], []),
    'tagmaster-ui': ('tagmasterUITests', ['tagmasterUITests'], []),
    'pitchperfect-ui': ('pitchperfectUITests', ['pitchperfectUITests'], []),
}


# Optional mapping for suites that share one runner job (empty now that
# pitchperfectlibTests runs inside the pitchperfect scheme).
JOBS = {}


def is_ui(suite):
    return suite.endswith('-ui')


def case_timeout(suite):
    return 90 if is_ui(suite) else 30


def selected(extended=False, app=None):
    """Suites for one app (str), several apps (list) or every app (None)."""
    apps = None if app is None else tuple([app] if isinstance(app, str) else app)
    return [suite for suite in SUITES
            if (extended or not is_ui(suite)) and (apps is None or suite.startswith(apps))]


def matrix(extended=False, app=None):
    jobs = {}
    for suite in selected(extended, app):
        jobs.setdefault(JOBS.get(suite, suite), []).append(suite)
    return {'include': [{'job': job, 'suites': ' '.join(suites),
                         'timeout': max(case_timeout(suite) for suite in suites)}
                        for job, suites in jobs.items()]}


def suites_in(selection):
    return [suite for entry in selection['include'] for suite in entry['suites'].split()]


def manifest(scheme, products):
    runs = list(products.glob(f'{scheme}_*.xctestrun'))
    if len(runs) != 1:
        raise ValueError(f'Expected one {scheme} test configuration, found {len(runs)}')
    return runs[0]


def validate_products(selection, products=Path('DerivedData/Build/Products')):
    for scheme in {SUITES[suite][0] for suite in suites_in(selection)}:
        path = manifest(scheme, products)
        data = plistlib.loads(path.read_bytes())
        coverage = (data.get('CodeCoverageBuildableInfos') or
                    data.get('__xctestrun_metadata__', {}).get('CodeCoverageBuildableInfos'))
        if not coverage:
            raise ValueError(f'{path}: missing coverage metadata; build for a concrete destination with coverage enabled')

        # A second build-for-testing can refresh the host app while leaving
        # the first .xctestrun and its coverage metadata intact.
        for target in data.values():
            if not isinstance(target, dict) or 'TestBundlePath' not in target:
                continue
            bundle = target['TestBundlePath'].replace('__TESTHOST__', target.get('TestHostPath', ''))
            bundle = Path(bundle.replace('__TESTROOT__', str(products)))
            if not bundle.is_dir():
                raise ValueError(f'{path}: missing test bundle {bundle}')


def command(suite, destination, products=Path('DerivedData/Build/Products')):
    scheme, only, skip = SUITES[suite]
    path = manifest(scheme, products)
    return ['xcodebuild', 'test-without-building', '-xctestrun', str(path),
            '-destination', destination, '-enableCodeCoverage', 'YES',
            '-resultBundlePath', f'{suite}-results.xcresult',
            '-parallel-testing-enabled', 'NO', '-test-timeouts-enabled', 'YES',
            '-default-test-execution-time-allowance', str(case_timeout(suite)),
            '-maximum-test-execution-time-allowance', str(case_timeout(suite)),
            *[f'-only-testing:{item}' for item in only],
            *[f'-skip-testing:{item}' for item in skip],
            'CODE_SIGNING_ALLOWED=NO']


def run_suite(suite, destination):
    def attempt():
        return ios_run.run(command(suite, destination), fail_fast=True,
                           test_timeout=case_timeout(suite),
                           keep_simulator_booted=True,
                           startup_probe_seconds=float(os.environ.get('IOS_STARTUP_PROBE_SECONDS', '0')))

    status = attempt()
    if status != ios_run.NEVER_STARTED:
        return status
    # A starved VM can stall before the first test. Nothing has been tested yet, so
    # restarting the simulator and trying once more cannot hide a failing test.
    print(f'{suite}: no test started; restarting the simulator and trying once more', flush=True)
    try:
        ios_simulator.shutdown(destination.rsplit('id=', 1)[-1], timeout=180)
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Simulator shutdown did not complete: {error}', flush=True)
    shutil.rmtree(f'{suite}-results.xcresult', ignore_errors=True)
    return attempt()


def run_suite(suite, destination):
    def attempt():
        return ios_run.run(command(suite, destination), fail_fast=True,
                           test_timeout=case_timeout(suite),
                           keep_simulator_booted=True,
                           startup_probe_seconds=float(os.environ.get('IOS_STARTUP_PROBE_SECONDS', '0')))

    status = attempt()
    if status != ios_run.NEVER_STARTED:
        return status
    # A starved VM can stall before the first test. Nothing has been tested yet, so
    # restarting the simulator and trying once more cannot hide a failing test.
    print(f'{suite}: no test started; restarting the simulator and trying once more', flush=True)
    try:
        ios_simulator.shutdown(destination.rsplit('id=', 1)[-1], timeout=180)
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Simulator shutdown did not complete: {error}', flush=True)
    shutil.rmtree(f'{suite}-results.xcresult', ignore_errors=True)
    return attempt()


def summarize(directory, expected):
    rows = ['### iOS CI', '', '| Suite | Passed | Skipped | Line coverage |',
            '| --- | ---: | ---: | ---: |']
    errors = []
    for suite in suites_in(expected):
        try:
            summary = json.loads((directory / f'{suite}-summary.json').read_text())
            validate(summary)
            required_targets = set(SUITES[suite][1])
            passed_targets = set(summary.get('passedTargets', []))
            missing_targets = sorted(required_targets - passed_targets)
            if missing_targets:
                raise ValueError('Missing passing test target(s): ' + ', '.join(missing_targets))
            report = ET.parse(directory / f'{suite}-junit.xml')
            check_durations(report, case_timeout(suite))
            coverage = json.loads((directory / f'{suite}-coverage.json').read_text())
            rows.append(f'| {suite} | {summary["passedTests"]} | '
                        f'{summary.get("skippedTests", 0)} | {coverage["lineCoverage"]:.2%} |')
        except (OSError, ValueError, KeyError, ET.ParseError) as error:
            errors.append(f'{suite}: {error}')
            rows.append(f'| {suite} | Missing or failed | | |')
    if errors:
        rows.extend(['', *[f'- {error}' for error in errors]])
    return '\n'.join(rows) + '\n', errors


def arm_native_deadline():
    """One CLI process per suite. Include boot, both attempts and any restart."""
    import signal
    import time

    deadline = os.environ.get('IOS_NATIVE_DEADLINE')
    if not deadline:
        return

    def expired(*_):
        # SystemExit unwinds ios_run's child cleanup and cannot be mistaken
        # for a recoverable simulator shutdown error or a startup failure.
        raise SystemExit('::error::iOS native test deadline reached. Reserving time for cleanup and reporting.')

    remaining = float(deadline) - time.time()
    if remaining <= 0:
        expired()
    signal.signal(signal.SIGALRM, expired)
    signal.setitimer(signal.ITIMER_REAL, remaining)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='action', required=True)
    selection = sub.add_parser('matrix')
    selection.add_argument('--extended', action='store_true')
    selection.add_argument('--app', choices=['pitchperfect', 'tagmaster'], action='append',
                           help='repeat to select several apps; omit for every app')
    products = sub.add_parser('validate-products')
    products.add_argument('--app', choices=['pitchperfect', 'tagmaster'], required=True)
    products.add_argument('--extended', action='store_true')
    runner = sub.add_parser('run')
    runner.add_argument('suite', choices=SUITES)
    runner.add_argument('destination')
    summary = sub.add_parser('summarize')
    summary.add_argument('directory', type=Path)
    args = parser.parse_args()
    if args.action == 'run':
        arm_native_deadline()

    if args.action == 'matrix':
        print(json.dumps(matrix(args.extended, args.app)))
        return 0
    if args.action == 'validate-products':
        validate_products(matrix(args.extended, args.app))
        return 0
    if args.action == 'run':
        return run_suite(args.suite, args.destination)
    text, errors = summarize(args.directory, json.loads(os.environ['IOS_TEST_MATRIX']))
    Path('ios-ci-comment.md').write_text(text)
    print(text)
    if os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as output:
            output.write(text)
    return int(bool(errors))


if __name__ == '__main__':
    raise SystemExit(main())
