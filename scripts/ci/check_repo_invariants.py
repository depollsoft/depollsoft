#!/usr/bin/env python3
"""Opt-in checks for recurring regressions in the mobile projects and runner docs."""
import argparse
import json
from pathlib import Path, PureWindowsPath
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
PROJECTS = tuple(f'iOS/{app}/{app}.xcodeproj/project.pbxproj' for app in ('pitchperfect', 'tagmaster'))
RESOLVED = 'iOS/iOS.xcworkspace/xcshareddata/swiftpm/Package.resolved'
GRADLE = ('Android/PitchPerfect/build.gradle', 'Android/TagMaster/build.gradle')
WORKFLOW = '.github/workflows/ios-app-tests.yml'
GUIDE = 'docs/public-repository.md'


def compare(dependencies, required):
    first, second = dependencies
    errors = []
    for name in required:
        for path, packages in dependencies.items():
            if name not in packages:
                errors.append(f'{path}: missing {name}')
        if dependencies[first].get(name) != dependencies[second].get(name):
            errors.append(f'{name} differs between {first} and {second}')
    return errors


def spm(files):
    packages = {}
    for path in PROJECTS:
        requirements = re.findall(
            r'XCRemoteSwiftPackageReference "([^"]+)" \*/\s*=\s*\{[^{}]*requirement\s*=\s*\{([^}]+)',
            files[path])
        packages[path] = {name: dict(re.findall(r'(\w+)\s*=\s*"?([^";\s]+)"?;', body))
                          for name, body in requirements}
    errors = compare(packages, ('firebase-ios-sdk', 'FirebaseUI-iOS'))
    versions = {}
    for path, deps in packages.items():
        ui = deps.get('FirebaseUI-iOS', {})
        versions[path] = ui.get('minimumVersion', ui.get('version', ''))
    pins = json.loads(files[RESOLVED])['pins']
    versions[RESOLVED] = next((p['state'].get('version', '') for p in pins if p['identity'] == 'firebaseui-ios'), '')
    # firebase/FirebaseUI-iOS#1397 crashes the sign-in picker on Mac below this floor.
    for path, value in versions.items():
        if not re.fullmatch(r'\d+\.\d+\.\d+', value) or tuple(map(int, value.split('.'))) < (16, 2, 0):
            errors.append(f'{path}: FirebaseUI-iOS must be at least 16.2.0, found {value!r}')
    return errors


def app_has_debug(text, app):
    # Follow the two configuration lists in Xcode's multiline object records.
    records = re.findall(
        r'(?ms)^([ \t]+)(\w+)[^=\n]*=\s*\{\s*'
        r'(isa = (?:PBXProject|PBXNativeTarget|XCConfigurationList|XCBuildConfiguration);.*?)^\1\};',
        text)
    objects = {key: body for _, key, body in records}
    conditions = {}
    for body in objects.values():
        if body.startswith('isa = PBXProject;'):
            owner = 'project'
        elif body.startswith('isa = PBXNativeTarget;') and re.search(rf'\bname = "?{re.escape(app)}"?;', body):
            owner = 'app'
        else:
            continue
        listing = re.search(r'buildConfigurationList = (\w+)', body)
        debug = listing and re.search(r'(\w+) /\* Debug \*/', objects.get(listing[1], ''))
        if not debug or debug[1] not in objects:
            return False
        setting = re.search(r'\bSWIFT_ACTIVE_COMPILATION_CONDITIONS\s*=\s*([^;]*);', objects[debug[1]])
        conditions[owner] = setting[1] if setting else '$(inherited)'

    # A target setting replaces the project setting unless it inherits explicitly.
    if 'app' not in conditions or 'project' not in conditions:
        return False
    flags = conditions['app'].replace('${inherited}', '$(inherited)')
    flags = flags.replace('$(inherited)', conditions['project'])
    return 'DEBUG' in re.split(r'[\s",]+', flags.strip().strip('()'))


