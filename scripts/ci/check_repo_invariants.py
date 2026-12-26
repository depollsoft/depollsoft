#!/usr/bin/env python3
"""Verify recurring repository invariants derived from past regressions.

Each rule encodes a concrete failure class recorded in git history and docs:
- ios_spm_alignment_and_floor: shared iOS SPM packages stay aligned across
  pitchperfect and tagmaster, and FirebaseUI-iOS stays >= 16.2.0 (PR #91).
- ios_swift_debug_and_duo_rules: Debug Swift builds define DEBUG (PR #76) and
  non-test iOS app code avoids UIScreen.main outside AdBanner.swift (PR #98).
- android_auth_deps_aligned: play-services-auth and firebase-ui-auth versions
  stay aligned across Android/PitchPerfect and Android/TagMaster (PR #67).
- docs_guidance_freshness: active agent docs match current CI runners and
  reference the repo invariant and evaluation scripts (PR #92-#94, #98).
"""
import argparse
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]

FIREBASEUI_FLOOR = (16, 2, 0)
SHARED_IOS_PACKAGES = ('firebase-ios-sdk', 'FirebaseUI-iOS')
SHARED_ANDROID_AUTH_DEPS = (
    'com.firebaseui:firebase-ui-auth',
    'com.google.android.gms:play-services-auth',
)
UISCREEN_MAIN_ALLOWED = {'iOS/pitchperfect/pitchperfect/AdBanner.swift'}


def _parse_version(text):
    parts = [int(part) for part in re.findall(r'\d+', text)]
    while len(parts) < 3:
        parts.append(0)
    return tuple(parts[:3])


def _parse_pbxproj_spm(pbxproj_path):
    text = pbxproj_path.read_text()
    block_re = re.compile(
        r'/\* XCRemoteSwiftPackageReference "([^"]+)" \*/ = \{([^}]+requirement = \{([^}]+)\}[^}]*)\};',
        re.DOTALL,
    )
    packages = {}
    for match in block_re.finditer(text):
        name, _body, req_body = match.groups()
        kind = re.search(r'kind\s*=\s*([^;\s]+);', req_body)
        minimum = re.search(r'minimumVersion\s*=\s*([^;\s]+);', req_body)
        revision = re.search(r'revision\s*=\s*([^;\s]+);', req_body)
        exact = re.search(r'version\s*=\s*([^;\s]+);', req_body)
        packages[name] = {
            'kind': kind.group(1) if kind else '',
            'minimumVersion': minimum.group(1) if minimum else '',
            'revision': revision.group(1) if revision else '',
            'version': exact.group(1) if exact else '',
        }
    return packages


def _check_ios_spm_alignment_and_floor(root):
    errors = []
    pp_path = root / 'iOS/pitchperfect/pitchperfect.xcodeproj/project.pbxproj'
    tm_path = root / 'iOS/tagmaster/tagmaster.xcodeproj/project.pbxproj'
    resolved_path = root / 'iOS/iOS.xcworkspace/xcshareddata/swiftpm/Package.resolved'
    for path in (pp_path, tm_path, resolved_path):
        if not path.is_file():
            errors.append(f'missing expected file: {path.relative_to(root)}')
    if errors:
        return errors

    pp_pkgs = _parse_pbxproj_spm(pp_path)
    tm_pkgs = _parse_pbxproj_spm(tm_path)

    for pkg in SHARED_IOS_PACKAGES:
        if pkg not in pp_pkgs:
            errors.append(f'pitchperfect.xcodeproj missing SPM package {pkg}')
        if pkg not in tm_pkgs:
            errors.append(f'tagmaster.xcodeproj missing SPM package {pkg}')
        if pkg in pp_pkgs and pkg in tm_pkgs and pp_pkgs[pkg] != tm_pkgs[pkg]:
            errors.append(
                f'SPM package {pkg} requirement diverged: '
                f'pitchperfect={pp_pkgs[pkg]} vs tagmaster={tm_pkgs[pkg]}'
            )

    for label, pkgs in (('pitchperfect', pp_pkgs), ('tagmaster', tm_pkgs)):
        fbui = pkgs.get('FirebaseUI-iOS')
        if fbui:
            ver_str = fbui.get('minimumVersion') or fbui.get('version')
            if not ver_str or _parse_version(ver_str) < FIREBASEUI_FLOOR:
                errors.append(
                    f'{label}: FirebaseUI-iOS requirement {ver_str!r} is below 16.2.0 '
                    '(Mac sign-in picker crash floor, firebase/FirebaseUI-iOS#1397)'
                )

    resolved = json.loads(resolved_path.read_text())
    fbui_pin = next((p for p in resolved.get('pins', []) if p.get('identity') == 'firebaseui-ios'), None)
    if not fbui_pin:
        errors.append('Package.resolved missing firebaseui-ios pin')
    else:
        resolved_ver = fbui_pin.get('state', {}).get('version', '')
        if not resolved_ver or _parse_version(resolved_ver) < FIREBASEUI_FLOOR:
            errors.append(
                f'Package.resolved firebaseui-ios version {resolved_ver!r} is below 16.2.0'
            )
    return errors


