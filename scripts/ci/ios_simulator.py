#!/usr/bin/env python3
"""Select or create a test iOS Simulator without leaking state across runs."""
from contextlib import contextmanager
import fcntl
import json
import plistlib
import os
import re
import shutil
from pathlib import Path
import subprocess
import sys
import time
import uuid


REGISTRY = Path('/tmp/depollsoft-ios-devices')
RESERVED_NAME = re.compile(
    r'(Store-(pitchperfect|tagmaster)-(iphone|ipad)(-[a-f0-9-]{36})?|Depollsoft-Test-[a-f0-9-]{36})'
)


def is_reserved_name(name):
    return bool(RESERVED_NAME.fullmatch(name or ''))


def is_reusable_device(device):
    """True only for stock, available, shut-down iPhone simulators with no live owner."""
    name = device.get('name', '')
    udid = device.get('udid', '')
    model = device.get('deviceTypeIdentifier', '')
    return (bool(device.get('isAvailable'))
            and bool(udid)
            and device.get('state') == 'Shutdown'
            and '.iPhone-' in model
            and not is_reserved_name(name)
            and not name.startswith(('Store-', 'Depollsoft-'))
            and not has_live_owner(udid))


def device_rank(model):
    """Prefer compact base iPhones to minimize framebuffer memory on CI VMs."""
    if '.iPhone-SE' in model:
        return (4, model)
    if re.search(r'\.iPhone-\d+e$', model):
        return (3, model)
    if re.search(r'\.iPhone-\d+$', model):
        return (2, model)
    if not any(token in model for token in ('-Max', '-Duo')):
        return (1, model)
    return (0, model)


