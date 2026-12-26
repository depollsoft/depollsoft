#!/usr/bin/env python3
"""Run repeatable, editable project-level evaluations from scripts/evals/cases.json.

Each evaluation exercises the repository's real tools and invariants against
deterministic fixtures (never mutating the working tree) or the live checkout.
Pass --out <path> outside the repository to save machine-readable results.
"""
import argparse
from contextlib import redirect_stdout
import importlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
DEFAULT_CASES = Path(__file__).with_name('cases.json')

sys.path.insert(0, str(ROOT / 'scripts/ci'))
sys.path.insert(0, str(ROOT / 'scripts/release'))


class EvalFailure(AssertionError):
    pass


def _run_capture_ios_runtime(params):
    import capture
    with patch.dict(os.environ, {'IOS_SIMULATOR_VERSION': ''}):
        actual = capture.ios_runtime(params['sdk'], params['runtimes'])
    expected = params['expected_runtime']
    if actual != expected:
        raise EvalFailure(f'capture.ios_runtime({params["sdk"]!r}) returned {actual!r}, expected {expected!r}')
    return f'selected {actual}'


def _run_ios_simulator_selection(params):
    import ios_simulator
    devices_json = json.dumps({'devices': params['devices']})
    runtimes_json = json.dumps({'runtimes': params['runtimes']})

    # Default selection (no version/device pin) must avoid Duo-only runtime.
    with patch.dict(os.environ, {'IOS_SIMULATOR_VERSION': '', 'IOS_SIMULATOR_DEVICE': ''}), \
            patch('ios_simulator.subprocess.check_output',
                  side_effect=[params['sdk'], devices_json, runtimes_json]):
        runtime, _build, model, _ = ios_simulator.resolve_runtime_and_model()
    if runtime != params['expected_default_runtime'] or model != params['expected_default_model']:
        raise EvalFailure(
            f'default resolve_runtime_and_model() returned ({runtime!r}, {model!r}), '
            f'expected ({params["expected_default_runtime"]!r}, {params["expected_default_model"]!r})'
        )

    # Also verify main() avoids Duo when creating a local simulator.
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / 'github_output'
        with patch.dict(os.environ, {
            'IOS_SIMULATOR_VERSION': '',
            'IOS_SIMULATOR_DEVICE': '',
            'RUNNER_ENVIRONMENT': '',
            'GITHUB_OUTPUT': str(out),
        }), patch('ios_simulator.subprocess.check_output', side_effect=[params['sdk'], devices_json]), \
                patch('ios_simulator.owner_identity', return_value={'pid': 1}), \
                patch('ios_simulator.create', return_value='new-sim') as create:
            ios_simulator.main()
        created_model, created_runtime = create.call_args.args[1:3]
        if created_runtime != params['expected_default_runtime'] or created_model != params['expected_default_model']:
            raise EvalFailure(
                f'default main() created ({created_runtime!r}, {created_model!r}), '
                f'expected ({params["expected_default_runtime"]!r}, {params["expected_default_model"]!r})'
            )

    # Explicit Duo device request must still find the Duo runtime.
    with patch.dict(os.environ, {
        'IOS_SIMULATOR_VERSION': '',
        'IOS_SIMULATOR_DEVICE': params['explicit_duo_model'],
    }), patch('ios_simulator.subprocess.check_output',
              side_effect=[params['sdk'], devices_json, runtimes_json]):
        duo_runtime, _build, duo_model, _ = ios_simulator.resolve_runtime_and_model()
    if duo_runtime != params['expected_explicit_runtime'] or duo_model != params['explicit_duo_model']:
        raise EvalFailure(
            f'explicit Duo request returned ({duo_runtime!r}, {duo_model!r}), '
            f'expected ({params["expected_explicit_runtime"]!r}, {params["explicit_duo_model"]!r})'
        )
    return f'default={runtime.rsplit(".", 1)[-1]}/{model.rsplit(".", 1)[-1]}, explicit_duo={duo_runtime.rsplit(".", 1)[-1]}'