def _strip_line_comments(text):
    return '\n'.join(re.sub(r'//.*', '', line) for line in text.splitlines())


def _check_ios_swift_debug_and_duo_rules(root):
    errors = []
    for label, rel in (
        ('pitchperfect', 'iOS/pitchperfect/pitchperfect.xcodeproj/project.pbxproj'),
        ('tagmaster', 'iOS/tagmaster/tagmaster.xcodeproj/project.pbxproj'),
    ):
        pbx = root / rel
        if not pbx.is_file():
            errors.append(f'missing {rel}')
            continue
        text = pbx.read_text()
        matches = re.findall(r'SWIFT_ACTIVE_COMPILATION_CONDITIONS\s*=\s*([^;]+);', text)
        has_debug = any(re.search(r'\bDEBUG\b', m) for m in matches)
        if not has_debug:
            errors.append(f'{label}: SWIFT_ACTIVE_COMPILATION_CONDITIONS does not define DEBUG')

    scan_dirs = (
        'iOS/pitchperfect/pitchperfect',
        'iOS/pitchperfect/pitchperfectlib',
        'iOS/tagmaster/tagmaster',
        'iOS/depolllib/depolllib',
    )
    pattern = re.compile(r'\bUIScreen\.main\b|\[\s*UIScreen\s+mainScreen\s*\]')
    for rel_dir in scan_dirs:
        directory = root / rel_dir
        if not directory.is_dir():
            continue
        for path in sorted(directory.rglob('*')):
            if path.suffix not in ('.swift', '.m', '.mm', '.h') or not path.is_file():
                continue
            rel = path.relative_to(root).as_posix()
            if rel in UISCREEN_MAIN_ALLOWED:
                continue
            code = _strip_line_comments(path.read_text(errors='replace'))
            if pattern.search(code):
                errors.append(
                    f'{rel}: uses UIScreen.main / [UIScreen mainScreen] outside allowed exception '
                    f'({", ".join(sorted(UISCREEN_MAIN_ALLOWED))})'
                )
    return errors


def _extract_gradle_deps(gradle_path):
    text = gradle_path.read_text()
    found = {}
    for artifact in SHARED_ANDROID_AUTH_DEPS:
        match = re.search(rf"['\"]{re.escape(artifact)}:([^'\"]+)['\"]", text)
        if match:
            found[artifact] = match.group(1)
    return found


def _check_android_auth_deps_aligned(root):
    errors = []
    pp_gradle = root / 'Android/PitchPerfect/build.gradle'
    tm_gradle = root / 'Android/TagMaster/build.gradle'
    for path in (pp_gradle, tm_gradle):
        if not path.is_file():
            errors.append(f'missing {path.relative_to(root)}')
    if errors:
        return errors

    pp_deps = _extract_gradle_deps(pp_gradle)
    tm_deps = _extract_gradle_deps(tm_gradle)
    for artifact in SHARED_ANDROID_AUTH_DEPS:
        if artifact not in pp_deps:
            errors.append(f'Android/PitchPerfect/build.gradle missing {artifact}')
        if artifact not in tm_deps:
            errors.append(f'Android/TagMaster/build.gradle missing {artifact}')
        if artifact in pp_deps and artifact in tm_deps and pp_deps[artifact] != tm_deps[artifact]:
            errors.append(
                f'{artifact} version diverged: PitchPerfect={pp_deps[artifact]} vs TagMaster={tm_deps[artifact]}'
            )
    return errors


