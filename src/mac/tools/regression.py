#!/usr/bin/env python3
"""Run all packaged checks on a logged-in Mac, with a fresh profile per check."""
import os
from pathlib import Path
import re
import subprocess
import tempfile


def main():
    mac = Path(__file__).resolve().parent.parent
    repo = mac.parents[1]
    binary = repo / 'build/mac/LightningText.app/Contents/MacOS/LightningText'
    if not binary.exists():
        raise SystemExit('Run ./src/build.sh first.')
    source = (mac / 'sources/lightning_text/main.swift').read_text()
    cases = [[flag] for flag in re.findall(r'arguments\.contains\("(--\w+test)"\)', source)]
    if not cases:
        raise SystemExit('No checks found in main.swift.')
    cases.append(['--diagramtest', '--large-diagram'])
    cases.append(['git-history'])
    failures = []
    for flags in cases:
        name = ' '.join(flags)
        with tempfile.TemporaryDirectory(prefix='lightningtext-test-') as home:
            env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, TMPDIR=home)
            for key in ('LT_STRESS_WRITER', 'LT_TOOLS_PREVIEW', 'LT_GIT_PREVIEW', 'LT_SETTINGS_PREVIEW'):
                env.pop(key, None)
            try:
                args = [str(binary)] + flags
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


if __name__ == '__main__':
    raise SystemExit(main())
