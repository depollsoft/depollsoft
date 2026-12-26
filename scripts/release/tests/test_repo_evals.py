import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / 'scripts/ci'))
sys.path.insert(0, str(ROOT / 'scripts/release'))
sys.path.insert(0, str(ROOT / 'scripts/evals'))

import capture
import check_repo_invariants
import check_sensitive_files
import ios_simulator
import release
import run_evals


class SensitiveFilesTests(unittest.TestCase):
    def test_blocks_credentials_exports_and_generated_release_dirs(self):
        blocked = [
            'Firebase/pitchperfect/allUsers',
            'Firebase/tagmaster/users.json',
            'Firebase/tagmaster/users.csv',
            'Android/release.keystore',
            'Android/upload.jks',
            'iOS/AuthKey_ABC123.p8',
            'certs/signing.pem',
            'certs/dev.mobileprovision',
            'api/.env',
            'api/.env.production',
            'secrets/play-service-account.json',
            'build/release/tagmaster-ios/index.html',
            '.venv-release/bin/python',
        ]
        for path in blocked:
            with self.subTest(path=path):
                self.assertTrue(check_sensitive_files.forbidden(path))

    def test_allows_public_development_and_client_configs(self):
        allowed = [
            'Android/debug.jks',
            'api/.env.example',
            'Android/PitchPerfect/google-services.json',
            'iOS/tagmaster/GoogleService-Info.plist',
            'docs/releases.md',
        ]
        for path in allowed:
            with self.subTest(path=path):
                self.assertFalse(check_sensitive_files.forbidden(path))


class SimulatorAndCaptureDuoTests(unittest.TestCase):
    def test_capture_ios_runtime_skips_duo_only_and_device_specific_runtimes(self):
        runtimes = [
            {
                'name': 'iOS 27.0',
                'version': '27.0',
                'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
                'isAvailable': True,
                'supportedDeviceTypes': [
                    {'name': 'iPhone 17 Pro Max'},
                    {'name': 'iPad Pro 13-inch (M5)'},
                ],
            },
            {
                'name': 'iOS 27.1',
                'version': '27.1',
                'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-1',
                'isAvailable': True,
                'supportedDeviceTypes': [{'name': 'iPhone Duo'}],
            },
            {
                'name': 'iOS 27.1',
                'version': '27.1',
                'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-1-iPhone19-2',
                'isAvailable': True,
            },
        ]
        with patch.dict(capture.os.environ, {'IOS_SIMULATOR_VERSION': ''}):
            self.assertEqual(
                capture.ios_runtime('27.1', runtimes),
                'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
            )

    def test_ios_simulator_prefers_standard_iphone_runtime_over_duo_only_runtime(self):
        devices = {
            'com.apple.CoreSimulator.SimRuntime.iOS-27-1': [
                {'name': 'iPhone Duo', 'udid': 'duo-1', 'state': 'Shutdown', 'isAvailable': True,
                 'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-Duo'},
            ],
            'com.apple.CoreSimulator.SimRuntime.iOS-27-0': [
                {'name': 'iPhone 17e', 'udid': '17e-1', 'state': 'Shutdown', 'isAvailable': True,
                 'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'},
            ],
        }
        runtimes = [
            {'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-1', 'buildversion': '24A94425'},
            {'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-0', 'buildversion': '24A434'},
        ]
        with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '', 'IOS_SIMULATOR_DEVICE': ''}), \
                patch('ios_simulator.subprocess.check_output',
                      side_effect=['27.1', json.dumps({'devices': devices}), json.dumps({'runtimes': runtimes})]):
            runtime, _build, model, _ = ios_simulator.resolve_runtime_and_model()
        self.assertEqual(runtime, 'com.apple.CoreSimulator.SimRuntime.iOS-27-0')
        self.assertEqual(model, 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e')


class AndroidChangelogAndWearValidationTests(unittest.TestCase):
    def test_validate_android_changelog_checks_version_key_and_top_heading(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            xml_path = root / 'Android/TagMaster/src/main/res/values/versionStrings.xml'
            xml_path.parent.mkdir(parents=True)
            xml_path.write_text(
                '<?xml version="1.0" encoding="utf-8"?>\n'
                '<resources>\n'
                '    <string name="VersionNumber">6.1.2</string>\n'
                '    <string name="Changelog"><![CDATA[Changes:\n'
                '        <p><h5>Version 6.1.2</h5>- Fix.<br /></p>\n'
                '    ]]></string>\n'
                '</resources>\n'
            )
            with patch.object(release, 'ROOT', root):
                release.validate_android_changelog('tagmaster', '6.1.2')
                with self.assertRaisesRegex(ValueError, 'VersionNumber'):
                    release.validate_android_changelog('tagmaster', '6.1.3')

            xml_path.write_text(
                '<?xml version="1.0" encoding="utf-8"?>\n'
                '<resources>\n'
                '    <string name="VersionNumber">6.1.3</string>\n'
                '    <string name="Changelog"><![CDATA[Changes:\n'
                '        <p><h5>Version 6.1.2</h5>- Old fix.<br /></p>\n'
                '    ]]></string>\n'
                '</resources>\n'
            )
            with patch.object(release, 'ROOT', root):
                with self.assertRaisesRegex(ValueError, 'newest Changelog entry'):
                    release.validate_android_changelog('tagmaster', '6.1.3')


class RepoInvariantsAndEvalSuiteTests(unittest.TestCase):
    def test_live_repo_invariants_pass(self):
        results = check_repo_invariants.check_all(ROOT)
        for rule, errors in results.items():
            with self.subTest(rule=rule):
                self.assertEqual(errors, [])

    def test_editable_eval_suite_passes_all_cases(self):
        summary = run_evals.run_suite()
        self.assertGreaterEqual(summary['total'], 12)
        failures = [r for r in summary['results'] if r['status'] != 'pass']
        self.assertEqual(failures, [], json.dumps(failures, indent=2))


if __name__ == '__main__':
    unittest.main()
