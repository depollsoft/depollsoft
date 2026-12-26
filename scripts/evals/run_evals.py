#!/usr/bin/env python3
"""Run opt-in regression cases from cases.json. Use the release Python environment."""
import argparse
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import re
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CASES = Path(__file__).with_name('cases.json')
sys.path.insert(0, str(ROOT / 'scripts/ci'))
sys.path.insert(0, str(ROOT / 'scripts/release'))

import check_repo_invariants as invariants
import release
from tests.test_release import GitFixture, plan


class AndroidChangelog(unittest.TestCase):
    def runTest(self):
        p = self.params
        app, old, new = p['app'], p['old_version'], p['new_version']
        config = release.APPS[app]['android_changelog']
        with tempfile.TemporaryDirectory() as folder, patch.object(release, 'ROOT', Path(folder)), \
                patch.object(release, 'listing'):
            xml = invariants.checked_path(release.ROOT, p['xml_relpath'])
            self.assertEqual(p['xml_relpath'], config['file'])
            self.assertEqual(p['version_key'], config['version_key'])
            xml.parent.mkdir(parents=True)
            release.write_json(release.plan_path(app), plan(app, {'android': {'version': new, 'build': p['build']}}))

            def write(displayed, entries):
                headings = ''.join(f'<h5>Version {v}</h5>' for v in entries)
                xml.write_text(f'<resources><string name="{p["version_key"]}">{displayed}</string>'
                               f'<string name="Changelog"><![CDATA[{headings}]]></string></resources>')

            write(old, [old])
            with self.assertRaisesRegex(ValueError, p['version_key']):
                release.validate_all()
            write(new, [old])
            with self.assertRaisesRegex(ValueError, 'newest Changelog entry'):
                release.validate_all()
            write(new, [new, old])
            release.validate_all()


class ReleaseEvidence(GitFixture, unittest.TestCase):
    def runTest(self):
        p = self.params
        owner = p['app']
        self.assertIn(owner, release.APPS)
        paths = p['shared_files'] + p['tracked_files']
        self.assertTrue(paths)
        for name in paths:
            target = invariants.checked_path(self.root, name)
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text('change')
            self.git('--literal-pathspecs', 'add', '--', name)
            self.git('commit', '-qm', f'change {name}')
        notes = self.root / 'notes.txt'
        notes.write_text('Updated shared iOS code and app assets.')
        for app, config in release.APPS.items():
            self.assertFalse(set(p['retired_paths']).intersection(release.SHARED + config['paths']))
            major = release.version(config['baseline']['ios'])[0] + 1
            args = SimpleNamespace(app=app, ios_version=f'{major}.0.0', android_version=None,
                                   build=1, notes=notes, since=self.base, ios_since=None)
            with patch.object(release, 'listing'):
                release.prepare(args)
            changes = release.plan_path(app).with_name('changes.md').read_text()
            for name in paths:
                self.assertEqual(f'change {name}' in changes, app == owner or name in p['shared_files'], name)


def check_invariant(params):
    rule = params['rule']
    check, _ = invariants.RULES[rule]
    files = invariants.inputs(rule)
    errors = check(files)
    if errors:
        raise AssertionError('; '.join(errors))
    mutations = params.get('mutations', [])
    for mutation in mutations:
        # Only replace the text of an existing input. Never write back to the checkout.
        name = mutation['file']
        text = files[name]
        if 'append' in mutation:
            modified = text + mutation['append']
        else:
            modified = re.sub(mutation['pattern'], mutation['replacement'], text, count=1)
        errors = check({**files, name: modified})
        if not any(mutation['expect'] in error for error in errors):
            raise AssertionError(f'{name}: expected {mutation["expect"]!r}, got {errors}')
    return f'{rule} passed' + (f', caught {len(mutations)} mutations' if mutations else '')


def run_case(case):
    kind, params = case['kind'], case['params']
    if kind == 'repo_invariant':
        return check_invariant(params)
    if kind == 'unittest':
        names = params['tests']
        if not names or not all(re.fullmatch(r'test_\w+\.\w+Tests\.test_\w+', name) for name in names):
            raise ValueError('Expected release test names of the form test_module.ClassTests.test_method')
        suite = unittest.defaultTestLoader.loadTestsFromNames(['tests.' + name for name in names])
    else:
        suite = {'release_android_changelog_sync': AndroidChangelog,
                 'release_evidence_paths': ReleaseEvidence}[kind]()
        suite.params = params
    result = unittest.TestResult()
    with redirect_stdout(io.StringIO()):
        suite.run(result)
    if not result.wasSuccessful() or result.skipped or not result.testsRun:
        issues = result.errors + result.failures + result.skipped
        raise AssertionError('\n'.join(f'{test}: {detail}' for test, detail in issues) or 'No successful tests')
    return '1 test passed' if result.testsRun == 1 else f'{result.testsRun} tests passed'


def run_suite(cases_path=DEFAULT_CASES, *, selected_ids=None, category=None):
    path = Path(cases_path)
    cases = json.loads(path.read_text())['cases']
    if category is not None:
        cases = [c for c in cases if c['category'] == category]
    if selected_ids is not None:
        missing = set(selected_ids) - {c['id'] for c in cases}
        if missing:
            raise ValueError(f'Unknown case(s) in selection: {sorted(missing)}')
        cases = [c for c in cases if c['id'] in selected_ids]
    if not cases:
        raise ValueError('No cases selected')

    results = []
    suite_start = time.monotonic()
    for case in cases:
        start = time.monotonic()
        try:
            detail = run_case(case)
            status = 'pass'
        except Exception as exc:
            status = 'fail'
            detail = f'{type(exc).__name__}: {exc}'
        results.append({
            'id': case['id'],
            'category': case['category'],
            'severity': case['severity'],
            'status': status,
            'duration_ms': round((time.monotonic() - start) * 1000, 1),
            'detail': detail,
        })
    passed = sum(1 for r in results if r['status'] == 'pass')
    return {
        'schema': 1,
        'cases_file': str(path.relative_to(ROOT) if path.is_relative_to(ROOT) else path),
        'total': len(results),
        'passed': passed,
        'failed': len(results) - passed,
        'pass_rate': round(passed / len(results), 4),
        'duration_ms': round((time.monotonic() - suite_start) * 1000, 1),
        'results': results,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--cases', type=Path, default=DEFAULT_CASES)
    parser.add_argument('--case', action='append', dest='selected_ids', help='run only the named case id(s)')
    parser.add_argument('--category', help='run only cases in this category')
    parser.add_argument('--out', type=Path, help='write JSON results to this path (use scratch outside git)')
    args = parser.parse_args(argv)

    try:
        summary = run_suite(args.cases, selected_ids=args.selected_ids, category=args.category)
    except (ValueError, KeyError, TypeError, OSError) as error:
        parser.error(str(error))
    for row in summary['results']:
        mark = 'PASS' if row['status'] == 'pass' else 'FAIL'
        print(f'[{mark}] ({row["severity"]:6s}) {row["id"]} ({row["duration_ms"]} ms): {row["detail"]}')
    print(f'\nSummary: {summary["passed"]}/{summary["total"]} passed '
          f'({summary["pass_rate"] * 100:.1f}%) in {summary["duration_ms"]} ms')
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(summary, indent=2) + '\n')
    return 0 if summary['failed'] == 0 else 1


if __name__ == '__main__':
    raise SystemExit(main())
