"""One validation build. Keep raw logs, homes and generated fixtures out of CI artifacts."""
from collections import defaultdict
from pathlib import Path
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

from interactive import CHECKS, decision
from metrics import compare, parse, startup_sample, summarize

BASE = '5efe8dccd6dde042da7452e1a3b28cd5fb58e8b0'
BETA2 = '4cb13a842d0271621eee757d306fe3e33c1dc7e9'
root = Path.cwd()
work = Path(tempfile.mkdtemp(prefix='reader-check-', dir='/tmp'))
out = Path(os.environ.get('READER_REPORT_DIR', work / 'report')).absolute()
out.mkdir(parents=True, exist_ok=True)
app = Path(os.environ.get('APP_BUNDLE', 'Iridecence PDF Reader.app')).absolute()
scratch = Path(os.environ.get('READER_SCRATCH', work / 'build')).absolute()
scratch.mkdir(parents=True, exist_ok=True)
fixtures = work / 'fixtures'
suite = root / 'perf/phase2'
report = dict(status='FAIL', baseline=BASE, beta2=BETA2, beta2_measurements={}, stages=[], interactive='BLOCKED',
              updater='pending', measurements={})
stage = 'setup'


def run(*args, cwd=root, env=None, timeout=600):
    process = subprocess.run(list(map(str, args)), env={**os.environ, **(env or {})}, cwd=cwd,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout)
    text = process.stdout.decode(errors='replace')
    with (work / 'validation.log').open('a') as log:
        log.write(text[-32000:])
    if process.returncode:
        # Keep raw output private. A failure identifies the exact command and local stage.
        raise RuntimeError(f'{Path(args[0]).name} exit {process.returncode}')
    return text


def begin(name):
    global stage
    stage = name
    report['stages'].append(dict(name=name, status='FAIL'))
    print(name, flush=True)
    (out / 'report.json').write_text(json.dumps({**report, 'status': 'RUNNING'}, indent=2))
    (out / 'summary.txt').write_text('RUNNING ' + name + '\n')


def passed():
    report['stages'][-1]['status'] = 'PASS'


def isolated(path):
    for child in ('cache', 'home', 'shots'):
        (path / child).mkdir(parents=True, exist_ok=True)
    return dict(CFFIXED_USER_HOME=str(path / 'home'), IRIDESCENCE_QA_CACHE_DIR=str(path / 'cache'))


def size(bundle):
    return sum(f.stat().st_size for f in bundle.rglob('*') if f.is_file())


def build():
    begin('identity')
    report.update(commit=run('git', 'rev-parse', 'HEAD').strip(), dirty=bool(run('git', 'status', '--porcelain')),
                  model=run('sysctl', '-n', 'hw.model').strip(), os=run('sw_vers', '-buildVersion').strip(),
                  architecture=platform.machine(), xcode=run('xcodebuild', '-version').strip(),
                  swift=run('swift', '--version').splitlines()[0], profile=os.environ.get('PROFILE', 'release'))
    if Path('Cargo.toml').exists() or Path('src').exists():
        raise ValueError('legacy sources')
    passed()
    begin('gate-self-tests')
    run(sys.executable, '-B', 'scripts/qa/test_metrics.py')
    passed()
    begin('swift-build')
    run('swift', 'build', '--scratch-path', scratch / 'swift')
    passed()
    begin('xctest')
    unit = work / 'unit'
    tests = run('swift', 'test', '--scratch-path', scratch / 'swift',
                env=dict(isolated(unit), READER_SELECTION_QA=str(unit / 'shots')))
    names = re.findall(r"Test Case '.*? (test\w+)\]' passed", tests)
    report['passed_tests'] = names
    report['layout_warnings'] = tests.count('Conflicting constraints detected')
    if report['layout_warnings']:
        raise ValueError('layout conflicts')
    beta_tests = {'testReusedOverflowTabTargetsCurrentFileWithoutReloading', 'testSettingsIndexTabControlsAndLiveSync',
                  'testDifferentialSearchEquivalenceAcrossMmapAndInMemory', 'testOCRConcurrentScratchBufferSafety',
                  'testMultiTabStatePreservation25TabsAndDirtyEvictionProtection', 'testTabBarViewReusesPillsAcrossTabSwitches'}
    if len(set(names)) < 93 or not beta_tests <= set(names) or not {'testNativeFilesAndDuplicatesAreAtomic', 'testWorkspaceClickSelection', 'testRuntimeConfigurationSecurityGuards'} <= set(names):
        raise ValueError('incomplete test discovery')
    (out / 'shots').mkdir(exist_ok=True)
    for name in ('selection-light.png', 'selection-dark.png', 'reading-light.png', 'reading-dark.png'):
        shutil.copyfile(unit / 'shots' / name, out / 'shots' / name)
    passed()
    begin('xcode-and-signature')
    run('./build_app.sh', '--bundle-only', env=dict(BUILD_DIR=os.environ.get('BUILD_DIR', str(scratch / 'xcode')),
                                                    APP_BUNDLE=str(app)))
    run('plutil', '-lint', app / 'Contents/Info.plist')
    run('codesign', '--verify', '--deep', '--strict', app)
    if report['profile'] == 'release':
        mode = 'release' if os.environ.get('REQUIRE_SPARKLE_PUBLIC_KEY') == '1' else 'ci'
        run('./scripts/updates/validate-release.sh', '--bundle', app, '--mode', mode)
        report['updater'] = 'Sparkle configuration, signatures and unit tests passed. No live update requested.'
    helper = app / 'Contents/Helpers/IridescenceIndexer'
    if not os.access(helper, os.X_OK):
        raise ValueError('missing indexer executable')
    run('codesign', '--verify', '--strict', helper)
    if not (app / 'Contents/Resources/AppIcon.icns').stat().st_size:
        raise ValueError('missing icon')
    passed()