@contextmanager
def allocation():
    # Protect only bookkeeping and allocation, never a build or test execution.
    with Path('/tmp/depollsoft-ios-simulator.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def process_identity(pid):
    result = subprocess.run(['ps', '-p', str(pid), '-o', 'ppid=', '-o', 'lstart=', '-o', 'comm='],
                            text=True, capture_output=True, timeout=5,
                            env=dict(os.environ, LC_ALL='C'))
    fields = result.stdout.strip().split(None, 6)
    if result.returncode or len(fields) != 7:
        return None
    return {'pid': pid, 'parent': int(fields[0]), 'started': ' '.join(fields[1:6]),
            'command': fields[6]}


def owner_identity(*, parent=False):
    # Runner.Worker lives for the entire Actions job, including the gaps between
    # shell steps. Process start time guards against reuse of its PID.
    pid = os.getpid()
    if os.environ.get('GITHUB_ACTIONS') == 'true':
        while pid > 1:
            identity = process_identity(pid)
            if not identity:
                break
            if Path(identity['command']).name == 'Runner.Worker':
                return identity
            pid = identity['parent']
        raise RuntimeError('Cannot identify the Actions job process owning this simulator')
    identity = process_identity(os.getppid() if parent else pid)
    if not identity:
        raise RuntimeError('Cannot identify the simulator owner process')
    return identity


def has_live_owner(udid):
    path = REGISTRY / (udid + '.json')
    if not path.exists():
        return False
    owner = json.loads(path.read_text())
    current = process_identity(owner['pid'])
    return current is not None and current['started'] == owner['started']


def create(name, model, runtime, owner=None):
    # Caller holds allocation() until creation and registration both finish.
    owner = owner or owner_identity()
    xcrun = os.environ.get('XCRUN', 'xcrun')
    udid = subprocess.check_output([xcrun, 'simctl', 'create', name, model, runtime],
                                   text=True, timeout=60).strip()
    try:
        REGISTRY.mkdir(mode=0o700, exist_ok=True)
        (REGISTRY / (udid + '.json')).write_text(json.dumps(owner))
    except BaseException:
        delete(udid)
        raise
    return udid


def delete(udid):
    xcrun = os.environ.get('XCRUN', 'xcrun')
    # A stuck shutdown must not prevent trying to delete our own device.
    try:
        shutdown(udid)
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Simulator shutdown did not complete: {error}', flush=True)
    subprocess.run([xcrun, 'simctl', 'delete', udid], check=True, timeout=30)
    (REGISTRY / (udid + '.json')).unlink(missing_ok=True)


def clean_abandoned():
    """Under allocation(), reclaim only owned devices whose job has exited."""
    xcrun = os.environ.get('XCRUN', 'xcrun')
    try:
        devices = json.loads(subprocess.check_output(
            [xcrun, 'simctl', 'list', 'devices', '-j'], text=True, timeout=60))['devices']
    except subprocess.TimeoutExpired:
        # Discovery can hang when abandoned simulators exhaust host resources.
        # Read only Apple's device metadata to recover our exact reserved names;
        # still ask simctl to shut down/delete them, never remove files ourselves.
        print('Simulator discovery stalled; reading device metadata for capture cleanup', flush=True)
        devices = {'local': []}
        for path in (Path.home() / 'Library/Developer/CoreSimulator/Devices').glob('*/device.plist'):
            device = plistlib.loads(path.read_bytes())
            if device.get('UDID') == path.parent.name:
                devices['local'].append({'name': device.get('name', ''), 'udid': device['UDID']})
    failures = []
    for available in devices.values():
        for device in available:
            # A maintainer can explicitly retire a legacy shared CI device
            # which predates ownership records. Preserve its data and all
            # other unregistered devices; never stop a registered live job.
            if (device['udid'] == os.environ.get('IOS_LEGACY_SIMULATOR_UDID')
                    and device.get('state') == 'Booted'
                    and not has_live_owner(device['udid'])):
                print(f"Retiring legacy CI simulator: {device['name']} ({device['udid']})", flush=True)
                shutdown(device['udid'])
            if is_reserved_name(device['name']) and not has_live_owner(device['udid']):
                print(f"Removing abandoned simulator: {device['name']} ({device['udid']})", flush=True)
                try:
                    delete(device['udid'])
                except (subprocess.SubprocessError, OSError) as error:
                    failures.append(str(error))
    if failures:
        raise RuntimeError('Could not clean abandoned simulators: ' + '; '.join(failures))


QUIET_SIMULATOR_DAEMONS = (
    'com.apple.intelligencecontextd',
    'com.apple.calaccessd',
    'com.apple.spotlightknowledged',
    'com.apple.spotlightknowledged.updater',
    'com.apple.corespotlightservice',
    'com.apple.photoanalysisd',
    'com.apple.mediaanalysisd',
    'com.apple.suggestd',
    'com.apple.siriinferenced',
    'com.apple.fitnesscoachingd',
    'com.apple.fitnessintelligenced',
    'com.apple.triald',
    'com.apple.linkd',
    'com.apple.amsengagementd',
    'com.apple.appstored',
    'com.apple.swcd',
)


def quiet_background_daemons(udid):
    """Best-effort disable of heavy simulator indexers that starve 3-core CI VMs."""
    xcrun = os.environ.get('XCRUN', 'xcrun')
    # Only disable (persists in the device's launchd state across boots); avoid
    # synchronous `launchctl bootout`, which regularly blocks past timeout on iOS 27.
    script = 'for s in "$@"; do launchctl disable "system/$s" 2>/dev/null || true; done'
    try:
        started = time.monotonic()
        subprocess.run(
            [xcrun, 'simctl', 'spawn', udid, '/bin/sh', '-c', script, '_', *QUIET_SIMULATOR_DAEMONS],
            capture_output=True, text=True, timeout=30,
        )
        print(
            f'Disabled {len(QUIET_SIMULATOR_DAEMONS)} noisy simulator daemons in '
            f'{time.monotonic() - started:.1f}s',
            flush=True,
        )
    except (subprocess.SubprocessError, OSError) as error:
        print(f'Simulator background daemon quieting skipped: {error}', flush=True)


def _simulator_cpu_percent():
    """Return total %CPU used by simulator runtime processes on this host."""
    try:
        output = subprocess.check_output(['ps', '-axo', '%cpu=,comm='], text=True, timeout=15)
    except subprocess.TimeoutExpired:
        return float('inf')
    except (subprocess.SubprocessError, OSError):
        return None
    total = 0.0
    for line in output.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2:
            continue
        cpu_str, comm = parts
        if ('CoreSimulator' in comm or 'SimRuntime' in comm or '.simruntime/' in comm
                or 'launchd_sim' in comm):
            try:
                total += float(cpu_str)
            except ValueError:
                pass
    return total


def _wait_for_template_settle(udid):
    """Wait for first-boot simulator background indexing to settle before caching."""
    min_settle = int(os.environ.get('IOS_TEMPLATE_SETTLE_SECONDS', '15'))
    if min_settle <= 0:
        return
    max_settle = max(min_settle, int(os.environ.get('IOS_TEMPLATE_MAX_SETTLE_SECONDS', '180')))
    idle_threshold = float(os.environ.get('IOS_TEMPLATE_IDLE_CPU', '25.0'))
    started = time.monotonic()
    time.sleep(min_settle)
    consecutive_idle = 0
    last_cpu = None
    while time.monotonic() - started < max_settle:
        last_cpu = _simulator_cpu_percent()
        if last_cpu is None:
            break
        if last_cpu <= idle_threshold:
            consecutive_idle += 1
            if consecutive_idle >= 3:
                print(
                    f'Simulator template settled after {time.monotonic() - started:.0f}s '
                    f'(sim CPU {last_cpu:.1f}%)',
                    flush=True,
                )
                quiet_background_daemons(udid)
                return
        else:
            consecutive_idle = 0
        time.sleep(5)
    elapsed = time.monotonic() - started
    cpu_note = f' (sim CPU {last_cpu:.1f}%)' if last_cpu is not None and last_cpu != float('inf') else ''
    print(f'Simulator template settle finished after {elapsed:.0f}s{cpu_note}', flush=True)
    quiet_background_daemons(udid)


def boot(udid):
    xcrun = os.environ.get('XCRUN', 'xcrun')
    print(f'Booting test simulator {udid}', flush=True)
    # -b boots a stopped device and also succeeds when it is already running.
    # A fresh iOS 26 device can spend several minutes in LaunchServices
    # data migration on hosted runners, before any app or test can start.
    result = subprocess.run([xcrun, 'simctl', 'bootstatus', udid, '-b'], check=True,
                            timeout=600, capture_output=True, text=True)
    print(result.stdout, end='', flush=True)
    # CoreSimulator can report migration failure with exit status zero even
    # when native apps launch successfully. Let actual test/capture readiness
    # checks decide success; preserve this diagnostic instead of rejecting it.
    if 'Data Migration Failed' in result.stdout:
        print('CoreSimulator reported migration errors; native tests will verify readiness', flush=True)
    if result.stderr:
        print(result.stderr, file=sys.stderr, flush=True)
    if os.environ.get('IOS_SIMULATOR_QUIET_DAEMONS') == 'true':
        quiet_background_daemons(udid)


def shutdown(udid, timeout=30):
    xcrun = os.environ.get('XCRUN', 'xcrun')
    print(f'Shutting down test simulator {udid}', flush=True)
    result = subprocess.run([xcrun, 'simctl', 'shutdown', udid],
                            capture_output=True, text=True, timeout=timeout)
    if result.returncode and 'current state: Shutdown' not in result.stderr:
        print(result.stderr, flush=True)
        result.check_returncode()


def main(reuse_existing=None):
    xcrun = os.environ.get('XCRUN', 'xcrun')
    if reuse_existing is None:
        # Ephemeral GitHub-hosted VMs start clean and are discarded after the job,
        # so reusing a stock Shutdown simulator skips simctl create/delete and
        # cold container initialization. Self-hosted runners and local machines
        # always create and delete an owned device to avoid stale app data.
        reuse_existing = os.environ.get('RUNNER_ENVIRONMENT') == 'github-hosted'

    def output(*args):
        return subprocess.check_output([xcrun, *args], text=True, timeout=60).strip()

    sdk = tuple(map(int, output('--sdk', 'iphonesimulator', '--show-sdk-version').split('.')))[:2]
    requested = os.environ.get('IOS_SIMULATOR_VERSION') or None
    devices = json.loads(output('simctl', 'list', 'devices', 'available', '-j'))['devices']
    runtimes = []
    for runtime, available in devices.items():
        # Plain iOS runtimes only (…SimRuntime.iOS-27-0). Images can also carry a
        # device-specific runtime such as …iOS-27-1-iPhone19-…, which only its own
        # device type can use.
        match = re.fullmatch(r'.*\.iOS-(\d+)-(\d+)(?:-\d+)?', runtime)
        if not match:
            continue
        version = (int(match[1]), int(match[2]))
        if requested and version != tuple(map(int, requested.split('.')))[:2]:
            continue
        if version > sdk:
            continue
        iphones = [device for device in available
                   if device.get('isAvailable') and '.iPhone-' in device.get('deviceTypeIdentifier', '')]
        if iphones:
            runtimes.append((version, runtime, iphones))
    if not runtimes:
        raise RuntimeError('No available iPhone runtime supported by the selected Xcode')
    _, runtime, iphones = max(runtimes)
    requested_model = os.environ.get('IOS_SIMULATOR_DEVICE') or None

    if reuse_existing:
        reusable = [device for device in iphones if is_reusable_device(device)]
        if requested_model:
            reusable = [device for device in reusable
                        if device.get('deviceTypeIdentifier') == requested_model]
        if reusable:
            chosen = max(reusable, key=lambda d: (device_rank(d.get('deviceTypeIdentifier', '')), d.get('udid', '')))
            udid = chosen['udid']
            model = chosen['deviceTypeIdentifier']
            owner = owner_identity(parent=True)
            REGISTRY.mkdir(mode=0o700, exist_ok=True)
            reservation = REGISTRY / (udid + '.json')
            reservation.write_text(json.dumps(owner))
            try:
                with Path(os.environ['GITHUB_OUTPUT']).open('a') as stream:
                    stream.write(
                        f'udid={udid}\n'
                        f'destination=platform=iOS Simulator,id={udid}\n'
                        f'created=false\n'
                    )
            except BaseException:
                reservation.unlink(missing_ok=True)
                raise
            print(f"Reusing existing simulator {chosen.get('name', udid)}: {udid} ({model}, {runtime})")
            return

    default_model = max((device['deviceTypeIdentifier'] for device in iphones), key=device_rank)
    # simctl create validates model/runtime compatibility, including models
    # with no saved device on the runner.
    model = requested_model or default_model
    name = f'Depollsoft-Test-{uuid.uuid4()}'
    udid = create(name, model, runtime, owner_identity(parent=True))
    try:
        with Path(os.environ['GITHUB_OUTPUT']).open('a') as stream:
            stream.write(
                f'udid={udid}\n'
                f'destination=platform=iOS Simulator,id={udid}\n'
                f'created=true\n'
            )
    except BaseException:
        delete(udid)
        raise
    print(f'Created {name}: {udid} ({model}, {runtime})')


def _devices_root():
    override = os.environ.get('IOS_SIMULATOR_DEVICES_DIR')
    if override:
        return Path(override)
    return Path.home() / 'Library/Developer/CoreSimulator/Devices'


def _copy_device_dir(src, dst):
    # APFS copy-on-write clone (-cR) copies a ~900 MB simulator folder in <0.5s
    # while keeping the cached template immutable; fall back if non-APFS.
    result = subprocess.run(['cp', '-cR', str(src), str(dst)],
                            capture_output=True, text=True)
    if result.returncode != 0:
        if dst.exists():
            shutil.rmtree(dst)
        shutil.copytree(src, dst, symlinks=True)


def _find_device(udid, xcrun=None):
    xcrun = xcrun or os.environ.get('XCRUN', 'xcrun')
    devices = json.loads(subprocess.check_output(
        [xcrun, 'simctl', 'list', 'devices', '-j'], text=True, timeout=60))['devices']
    for available in devices.values():
        for device in available:
            if device.get('udid') == udid:
                return device
    return None


def _restart_core_simulator_service():
    subprocess.run(['killall', '-9', 'com.apple.CoreSimulator.CoreSimulatorService'],
                   check=False, capture_output=True, text=True, timeout=15)


def _wait_for_device(udid, *, predicate, timeout=20, interval=0.5, xcrun=None):
    deadline = time.monotonic() + timeout
    while True:
        try:
            device = _find_device(udid, xcrun=xcrun)
        except (subprocess.SubprocessError, OSError, json.JSONDecodeError):
            device = None
        if device is not None and predicate(device):
            return device
        if time.monotonic() >= deadline:
            return None
        time.sleep(interval)


def resolve_runtime_and_model():
    xcrun = os.environ.get('XCRUN', 'xcrun')

    def output(*args):
        return subprocess.check_output([xcrun, *args], text=True, timeout=60).strip()

    sdk = tuple(map(int, output('--sdk', 'iphonesimulator', '--show-sdk-version').split('.')))[:2]
    requested = os.environ.get('IOS_SIMULATOR_VERSION') or None
    devices = json.loads(output('simctl', 'list', 'devices', 'available', '-j'))['devices']
    runtimes_raw = json.loads(output('simctl', 'list', 'runtimes', '-j')).get('runtimes', [])
    build_by_id = {r.get('identifier'): r.get('buildversion') for r in runtimes_raw if r.get('identifier')}

    runtimes = []
    for runtime, available in devices.items():
        # Plain iOS runtimes only (…SimRuntime.iOS-27-0). Images can also carry a
        # device-specific runtime such as …iOS-27-1-iPhone19-…, which only its own
        # device type can use.
        match = re.fullmatch(r'.*\.iOS-(\d+)-(\d+)(?:-\d+)?', runtime)
        if not match:
            continue
        version = (int(match[1]), int(match[2]))
        if requested and version != tuple(map(int, requested.split('.')))[:2]:
            continue
        if version > sdk:
            continue
        iphones = [device for device in available
                   if device.get('isAvailable') and '.iPhone-' in device.get('deviceTypeIdentifier', '')]
        if iphones:
            runtimes.append((version, runtime, iphones))
    if not runtimes:
        raise RuntimeError('No available iPhone runtime supported by the selected Xcode')
    _, runtime, iphones = max(runtimes)
    requested_model = os.environ.get('IOS_SIMULATOR_DEVICE') or None
    default_model = max((device['deviceTypeIdentifier'] for device in iphones), key=device_rank)
    model = requested_model or default_model
    runtime_build = build_by_id.get(runtime) or runtime.rsplit('.', 1)[-1]
    return runtime, runtime_build, model, iphones


def template_key():
    runtime, runtime_build, model, _ = resolve_runtime_and_model()
    short_device = model.rsplit('.', 1)[-1]
    with Path(os.environ['GITHUB_OUTPUT']).open('a') as stream:
        stream.write(
            f'runtime_id={runtime}\n'
            f'runtime_build={runtime_build}\n'
            f'device_type={short_device}\n'
        )
    print(f'Simulator template key: {runtime} ({runtime_build}), {short_device}', flush=True)


def prepare_from_template(template_dir):
    template_path = Path(template_dir)
    runtime, runtime_build, model, _ = resolve_runtime_and_model()
    devices_root = _devices_root()
    meta_path = template_path / 'template.json'

    if meta_path.is_file():
        try:
            meta = json.loads(meta_path.read_text())
            udid = meta.get('udid', '')
            src = template_path / udid
            if (udid
                    and meta.get('runtime') == runtime
                    and meta.get('runtime_build') == runtime_build
                    and meta.get('device_type') == model
                    and (src / 'device.plist').is_file()):
                devices_root.mkdir(parents=True, exist_ok=True)
                dst = devices_root / udid
                if dst.exists():
                    shutil.rmtree(dst)
                _copy_device_dir(src, dst)
                _restart_core_simulator_service()
                found = _wait_for_device(
                    udid,
                    predicate=lambda d: d.get('isAvailable', True),
                    timeout=20,
                )
                if found is not None:
                    owner = owner_identity(parent=True)
                    REGISTRY.mkdir(mode=0o700, exist_ok=True)
                    (REGISTRY / (udid + '.json')).write_text(json.dumps(owner))
                    with Path(os.environ['GITHUB_OUTPUT']).open('a') as stream:
                        stream.write(
                            f'udid={udid}\n'
                            f'destination=platform=iOS Simulator,id={udid}\n'
                            f'created=true\n'
                            f'template_hit=true\n'
                        )
                    print(f'Restored pre-booted simulator template {udid} ({model}, {runtime_build})', flush=True)
                    return
                print(f'CoreSimulator did not discover restored template {udid}; falling back to fresh seed.', flush=True)
                shutil.rmtree(dst, ignore_errors=True)
            else:
                print('Cached simulator template metadata mismatch; seeding fresh template.', flush=True)
        except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
            print(f'Failed to restore simulator template ({error}); falling back to fresh seed.', flush=True)

    # Cache miss (or restore failed): create, boot through Data Migration,
    # settle briefly, shut down cleanly, and stage an immutable template copy.
    name = f'Depollsoft-Test-{uuid.uuid4()}'
    udid = create(name, model, runtime, owner_identity(parent=True))
    try:
        print(f'Seeding pre-booted simulator template {udid} ({model}, {runtime_build})', flush=True)
        boot(udid)
        _wait_for_template_settle(udid)
        try:
            shutdown(udid, timeout=180)
            stopped = _wait_for_device(udid, predicate=lambda d: d.get('state') == 'Shutdown', timeout=60)
            src = devices_root / udid
            if stopped is not None and (src / 'device.plist').is_file():
                if template_path.exists():
                    shutil.rmtree(template_path)
                template_path.mkdir(parents=True, exist_ok=True)
                _copy_device_dir(src, template_path / udid)
                (template_path / 'template.json').write_text(json.dumps({
                    'udid': udid,
                    'runtime': runtime,
                    'runtime_build': runtime_build,
                    'device_type': model,
                }))
                print(f'Staged clean shutdown simulator template at {template_path}', flush=True)
            else:
                print(f'Warning: simulator {udid} did not settle cleanly to Shutdown; skipping template staging.', flush=True)
        except (OSError, subprocess.SubprocessError) as error:
            print(f'Warning: could not stage simulator template ({error}); recreating a clean simulator.', flush=True)
            try:
                delete(udid)
            except (OSError, subprocess.SubprocessError):
                pass
            udid = create(f'Depollsoft-Test-{uuid.uuid4()}', model, runtime, owner_identity(parent=True))

        with Path(os.environ['GITHUB_OUTPUT']).open('a') as stream:
            stream.write(
                f'udid={udid}\n'
                f'destination=platform=iOS Simulator,id={udid}\n'
                f'created=true\n'
                f'template_hit=false\n'
            )
    except BaseException:
        delete(udid)
        raise


def cli(argv=None):
    args = sys.argv[1:] if argv is None else list(argv)
    if len(args) == 2 and args[0] == '--delete':
        delete(args[1])
    elif len(args) == 2 and args[0] == '--shutdown':
        shutdown(args[1])
        (REGISTRY / (args[1] + '.json')).unlink(missing_ok=True)
    elif args == ['--template-key']:
        template_key()
    elif len(args) == 2 and args[0] == '--template-dir':
        with allocation():
            clean_abandoned()
            prepare_from_template(args[1])
    elif len(args) == 0:
        with allocation():
            clean_abandoned()
            main()
    elif args == ['--reuse-existing']:
        with allocation():
            clean_abandoned()
            main(reuse_existing=True)
    else:
        raise SystemExit(
            'Usage: ios_simulator.py [--reuse-existing | --template-key | '
            '--template-dir PATH | --shutdown UDID | --delete UDID]'
        )


if __name__ == '__main__':
    cli()
