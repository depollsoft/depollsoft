#!/usr/bin/env python3
"""Capture Pitch Perfect's Apple Watch app on a disposable watch simulator."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
import uuid

from PIL import Image
from capture import APPS, WATCH_SCENES, WATCH_SIZE, NativeCaptureError, ios_simulator, native_capture, output, run, run_owned
from release import ROOT, fingerprint, git, write_json

DEVICE = 'Apple Watch Series 12 (46mm)'
BUNDLE = APPS['pitchperfect']['bundle_id'] + '.watchkitapp'
# Each scene's range (F to F or not) and the cells it holds down.
SCENES = dict(zip(WATCH_SCENES, [('NO', '9'), ('NO', '0,4,7,10'), ('YES', '0,7')]))


def watch_runtime(sdk, runtimes):
    limit = tuple(map(int, sdk.split('.')))[:2]
    candidates = [(tuple(map(int, item['version'].split('.')))[:2], item['identifier']) for item in runtimes
                  if item.get('isAvailable') and item['name'].startswith('watchOS')]
    candidates = [item for item in candidates if item[0] <= limit]
    if not candidates:
        raise ValueError('Install a watchOS simulator runtime supported by the selected Xcode '
                         '(xcodebuild -downloadPlatform watchOS)')
    return max(candidates)[1]


def wait_for_file(path, timeout=90):
    deadline = time.monotonic() + timeout
    while not path.exists():
        if time.monotonic() > deadline:
            raise NativeCaptureError(f'The watch app never showed its scene: {path}')
        time.sleep(.5)


def capture_scenes(app_path, dest, env):
    """Capture the real watch app. It presses its own notes (WatchStoreScene.swift):
    simctl can't touch the screen, and the simulator has one finger anyway."""
    dest.mkdir(parents=True, exist_ok=True)
    sdk = output('xcrun', '--sdk', 'watchsimulator', '--show-sdk-version')
    runtime = watch_runtime(sdk, json.loads(output('xcrun', 'simctl', 'list', 'runtimes', '-j'))['runtimes'])
    with ios_simulator.allocation():
        ios_simulator.clean_abandoned()
        udid = ios_simulator.create(f'Store-pitchperfect-watch-{uuid.uuid4()}', DEVICE, runtime)

    def take(attempt):
        if attempt:
            ios_simulator.shutdown(udid)
            run('xcrun', 'simctl', 'erase', udid, timeout=60)
        ios_simulator.boot(udid)
        for scene, (high_range, cells) in SCENES.items():
            # Reinstalling clears the last scene's marker and saved range.
            subprocess.run(['xcrun', 'simctl', 'uninstall', udid, BUNDLE], check=False, timeout=60)
            run('xcrun', 'simctl', 'install', udid, app_path, timeout=180)
            run('xcrun', 'simctl', 'launch', udid, BUNDLE,
                '-depollsoft.pitchperfect.isFToF', high_range,
                env=dict(env, SIMCTL_CHILD_WATCH_STORE_CELLS=cells), timeout=180)
            data = output('xcrun', 'simctl', 'get_app_container', udid, BUNDLE, 'data')
            wait_for_file(Path(data) / 'Documents/store-scene-ready')
            target = dest / f'{scene}.png'
            run('xcrun', 'simctl', 'io', udid, 'screenshot', '--type=png', '--mask=ignored', target, timeout=60)
            with Image.open(target) as image:
                image.convert('RGB').save(target)

    try:
        native_capture('pitchperfect', 'watch', take, simulator=True)
    finally:
        ios_simulator.delete(udid)


def build(env):
    derived = ROOT / 'build/release/DerivedData/watch'
    packages = os.environ.get('XCODE_SOURCE_PACKAGES_PATH', '').strip() or ROOT / 'build/release/SourcePackages'
    run_owned('xcodebuild', '-quiet', 'build', *(['-jobs', '2'] if os.environ.get('CI') == 'true' else []),
              '-workspace', ROOT / 'iOS/iOS.xcworkspace', '-scheme', 'PitchPerfectWatch',
              '-derivedDataPath', derived, '-clonedSourcePackagesDirPath', packages,
              '-onlyUsePackageVersionsFromResolvedFile', '-skipPackagePluginValidation',
              '-destination', 'generic/platform=watchOS Simulator', f'ARCHS={os.uname().machine}',
              'CODE_SIGNING_ALLOWED=NO', 'COMPILER_INDEX_STORE_ENABLE=NO', env=env, timeout=1200)
    return derived / 'Build/Products/Debug-watchsimulator/PitchPerfectWatch.app'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    evidence = {'source_sha': git('rev-parse', 'HEAD'), 'source_fingerprint': fingerprint()}
    env = dict(os.environ)
    capture_scenes(build(env), args.output, env)
    if (git('rev-parse', 'HEAD'), fingerprint()) != tuple(evidence.values()):
        raise ValueError('Source changed during watch capture; rerun from a stable checkout')
    for scene in SCENES:
        path = args.output / f'{scene}.png'
        with Image.open(path) as image:
            if image.size != WATCH_SIZE:
                raise ValueError(f'Unexpected watch size: {image.size}')
        write_json(args.output / f'{scene}.json',
                   {**evidence, 'sha256': hashlib.sha256(path.read_bytes()).hexdigest()})


if __name__ == '__main__':
    main()