def smoke():
    begin('bundle-and-pasteboard')
    run(sys.executable, suite / 'fixtures.py', fixtures)
    run('swiftc', '-O', 'scripts/qa/check.swift', '-o', work / 'check')
    test = work / 'QA.app'
    run('ditto', app, test)
    run('/usr/libexec/PlistBuddy', '-c', 'Set :CFBundleIdentifier org.111iridescence.reader.regression',
        test / 'Contents/Info.plist')
    run('./scripts/updates/sign-bundle.sh', '--bundle', test, '--identity', '-')
    launches, switches = [], []
    for i in range(4):
        board = 'reader-qa-' + uuid.uuid4().hex
        env = dict(isolated(work / 'smoke'), READER_QA_BOARD=board, READER_QA_FIXTURES=str(fixtures))
        start = time.monotonic()
        result = run(test / 'Contents/MacOS/Iridescence', env=env, timeout=45)
        if 'probe_ok' not in result:
            raise ValueError('missing smoke marker')
        elapsed = float(re.search(r'^ready ([0-9.]+)', result, re.M)[1]) - start
        if not 0 < elapsed < 45:
            raise ValueError('invalid launch clock')
        launches.append(elapsed * 1000)
        switches.append(float(re.search(r'^switch24 ([0-9.]+)', result, re.M)[1]))
        run(work / 'check', 'files', board, fixtures / 'tabs')
    report.update(first_profile_launch_ms=launches[0], warm_launch_ms=summarize(launches[1:]),
                  switch24_ms=summarize(switches))
    passed()


def probe(source, target, flags):
    native = source / 'Sources/IridescenceNativeCore'
    objects = []
    if native.is_dir():
        flags = [*flags, '-target', 'arm64-apple-macosx26.0', '-I', native / 'include']
        for file in sorted([*native.glob('*.c'), *native.glob('*.s')]):
            obj = work / f'{target.name}-{file.stem}.o'
            cflags = ['-std=c11', '-O3', '-mcpu=apple-m1', '-fno-math-errno'] if file.suffix == '.c' else []
            run('clang', '-arch', 'arm64', '-mmacosx-version-min=26.0', *cflags, '-I', native / 'include',
                '-c', file, '-o', obj)
            objects.append(obj)
    run('swiftc', '-O', '-whole-module-optimization', '-swift-version', '6', *flags, suite / 'Metrics.swift',
        *sorted((source / 'Sources/IridescenceCore').glob('*.swift')), suite / 'main.swift', *objects, '-o', target)