def swift(files):
    errors = []
    for path in PROJECTS:
        if not app_has_debug(files[path], Path(path).parent.stem):
            errors.append(f'{path}: application Debug is missing the Swift DEBUG condition')
    for path, text in files.items():
        if path in PROJECTS or path == 'iOS/pitchperfect/pitchperfect/AdBanner.swift':
            continue
        if path.startswith('iOS/shared/') and 'import XCTest' in text:
            continue
        code = re.sub(r'//[^\n]*|/\*.*?\*/', '', text, flags=re.S)
        if re.search(r'\bUIScreen\.main\b|\[\s*UIScreen\s+mainScreen\s*\]', code):
            errors.append(f'{path}: use window geometry instead of UIScreen.main')
    return errors


def android_auth(files):
    artifact = re.compile(r"""(?m)^\s*implementation\s*\(?['"]([^:'"]+:[^:'"]+):([^'"]+)['"]""")
    # Keep quoted coordinates and paths intact, including glob patterns containing /*.
    tokens = re.compile(r"""('(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/""", re.S)
    dependencies = {}
    for path in GRADLE:
        active = tokens.sub(lambda match: match[1] or ' ', files[path])
        dependencies[path] = dict(artifact.findall(active))
    return compare(dependencies,
                   ('com.firebaseui:firebase-ui-auth', 'com.google.android.gms:play-services-auth'))


def runner_docs(files):
    runner = re.search(r'iOS builds, tests and screenshots use\s+`([\w.-]+)`', files[GUIDE])
    jobs = re.findall(r'(?m)^[ \t]+runs-on:[ \t]*([^\n#]*)', files[WORKFLOW])
    if not runner or not jobs or any(job.strip().strip('"\'') != runner[1] for job in jobs):
        return [f'{GUIDE}: check the documented iOS build runner against {WORKFLOW} ({jobs})']
    return []


RULES = {
    'ios_spm_alignment_and_floor': (spm, (*PROJECTS, RESOLVED)),
    'ios_swift_debug_and_duo_rules': (swift, PROJECTS),
    'android_auth_deps_aligned': (android_auth, GRADLE),
    'docs_guidance_freshness': (runner_docs, (WORKFLOW, GUIDE)),
}


def checked_path(root, name):
    path = Path(name)
    if (not path.parts or path.anchor or PureWindowsPath(name).anchor or '\\' in name
            or any(part == '..' or part.lower() == '.git' for part in path.parts)):
        raise ValueError(f'Invalid relative path: {name!r}')
    target = root
    for part in path.parts:
        target /= part
        if target.is_symlink():
            raise ValueError(f'Symlink in path: {name!r}')
    return target


def sources(root):
    # Ask Git for source paths so ignored build trees never enter the scan.
    paths = subprocess.check_output(
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', 'iOS'],
        cwd=root, text=True)
    for name in paths.split('\0'):
        path = Path(name)
        if path.suffix in {'.swift', '.m', '.mm', '.h'} and not any(p.endswith('Tests') for p in path.parts):
            yield name


def inputs(rule, root=ROOT):
    check, paths = RULES[rule]
    files = {name: checked_path(root, name).read_text() for name in paths}
    if check is swift:
        for name in sources(root):
            path = checked_path(root, name)
            if path.is_file():  # git ls-files includes unstaged deletions
                files[name] = path.read_text()
    return files


def check_rule(rule, root=ROOT):
    try:
        return RULES[rule][0](inputs(rule, root))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        return [str(error)]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=ROOT)
    parser.add_argument('--rule', action='append', choices=RULES, dest='rules')
    parser.add_argument('--json', action='store_true', dest='as_json')
    args = parser.parse_args(argv)
    results = {name: check_rule(name, args.root) for name in args.rules or RULES}
    failed = any(results.values())
    if args.as_json:
        print(json.dumps({'ok': not failed, 'results': results}, indent=2))
    else:
        for name, errors in results.items():
            print('[FAIL]' if errors else '[PASS]', name)
            for error in errors:
                print(f'  - {error}')
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