def _check_docs_guidance_freshness(root):
    errors = []
    doc_files = []
    agents = root / 'AGENTS.md'
    if agents.is_file():
        doc_files.append(agents)
    else:
        errors.append('missing AGENTS.md')
    docs_dir = root / 'docs'
    if docs_dir.is_dir():
        doc_files.extend(sorted(docs_dir.glob('*.md')))
    skills_dir = root / '.agents/skills'
    if skills_dir.is_dir():
        doc_files.extend(sorted(skills_dir.rglob('SKILL.md')))

    for path in doc_files:
        rel = path.relative_to(root).as_posix()
        text = path.read_text()
        if re.search(r'`macos-latest`', text):
            errors.append(f'{rel}: references stale `macos-latest` runner instead of `xcode-27`')
        if re.search(r'\b(CLAUDE\.md|GEMINI\.md)\b', text):
            errors.append(f'{rel}: references removed agent guide CLAUDE.md/GEMINI.md')

    if agents.is_file():
        agents_text = agents.read_text()
        for tool in ('scripts/ci/check_repo_invariants.py', 'scripts/evals/run_evals.py'):
            if tool not in agents_text:
                errors.append(f'AGENTS.md does not document {tool}')
    return errors


RULES = {
    'ios_spm_alignment_and_floor': (
        _check_ios_spm_alignment_and_floor,
        [
            'iOS/pitchperfect/pitchperfect.xcodeproj/project.pbxproj',
            'iOS/tagmaster/tagmaster.xcodeproj/project.pbxproj',
            'iOS/iOS.xcworkspace/xcshareddata/swiftpm/Package.resolved',
        ],
    ),
    'ios_swift_debug_and_duo_rules': (
        _check_ios_swift_debug_and_duo_rules,
        [
            'iOS/pitchperfect/pitchperfect.xcodeproj/project.pbxproj',
            'iOS/tagmaster/tagmaster.xcodeproj/project.pbxproj',
            'iOS/pitchperfect/pitchperfect',
            'iOS/pitchperfect/pitchperfectlib',
            'iOS/tagmaster/tagmaster',
            'iOS/depolllib/depolllib',
        ],
    ),
    'android_auth_deps_aligned': (
        _check_android_auth_deps_aligned,
        [
            'Android/PitchPerfect/build.gradle',
            'Android/TagMaster/build.gradle',
        ],
    ),
    'docs_guidance_freshness': (
        _check_docs_guidance_freshness,
        [
            'AGENTS.md',
            'docs',
            '.agents/skills',
        ],
    ),
}


def rule_paths(rule):
    return list(RULES[rule][1])


def check_rule(rule, root=ROOT):
    return RULES[rule][0](Path(root))


def check_all(root=ROOT, selected=None):
    names = list(selected) if selected else list(RULES)
    return {name: check_rule(name, root=root) for name in names}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--rule', action='append', choices=list(RULES), dest='rules')
    parser.add_argument('--json', action='store_true', dest='as_json')
    args = parser.parse_args(argv)

    results = check_all(root=args.root, selected=args.rules)
    failed = {name: errs for name, errs in results.items() if errs}
    if args.as_json:
        print(json.dumps({'ok': not failed, 'results': results}, indent=2))
    else:
        for name, errs in results.items():
            if errs:
                print(f'[FAIL] {name}')
                for err in errs:
                    print(f'  - {err}')
            else:
                print(f'[PASS] {name}')
    return 1 if failed else 0


if __name__ == '__main__':
    raise SystemExit(main())
