from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'ci'))
import check_sensitive_files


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
