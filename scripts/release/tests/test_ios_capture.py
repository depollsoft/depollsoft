from contextlib import ExitStack, nullcontext
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import capture
import watch
from PIL import Image


class IOSCaptureTests(unittest.TestCase):
    def exercise(self, app, *, fail_build=False, retry=False):
        calls = []
        tours = 0

        def run(*args, **kwargs):
            nonlocal tours
            args = list(map(str, args))
            calls.append(args)
            if 'build-for-testing' in args and fail_build:
                raise subprocess.CalledProcessError(65, args)
            if 'test-without-building' in args:
                tours += 1
                if retry and tours == 1:
                    raise subprocess.CalledProcessError(65, args)
            if args[:4] == ['xcrun', 'xcresulttool', 'export', 'attachments']:
                dest = Path(args[args.index('--output-path') + 1])
                dest.mkdir()
                attachments = []
                color = 'white' if dest.name.endswith('light') else 'black'
                for scene in capture.APPS[app]['scenes']:
                    name = f'store-{scene}'
                    Image.new('RGBA', (2, 2), color).save(dest / (name + '.png'))
                    attachments.append({'suggestedHumanReadableName': name + '_1.png',
                                        'exportedFileName': name + '.png'})
                (dest / 'manifest.json').write_text(json.dumps([{'attachments': attachments}]))

        runtime = json.dumps({'runtimes': [{'name': 'iOS 26.2', 'version': '26.2',
                                           'identifier': 'runtime', 'isAvailable': True}]})
        with tempfile.TemporaryDirectory() as folder, ExitStack() as stack:
            dest = Path(folder)
            stack.enter_context(patch.dict(capture.os.environ, {'DEVELOPER_DIR': '/test/Xcode'}))
            stack.enter_context(patch.object(capture.subprocess, 'check_output', side_effect=['26.2', runtime]))
            uninstall = stack.enter_context(patch.object(capture.subprocess, 'run'))
            stack.enter_context(patch.object(capture, 'run', side_effect=run))
            stack.enter_context(patch.object(capture, 'run_owned', side_effect=run))
            stack.enter_context(patch.object(capture.time, 'sleep'))
            stack.enter_context(patch.object(capture.ios_simulator, 'allocation', side_effect=nullcontext))
            stack.enter_context(patch.object(capture.ios_simulator, 'clean_abandoned'))
            create = stack.enter_context(patch.object(capture.ios_simulator, 'create', side_effect=['phone', 'tablet']))
            stack.enter_context(patch.object(capture.ios_simulator, 'boot'))
            stack.enter_context(patch.object(capture.ios_simulator, 'shutdown'))
            delete = stack.enter_context(patch.object(capture.ios_simulator, 'delete'))
            if fail_build:
                with self.assertRaises(subprocess.CalledProcessError):
                    capture.ios(app, dest)
                create.assert_not_called()
            else:
                capture.ios(app, dest)
                self.assertEqual([call.args[0] for call in delete.call_args_list], ['phone', 'tablet'])
                self.assertTrue(all(call.args[0][:3] == ['xcrun', 'simctl', 'uninstall']
                                    for call in uninstall.call_args_list))
                self.assertEqual(uninstall.call_count, tours)
                expected = set()
                for family in ('iphone', 'ipad'):
                    for scene in capture.APPS[app]['scenes']:
                        for theme, color in [('light', (255, 255, 255)), ('dark', (0, 0, 0))]:
                            relative = capture.screenshot_path(app, 'ios', family, f'{scene}-{theme}')
                            expected.add(relative)
                            with Image.open(dest / relative) as image:
                                self.assertEqual(image.mode, 'RGB')
                                self.assertEqual(image.getpixel((0, 0)), color)
                self.assertEqual({str(p.relative_to(dest)) for p in dest.rglob('*.png')}, expected)
            return calls, json.loads((dest / 'capture-timings.json').read_text())

    def test_all_appearances_reuse_one_build_with_fresh_app_data(self):
        for app in capture.APPS:
            with self.subTest(app=app):
                with patch.dict('os.environ', {'CI': ''}):
                    calls, timings = self.exercise(app)
                self.assertEqual(sum('build-for-testing' in c for c in calls), 1)
                build_call = next(c for c in calls if 'build-for-testing' in c)
                self.assertNotIn('-jobs', build_call)
                self.assertIn('COMPILER_INDEX_STORE_ENABLE=NO', build_call)
                self.assertEqual(build_call[build_call.index('-scheme') + 1], f'{app}UITests')
                self.assertEqual(sum('test-without-building' in c for c in calls), 4)
                self.assertFalse(any('erase' in c for c in calls))
                self.assertEqual([t['stage'] for t in timings],
                                 ['build', 'iphone-light-0', 'iphone-dark-0', 'ipad-light-0', 'ipad-dark-0'])
                self.assertTrue(all(t['success'] for t in timings))
                with patch.dict('os.environ', {'CI': 'true'}):
                    ci_calls, _ = self.exercise(app)
                ci_build = next(c for c in ci_calls if 'build-for-testing' in c)
                self.assertIn('-jobs', ci_build)
                self.assertEqual(ci_build[ci_build.index('-jobs') + 1], '2')

    def test_optional_spm_and_cas_cache_env_overrides_pass_through(self):
        env = {
            'CI': 'true',
            'XCODE_SOURCE_PACKAGES_PATH': '/tmp/SourcePackages',
            'XCODE_SKIP_PACKAGE_RESOLUTION': 'true',
            'XCODE_CAS_PATH': '/tmp/.xcode-cas',
        }
        with patch.dict('os.environ', env):
            calls, _ = self.exercise('tagmaster')
        build_call = next(c for c in calls if 'build-for-testing' in c)
        self.assertEqual(build_call[build_call.index('-clonedSourcePackagesDirPath') + 1],
                         '/tmp/SourcePackages')
        self.assertIn('-disableAutomaticPackageResolution', build_call)
        self.assertIn('-skipPackagePluginValidation', build_call)
        self.assertIn('COMPILATION_CACHE_ENABLE_CACHING=YES', build_call)
        self.assertIn('COMPILATION_CACHE_CAS_PATH=/tmp/.xcode-cas', build_call)
        self.assertIn('COMPILATION_CACHE_KEEP_CAS_DIRECTORY=YES', build_call)

    def test_retry_resets_own_device_without_rebuilding(self):
        calls, timings = self.exercise('pitchperfect', retry=True)
        self.assertEqual(sum('build-for-testing' in c for c in calls), 1)
        self.assertEqual(sum('test-without-building' in c for c in calls), 5)
        self.assertIn(['xcrun', 'simctl', 'erase', 'phone'], calls)
        self.assertEqual([t['success'] for t in timings], [True, False, True, True, True, True])

    def test_build_failure_records_timing_without_starting_simulator(self):
        calls, timings = self.exercise('tagmaster', fail_build=True)
        self.assertEqual(len(calls), 1)
        self.assertEqual(timings[0]['stage'], 'build')
        self.assertFalse(timings[0]['success'])