def _run_release_android_changelog_sync(params):
    import release
    app = params['app']
    old_ver = params['old_version']
    new_ver = params['new_version']
    key = params['version_key']

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name in release.APPS:
            (root / 'store' / name).mkdir(parents=True)
            (root / 'store' / name / 'listing.json').write_text(
                (ROOT / 'store' / name / 'listing.json').read_text()
            )
        (root / 'releases' / app).mkdir(parents=True)
        plan = {
            'schema': 1,
            'app': app,
            'platforms': {'android': {'version': new_ver, 'build': params['build']}},
            'notes': 'Fixes an audio issue on Android.',
            'since': {'android': 'a' * 40},
        }
        (root / 'releases' / app / 'release.json').write_text(json.dumps(plan))
        xml_path = root / params['xml_relpath']
        xml_path.parent.mkdir(parents=True)

        # 1) Stale displayed version AND missing top Changelog entry must fail.
        stale_xml = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<resources>\n'
            f'    <string name="{key}">{old_ver}</string>\n'
            '    <string name="Changelog"><![CDATA[Changes:\n'
            f'        <p><h5>Version {old_ver}</h5>- Old entry.<br /></p>\n'
            '    ]]></string>\n'
            '</resources>\n'
        )
        xml_path.write_text(stale_xml)
        with patch.object(release, 'ROOT', root):
            try:
                release.validate_all() if hasattr(release, 'validate_all') else _legacy_validate(release)
            except ValueError:
                pass
            else:
                raise EvalFailure(f'release validation accepted stale {key}={old_ver} for plan {new_ver}')

        # 2) Updated displayed version without prepended Changelog entry must fail.
        missing_entry_xml = stale_xml.replace(f'>{old_ver}<', f'>{new_ver}<', 1)
        xml_path.write_text(missing_entry_xml)
        with patch.object(release, 'ROOT', root):
            try:
                release.validate_all() if hasattr(release, 'validate_all') else _legacy_validate(release)
            except ValueError:
                pass
            else:
                raise EvalFailure(f'release validation accepted missing <h5>Version {new_ver}</h5> entry in Changelog')

        # 3) Matching displayed version + prepended entry + preserved old entry must pass.
        synced_xml = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<resources>\n'
            f'    <string name="{key}">{new_ver}</string>\n'
            '    <string name="Changelog"><![CDATA[Changes:\n'
            f'        <p><h5>Version {new_ver}</h5>- New entry.<br /></p>\n'
            f'        <p><h5>Version {old_ver}</h5>- Old entry.<br /></p>\n'
            '    ]]></string>\n'
            '</resources>\n'
        )
        xml_path.write_text(synced_xml)
        with patch.object(release, 'ROOT', root):
            if hasattr(release, 'validate_all'):
                release.validate_all()
            else:
                _legacy_validate(release)
    return 'rejected stale version and missing entry; accepted synced changelog'


def _legacy_validate(release_mod):
    for app in release_mod.APPS:
        release_mod.listing(app)
        if release_mod.plan_path(app).exists():
            release_mod.validate_plan(app, json.loads(release_mod.plan_path(app).read_text()))


def _run_release_evidence_paths(params):
    import release
    app = params['app']

    # Check configured paths exist and contain no retired entries.
    retired_present = [p for p in params['retired_paths'] if p in release.SHARED or p in release.APPS[app]['paths']]
    if retired_present:
        raise EvalFailure(f'retired path(s) still configured in release evidence: {", ".join(retired_present)}')

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        def git(*args):
            return subprocess.check_output(['git', *args], cwd=root, text=True).strip()
        git('init', '-q')
        git('config', 'user.name', 'Eval')
        git('config', 'user.email', 'eval@example.invalid')
        (root / 'README.md').write_text('base\n')
        git('add', '.')
        git('commit', '-qm', 'base')
        base_sha = git('rev-parse', 'HEAD')

        messages = []
        for idx, relpath in enumerate(params['tracked_files'], 1):
            target = root / relpath
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(f'change {idx}\n')
            msg = f'eval commit touching {relpath}'
            messages.append(msg)
            git('add', '.')
            git('commit', '-qm', msg)

        notes = root / 'notes.txt'
        notes.write_text('Updated shared iOS and Pitch Perfect assets.')
        args = SimpleNamespace(
            app=app, ios_version='3.9.9', android_version='5.9.9',
            build=1800000000, notes=str(notes), since=base_sha,
            ios_since=None, android_since=None,
        )
        with patch.object(release, 'ROOT', root), patch.object(release, 'listing', return_value={}):
            release.prepare(args)
        changes_text = (root / 'releases' / app / 'changes.md').read_text()
        missing = [msg for msg in messages if msg not in changes_text]
        if missing:
            raise EvalFailure(f'changes.md omitted commits: {missing}')
    return f'captured {len(messages)} shared/app commits and no retired paths'