def reference(side, revision, version, build_number):
    original = work / (side + '-sources')
    original.mkdir()
    with (work / 'base.tar').open('wb') as archive:
        subprocess.run(['git', 'archive', revision, 'Sources', 'Tests', 'Resources', 'Iridescence.xcodeproj', 'build_app.sh',
                        'AppIcon.icns', 'scripts/updates', 'Package.swift', 'Package.resolved'], stdout=archive, check=True)
    run('tar', '-xf', work / 'base.tar', '-C', original)
    bundle = work / (side + '.app')
    run('./build_app.sh', cwd=original, env=dict(APP_BUNDLE=str(bundle), BUILD_DIR=str(work / (side + '-build')),
        APP_VERSION=version, APP_BUILD=build_number, PROFILE='release', CODE_SIGN_IDENTITY='-'))
    probe(original, work / side, [])
    return size(bundle)


def matrix():
    begin('reference-and-candidate')
    series = {side: defaultdict(list) for side in ('baseline', 'beta2', 'candidate')}
    series['baseline']['bundle_bytes'].append(reference('baseline', BASE, '2.6.2', '2060299'))
    series['beta2']['bundle_bytes'].append(reference('beta2', BETA2, '3.0.0-beta.2', '3000022'))
    probe(root, work / 'candidate', ['-D', 'READER_COPY_QA'])
    series['candidate']['bundle_bytes'].append(size(app))
    passed()
    begin('bundled-indexer')
    env = isolated(work / 'helper')
    env['IRIDESCENCE_INDEXER_PATH'] = str(app / 'Contents/Helpers/IridescenceIndexer')
    env['IRIDESCENCE_INDEXER_MODE'] = 'helper'
    output = run(work / 'candidate', fixtures, 'helper', env=env, timeout=60)
    if 'helper_ok' not in output:
        raise ValueError('bundled helper failed or fell back to in-process indexing')
    passed()
    # Pair like workloads back to back. Each version goes first equally often.
    rounds = 4
    report['rounds'] = rounds
    launches = 5
    report['launches_per_round'] = launches
    startup = defaultdict(list)

    def record_startup(side, mode, result, full):
        phases = startup_sample(result)
        total = phases.pop('home_ready')
        if full:
            # parse() already counted this launch. Preserve the full-run subset for diagnosis.
            startup[f'{side}.{mode}.full_run_ms'].append(total)
        else:
            series[side][mode + '.home_ready_ms'].append(total)
        for phase, value in phases.items():
            startup[f'{side}.{mode}.{phase}_ms'].append(value)

    for i in range(rounds):
        # Rotate the middle slot as well as reversing each comparison.
        order = (('baseline', 'candidate', 'beta2'), ('beta2', 'candidate', 'baseline'),
                 ('candidate', 'beta2', 'baseline'), ('baseline', 'beta2', 'candidate'))[i]
        for mode in ('text-1000', 'index', 'scan-100', 'geometry'):
            begin(f'{mode}-{i + 1}')
            for side in order:
                dest = work / f'{side}-{mode}-{i}'
                arg = dict(index=dest / 'legacy.bin', geometry=dest / 'shots', **{'scan-100': 15}).get(mode, 1)
                result = run(work / side, fixtures, mode, arg, env=isolated(dest), timeout=180)
                if mode == 'geometry':
                    continue
                for key, value in parse(mode, result).items():
                    series[side][key].append(value)
                if mode != 'index':
                    record_startup(side, mode, result, full=True)
            if mode != 'index' and mode != 'geometry':
                # Same launch code in fresh processes. No retries or discarded samples.
                for j in range(1, launches):
                    for side in (order[::-1] if j % 2 else order):
                        dest = work / f'{side}-{mode}-{i}-home-{j}'
                        result = run(work / side, fixtures, 'home', env=isolated(dest), timeout=45)
                        record_startup(side, mode, result, full=False)
            passed()
    report['startup'] = {key: summarize(values) for key, values in startup.items()}

    # Candidate-only rendering must not warm or evict caches between paired probes.
    begin('regions')
    regions = []
    for i in range(rounds):
        result = run(work / 'candidate', fixtures, 'regions', env=isolated(work / f'regions-{i}'), timeout=180)
        captures = [list(map(float, line.split()[1:])) for line in result.splitlines() if line.startswith('region ')]
        if len(captures) != 20 or captures[-1][1] - captures[4][1] > 64 * 1024**2:
            raise ValueError('capture count or footprint growth')
        regions.extend(row[0] for row in captures)
    report['region_ms'] = summarize(regions)
    passed()
    begin('visual-diff')
    report['visual'] = {}
    report['beta2_visual'] = {}
    shots = out / 'shots'
    shots.mkdir(exist_ok=True)
    for i in range(rounds):
        for width in (740, 900, 1080, 1280):
            for theme in ('light', 'dark'):
                name = f'workspace-{width}-{theme}.png'
                b = work / f'candidate-geometry-{i}/shots' / name
                for side, field in (('baseline', 'visual'), ('beta2', 'beta2_visual')):
                    a = work / f'{side}-geometry-{i}/shots' / name
                    mean, changed = run(work / 'check', a, b).split()
                    report[field][str(i) + '-' + name] = [float(mean), int(changed)]
                    if float(mean) > 6 or int(changed) > 800:
                        raise ValueError('visual regression against ' + side)
                if i == 0:
                    shutil.copyfile(b, shots / name)
                if theme == 'dark':
                    light = b.with_name(name.replace('dark', 'light'))
                    if float(run(work / 'check', light, b).split()[0]) < 10:
                        raise ValueError('missing theme change')
    passed()
    begin('performance-budgets')
    for side, field in (('baseline', 'measurements'), ('beta2', 'beta2_measurements')):
        if series[side].keys() != series['candidate'].keys():
            raise ValueError('different measurement sets')
        for key, values in series[side].items():
            expected = 1 if key == 'bundle_bytes' else rounds
            if key.endswith('.home_ready_ms'):
                expected *= launches
            if len(values) != expected or len(series['candidate'][key]) != expected:
                raise ValueError('unpaired samples')
            report[field][key] = compare(key, values, series['candidate'][key])
    if any(v['status'] == 'FAIL' for field in ('measurements', 'beta2_measurements') for v in report[field].values()):
        raise ValueError('regression')
    passed()