class WatchCaptureTests(unittest.TestCase):
    def test_runtime_is_the_newest_watchos_the_sdk_supports(self):
        runtimes = [{'name': f'{name} {version}', 'version': version, 'identifier': f'{name}-{version}',
                     'isAvailable': available} for name, version, available in
                    [('watchOS', '26.5', True), ('watchOS', '27.0', True), ('watchOS', '27.3', True),
                     ('watchOS', '27.1', False), ('iOS', '27.1', True)]]
        self.assertEqual(watch.watch_runtime('27.1', runtimes), 'watchOS-27.0')
        with self.assertRaisesRegex(ValueError, 'downloadPlatform watchOS'):
            watch.watch_runtime('26.0', runtimes)

    def exercise(self, failures):
        launches = []

        def run(*args, **kwargs):
            args = list(map(str, args))
            if 'launch' in args:
                launches.append((args[-1], kwargs['env']['SIMCTL_CHILD_WATCH_STORE_CELLS']))
            if 'screenshot' in args:
                Image.new('RGBA', capture.WATCH_SIZE, 'black').save(args[-1])

        with tempfile.TemporaryDirectory() as folder, ExitStack() as stack:
            for name in ('clean_abandoned', 'boot', 'shutdown'):
                stack.enter_context(patch.object(capture.ios_simulator, name))
            stack.enter_context(patch.object(capture.ios_simulator, 'allocation', side_effect=nullcontext))
            stack.enter_context(patch.object(capture.ios_simulator, 'create', return_value='watch'))
            delete = stack.enter_context(patch.object(capture.ios_simulator, 'delete'))
            stack.enter_context(patch.object(capture.subprocess, 'run'))
            stack.enter_context(patch.object(watch, 'run', side_effect=run))
            stack.enter_context(patch.object(watch, 'watch_runtime'))
            stack.enter_context(patch.object(watch, 'output', return_value='{"runtimes": []}'))
            stack.enter_context(patch.object(capture.time, 'sleep'))
            stack.enter_context(patch.object(watch, 'wait_for_file', side_effect=failures + [None] * 9))
            try:
                watch.capture_scenes('app', Path(folder), {})
            finally:
                delete.assert_called_once_with('watch')
            for scene in watch.SCENES:
                with Image.open(Path(folder) / f'{scene}.png') as image:
                    self.assertEqual(image.mode, 'RGB')
        return launches

    def test_captures_every_scene_and_retries_once(self):
        scenes = list(watch.SCENES.values())
        self.assertEqual(self.exercise([]), scenes)
        error = capture.NativeCaptureError('never ready')
        self.assertEqual(self.exercise([error]), scenes[:1] + scenes)
        with self.assertRaises(capture.NativeCaptureError):
            self.exercise([error, error])

    def test_abandoned_watch_simulators_are_recognised(self):
        name = 'Store-pitchperfect-watch-12345678-1234-1234-1234-123456789abc'
        self.assertTrue(capture.ios_simulator.is_reserved_name(name))

    def test_only_screenshots_of_this_source_are_uploaded(self):
        with tempfile.TemporaryDirectory() as folder:
            folder = Path(folder)
            (folder / 'a.png').write_bytes(b'pixels')
            evidence = {'source_sha': capture.git('rev-parse', 'HEAD'), 'source_fingerprint': capture.fingerprint(),
                        'sha256': capture.hashlib.sha256(b'pixels').hexdigest()}
            (folder / 'a.json').write_text(json.dumps(evidence))
            capture.copy_evidenced(folder, 'a', folder / 'out/b.png')
            self.assertEqual((folder / 'out/b.png').read_bytes(), b'pixels')
            (folder / 'a.json').write_text(json.dumps({**evidence, 'source_sha': 'other'}))
            with self.assertRaisesRegex(ValueError, 'does not match this source'):
                capture.copy_evidenced(folder, 'a', folder / 'out/c.png')


class OwnedCommandTests(unittest.TestCase):
    def test_descendants_stop_after_completion_or_timeout(self):
        for timeout in (False, True):
            with self.subTest(timeout=timeout), tempfile.TemporaryDirectory() as folder:
                heartbeat = Path(folder) / 'heartbeat'
                script = '''
import os, signal, sys, time
from pathlib import Path
path = Path(sys.argv[1])
pid = os.fork()
if pid == 0:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    while True:
        path.write_text(str(time.monotonic_ns()))
        time.sleep(.01)
while not path.exists():
    time.sleep(.01)
if sys.argv[2] == 'timeout':
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    time.sleep(60)
'''
                arguments = (sys.executable, '-c', script, str(heartbeat),
                             'timeout' if timeout else 'complete')
                if timeout:
                    with self.assertRaises(subprocess.TimeoutExpired):
                        capture.run_owned(*arguments, timeout=2, env=os.environ, shutdown_timeout=.1)
                else:
                    capture.run_owned(*arguments, timeout=2, env=os.environ, shutdown_timeout=.1)
                self.assertTrue(heartbeat.exists())
                previous = heartbeat.read_text()
                time.sleep(.1)
                self.assertEqual(heartbeat.read_text(), previous, 'Command descendant is still running')
