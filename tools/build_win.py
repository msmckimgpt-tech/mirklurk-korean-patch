"""Developer build: apply patch/*.csx (in file name order) to an original data.win.

Usage:
  python -I tools/build_win.py ORIGINAL OUTPUT [--utmt UndertaleModCli.exe]
         [--check-deterministic] [--only 10-font.csx ...] [--timeout SECONDS]
         [--groups font,keytoken,...] [--report REPORT.json] [--selfcheck]
  python -I tools/build_win.py ORIGINAL --probe [--report REPORT.json]

Without --groups, --report and --probe every patch group is applied and any failure aborts: the
result is byte for byte what this script always produced. --groups applies only the listed groups
(a listed group that cannot be applied aborts the build). --probe checks every group read-only and
writes the JSON report (patch/FORMAT.md); no output file is made. --selfcheck re-reads the built file
with patch/support/selfcheck.csx before it is moved to OUTPUT.

The original file is only read. UndertaleModCli writes into a temporary folder next to
the output; the output is replaced only after a successful build.
"""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0' / 'UndertaleModCli.exe'
FAILURE_MARKERS = ('ScriptException', 'CompilationErrorException', 'error CS', 'Exception:')


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest().upper()


def group_ids():
    data = json.loads((ROOT / 'patch' / 'groups.json').read_text(encoding='utf-8'))
    return [g['id'] for g in data['groups']]


def utmt_env(mode=None, groups=None, report=None, expect=None):
    """Environment of the UndertaleModCli process; without any option it is the plain environment."""
    env = dict(os.environ)
    for name in ('KOPATCH_MODE', 'KOPATCH_GROUPS', 'KOPATCH_REPORT', 'KOPATCH_EXPECT_GROUPS', 'KOPATCH_RUN'):
        env.pop(name, None)
    if mode:
        env['KOPATCH_MODE'] = mode
    if groups:
        env['KOPATCH_GROUPS'] = ','.join(groups)
    if report:
        env['KOPATCH_REPORT'] = str(report)
    if expect:
        env['KOPATCH_EXPECT_GROUPS'] = ','.join(expect)
    return env


def run_utmt(utmt, source, scripts, target, timeout, env=None, quiet=False):
    command = [str(utmt), 'load', str(source)]
    for script in scripts:
        command += ['-s', str(script)]
    if target is not None:
        command += ['-o', str(target)]
    try:
        # UndertaleModCli can hang when it inherits a console input handle.
        result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        raise SystemExit(f'UndertaleModCli did not finish within {timeout} s')
    log = (result.stdout + result.stderr).decode('utf-8', errors='replace')
    if not quiet:
        print(log.rstrip())
    # A failing script does not necessarily change the exit code, so check the log as well.
    failed = [m for m in FAILURE_MARKERS if m in log]
    if result.returncode != 0 or failed or (target is not None and (not target.is_file() or target.stat().st_size == 0)):
        raise SystemExit(f'build failed (exit code {result.returncode}, markers {failed})')
    return log


def build(utmt, source, scripts, directory, timeout, env=None):
    target = Path(directory) / 'data.win'
    run_utmt(utmt, source, scripts, target, timeout, env)
    return target, sha256(target)


