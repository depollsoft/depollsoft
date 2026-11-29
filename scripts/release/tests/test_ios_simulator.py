from pathlib import Path
import json
import plistlib
import tempfile
import subprocess
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / 'ci'))
import ios_simulator
from ios_simulator import (
    boot, shutdown, delete, clean_abandoned, owner_identity, has_live_owner,
    process_identity, main, cli, device_rank, is_reusable_device,
)


class SimulatorCleanupTests(unittest.TestCase):
    def test_requested_model_creates_a_new_device_on_the_pinned_runtime(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-26-5'
        model = 'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation'
        existing = {'devices': {runtime: [{
            'isAvailable': True, 'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-16e',
        }]}}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '26.5',
                    'IOS_SIMULATOR_DEVICE': model, 'RUNNER_ENVIRONMENT': '',
                    'GITHUB_OUTPUT': str(output)}), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['26.5', json.dumps(existing)]), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123}), \
                    patch('ios_simulator.create', return_value='new-owned-device') as create:
                main()
            self.assertEqual(create.call_args.args[1:3], (model, runtime))
            written = output.read_text()
            self.assertIn('id=new-owned-device', written)
            self.assertIn('created=true\n', written)

    def test_device_specific_runtimes_are_skipped(self):
        # The xcode-27 image lists a runtime for one device type beside the plain ones.
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        phone = {'isAvailable': True, 'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'}
        existing = {'devices': {
            'com.apple.CoreSimulator.SimRuntime.iOS-27-1-iPhone19-2': [dict(phone)],
            runtime: [dict(phone)],
            'com.apple.CoreSimulator.SimRuntime.watchOS-12-0': [],
        }}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '', 'IOS_SIMULATOR_DEVICE': '',
                    'RUNNER_ENVIRONMENT': '', 'GITHUB_OUTPUT': str(output)}), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123}), \
                    patch('ios_simulator.create', return_value='new-owned-device') as create:
                main()
            self.assertEqual(create.call_args.args[2], runtime)

    def test_hosted_runner_reuses_compact_shutdown_simulator_without_creating(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        existing = {'devices': {runtime: [
            {'name': 'iPhone 18 Pro Max', 'udid': 'u-max', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max'},
            {'name': 'iPhone 17', 'udid': 'u-17', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'},
            {'name': 'iPhone 17e', 'udid': 'u-17e', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'},
            {'name': 'iPhone Air', 'udid': 'u-air', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-Air'},
        ]}}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            registry = Path(directory) / 'registry'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': '',
                    'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(output)}), \
                    patch('ios_simulator.REGISTRY', registry), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123, 'started': 'Mon'}), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                    patch('ios_simulator.create') as create:
                main()
            create.assert_not_called()
            written = output.read_text()
            self.assertIn('udid=u-17e\n', written)
            self.assertIn('destination=platform=iOS Simulator,id=u-17e\n', written)
            self.assertIn('created=false\n', written)
            self.assertTrue((registry / 'u-17e.json').is_file())

    def test_reuse_registers_ownership_and_shutdown_releases_it(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        iphone17e = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'
        existing = {'devices': {runtime: [
            {'name': 'iPhone 17e', 'udid': 'stock-1', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': iphone17e},
            {'name': 'iPhone 17e', 'udid': 'stock-2', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': iphone17e},
        ]}}
        with tempfile.TemporaryDirectory() as directory:
            out1 = Path(directory) / 'out1'
            out2 = Path(directory) / 'out2'
            registry = Path(directory) / 'registry'
            owner = {'pid': 999, 'started': 'Mon Nov 29 01:00:00 2026'}
            with patch('ios_simulator.REGISTRY', registry), \
                    patch('ios_simulator.owner_identity', return_value=owner), \
                    patch('ios_simulator.process_identity', return_value=owner), \
                    patch('ios_simulator.create') as create:
                with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': '',
                        'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(out1)}), \
                        patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]):
                    main()
                with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': '',
                        'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(out2)}), \
                        patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]):
                    main()
                create.assert_not_called()
                first_udid = dict(line.split('=', 1) for line in out1.read_text().splitlines())['udid']
                second_udid = dict(line.split('=', 1) for line in out2.read_text().splitlines())['udid']
                self.assertNotEqual(first_udid, second_udid)
                self.assertTrue((registry / f'{first_udid}.json').is_file())
                with patch('ios_simulator.shutdown') as stop:
                    cli(['--shutdown', first_udid])
                stop.assert_called_once_with(first_udid)
                self.assertFalse((registry / f'{first_udid}.json').is_file())

    def test_hosted_runner_matches_pinned_model_or_falls_back_to_create(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        se = 'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation'
        iphone17 = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17'
        existing = {'devices': {runtime: [
            {'name': 'iPhone 17', 'udid': 'booted-17', 'state': 'Booted', 'isAvailable': True,
             'deviceTypeIdentifier': iphone17},
            {'name': 'iPhone 17', 'udid': 'shutdown-17', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': iphone17},
        ]}}
        with tempfile.TemporaryDirectory() as directory:
            # Matching pinned model reuses the Shutdown device (skipping the Booted one).
            matched = Path(directory) / 'matched'
            registry = Path(directory) / 'registry'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': iphone17,
                    'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(matched)}), \
                    patch('ios_simulator.REGISTRY', registry), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123, 'started': 'Mon'}), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                    patch('ios_simulator.create') as create:
                main()
            create.assert_not_called()
            self.assertIn('udid=shutdown-17\n', matched.read_text())
            self.assertIn('created=false\n', matched.read_text())

            # Absent pinned model falls back to simctl create instead of switching models.
            fallback = Path(directory) / 'fallback'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': se,
                    'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(fallback)}), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123}), \
                    patch('ios_simulator.create', return_value='created-se') as create:
                main()
            self.assertEqual(create.call_args.args[1:3], (se, runtime))
            self.assertIn('udid=created-se\n', fallback.read_text())
            self.assertIn('created=true\n', fallback.read_text())

    def test_self_hosted_and_local_never_reuse_existing_simulators(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        existing = {'devices': {runtime: [
            {'name': 'iPhone 17e', 'udid': 'u-17e', 'state': 'Shutdown', 'isAvailable': True,
             'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'},
        ]}}
        for runner_env in ('self-hosted', ''):
            with self.subTest(runner_env=runner_env), tempfile.TemporaryDirectory() as directory:
                output = Path(directory) / 'output'
                with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': '',
                        'RUNNER_ENVIRONMENT': runner_env, 'GITHUB_OUTPUT': str(output)}), \
                        patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                        patch('ios_simulator.owner_identity', return_value={'pid': 123}), \
                        patch('ios_simulator.create', return_value='owned-new') as create:
                    main()
                create.assert_called_once()
                self.assertIn('udid=owned-new\n', output.read_text())
                self.assertIn('created=true\n', output.read_text())

    def test_reuse_skips_reserved_booted_and_live_owned_devices(self):
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-27-0'
        iphone17e = 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'
        existing = {'devices': {runtime: [
            {'name': 'Store-pitchperfect-iphone', 'udid': 'store-1', 'state': 'Shutdown',
             'isAvailable': True, 'deviceTypeIdentifier': iphone17e},
            {'name': 'Depollsoft-Test-00000000-0000-0000-0000-000000000001', 'udid': 'test-1',
             'state': 'Shutdown', 'isAvailable': True, 'deviceTypeIdentifier': iphone17e},
            {'name': 'iPhone 17e', 'udid': 'booted-1', 'state': 'Booted',
             'isAvailable': True, 'deviceTypeIdentifier': iphone17e},
            {'name': 'iPhone 17e', 'udid': 'owned-1', 'state': 'Shutdown',
             'isAvailable': True, 'deviceTypeIdentifier': iphone17e},
        ]}}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with patch.dict('os.environ', {'IOS_SIMULATOR_VERSION': '27.0', 'IOS_SIMULATOR_DEVICE': '',
                    'RUNNER_ENVIRONMENT': 'github-hosted', 'GITHUB_OUTPUT': str(output)}), \
                    patch('ios_simulator.has_live_owner', side_effect=lambda u: u == 'owned-1'), \
                    patch('ios_simulator.subprocess.check_output', side_effect=['27.1', json.dumps(existing)]), \
                    patch('ios_simulator.owner_identity', return_value={'pid': 123}), \
                    patch('ios_simulator.create', return_value='fresh-owned') as create:
                main()
            create.assert_called_once()
            self.assertIn('udid=fresh-owned\n', output.read_text())
            self.assertIn('created=true\n', output.read_text())

    def test_cli_supports_reuse_existing_shutdown_and_delete(self):
        with patch('ios_simulator.shutdown') as stop, patch('ios_simulator.delete') as remove:
            cli(['--shutdown', 'reused-udid'])
            stop.assert_called_once_with('reused-udid')
            remove.assert_not_called()

        with patch('ios_simulator.shutdown') as stop, patch('ios_simulator.delete') as remove:
            cli(['--delete', 'owned-udid'])
            remove.assert_called_once_with('owned-udid')
            stop.assert_not_called()

        with patch('ios_simulator.allocation'), patch('ios_simulator.clean_abandoned') as clean, \
                patch('ios_simulator.main') as run_main:
            cli(['--reuse-existing'])
            clean.assert_called_once()
            run_main.assert_called_once_with(reuse_existing=True)

    def test_device_rank_prefers_compact_models(self):
        models = [
            'com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max',
            'com.apple.CoreSimulator.SimDeviceType.iPhone-Air',
            'com.apple.CoreSimulator.SimDeviceType.iPhone-17',
            'com.apple.CoreSimulator.SimDeviceType.iPhone-17e',
            'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
        ]
        ordered = sorted(models, key=device_rank, reverse=True)
        self.assertEqual([m.rsplit('.', 1)[-1] for m in ordered[:3]],
                         ['iPhone-SE-3rd-generation', 'iPhone-17e', 'iPhone-17'])
        self.assertEqual(ordered[-1].rsplit('.', 1)[-1], 'iPhone-18-Pro-Max')

    def test_boot_waits_and_also_handles_an_already_booted_device(self):
        with patch.dict('os.environ', {'IOS_SIMULATOR_QUIET_DAEMONS': ''}), \
                patch('ios_simulator.subprocess.run', return_value=subprocess.CompletedProcess(
                    ['simctl'], 0, 'Finished', '')) as run:
            boot('owned-device')
        self.assertEqual(run.call_count, 1)
        self.assertEqual(run.call_args.args[0][-3:], ['bootstatus', 'owned-device', '-b'])
        self.assertEqual(run.call_args.kwargs['timeout'], 600)

    def test_boot_quiets_background_daemons_when_opted_in_without_failing(self):
        with patch.dict('os.environ', {'IOS_SIMULATOR_QUIET_DAEMONS': 'true'}), \
                patch('ios_simulator.subprocess.run', side_effect=[
                    subprocess.CompletedProcess(['simctl'], 0, 'Finished', ''),
                    subprocess.TimeoutExpired('simctl spawn', 15),
                ]) as run:
            boot('owned-device')
        self.assertEqual(run.call_count, 2)
        self.assertEqual(run.call_args_list[1].args[0][1:4], ['simctl', 'spawn', 'owned-device'])

    def test_migration_diagnostic_does_not_override_successful_exit(self):
        result = subprocess.CompletedProcess(['simctl'], 0,
            'Status=3, isTerminal=YES\nData Migration Failed\n', '')
        with patch('ios_simulator.subprocess.run', return_value=result):
            boot('owned-device')

    def test_shutdown_accepts_stopped_devices_but_preserves_other_failures(self):
        for error in ['Unable to shutdown device in current state: Shutdown', 'Device unavailable']:
            result = subprocess.CompletedProcess(['simctl'], 149, '', error)
            with self.subTest(error=error), patch('ios_simulator.subprocess.run', return_value=result):
                if 'current state: Shutdown' in error:
                    shutdown('owned-device')
                else:
                    with self.assertRaises(subprocess.CalledProcessError):
                        shutdown('owned-device')

    def test_explicit_legacy_retirement_preserves_data_and_live_owners(self):
        data = {'devices': {'runtime': [dict(name='iPhone 16e', udid=udid, state='Booted')
                                        for udid in ['legacy', 'personal']]}}
        for live in [False, True]:
            with self.subTest(live=live), \
                 patch.dict('os.environ', {'IOS_LEGACY_SIMULATOR_UDID': 'legacy'}), \
                 patch('ios_simulator.subprocess.check_output', return_value=json.dumps(data)), \
                 patch('ios_simulator.has_live_owner', return_value=live), \
                 patch('ios_simulator.shutdown') as shutdown, patch('ios_simulator.delete') as remove:
                clean_abandoned()
                remove.assert_not_called()
                if live:
                    shutdown.assert_not_called()
                else:
                    shutdown.assert_called_once_with('legacy')

    def test_delete_is_attempted_after_shutdown_hangs(self):
        with patch('ios_simulator.subprocess.run', side_effect=[
            subprocess.TimeoutExpired('simctl shutdown', 30), None,
        ]) as run:
            delete('owned-device')
        self.assertEqual([call.args[0][-2:] for call in run.call_args_list],
                         [['shutdown', 'owned-device'], ['delete', 'owned-device']])
        self.assertTrue(all(call.kwargs['timeout'] == 30 for call in run.call_args_list))

    def test_delete_failure_is_not_hidden(self):
        with patch('ios_simulator.subprocess.run', side_effect=[
            subprocess.CompletedProcess(['simctl'], 0, '', ''), subprocess.TimeoutExpired('simctl delete', 30),
        ]), self.assertRaises(subprocess.TimeoutExpired):
            delete('owned-device')

    def test_abandoned_capture_cleanup_preserves_other_devices(self):
        names = ['Store-pitchperfect-iphone', 'Store-tagmaster-ipad',
                 'iPhone 16e', 'Depollsoft-CI-waiting-job', 'Store-personal-iphone',
                 'Store-tagmaster-iphone-personal']
        data = {'devices': {'runtime': [dict(name=name, udid=str(index), state='Booted')
                                        for index, name in enumerate(names)]}}
        with patch('ios_simulator.subprocess.check_output', return_value=json.dumps(data)), \
                patch('ios_simulator.delete') as remove:
            clean_abandoned()
        self.assertEqual([call.args[0] for call in remove.call_args_list], ['0', '1'])

    def test_cleanup_recovers_names_from_metadata_when_discovery_hangs(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            devices = home / 'Library/Developer/CoreSimulator/Devices'
            for udid, name in [('owned', 'Store-tagmaster-iphone'), ('personal', 'iPhone 16e')]:
                path = devices / udid / 'device.plist'
                path.parent.mkdir(parents=True)
                path.write_bytes(plistlib.dumps({'UDID': udid, 'name': name}))
            with patch('ios_simulator.Path.home', return_value=home), \
                 patch('ios_simulator.subprocess.check_output',
                       side_effect=subprocess.TimeoutExpired('simctl list', 60)), \
                 patch('ios_simulator.delete') as remove:
                clean_abandoned()
            remove.assert_called_once_with('owned')

    def test_cleanup_attempts_remaining_devices_after_one_failure(self):
        data = {'devices': {'runtime': [dict(name='Store-tagmaster-iphone', udid=str(index))
                                        for index in range(2)]}}
        with patch('ios_simulator.subprocess.check_output', return_value=json.dumps(data)), \
             patch('ios_simulator.delete', side_effect=[
                 subprocess.TimeoutExpired('simctl delete', 30), None]) as remove:
            with self.assertRaisesRegex(RuntimeError, 'Could not clean'):
                clean_abandoned()
        self.assertEqual(remove.call_count, 2)

    def test_actions_owner_is_worker_across_shell_steps(self):
        identities = {
            30: dict(pid=30, parent=20, started='child', command='python3'),
            20: dict(pid=20, parent=10, started='shell', command='bash'),
            10: dict(pid=10, parent=1, started='job', command='/runner/bin/Runner.Worker'),
        }
        with patch.dict('os.environ', {'GITHUB_ACTIONS': 'true'}), \
             patch('ios_simulator.os.getpid', return_value=30), \
             patch('ios_simulator.process_identity', side_effect=identities.get):
            self.assertEqual(owner_identity(), identities[10])

    def test_live_owners_survive_cleanup_but_reused_pids_do_not(self):
        with tempfile.TemporaryDirectory() as directory:
            registry = Path(directory)
            (registry / 'active.json').write_text(json.dumps({'pid': 10, 'started': 'today'}))
            (registry / 'reused.json').write_text(json.dumps({'pid': 10, 'started': 'yesterday'}))
            data = {'devices': {'runtime': [dict(name='Store-tagmaster-iphone', udid=udid)
                                            for udid in ['active', 'reused', 'unregistered']]}}
            with patch('ios_simulator.REGISTRY', registry), \
                 patch('ios_simulator.process_identity', return_value={'started': 'today'}), \
                 patch('ios_simulator.subprocess.check_output', return_value=json.dumps(data)), \
                 patch('ios_simulator.delete') as remove:
                clean_abandoned()
            self.assertEqual([call.args[0] for call in remove.call_args_list], ['reused', 'unregistered'])

    def test_exited_owner_is_not_live(self):
        with tempfile.TemporaryDirectory() as directory:
            registry = Path(directory)
            (registry / 'exited.json').write_text(json.dumps({'pid': 10, 'started': 'today'}))
            with patch('ios_simulator.REGISTRY', registry), \
                 patch('ios_simulator.process_identity', return_value=None):
                self.assertFalse(has_live_owner('exited'))

    def test_template_key_writes_runtime_build_and_short_device(self):
        with tempfile.TemporaryDirectory() as directory:
            output_file = Path(directory) / 'github_output.txt'
            devices = {
                'devices': {
                    'com.apple.CoreSimulator.SimRuntime.iOS-27-0': [
                        {'udid': 'u1', 'name': 'iPhone 17e', 'state': 'Shutdown',
                         'isAvailable': True,
                         'deviceTypeIdentifier': 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e'},
                    ]
                }
            }
            runtimes = {
                'runtimes': [
                    {'identifier': 'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
                     'buildversion': '24A94232'}
                ]
            }

            def fake_check_output(cmd, **kwargs):
                if '--show-sdk-version' in cmd:
                    return '27.1\n'
                if 'runtimes' in cmd:
                    return json.dumps(runtimes)
                return json.dumps(devices)

            env = {
                'GITHUB_OUTPUT': str(output_file),
                'IOS_SIMULATOR_VERSION': '27.0',
                'IOS_SIMULATOR_DEVICE': 'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
            }
            with patch.dict('os.environ', env, clear=False), \
                 patch('ios_simulator.subprocess.check_output', side_effect=fake_check_output):
                ios_simulator.cli(['--template-key'])

            text = output_file.read_text()
            self.assertIn('runtime_id=com.apple.CoreSimulator.SimRuntime.iOS-27-0\n', text)
            self.assertIn('runtime_build=24A94232\n', text)
            self.assertIn('device_type=iPhone-SE-3rd-generation\n', text)

    def test_prepare_from_template_restores_cached_device_and_restarts_service(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            template_dir = root / 'template'
            devices_dir = root / 'Devices'
            registry = root / 'registry'
            output_file = root / 'github_output.txt'

            udid = 'CACHED-UDID-1234'
            (template_dir / udid).mkdir(parents=True)
            (template_dir / udid / 'device.plist').write_bytes(plistlib.dumps({'UDID': udid}))
            (template_dir / 'template.json').write_text(json.dumps({
                'udid': udid,
                'runtime': 'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
                'runtime_build': '24A94232',
                'device_type': 'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
            }))

            with patch.dict('os.environ', {
                'GITHUB_OUTPUT': str(output_file),
                'IOS_SIMULATOR_DEVICES_DIR': str(devices_dir),
            }, clear=False), \
                 patch('ios_simulator.REGISTRY', registry), \
                 patch('ios_simulator.resolve_runtime_and_model', return_value=(
                     'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
                     '24A94232',
                     'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
                     [],
                 )), \
                 patch('ios_simulator._restart_core_simulator_service') as restart, \
                 patch('ios_simulator._wait_for_device', return_value={'udid': udid, 'isAvailable': True}), \
                 patch('ios_simulator.owner_identity', return_value={'pid': 10, 'started': 'now'}):
                ios_simulator.prepare_from_template(template_dir)

            restart.assert_called_once()
            self.assertTrue((devices_dir / udid / 'device.plist').is_file())
            self.assertTrue((registry / f'{udid}.json').is_file())
            text = output_file.read_text()
            self.assertIn(f'udid={udid}\n', text)
            self.assertIn('template_hit=true\n', text)
            self.assertIn('created=true\n', text)

    def test_prepare_from_template_seeds_on_miss_and_stages_shutdown_copy(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            template_dir = root / 'template'
            devices_dir = root / 'Devices'
            output_file = root / 'github_output.txt'
            seeded_udid = 'SEEDED-UDID-5678'
            (devices_dir / seeded_udid).mkdir(parents=True)
            (devices_dir / seeded_udid / 'device.plist').write_bytes(plistlib.dumps({'UDID': seeded_udid}))

            with patch.dict('os.environ', {
                'GITHUB_OUTPUT': str(output_file),
                'IOS_SIMULATOR_DEVICES_DIR': str(devices_dir),
                'IOS_TEMPLATE_SETTLE_SECONDS': '0',
            }, clear=False), \
                 patch('ios_simulator.resolve_runtime_and_model', return_value=(
                     'com.apple.CoreSimulator.SimRuntime.iOS-27-0',
                     '24A94232',
                     'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
                     [],
                 )), \
                 patch('ios_simulator.create', return_value=seeded_udid) as create_mock, \
                 patch('ios_simulator.boot') as boot_mock, \
                 patch('ios_simulator.shutdown') as shutdown_mock, \
                 patch('ios_simulator._wait_for_device', return_value={'udid': seeded_udid, 'state': 'Shutdown'}), \
                 patch('ios_simulator.owner_identity', return_value={'pid': 10, 'started': 'now'}):
                ios_simulator.prepare_from_template(template_dir)

            create_mock.assert_called_once()
            boot_mock.assert_called_once_with(seeded_udid)
            shutdown_mock.assert_called_once_with(seeded_udid, timeout=180)
            self.assertTrue((template_dir / seeded_udid / 'device.plist').is_file())
            meta = json.loads((template_dir / 'template.json').read_text())
            self.assertEqual(meta['udid'], seeded_udid)
            self.assertEqual(meta['runtime_build'], '24A94232')
            text = output_file.read_text()
            self.assertIn(f'udid={seeded_udid}\n', text)
            self.assertIn('template_hit=false\n', text)

    def test_wait_for_template_settle_waits_for_consecutive_idle_samples(self):
        # Busy -> ps timeout (inf) -> idle -> idle -> idle => settles after 3 consecutive idle checks.
        with patch.dict('os.environ', {
            'IOS_TEMPLATE_SETTLE_SECONDS': '1',
            'IOS_TEMPLATE_MAX_SETTLE_SECONDS': '120',
            'IOS_TEMPLATE_IDLE_CPU': '25.0',
        }, clear=False), \
             patch('ios_simulator.quiet_background_daemons') as quiet, \
             patch('ios_simulator._simulator_cpu_percent', side_effect=[85.0, float('inf'), 10.0, 8.0, 5.0]) as cpu, \
             patch('ios_simulator.time.sleep') as sleep:
            ios_simulator._wait_for_template_settle('SEED-1')
        quiet.assert_called_once_with('SEED-1')
        self.assertEqual(cpu.call_count, 5)
        self.assertEqual(sleep.call_count, 5)  # 1 initial + 4 intervals before 3rd idle sample

    def test_simulator_cpu_percent_sums_only_simulator_processes(self):
        ps_out = (
            ' 45.2 /Library/Developer/CoreSimulator/Volumes/iOS_24A/iOS.simruntime/Contents/Resources/RuntimeRoot/usr/libexec/spotlightknowledged\n'
            ' 12.8 /Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS.simruntime/sbin/launchd_sim\n'
            ' 99.0 /Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend\n'
        )
        with patch('ios_simulator.subprocess.check_output', return_value=ps_out):
            total = ios_simulator._simulator_cpu_percent()
        self.assertAlmostEqual(total, 58.0, places=1)
