#!/usr/bin/env python3
"""Repeat the README benchmarks with generated files and isolated preferences.

Run ./src/build.sh first. Timings use a release source copy with a measurement
hook; resource measurements use the unmodified .app. No user documents or
preferences are opened. Cache contents are not purged and the OS is not rebooted.
"""
import argparse
import ctypes as C
import hashlib
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import tempfile
import threading
import time


class Usage(C.Structure):
    _fields_ = [('uuid', C.c_uint8 * 16)] + [(name, C.c_uint64) for name in (
        'user', 'system', 'pkg_wakeups', 'interrupt_wakeups', 'pageins', 'wired',
        'rss', 'footprint', 'start', 'exit', 'child_user', 'child_system',
        'child_pkg', 'child_interrupt', 'child_pageins', 'child_elapsed', 'read', 'written')]


class Timebase(C.Structure):
    _fields_ = [('numer', C.c_uint32), ('denom', C.c_uint32)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--quick', action='store_true', help='One run per case; otherwise three, and ten startup runs')
    args = parser.parse_args()
    mac = Path(__file__).resolve().parent.parent
    repo = mac.parents[1]
    binary = repo / 'build/mac/LightningText.app/Contents/MacOS/LightningText'
    if not binary.exists():
        parser.error('Build the release app with ./src/build.sh first.')
    proc = C.CDLL('/usr/lib/libproc.dylib')
    proc.proc_pid_rusage.argtypes = [C.c_int, C.c_int, C.c_void_p]
    timebase = Timebase()
    C.CDLL('/usr/lib/libSystem.B.dylib').mach_timebase_info(C.byref(timebase))
    seconds_per_tick = timebase.numer / timebase.denom / 1e9

    def usage(pid):
        value = Usage()
        if proc.proc_pid_rusage(pid, 2, C.byref(value)) != 0:
            raise RuntimeError('Unable to read benchmark process usage')
        return dict(cpu_seconds=(value.user + value.system) * seconds_per_tick,
                    rss_mib=value.rss / 1048576, footprint_mib=value.footprint / 1048576)

    report = dict(commit=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo, text=True).strip(),
                  working_tree_dirty=bool(subprocess.check_output(['git', 'status', '--porcelain'], cwd=repo, text=True).strip()),
                  binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                  system=subprocess.check_output(['sw_vers'], text=True),
                  hardware=subprocess.check_output(['sysctl', '-n', 'machdep.cpu.brand_string', 'hw.memsize', 'hw.logicalcpu'], text=True),
                  swift=subprocess.check_output(['swift', '--version'], text=True),
                  method='No cache purge. Fresh isolated homes. Timings include a forced offscreen frame. '
                         'Resources: unmodified app, 10 seconds per case, CPU over the last 5 seconds, '
                         '100% = one core. Peak memory sampled every 100 ms. Window activation is OS-controlled.',
                  timings=[], resources=[])

    def save():
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(json.dumps(report, indent=2))

    with tempfile.TemporaryDirectory(prefix='lightningtext-bench-') as directory:
        root = Path(directory)
        source = root / 'source'
        source.mkdir()
        shutil.copy2(mac / 'Package.swift', source / 'Package.swift')
        shutil.copytree(mac / 'sources', source / 'sources')
        shutil.copy2(mac / 'tools/benchmark_probe.swift', source / 'sources/lightning_text/app/benchmark_probe.swift')
        delegate = source / 'sources/lightning_text/app/app_delegate.swift'
        text = delegate.read_text()
        marker = text.index('    @discardableResult func createEditor(')
        insertion = text[:marker].rfind('    }')
        text = text[:insertion] + '        if let controller = focusedEditor { BenchmarkProbe.finished(controller) }\n' + text[insertion:]
        delegate.write_text(text)
        build = [str(mac / 'tools/swift_tool.sh'), 'build', '--package-path', str(source), '-c', 'release']
        if '-debug-info-format' in subprocess.check_output(['swift', 'build', '--help'], text=True):
            build += ['-debug-info-format', 'none']
        subprocess.run(build, check=True, stdout=subprocess.DEVNULL)
        probe = Path(subprocess.check_output(build + ['--show-bin-path'], text=True).strip()) / 'LightningText'

        fixtures = root / 'fixtures'
        fixtures.mkdir()
        line = ('2026-12-11 12:00:00 INFO request_id=0123456789abcdef method=GET path=/api/items '
                'status=200 elapsed_ms=12 user=sample  ' + 'x' * 15 + '\n').encode()
        for size in [1, 10, 30, 100]:
            count = size * 1048576
            (fixtures / f'log-{size}MiB.txt').write_bytes((line * ((count + len(line) - 1) // len(line)))[:count - 1] + b'\n')
        record = b'{"id":12345,"name":"sample","enabled":true,"values":[1,2,3],"payload":"abcdefghijk"},\n'
        data = b'[\n' + record * ((10 * 1048576 - 4) // len(record))
        (fixtures / 'records-10MiB.json').write_bytes(data[:-2] + b'\n]\n')
        (fixtures / 'single-line-10MiB.txt').write_bytes(b'a' * (10 * 1048576))
        (fixtures / 'binary-100MiB.bin').write_bytes(bytes(range(256)) * (100 * 1048576 // 256))

        def environment(name, wrap=False):
            home = root / 'homes' / name
            prefs = home / '.lightning-text'
            prefs.mkdir(parents=True)
            (prefs / 'Preferences.json').write_text(json.dumps(dict(word_wrap=wrap, opacity=0, font_face='Menlo',
                font_size=12, lightningtext_line_padding=0, show_minimap=True, lightningtext_show_sidebar=False)))
            return dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), TMPDIR=str(home))

        def timing(name, file=None, wrap=False, startup=False, edit=False):
            env = environment(name, wrap)
            env['LT_AUDIT_PROBE'] = '1'
            if file: env['LT_AUDIT_FILE'] = str(fixtures / file)
            if startup: env['LT_AUDIT_STARTUP_ONLY'] = '1'
            if edit: env['LT_AUDIT_EDIT'] = '1'
            events = []
            start = time.perf_counter()
            child = subprocess.Popen([str(probe)], env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
            timer = threading.Timer(90, child.kill)
            timer.start()
            try:
                for line in child.stdout:
                    if not line.startswith('{'): continue
                    event = json.loads(line)
                    event['parent_elapsed_ms'] = (time.perf_counter() - start) * 1000
                    events.append(event)
                code = child.wait()
                if code or not events: raise RuntimeError(f'{name}: probe failed ({code})')
            finally:
                timer.cancel()
                if child.poll() is None: child.kill(); child.wait()
            report['timings'].append(dict(name=name, file=file, wrap=wrap, events=events))
            save()
            print(name, 'ok', flush=True)

        for i in range(1 if args.quick else 10): timing(f'startup-{i}', startup=True)
        cases = ['log-1MiB.txt', 'log-10MiB.txt', 'log-30MiB.txt', 'log-100MiB.txt', 'records-10MiB.json',
                 'single-line-10MiB.txt', 'binary-100MiB.bin']
        for file in cases:
            for i in range(1 if args.quick or file in cases[-2:] else 3):
                timing(f'{file}-{i}', file, edit=i == 0 and file not in cases[-2:])
        timing('wrap-10MiB', cases[1], wrap=True, edit=True)

        for file in [None] + cases:
            if hashlib.sha256(binary.read_bytes()).hexdigest() != report['binary_sha256']:
                raise RuntimeError('The release app changed during measurement. Rebuild and rerun.')
            name = file or 'empty'
            env = environment('resources-' + name)
            child = subprocess.Popen([str(binary)] + ([str(fixtures / file)] if file else []), env=env,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                samples = []
                start = time.monotonic()
                while time.monotonic() - start < 5:
                    if child.poll() is not None: raise RuntimeError(f'{name}: app exited')
                    samples.append(usage(child.pid)); time.sleep(0.1)
                before = usage(child.pid); start = time.monotonic()
                while time.monotonic() - start < 5:
                    samples.append(usage(child.pid)); time.sleep(0.1)
                after = usage(child.pid)
                if child.poll() is not None or after['footprint_mib'] < 1:
                    raise RuntimeError(f'{name}: incomplete resource sample')
                report['resources'].append(dict(file=name, **after,
                    idle_cpu_percent=(after['cpu_seconds'] - before['cpu_seconds']) / (time.monotonic() - start) * 100,
                    sampled_peak_footprint_mib=max(s['footprint_mib'] for s in samples),
                    sampled_peak_rss_mib=max(s['rss_mib'] for s in samples)))
                save()
                print(name, 'resources ok', flush=True)
            finally:
                # Only generated fixtures and isolated recovery data belong to this process.
                child.terminate()
                try: child.wait(timeout=3)
                except subprocess.TimeoutExpired: child.kill(); child.wait()
        startup = [t['events'][0]['parent_elapsed_ms'] for t in report['timings'] if t['name'].startswith('startup')]
        report['startup_median_ms'] = statistics.median(startup)
        save()
    print(args.output.resolve())


if __name__ == '__main__':
    main()
