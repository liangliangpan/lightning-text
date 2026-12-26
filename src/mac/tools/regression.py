#!/usr/bin/env python3
"""Smoke-test the shipping app, then run the suite in an isolated instrumented Release."""
import sys
import shutil
import os
from pathlib import Path
import re
import subprocess
import tempfile


def run_suite(mac, binary):
    source = (mac / 'sources/lightning_text/main.swift').read_text()
    cases = [[flag] for flag in re.findall(r'arguments\.contains\("(--\w+test)"\)', source)]
    if not cases:
        raise SystemExit('No checks found in main.swift.')
    cases.append(['--diagramtest', '--large-diagram'])
    cases.append(['git-history'])
    cases.append(['ai-service'])
    failures = []
    for flags in cases:
        name = ' '.join(flags)
        with tempfile.TemporaryDirectory(prefix='lightningtext-test-') as home:
            env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home)
            for key in ('LT_STRESS_WRITER', 'LT_TOOLS_PREVIEW', 'LT_GIT_PREVIEW', 'LT_SETTINGS_PREVIEW'):
                env.pop(key, None)
            try:
                args = [str(binary)] + flags
                if name == 'ai-service':
                    args = [sys.executable, 'tools/ai_service_test.py', str(binary.parents[1] / 'Helpers/LightningTextAI')]
                if name == 'git-history':
                    probe = Path(home) / 'git-history-test'
                    subprocess.run(['tools/swift_tool.sh', 'swiftc', '-swift-version', '5',
                                    'git_history/repository.swift', 'git_history/sync.swift', 'tools/git_history_test.swift',
                                    '-o', str(probe)], cwd=mac, check=True, timeout=120)
                    args = [str(probe)]
                run = subprocess.run(args, env=env, cwd=mac, timeout=240,
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                     text=True, errors='replace')
            except subprocess.CalledProcessError:
                failures.append(name)
                print(name, 'could not compile', flush=True)
                continue
            except subprocess.TimeoutExpired:
                failures.append(name)
                print(name, 'timed out', flush=True)
                continue
            output = run.stdout.strip()
            if run.returncode or re.search(r'\bFAIL\b|\b[1-9]\d* failures|❌', output):
                failures.append(name)
                print(name, 'failed', run.returncode, output[-2500:], flush=True)
            else:
                print(name, output.split('\n')[-1][:160], flush=True)
    print(f'{len(cases)-len(failures)}/{len(cases)} passed', ', '.join(failures))
    return int(bool(failures))


def smoke(app):
    binary = app / 'Contents/MacOS/LightningText'
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
    with tempfile.TemporaryDirectory(prefix='lt-smoke-') as home:
        env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home, LT_BENCH_VERIFY='1')
        sample = Path(home) / 'unicode.txt'
        original = ('LightningText 文字 字\n' * 80).encode()
        sample.write_bytes(original)
        result = subprocess.run([str(binary), '--bench', str(sample)], env=env, capture_output=True,
                                timeout=45, text=True, check=True)
        if 'roundtrip and plug-ins verified' not in result.stdout or sample.read_bytes() != original:
            raise RuntimeError('Release save/reopen or plug-in check failed')
        subprocess.run([str(binary), '--preview', str(Path(home) / 'window')], env=env, timeout=30, check=True)
        for suffix in ('', '-find', '-palette'):
            if (Path(home) / ('window' + suffix + '.png')).stat().st_size < 1024:
                raise RuntimeError('Release preview failed')
    print('Shipping app verified: launch, edit, save, reopen, plug-ins, find and palette', flush=True)


def main():
    mac = Path(__file__).resolve().parent.parent
    app = mac.parents[1] / 'build/mac/LightningText.app'
    if not app.exists():
        raise SystemExit('Run ./src/build.sh release first.')
    smoke(app)
    if sys.argv[1:] == ['--smoke']:
        return 0
    if len(sys.argv) != 1:
        raise SystemExit('Usage: regression.py [--smoke]')
    # Match production optimization and resources without installing test code.
    with tempfile.TemporaryDirectory(prefix='lt-regression-') as work:
        test_app = Path(work) / 'LightningText.app'
        shutil.copytree(app, test_app, symlinks=True)
        build = [str(mac / 'tools/swift_tool.sh'), 'build', '--package-path', str(mac),
                 '--scratch-path', str(Path(work) / 'scratch'), '-c', 'release', '-Xswiftc', '-DLIGHTNINGTEXT_TESTS']
        subprocess.run(build, check=True)
        folder = subprocess.check_output(build + ['--show-bin-path'], text=True).strip()
        binary = test_app / 'Contents/MacOS/LightningText'
        shutil.copy2(Path(folder) / 'LightningText', binary)
        # cfprefsd can resolve UserDefaults by bundle ID even with CFFIXED_USER_HOME.
        # Keep the AI Hub layout and last-chat fixtures out of the user's preferences.
        domain = 'com.local.lightningtext.' + Path(work).name.replace('_', '-')
        subprocess.run(['plutil', '-replace', 'CFBundleIdentifier', '-string', domain,
                        str(test_app / 'Contents/Info.plist')], check=True)
        subprocess.run(['codesign', '-f', '-s', '-', str(test_app)], check=True)
        try:
            return run_suite(mac, binary)
        finally:
            subprocess.run(['defaults', 'delete', domain], stderr=subprocess.DEVNULL)


if __name__ == '__main__':
    raise SystemExit(main())
