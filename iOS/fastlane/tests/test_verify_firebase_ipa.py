import copy
import datetime
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import verify_firebase_ipa as verifier


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.identifier = verifier.BUNDLES["PitchPerfect"] + ".widget"
        self.signed = {
            "application-identifier": verifier.TEAM + "." + self.identifier,
            "com.apple.developer.team-identifier": verifier.TEAM,
            "com.apple.security.application-groups": [verifier.GROUP],
        }
        self.profile = {
            "Entitlements": copy.deepcopy(self.signed),
            "ProvisionedDevices": ["test-device"],
            "ExpirationDate": datetime.datetime.now() + datetime.timedelta(days=1),
        }

    def check(self):
        verifier.check_entitlements(self.identifier, self.signed, self.profile)

    def test_valid_shared_group(self):
        self.check()

    def test_missing_signed_group(self):
        del self.signed["com.apple.security.application-groups"]
        with self.assertRaisesRegex(ValueError, "signed binary has no private App Group"):
            self.check()

    def test_profile_does_not_grant_group(self):
        self.profile["Entitlements"]["com.apple.security.application-groups"] = []
        with self.assertRaisesRegex(ValueError, "profile does not grant"):
            self.check()

    def test_wrong_profile(self):
        self.profile["Entitlements"]["application-identifier"] += ".wrong"
        with self.assertRaisesRegex(ValueError, "different app"):
            self.check()

    def test_expired_profile(self):
        self.profile["ExpirationDate"] = datetime.datetime(2000, 1, 1)
        with self.assertRaisesRegex(ValueError, "expired"):
            self.check()

    def test_empty_signature_from_old_widget(self):
        self.signed = {}
        with self.assertRaisesRegex(ValueError, "signed application identifier"):
            self.check()

    def test_missing_widget_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "pitchperfect.app"
            app.mkdir()
            with (app / "Info.plist").open("wb") as output:
                plistlib.dump({"CFBundleIdentifier": verifier.BUNDLES["PitchPerfect"],
                               "CFBundleVersion": "123"}, output)
            with self.assertRaisesRegex(ValueError, "widget extension is missing"):
                verifier.inspect_bundles(Path(directory), "PitchPerfect")

    def test_watch_app_needs_no_group(self):
        self.identifier = verifier.BUNDLES["PitchPerfect"] + ".watchkitapp"
        self.signed = {
            "application-identifier": verifier.TEAM + "." + self.identifier,
            "com.apple.developer.team-identifier": verifier.TEAM,
        }
        self.profile["Entitlements"] = copy.deepcopy(self.signed)
        self.check()

    def write_app(self, root, watch):
        identifier = verifier.BUNDLES["PitchPerfect"]
        app = root / "pitchperfect.app"
        infos = {
            app: {"CFBundleIdentifier": identifier},
            app / "PlugIns/PitchPerfectWidget.appex": {
                "CFBundleIdentifier": identifier + ".widget",
                "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}},
        }
        if watch is not None:
            infos[app / "Watch/PitchPerfectWatch.app"] = {
                "CFBundleIdentifier": identifier + ".watchkitapp",
                "WKCompanionAppBundleIdentifier": identifier, **watch}
        for bundle, info in infos.items():
            bundle.mkdir(parents=True)
            with (bundle / "Info.plist").open("wb") as output:
                plistlib.dump({"CFBundleVersion": "123", **info}, output)

    def test_watch_app_is_inspected(self):
        cases = [({}, None), (None, "watch app is missing"),
                 ({"WKCompanionAppBundleIdentifier": "depollsoft.pitchperfect"}, "different companion"),
                 ({"CFBundleVersion": "122"}, "App/watch build numbers differ")]
        for watch, error in cases:
            with self.subTest(error=error), tempfile.TemporaryDirectory() as directory:
                self.write_app(Path(directory), watch)
                if error:
                    with self.assertRaisesRegex(ValueError, error):
                        verifier.inspect_bundles(Path(directory), "PitchPerfect")
                else:
                    self.assertEqual(len(verifier.inspect_bundles(Path(directory), "PitchPerfect")), 3)

    def test_same_devices_matching_bundles(self):
        verifier.check_same_devices({
            "depollsoft.pitchperfect.private": {"ProvisionedDevices": ["AAA", "BBB"]},
            "depollsoft.pitchperfect.private.widget": {"ProvisionedDevices": ["bbb", "aaa"]},
        })

    def test_same_devices_single_bundle(self):
        verifier.check_same_devices({
            "depollsoft.tagmaster.private": {"ProvisionedDevices": ["AAA"]},
        })

    def test_same_devices_rejects_mismatched_widget(self):
        with self.assertRaisesRegex(ValueError, "list different devices"):
            verifier.check_same_devices({
                "depollsoft.pitchperfect.private": {"ProvisionedDevices": ["AAA", "BBB"]},
                "depollsoft.pitchperfect.private.widget": {"ProvisionedDevices": ["AAA"]},
            })

    def test_expected_devices_passes_when_all_registered_present(self):
        verifier.check_expected_devices(
            {"depollsoft.tagmaster.private": {"ProvisionedDevices": ["AAA", "bbb"]}},
            ["aaa", "BBB"],
        )

    def test_expected_devices_rejects_missing_new_iphone(self):
        with self.assertRaisesRegex(ValueError, "missing 1 registered device"):
            verifier.check_expected_devices(
                {"depollsoft.tagmaster.private": {"ProvisionedDevices": ["OLD-PHONE"]}},
                ["OLD-PHONE", "NEW-IPHONE"],
            )

    def test_expected_devices_rejects_empty_expected_list(self):
        with self.assertRaisesRegex(ValueError, "at least one registered iOS device"):
            verifier.check_expected_devices(
                {"depollsoft.tagmaster.private": {"ProvisionedDevices": ["OLD-PHONE"]}},
                [],
            )

    def test_cli_check_profiles_exits_3_when_missing_device(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            manifest = root / "Profiles.plist"
            expected = root / "ExpectedDevices.plist"
            with manifest.open("wb") as out:
                plistlib.dump({"depollsoft.tagmaster.private": str(root / "tm.mobileprovision")}, out)
            with expected.open("wb") as out:
                plistlib.dump(["OLD-PHONE", "NEW-IPHONE"], out)
            original_read_profile = verifier.read_profile
            original_argv = sys.argv
            try:
                verifier.read_profile = lambda _path: {"ProvisionedDevices": ["OLD-PHONE"]}
                sys.argv = [
                    "verify_firebase_ipa.py",
                    "--archive", str(root),
                    "--app", "TagMaster",
                    "--check-profiles", str(manifest),
                    "--expected-devices", str(expected),
                ]
                with self.assertRaises(SystemExit) as exit_info:
                    verifier.main()
                self.assertEqual(exit_info.exception.code, 3)

                verifier.read_profile = lambda _path: {"ProvisionedDevices": ["OLD-PHONE", "NEW-IPHONE"]}
                verifier.main()
            finally:
                verifier.read_profile = original_read_profile
                sys.argv = original_argv


if __name__ == "__main__":
    unittest.main()
