from pathlib import Path
import json
import plistlib
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'ci'))
import ios_suites
from ios_suites import JOBS, SUITES, command, matrix, summarize, suites_in, validate_products, case_timeout


class ParallelSuiteTests(unittest.TestCase):
    def test_only_a_run_that_never_began_a_test_is_retried_and_only_once(self):
        for statuses, expected, shutdowns in [([0], 0, 0), ([1], 1, 0), ([75, 0], 0, 1),
                                              ([75, 1], 1, 1), ([75, 75], 75, 1)]:
            with self.subTest(statuses=statuses), \
                    patch('ios_suites.command', return_value=['xcodebuild']), \
                    patch('ios_suites.shutil.rmtree'), \
                    patch('ios_suites.ios_simulator.shutdown') as shutdown, \
                    patch('ios_suites.ios_run.run', side_effect=statuses) as run:
                status = ios_suites.run_suite('tagmaster', 'platform=iOS Simulator,id=owned-device')
            self.assertEqual((status, run.call_count), (expected, len(statuses)))
            self.assertEqual(shutdown.call_count, shutdowns)
            if shutdowns:
                self.assertEqual(shutdown.call_args.args, ('owned-device',))

    def test_apps_partition_all_suites_and_only_optional_ui_is_added(self):
        standard = set(suites_in(matrix()))
        pitch = set(suites_in(matrix(app='pitchperfect')))
        tag = set(suites_in(matrix(app='tagmaster')))
        self.assertFalse(pitch & tag)
        self.assertEqual(pitch | tag, standard)
        self.assertEqual(set(suites_in(matrix(True))) - standard, {'pitchperfect-ui', 'tagmaster-ui'})
        self.assertFalse({suite for suite in standard if suite.endswith('-ui')})

    def test_every_suite_runs_in_exactly_one_job_and_shared_jobs_keep_the_widest_budget(self):
        for extended in (False, True):
            entries = matrix(extended)['include']
            suites = suites_in(matrix(extended))
            self.assertEqual(len(suites), len(set(suites)))
            self.assertEqual(len({entry['job'] for entry in entries}), len(entries))
            for entry in entries:
                self.assertEqual(entry['timeout'],
                                 max(case_timeout(suite) for suite in entry['suites'].split()))
        pitch = {entry['job']: entry['suites'].split() for entry in matrix(app='pitchperfect')['include']}
        self.assertEqual(pitch, {'pitchperfect': ['pitchperfect']})
        self.assertEqual(SUITES['pitchperfect'][1], ['pitchperfectTests', 'pitchperfectlibTests'])
        self.assertEqual(SUITES['tagmaster-ui'][0], 'tagmasterUITests')
        self.assertEqual(matrix(app=['pitchperfect']), matrix(app='pitchperfect'))
        self.assertEqual(matrix(app=['tagmaster', 'pitchperfect']), matrix())
        self.assertEqual(matrix(True, app=['tagmaster']), matrix(True, app='tagmaster'))
        self.assertEqual(matrix(app=[]), {'include': []})
        for suite, job in JOBS.items():
            self.assertTrue(suite.startswith(job), 'shared jobs must stay within one app')

    def test_every_ui_class_including_new_classes_runs_exactly_once(self):
        root = Path(__file__).resolve().parents[3] / 'iOS/tagmaster/tagmasterUITests'
        classes = ['FutureRegressionTests']
        for source in root.glob('*.swift'):
            classes.extend(re.findall(r'class\s+(\w+)\s*:\s*(?:XCTestCase|TagMasterUITestCase)', source.read_text()))
        for name in classes:
            identifier = f'tagmasterUITests/{name}'
            owners = []
            for suite, (_, only, skip) in SUITES.items():
                if not suite.startswith('tagmaster-ui'):
                    continue
                matches = lambda choices: any(identifier == item or identifier.startswith(item + '/')
                                               for item in choices)
                if matches(only) and not matches(skip):
                    owners.append(suite)
            self.assertEqual(len(owners), 1, (identifier, owners))

    def test_prebuilt_commands_never_resolve_packages_or_build_again(self):
        with tempfile.TemporaryDirectory() as directory:
            products = Path(directory)
            for suite, (scheme, only, skip) in SUITES.items():
                (products / f'{scheme}_iphonesimulator26.5-arm64.xctestrun').touch()
                args = command(suite, 'platform=iOS Simulator,id=owned', products)
                self.assertEqual(args[:2], ['xcodebuild', 'test-without-building'])
                self.assertNotIn('-workspace', args)
                self.assertIn(f'{suite}-results.xcresult', args)
                self.assertIn('-parallel-testing-enabled', args)
                self.assertEqual(args[args.index('-maximum-test-execution-time-allowance') + 1],
                                 str(case_timeout(suite)))
            (products / 'tagmaster_other.xctestrun').touch()
            with self.assertRaises(ValueError):
                command('tagmaster', 'owned', products)

    def test_generic_builds_without_coverage_metadata_are_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            path = folder / 'tagmaster_iphonesimulator26.5-arm64.xctestrun'
            selection = matrix(app='tagmaster')
            path.write_bytes(plistlib.dumps({'__xctestrun_metadata__': {'FormatVersion': 1}}))
            with self.assertRaisesRegex(ValueError, 'missing coverage metadata'):
                validate_products(selection, folder)
            for data in [
                {'__xctestrun_metadata__': {'CodeCoverageBuildableInfos': [{'Name': 'App'}]}},
                {'CodeCoverageBuildableInfos': [{'Name': 'App'}]},
            ]:
                path.write_bytes(plistlib.dumps(data))
                validate_products(selection, folder)

    def test_ui_rebuild_cannot_leave_a_stale_hosted_test_manifest(self):
        with tempfile.TemporaryDirectory() as directory:
            products = Path(directory)
            debug = products / 'Debug-iphonesimulator'
            for scheme, host in [('tagmaster', 'tagmaster.app'),
                                 ('tagmasterUITests', 'tagmasterUITests-Runner.app')]:
                target = 'tagmasterTests' if scheme == 'tagmaster' else scheme
                bundle = debug / host / 'PlugIns' / f'{target}.xctest'
                bundle.mkdir(parents=True)
                data = {
                    '__xctestrun_metadata__': {'CodeCoverageBuildableInfos': [{'Name': 'App'}]},
                    target: {
                        'TestHostPath': f'__TESTROOT__/Debug-iphonesimulator/{host}',
                        'TestBundlePath': f'__TESTHOST__/PlugIns/{target}.xctest',
                    },
                }
                (products / f'{scheme}_iphonesimulator27.1-arm64.xctestrun').write_bytes(plistlib.dumps(data))
            selection = matrix(True, app='tagmaster')
            validate_products(selection, products)
            (debug / 'tagmaster.app/PlugIns/tagmasterTests.xctest').rmdir()
            with self.assertRaisesRegex(ValueError, 'missing test bundle .*tagmasterTests.xctest'):
                validate_products(selection, products)

    def write_result(self, folder, suite, classname=None, duration=1, passed_targets=None):
        targets = list(SUITES[suite][1]) if passed_targets is None else list(passed_targets)
        (folder / f'{suite}-summary.json').write_text(json.dumps({
            'result': 'Passed', 'totalTestCount': 1, 'passedTests': 1,
            'failedTests': 0, 'skippedTests': 0, 'passedTargets': targets,
        }))
        (folder / f'{suite}-junit.xml').write_text(
            f'<testsuites><testsuite><testcase classname="{classname or suite}" '
            f'name="testExample" time="{duration}"/></testsuite></testsuites>')
        (folder / f'{suite}-coverage.json').write_text('{"lineCoverage": 0.5}')

    def test_missing_or_slow_results_cannot_pass_aggregate(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            expected = matrix(app='pitchperfect')
            _, errors = summarize(folder, expected)
            self.assertTrue(errors)
            # Missing pitchperfectlibTests must fail closed even when pitchperfectTests passed.
            self.write_result(folder, 'pitchperfect', passed_targets=['pitchperfectTests'])
            _, errors = summarize(folder, expected)
            self.assertTrue(errors)
            self.assertIn('pitchperfectlibTests', errors[0])
            self.write_result(folder, 'pitchperfect')
            _, errors = summarize(folder, expected)
            self.assertFalse(errors)
            self.write_result(folder, 'pitchperfect', duration=31)
            _, errors = summarize(folder, expected)
            self.assertTrue(errors)

    def test_ui_uses_a_bounded_budget_for_native_automation(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            expected = {'include': [{'job': 'tagmaster-ui', 'suites': 'tagmaster-ui'}]}
            self.write_result(folder, 'tagmaster-ui', duration=60)
            self.assertFalse(summarize(folder, expected)[1])
            self.write_result(folder, 'tagmaster-ui', duration=91)
            self.assertTrue(summarize(folder, expected)[1])
        for entry in matrix(True)['include']:
            self.assertEqual(entry['timeout'], 90 if entry['job'].endswith('-ui') else 30)