def interactive():
    begin('interactive-evidence')
    evidence = json.loads(os.environ.get('READER_INTERACTIVE_REPORT', '{}'))
    status = decision(report, evidence, os.environ)
    report['interactive'] = status
    report['stages'][-1]['status'] = status
    if status == 'BLOCKED':
        report['status'] = 'BLOCKED'
        raise ValueError('missing interactive evidence for clean commit')
    if status == 'WAIVED':
        report['interactive_exception'] = evidence['exception']
        report['unobserved'] = list(CHECKS)
        print('::warning::Interactive QA waived for beta 3 only. See release notes.', flush=True)


print('Local diagnostics', work, flush=True)
try:
    build()
    smoke()
    matrix()
    if '--release' in sys.argv or os.environ.get('READER_RELEASE') == '1':
        interactive()
    report['status'] = 'PASS'
except Exception as error:
    print('Stopped at', stage, type(error).__name__, str(error)[:200] if isinstance(error, (RuntimeError, ValueError)) else '')
finally:
    report['exit_code'] = int(report['status'] != 'PASS')
    (out / 'report.json').write_text(json.dumps(report, indent=2, allow_nan=False))
    automation = 'PASS' if report['status'] == 'BLOCKED' and stage == 'interactive-evidence' else report['status']
    lines = [automation + ' automated gates', 'Interactive ' + report['interactive']]
    if report.get('layout_warnings'):
        lines.append('FAIL AppKit constraint conflict')
    lines.extend(s['status'] + ' ' + s['name'] for s in report['stages'])
    for version, field in (('2.6.2', 'measurements'), ('3.0.0-beta.2', 'beta2_measurements')):
        lines.append('Reference ' + version)
        for key, entry in report[field].items():
            why = ''.join(' ' + reason for reason in entry['reasons'])
            lines.append(f"{entry['status']} {key} {entry['baseline']['median']:.4f} -> {entry['candidate']['median']:.4f}{why}")
    (out / 'summary.txt').write_text('\n'.join(lines) + '\n')
    print(*lines, sep='\n')
    print('QA report', out)
    # This directory was created exclusively by this invocation. Keep local diagnostics on failures.
    if report['status'] == 'PASS':
        for directory in work.iterdir():
            if directory.is_dir() and directory != out and directory not in out.parents and directory not in app.parents:
                shutil.rmtree(directory, ignore_errors=True)
        (work / 'base.tar').unlink(missing_ok=True)
sys.exit(report['exit_code'])