def read_report(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def clear_report(report):
    if report:
        for p in (Path(report), Path(str(report) + '.baseline.json')):
            if p.exists():
                p.unlink()


def print_groups(report):
    for g in report.get('groups', []):
        print(f"  {g['status']:<18} {g['id']:<12} {g.get('detail', '')}")


def selfcheck(utmt, built, report, expect, timeout):
    script = ROOT / 'patch' / 'support' / 'selfcheck.csx'
    log = run_utmt(utmt, built, [script], None, timeout, utmt_env(report=report, expect=expect), quiet=True)
    for line in log.splitlines():
        if line.startswith('KOPATCH-SELFCHECK') or line.startswith('selfcheck:'):
            print(line)
    if 'KOPATCH-SELFCHECK ok=true' not in log:
        raise SystemExit('selfcheck failed')


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('original', type=Path)
    parser.add_argument('output', type=Path, nargs='?')
    parser.add_argument('--utmt', type=Path, default=DEFAULT_UTMT)
    parser.add_argument('--only', nargs='+', help='apply only these script names from patch/')
    parser.add_argument('--check-deterministic', action='store_true', help='build twice and compare hashes')
    parser.add_argument('--timeout', type=int, default=300)
    parser.add_argument('--groups', help='comma list of group ids to apply (default: all)')
    parser.add_argument('--report', type=Path, help='JSON report (KOPATCH_REPORT)')
    parser.add_argument('--probe', action='store_true', help='read-only compatibility check, no output file')
    parser.add_argument('--selfcheck', action='store_true', help='check the built file with patch/support/selfcheck.csx')
    args = parser.parse_args()

    original = args.original.resolve()
    if not original.is_file():
        raise SystemExit(f'original not found: {original}')
    if not args.utmt.is_file():
        raise SystemExit(f'UndertaleModCli not found: {args.utmt}')
    scripts = sorted((ROOT / 'patch').glob('*.csx'), key=lambda p: p.name)
    if args.only:
        scripts = [p for p in scripts if p.name in args.only]
        if len(scripts) != len(set(args.only)):
            raise SystemExit('some --only scripts were not found in patch/')
    if not scripts:
        raise SystemExit('no patch scripts')
    groups = [g.strip() for g in args.groups.split(',') if g.strip()] if args.groups else None
    if groups:
        unknown = [g for g in groups if g not in group_ids()]
        if unknown:
            raise SystemExit('unknown groups: ' + ', '.join(unknown))
    print('scripts:', ', '.join(p.name for p in scripts))
    before = sha256(original)
    print('original SHA-256', before)
    report = args.report.resolve() if args.report else None

    if args.probe:
        if args.output or args.selfcheck or args.check_deterministic:
            raise SystemExit('--probe takes no output, --selfcheck or --check-deterministic')
        if report is None:
            report = Path(tempfile.gettempdir()) / f'kopatch-probe-{os.getpid()}.json'
        clear_report(report)
        run_utmt(args.utmt, original, scripts, None, args.timeout, utmt_env('probe', groups, report))
        if sha256(original) != before:
            raise SystemExit('original file changed during the probe')
        data = read_report(report)
        print('probe report', report)
        print_groups(data)
        return

    if args.output is None:
        raise SystemExit('OUTPUT is required (or use --probe)')
    output = args.output.resolve()
    if output.exists() and os.path.samefile(original, output):
        raise SystemExit('output must not be the original file')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='build-', dir=output.parent) as first:
        if args.selfcheck and report is None:
            report = Path(first) / 'report.json'
        use_env = groups is not None or report is not None
        clear_report(report)
        env = utmt_env('build', groups, report) if use_env else utmt_env()
        built, digest = build(args.utmt, original, scripts, first, args.timeout, env)
        if report is not None:
            print('report', report)
            print_groups(read_report(report))
        if args.selfcheck:
            selfcheck(args.utmt, built, report, groups or group_ids(), args.timeout)
        if args.check_deterministic:
            with tempfile.TemporaryDirectory(prefix='build-', dir=output.parent) as second:
                second_report = Path(second) / 'report.json' if report is not None else None
                clear_report(second_report)
                env2 = utmt_env('build', groups, second_report) if use_env else utmt_env()
                _, other = build(args.utmt, original, scripts, second, args.timeout, env2)
            if other != digest:
                raise SystemExit(f'not deterministic: {digest} != {other}')
            print('deterministic: two builds have the same SHA-256')
        if sha256(original) != before:
            raise SystemExit('original file changed during the build')
        if report is not None and Path(first) in report.parents:
            pass  # the temporary report disappears with the temporary folder
        os.replace(built, output)
    print('output', output)
    print('size', output.stat().st_size)
    print('output SHA-256', digest)


if __name__ == '__main__':
    main()
