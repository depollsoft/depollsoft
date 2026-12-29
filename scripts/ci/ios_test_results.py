#!/usr/bin/env python3
"""Verify actual XCTest results; xcpretty can emit empty reports for parallel tests."""
import json
import os
from pathlib import Path
import subprocess
import sys
import xml.etree.ElementTree as ET


REQUIRED_TARGETS = {
    'pitchperfect': ('pitchperfectTests', 'pitchperfectlibTests'),
    'tagmaster': ('tagmasterTests',),
    'pitchperfect-ui': ('pitchperfectUITests',),
    'tagmaster-ui': ('tagmasterUITests',),
}


def validate(summary):
    if (summary.get('result') != 'Passed' or summary.get('totalTestCount', 0) <= 0
            or summary.get('passedTests', 0) <= 0 or summary.get('failedTests', 0) != 0
            or summary.get('testFailures')):
        raise ValueError('Tests failed, were skipped, or did not run successfully')


def passed_targets(tree):
    """Return every ancestor bundle/target name that had at least one passed Test Case."""
    targets = set()

    def visit(node, ancestors):
        name = node.get('name', '')
        if node.get('nodeType') == 'Test Case':
            if node.get('result') == 'Passed':
                targets.update(ancestors)
            return
        normalized = name[:-7] if name.endswith('.xctest') else name
        next_ancestors = (*ancestors, normalized) if normalized else ancestors
        for child in node.get('children', []):
            visit(child, next_ancestors)

    for node in tree.get('testNodes', []):
        visit(node, ())
    return sorted(targets)


def validate_targets(scheme, tree, required=None):
    expected = tuple(REQUIRED_TARGETS.get(scheme, ()) if required is None else required)
    found = set(passed_targets(tree))
    missing = [target for target in expected if target not in found]
    if missing:
        raise ValueError('Missing passing test target(s): ' + ', '.join(missing))
    return sorted(found)


def junit(scheme, tree):
    cases = []
    def visit(node, parent=''):
        if node['nodeType'] == 'Test Case':
            case = ET.Element('testcase', name=node['name'], classname=parent,
                              time=str(node.get('durationInSeconds', 0)))
            result = node.get('result')
            if result in ('Skipped', 'Expected Failure'):
                ET.SubElement(case, 'skipped', message=result)
            elif result != 'Passed':
                ET.SubElement(case, 'failure' if result == 'Failed' else 'error',
                              message=node.get('details') or str(result))
            cases.append(case)
        else:
            for child in node.get('children', []):
                visit(child, node['name'])
    for node in tree.get('testNodes', []):
        visit(node)
    if not cases:
        raise ValueError('Xcode returned no test cases')
    root = ET.Element('testsuites')
    suite = ET.SubElement(root, 'testsuite', name=scheme, tests=str(len(cases)),
                         **{kind + 's': str(sum(case.find(kind) is not None for case in cases))
                            for kind in ('failure', 'error')},
                         skipped=str(sum(case.find('skipped') is not None for case in cases)))
    suite.extend(cases)
    return ET.ElementTree(root)


def check_durations(report, limit):
    cases = sorted(report.findall('.//testcase'),
                   key=lambda case: float(case.get('time', 0)), reverse=True)
    for case in cases[:5]:
        print(f'{case.get("classname")}/{case.get("name")}: {float(case.get("time", 0)):.2f}s')
    slow = [case for case in cases if float(case.get('time', 0)) > limit]
    if slow:
        names = ', '.join(f'{case.get("classname")}/{case.get("name")} ({case.get("time")}s)'
                          for case in slow)
        raise ValueError(f'Tests exceeded the {limit:g}s budget: {names}')


