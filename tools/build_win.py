"""Developer build: apply patch/*.csx (in file name order) to an original data.win.

Usage:
  python -I tools/build_win.py ORIGINAL OUTPUT [--utmt UndertaleModCli.exe]
         [--check-deterministic] [--only 10-font.csx ...] [--timeout SECONDS]

The original file is only read. UndertaleModCli writes into a temporary folder next to
the output; the output is replaced only after a successful build.
"""
import argparse
import hashlib
import os
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0' / 'UndertaleModCli.exe'


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest().upper()


def run_utmt(utmt, source, scripts, target, timeout):
    command = [str(utmt), 'load', str(source)]
    for script in scripts:
        command += ['-s', str(script)]
    command += ['-o', str(target)]
    try:
        # UndertaleModCli can hang when it inherits a console input handle.
        result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise SystemExit(f'UndertaleModCli did not finish within {timeout} s')
    log = (result.stdout + result.stderr).decode('utf-8', errors='replace')
    print(log.rstrip())
    # A failing script does not necessarily change the exit code, so check the log as well.
    failed = [m for m in ('ScriptException', 'CompilationErrorException', 'error CS', 'Exception:') if m in log]
    if result.returncode != 0 or failed or not target.is_file() or target.stat().st_size == 0:
        raise SystemExit(f'build failed (exit code {result.returncode}, markers {failed})')


def build(utmt, source, scripts, directory, timeout):
    target = Path(directory) / 'data.win'
    run_utmt(utmt, source, scripts, target, timeout)
    return target, sha256(target)


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('original', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--utmt', type=Path, default=DEFAULT_UTMT)
    parser.add_argument('--only', nargs='+', help='apply only these script names from patch/')
    parser.add_argument('--check-deterministic', action='store_true', help='build twice and compare hashes')
    parser.add_argument('--timeout', type=int, default=300)
    args = parser.parse_args()

    original, output = args.original.resolve(), args.output.resolve()
    if not original.is_file():
        raise SystemExit(f'original not found: {original}')
    if not args.utmt.is_file():
        raise SystemExit(f'UndertaleModCli not found: {args.utmt}')
    if output.exists() and os.path.samefile(original, output):
        raise SystemExit('output must not be the original file')
    scripts = sorted((ROOT / 'patch').glob('*.csx'), key=lambda p: p.name)
    if args.only:
        scripts = [p for p in scripts if p.name in args.only]
        if len(scripts) != len(set(args.only)):
            raise SystemExit('some --only scripts were not found in patch/')
    if not scripts:
        raise SystemExit('no patch scripts')
    print('scripts:', ', '.join(p.name for p in scripts))
    before = sha256(original)
    print('original SHA-256', before)

    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='build-', dir=output.parent) as first:
        built, digest = build(args.utmt, original, scripts, first, args.timeout)
        if args.check_deterministic:
            with tempfile.TemporaryDirectory(prefix='build-', dir=output.parent) as second:
                _, other = build(args.utmt, original, scripts, second, args.timeout)
            if other != digest:
                raise SystemExit(f'not deterministic: {digest} != {other}')
            print('deterministic: two builds have the same SHA-256')
        if sha256(original) != before:
            raise SystemExit('original file changed during the build')
        os.replace(built, output)
    print('output', output)
    print('size', output.stat().st_size)
    print('output SHA-256', digest)


if __name__ == '__main__':
    main()