def _run_release_wear_notes_validation(params):
    import release
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        for name in release.APPS:
            (root / 'store' / name).mkdir(parents=True)
            (root / 'store' / name / 'listing.json').write_text(
                (ROOT / 'store' / name / 'listing.json').read_text()
            )
        for raw_note in params['invalid_notes']:
            note = 'a' * 501 if raw_note == 'x501' else raw_note
            apps_copy = json.loads(json.dumps(release.APPS))
            apps_copy['pitchperfect']['wear']['notes'] = note
            with patch.object(release, 'ROOT', root), patch.object(release, 'APPS', apps_copy):
                try:
                    if hasattr(release, 'validate_all'):
                        release.validate_all()
                    else:
                        _legacy_validate(release)
                except ValueError:
                    continue
                raise EvalFailure(f'release validation accepted invalid wear.notes ({len(note)} chars: {note[:30]!r})')
    return f'rejected {len(params["invalid_notes"])} invalid wear.notes fixtures'


def _run_review_offline_import(params):
    code = f"""
import importlib.abc, sys
class BlockCertifi(importlib.abc.MetaPathFinder):
    def find_spec(self, fullname, path, target=None):
        if fullname == 'certifi' or fullname.startswith('certifi.'):
            raise ModuleNotFoundError("No module named 'certifi'")
        return None
sys.meta_path.insert(0, BlockCertifi())
sys.path.insert(0, {str(ROOT / 'scripts/release')!r})
import review
parser = review.PlayScreenshots()
parser.feed({params['sample_html']!r})
assert parser.urls == {params['expected_urls']!r}, parser.urls
print('OK')
"""
    result = subprocess.run([sys.executable, '-c', code], capture_output=True, text=True, timeout=30)
    if result.returncode != 0 or 'OK' not in result.stdout:
        detail = (result.stderr or result.stdout).strip().splitlines()[-1] if (result.stderr or result.stdout).strip() else f'exit {result.returncode}'
        raise EvalFailure(f'offline review import failed without certifi: {detail}')
    return 'imported review.py and parsed Play HTML without certifi'


def _run_sensitive_files_policy(params):
    import check_sensitive_files
    missed = [p for p in params['must_block'] if not check_sensitive_files.forbidden(p)]
    false_pos = [p for p in params['must_allow'] if check_sensitive_files.forbidden(p)]
    errors = []
    if missed:
        errors.append(f'failed to block: {", ".join(missed)}')
    if false_pos:
        errors.append(f'falsely blocked: {", ".join(false_pos)}')
    if errors:
        raise EvalFailure('; '.join(errors))
    return f'blocked {len(params["must_block"])}/{len(params["must_block"])}, allowed {len(params["must_allow"])}/{len(params["must_allow"])}'


def _load_invariant_checker():
    script = ROOT / 'scripts/ci/check_repo_invariants.py'
    if not script.is_file():
        raise EvalFailure('tool missing: scripts/ci/check_repo_invariants.py')
    return importlib.import_module('check_repo_invariants')


def _run_repo_invariant_live(params):
    checker = _load_invariant_checker()
    errors = checker.check_rule(params['rule'], ROOT)
    if errors:
        raise EvalFailure('; '.join(errors))
    return f'rule {params["rule"]} passed on live repo'