def format_coverage_report(report):
    """Render a readable target/file table from `xccov view --report --json` output."""
    targets = report.get('targets', [])
    name_width = max(
        [len('Name'), len('Total')]
        + [len(str(target.get('name', ''))) for target in targets]
        + [len(f"  {entry.get('name', '')}") for target in targets for entry in target.get('files', [])],
    )
    total_cov = float(report.get('lineCoverage', 0.0)) * 100.0
    total_covered = int(report.get('coveredLines', 0))
    total_exec = int(report.get('executableLines', 0))
    rows = [
        f'{"Name":<{name_width}}  Coverage',
        f'{"-" * name_width}  --------',
        f'{"Total":<{name_width}}  {total_cov:6.2f}% ({total_covered}/{total_exec})',
    ]
    for target in targets:
        t_name = str(target.get('name', ''))
        t_cov = float(target.get('lineCoverage', 0.0)) * 100.0
        t_covered = int(target.get('coveredLines', 0))
        t_exec = int(target.get('executableLines', 0))
        rows.append(f'{t_name:<{name_width}}  {t_cov:6.2f}% ({t_covered}/{t_exec})')
        for entry in target.get('files', []):
            f_name = f"  {entry.get('name', '')}"
            f_cov = float(entry.get('lineCoverage', 0.0)) * 100.0
            f_covered = int(entry.get('coveredLines', 0))
            f_exec = int(entry.get('executableLines', 0))
            rows.append(f'{f_name:<{name_width}}  {f_cov:6.2f}% ({f_covered}/{f_exec})')
    return '\n'.join(rows) + '\n'


def export_coverage(scheme, bundle):
    # Keep partial stdout out of the artifact glob if xccov stalls or fails.
    raw = subprocess.check_output([
        os.environ.get('XCRUN', 'xcrun'), 'xccov', 'view', '--report', '--json', str(bundle),
    ], text=True, timeout=60)
    report = json.loads(raw)
    fraction = report.get('lineCoverage') if isinstance(report, dict) else None
    if type(fraction) not in (int, float) or not 0 <= fraction <= 1:
        raise ValueError('xccov returned missing or invalid lineCoverage')
    targets = report.get('targets')
    if not isinstance(targets, list) or not targets:
        raise ValueError('xccov returned no coverage targets')
    rendered = format_coverage_report(report)
    Path(f'{scheme}-coverage.txt').write_text(rendered)
    Path(f'{scheme}-coverage.json').write_text(raw)


def main(schemes, *, coverage=False):
    failed = False
    for scheme in schemes:
        try:
            suffixes = ('coverage.json', 'coverage.txt') if coverage else ('summary.json', 'junit.xml')
            for suffix in suffixes:
                Path(f'{scheme}-{suffix}').unlink(missing_ok=True)
            # Interrupted runs can leave a directory that neither tool can open.
            bundle = Path(f'{scheme}-results.xcresult')
            if not (bundle / 'Info.plist').is_file():
                raise ValueError(f'Missing {bundle}/Info.plist. Check the native test log for an interrupted run.')
            if coverage:
                export_coverage(scheme, bundle)
                continue
            raw = subprocess.check_output([
                os.environ.get('XCRUN', 'xcrun'), 'xcresulttool', 'get', 'test-results', 'summary',
                '--path', f'{scheme}-results.xcresult', '--compact',
            ], text=True, timeout=60)
            summary = json.loads(raw)
            tree = json.loads(subprocess.check_output([
                os.environ.get('XCRUN', 'xcrun'), 'xcresulttool', 'get', 'test-results', 'tests',
                '--path', f'{scheme}-results.xcresult', '--compact',
            ], text=True, timeout=60))
            report = junit(scheme, tree)
            report.write(f'{scheme}-junit.xml', encoding='utf-8', xml_declaration=True)
            summary['passedTargets'] = passed_targets(tree)
            Path(f'{scheme}-summary.json').write_text(json.dumps(summary, indent=2) + '\n')
            validate(summary)
            validate_targets(scheme, tree)
            if os.environ.get('IOS_MAX_TEST_SECONDS'):
                check_durations(report, float(os.environ['IOS_MAX_TEST_SECONDS']))
            print(f'{scheme}: {summary["passedTests"]} passed, {summary.get("skippedTests", 0)} skipped')
        except (OSError, subprocess.SubprocessError, ValueError) as error:
            print(f'::error::{scheme}: {error}')
            failed = True
    return int(failed)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit('Provide at least one test scheme')
    if sys.argv[1] == '--export-coverage':
        if len(sys.argv) < 3:
            raise SystemExit('Provide at least one test scheme')
        raise SystemExit(main(sys.argv[2:], coverage=True))
    if sys.argv[1] == '--format-coverage':
        if len(sys.argv) != 4:
            raise SystemExit('Usage: ios_test_results.py --format-coverage <json> <txt>')
        data = json.loads(Path(sys.argv[2]).read_text())
        Path(sys.argv[3]).write_text(format_coverage_report(data))
        raise SystemExit(0)
    raise SystemExit(main(sys.argv[1:]))
