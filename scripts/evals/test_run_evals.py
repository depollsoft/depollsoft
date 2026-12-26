"""Runner tests use scratch fixtures only. Run with unittest discover -s scripts/evals."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import run_evals
from check_repo_invariants import (
    GRADLE, GUIDE, PROJECTS, WORKFLOW, android_auth, checked_path, runner_docs, sources, swift,
)


class EvalTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def test_rejects_empty_and_partial_selections(self):
        catalog = self.root / 'cases.json'
        catalog.write_text(json.dumps({'cases': [{'id': 'sample', 'category': 'example'}]}))
        for args in [{'selected_ids': []}, {'selected_ids': ['sample', 'typo']}, {'category': 'typo'}]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                run_evals.run_suite(catalog, **args)
        catalog.write_text('{"cases":[]}')
        with self.assertRaises(ValueError):
            run_evals.run_suite(catalog)

    def test_fixture_paths_cannot_escape_or_use_symlinks(self):
        (self.root / 'link').symlink_to(self.root, target_is_directory=True)
        for name in ['', '.', '..', 'a/../b', '/absolute', r'C:\temp', '.git/config', 'link', 'link/file']:
            with self.subTest(name=name), self.assertRaises(ValueError):
                checked_path(self.root, name)
        self.assertEqual(checked_path(self.root, 'a/file'), self.root / 'a/file')

    def test_source_scan_omits_ignored_builds(self):
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        (self.root / '.gitignore').write_text('build/\n')
        (self.root / 'iOS/build').mkdir(parents=True)
        (self.root / 'iOS/build/Generated.swift').touch()
        (self.root / 'iOS/Source.swift').touch()
        self.assertEqual(list(sources(self.root)), ['iOS/Source.swift'])


class InvariantTests(unittest.TestCase):
    def test_commented_auth_dependencies_are_not_declarations(self):
        active = "implementation 'com.google.android.gms:play-services-auth:2.0'"
        prefix = "implementation 'com.firebaseui:firebase-ui-auth:1.0'\n"
        files = {path: prefix + active for path in GRADLE}
        self.assertEqual(android_auth(files), [])
        path = GRADLE[-1]
        files[path] = prefix + '/* disabled\n' + active + '\n*/'
        self.assertTrue(android_auth(files))
        files[path] = prefix + 'def path = "assets/**"\n' + active + '\n/*\n' + active.replace('2.0', '1.0') + '\n*/'
        self.assertEqual(android_auth(files), [])


    def test_only_the_apps_effective_swift_debug_condition_counts(self):
        def project(app, project_flags, app_flags):
            records = []
            for name, flags in [(app, app_flags), (app + 'Tests', 'DEBUG'), ('Project', project_flags)]:
                kind = 'PBXProject' if name == 'Project' else 'PBXNativeTarget'
                setting = '' if flags is None else f'SWIFT_ACTIVE_COMPILATION_CONDITIONS = "{flags}";'
                records.append(f"""        {name} = {{
            isa = {kind};
            buildConfigurationList = {name}List;
            name = {name};
        }};
        {name}List = {{
            isa = XCConfigurationList;
            buildConfigurations = ({name}Debug /* Debug */,);
        }};
        {name}Debug /* Debug */ = {{
            isa = XCBuildConfiguration;
            buildSettings = {{ {setting} }};
            name = Debug;
        }};""")
            return '\n'.join(records)

        for project_flags, app_flags, expected in [
            (None, None, False),  # Only the test target defines DEBUG.
            ('DEBUG', None, True),
            ('DEBUG', 'FEATURE', False),
            ('DEBUG', 'FEATURE $(inherited)', True),
            (None, 'DEBUG', True),
        ]:
            with self.subTest(project=project_flags, app=app_flags):
                files = {path: project(Path(path).parent.stem, project_flags, app_flags) for path in PROJECTS}
                self.assertEqual(len(swift(files)), 0 if expected else len(PROJECTS))

    def test_every_ios_job_uses_the_documented_build_runner(self):
        guide = ('iOS builds, tests and screenshots use `xcode-27`.\n'
                 'The signing job uses `macos-latest`.')
        workflow = 'jobs:\n  build:\n    runs-on: xcode-27\n  test:\n    runs-on: xcode-27\n'
        self.assertEqual(runner_docs({GUIDE: guide, WORKFLOW: workflow}), [])
        for count in (1, 2):
            with self.subTest(changed_jobs=count):
                changed = workflow.replace('xcode-27', 'macos-latest', count)
                self.assertTrue(runner_docs({GUIDE: guide, WORKFLOW: changed}))