def _copy_subset(src_root, dst_root, relpaths):
    for rel in relpaths:
        src = src_root / rel
        dst = dst_root / rel
        if src.is_dir():
            shutil.copytree(src, dst)
        elif src.is_file():
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)


def _run_repo_invariant_with_mutations(params):
    checker = _load_invariant_checker()
    rule = params['rule']

    # 1) Live repo must pass.
    live_errors = checker.check_rule(rule, ROOT)
    if live_errors:
        raise EvalFailure(f'live repo failed {rule}: ' + '; '.join(live_errors))

    # 2) Each deterministic mutated fixture must be caught.
    subset = checker.rule_paths(rule)
    caught = 0
    for mutation in params['mutations']:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            _copy_subset(ROOT, root, subset)
            target = root / mutation['file']
            text = target.read_text()
            if 'replace_from' in mutation:
                if mutation['replace_from'] not in text:
                    raise EvalFailure(f'mutation {mutation["name"]} target text not found in {mutation["file"]}')
                text = text.replace(mutation['replace_from'], mutation['replace_to'], 1)
            if 'append' in mutation:
                text = text + mutation['append']
            target.write_text(text)
            errors = checker.check_rule(rule, root)
            if not errors:
                raise EvalFailure(f'mutation {mutation["name"]} was NOT caught by rule {rule}')
            caught += 1
    return f'live repo passed; caught {caught}/{len(params["mutations"])} mutated regressions'


def _run_changed_apps_boundaries(params):
    import changed_apps
    for check in params['checks']:
        actual = changed_apps.select(check['paths'])
        if actual != check['expected']:
            raise EvalFailure(f'select({check["paths"]!r}) = {actual!r}, expected {check["expected"]!r}')
    # Verify 300-file compare fallback.
    listing = '\n'.join(f'api/file{i}' for i in range(changed_apps.COMPARE_FILE_LIMIT)) + '\n'
    with patch.object(changed_apps, 'gh', return_value=listing):
        if changed_apps.changed_files('push', {'before': 'a' * 40, 'after': 'b' * 40}, 'o/r') is not None:
            raise EvalFailure('300-file push compare did not fall back to selecting everything')
    return f'verified {len(params["checks"])} prefix boundaries + 300-file fallback'


RUNNERS = {
    'capture_ios_runtime': _run_capture_ios_runtime,
    'ios_simulator_selection': _run_ios_simulator_selection,
    'release_android_changelog_sync': _run_release_android_changelog_sync,
    'release_evidence_paths': _run_release_evidence_paths,
    'release_wear_notes_validation': _run_release_wear_notes_validation,
    'review_offline_import': _run_review_offline_import,
    'sensitive_files_policy': _run_sensitive_files_policy,
    'repo_invariant_live': _run_repo_invariant_live,
    'repo_invariant_with_mutations': _run_repo_invariant_with_mutations,
    'changed_apps_boundaries': _run_changed_apps_boundaries,
}


def run_suite(cases_path=DEFAULT_CASES, *, selected_ids=None, category=None):
    data = json.loads(Path(cases_path).read_text())
    cases = data['cases']
    if selected_ids:
        wanted = set(selected_ids)
        cases = [c for c in cases if c['id'] in wanted]
    if category:
        cases = [c for c in cases if c['category'] == category]

    results = []
    suite_start = time.monotonic()
    for case in cases:
        start = time.monotonic()
        runner = RUNNERS.get(case['kind'])
        if runner is None:
            status = 'fail'
            detail = f'unknown eval kind: {case["kind"]}'
        else:
            try:
                with redirect_stdout(io.StringIO()):
                    detail = runner(case['params'])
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
        'cases_file': str(Path(cases_path).relative_to(ROOT)) if Path(cases_path).is_relative_to(ROOT) else str(cases_path),
        'total': len(results),
        'passed': passed,
        'failed': len(results) - passed,
        'pass_rate': round(passed / len(results), 4) if results else 1.0,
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

    summary = run_suite(args.cases, selected_ids=args.selected_ids, category=args.category)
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
