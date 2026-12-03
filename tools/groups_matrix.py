"""Development check of the patch groups (not shipped). Everything is written below --work.

For each original data.win it runs
  1. a probe of the unchanged original: every group must be "ok", and the probe must agree with
     a normal full build (same group statuses, same entry fingerprints);
  2. a build without one group at a time (plus every group that requires it): it must succeed and
     pass patch/support/selfcheck.csx (groups added and removed exactly as asked);
  3. a build with only the required groups;
  4. requests that must abort without an output file: a request without a required group, a request
     for a group whose required group is missing;
  5. a control: selfcheck run on a file with one group missing but told that all groups are in it must fail;
  6. variants of the data.win with one anchor broken on purpose (made with UndertaleModCli): the probe must
     name exactly the damaged group, a full build must abort, and a build without that group must pass
     selfcheck.
The result table goes to <work>/<label>/matrix.md and matrix.json.

Usage:
  python -I -X utf8 tools/groups_matrix.py [--work DIR] [--builds old new] [--jobs 3] [--no-variants]
"""
import argparse
import importlib.util
import json
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAIN = Path(r'G:\dev\tran\Mirklurk\.work')
BUILDS = {
    'old': MAIN / 'origgame' / 'data.win',
    'new': MAIN / 'newbuild-27081425' / 'data.win',
}
BUILD_PY = ROOT / 'tools' / 'build_win.py'
spec = importlib.util.spec_from_file_location('build_win', BUILD_PY)
bw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bw)

# Makes a copy of the data.win with one anchor of 20-korean-code.csx changed (the file is saved with -o).
VARIANT = r'''
using System; using System.Linq; using System.Collections.Generic;
using Underanalyzer.Decompiler; using UndertaleModLib.Compiler; using UndertaleModLib.Models;
EnsureDataLoaded();
string spec = Environment.GetEnvironmentVariable("VARIANT_SPEC"); // entry|||find|||replace
var parts = spec.Split(new[] { "|||" }, StringSplitOptions.None);
var context = new GlobalDecompileContext(Data);
var code = Data.Code.ByName(parts[0]);
string text = new DecompileContext(context, code, Data.ToolInfo.DecompilerSettings).DecompileToString().Replace("\r\n", "\n");
int n = 0; for (int at = text.IndexOf(parts[1], StringComparison.Ordinal); at >= 0; at = text.IndexOf(parts[1], at + 1, StringComparison.Ordinal)) n++;
if (n == 0) throw new ScriptException("variant: text not found");
// replace only the first occurrence
int first = text.IndexOf(parts[1], StringComparison.Ordinal);
text = text.Substring(0, first) + parts[2] + text.Substring(first + parts[1].Length);
var g = new CodeImportGroup(Data);
g.QueueReplace(parts[0], text);
g.Import();
Console.WriteLine("variant: changed " + parts[0]);
'''

# name, entry, find, replace, expected failing group, expected status
VARIANTS = [
    ('helpbox-missing', 'gml_Object_UI_Draw_64', 'var TTY = tty - (S * 3);', 'var TTY = tty - (S * 4);', 'helpbox', 'anchor-missing'),
    ('units-count', 'gml_Object_UI_Draw_64', '+ " " + tilesString;', '+ "  " + tilesString;', 'units', 'anchor-count'),
    ('ime-missing', 'gml_Object_cursor_Step_1', 'steam_update();', 'steam_update(); steam_update();', 'ime', 'anchor-missing'),
]


class Table:
    def __init__(self):
        self.rows = []

    def add(self, section, name, ok, note=''):
        self.rows.append({'section': section, 'name': name, 'ok': bool(ok), 'note': note})
        print(('PASS ' if ok else 'FAIL ') + f'[{section}] {name}' + (f' - {note}' if note else ''), flush=True)

    @property
    def ok(self):
        return all(r['ok'] for r in self.rows)


def load_groups():
    data = json.loads((ROOT / 'patch' / 'groups.json').read_text(encoding='utf-8'))
    return data['groups']


def closure(groups, removed):
    """The group to remove and every group that (indirectly) requires it."""
    gone = {removed}
    changed = True
    while changed:
        changed = False
        for g in groups:
            if g['id'] not in gone and any(r in gone for r in g['requires']):
                gone.add(g['id'])
                changed = True
    return gone


def run_build(original, out_dir, groups, extra=()):
    """Runs tools/build_win.py; returns (exit code, log, report dict or None)."""
    out_dir.mkdir(parents=True, exist_ok=True)
    output = out_dir / 'data.win'
    report = out_dir / 'report.json'
    for p in (output, report, Path(str(report) + '.baseline.json')):
        if p.exists():
            p.unlink()
    command = [sys.executable, '-I', '-X', 'utf8', str(BUILD_PY), str(original), str(output), '--report', str(report)]
    if groups is not None:
        command += ['--groups', ','.join(groups)]
    command += list(extra)
    started = time.time()
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=1500)
    log = (result.stdout + result.stderr).decode('utf-8', errors='replace')
    (out_dir / 'build.log').write_text(log, encoding='utf-8')
    data = json.loads(report.read_text(encoding='utf-8')) if report.exists() else None
    return result.returncode, log, data, output, time.time() - started


def run_probe(original, out_dir):
    out_dir.mkdir(parents=True, exist_ok=True)
    report = out_dir / 'probe.json'
    if report.exists():
        report.unlink()
    command = [sys.executable, '-I', '-X', 'utf8', str(BUILD_PY), str(original), '--probe', '--report', str(report)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=900)
    log = (result.stdout + result.stderr).decode('utf-8', errors='replace')
    (out_dir / 'probe.log').write_text(log, encoding='utf-8')
    return result.returncode, log, (json.loads(report.read_text(encoding='utf-8')) if report.exists() else None)


def statuses(report):
    return {g['id']: g['status'] for g in report['groups']}


def selfcheck_of(report):
    return (report or {}).get('selfcheck', {})


def leave_one_out(label, original, work, groups, jobs, table, keep):
    ids = [g['id'] for g in groups]
    tasks = []
    for g in groups:
        if g['tier'] == 'required':
            continue
        gone = closure(groups, g['id'])
        tasks.append((g['id'], [i for i in ids if i not in gone], sorted(gone)))

    def one(task):
        gid, request, gone = task
        d = work / label / f'minus-{gid}'
        code, log, report, output, seconds = run_build(original, d, request, ['--selfcheck'])
        if not keep and output.exists():
            output.unlink()
        return task, code, log, report, seconds

    with ThreadPoolExecutor(max_workers=jobs) as pool:
        for task, code, log, report, seconds in pool.map(one, tasks):
            gid, request, gone = task
            sc = selfcheck_of(report)
            applied = (report or {}).get('applied', [])
            ok = (code == 0 and sc.get('ok') is True and sorted(applied) == sorted(request)
                  and all(statuses(report)[i] == 'skipped-by-request' for i in gone))
            table.add('leave-one-out', f'{label}: without {gid}' + (f' (+ {", ".join(g for g in gone if g != gid)})' if len(gone) > 1 else ''),
                      ok, f'exit {code}, selfcheck {sc.get("ok")} ({sc.get("checks")} checks), {len(applied)} groups, {seconds:.0f} s')


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--work', type=Path, default=ROOT / '.work' / 'a1' / 'matrix')
    parser.add_argument('--builds', nargs='+', default=['old', 'new'], choices=sorted(BUILDS))
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--no-variants', action='store_true')
    parser.add_argument('--keep', action='store_true', help='keep the built data.win files (465 MB each)')
    args = parser.parse_args()
    groups = load_groups()
    ids = [g['id'] for g in groups]
    required = [g['id'] for g in groups if g['tier'] == 'required']
    table = Table()
    args.work.mkdir(parents=True, exist_ok=True)

    for label in args.builds:
        original = BUILDS[label]
        base = args.work / label
        sha_before = bw.sha256(original)

        # 1. probe == full build
        code, log, probe = run_probe(original, base / 'probe')
        table.add('probe', f'{label}: every group ok on the unchanged original',
                  code == 0 and probe is not None and all(s == 'ok' for s in statuses(probe).values()) and list(statuses(probe)) == ids,
                  str(statuses(probe) if probe else log[-200:]))
        code, log, full, output, seconds = run_build(original, base / 'full', None, ['--selfcheck'])
        table.add('full', f'{label}: full build with selfcheck', code == 0 and selfcheck_of(full).get('ok') is True and sorted(full['applied']) == sorted(ids),
                  f'exit {code}, {selfcheck_of(full).get("checks")} checks, {seconds:.0f} s')
        if probe and full:
            same_entries = probe['entries'] == full['entries']
            table.add('probe', f'{label}: probe and build agree (group statuses, entry fingerprints, markers, gen8)',
                      statuses(probe) == statuses(full) and same_entries and probe['gen8'] == full['gen8'] and probe['markers'] == full['markers'])
        if not args.keep and output.exists():
            output.unlink()

        # 2. leave-one-out
        leave_one_out(label, original, args.work, groups, args.jobs, table, args.keep)

        # 3. required groups only
        code, log, report, output, seconds = run_build(original, base / 'required-only', required, ['--selfcheck'])
        sc = selfcheck_of(report)
        table.add('required-only', f'{label}: only {", ".join(required)}', code == 0 and sc.get('ok') is True and sorted(report['applied']) == sorted(required),
                  f'exit {code}, selfcheck {sc.get("ok")}, {seconds:.0f} s')
        if not args.keep and output.exists():
            output.unlink()

        # 4. requests that must abort
        for name, request in (
            ('without font (required)', [i for i in ids if i != 'font']),
            ('without keytoken (required)', [i for i in ids if i != 'keytoken']),
            ('miss-popup and flags without images (requires)', [i for i in ids if i != 'images']),
        ):
            code, log, report, output, seconds = run_build(original, base / 'abort', request)
            table.add('abort', f'{label}: request {name} aborts without output', code != 0 and not output.exists(),
                      f'exit {code}, output exists {output.exists()}')

        # 5. control: selfcheck must notice a missing group
        d = base / 'control'
        code, log, report, output, seconds = run_build(original, d, [i for i in ids if i != 'dialogue'])
        if code == 0 and output.exists():
            try:
                bw.selfcheck(bw.DEFAULT_UTMT, output, d / 'report.json', ids, 300)
                table.add('control', f'{label}: selfcheck rejects a file that lacks a group it is told to expect', False, 'selfcheck passed')
            except SystemExit:
                data = json.loads((d / 'report.json').read_text(encoding='utf-8'))
                fails = data['selfcheck']['failures']
                table.add('control', f'{label}: selfcheck rejects a file that lacks a group it is told to expect',
                          not data['selfcheck']['ok'] and any('dialogue' in f for f in fails), '; '.join(fails)[:150])
            if not args.keep:
                output.unlink()
        else:
            table.add('control', f'{label}: control build', False, log[-200:])

        # 6. variants with a broken anchor (made from the new build only: the old one behaves the same)
        if not args.no_variants and label == 'new':
            utmt = bw.DEFAULT_UTMT
            for name, entry, find, replace, bad_group, bad_status in VARIANTS:
                vdir = args.work / 'variants'
                vdir.mkdir(parents=True, exist_ok=True)
                vscript = vdir / 'make-variant.csx'
                vscript.write_text(VARIANT, encoding='utf-8')
                vwin = vdir / f'{name}.win'
                if not vwin.exists():
                    env = bw.utmt_env()
                    env['VARIANT_SPEC'] = '|||'.join((entry, find, replace))
                    try:
                        bw.run_utmt(utmt, original, [vscript], vwin, 600, env, quiet=True)
                    except SystemExit as e:
                        table.add('variant', f'{name}: variant made', False, str(e))
                        continue
                code, log, probe = run_probe(vwin, vdir / name / 'probe')
                st = statuses(probe) if probe else {}
                others_ok = all(v == 'ok' for k, v in st.items() if k != bad_group)
                table.add('variant', f'{name}: probe flags only {bad_group} ({bad_status})',
                          code == 0 and st.get(bad_group) == bad_status and others_ok,
                          '; '.join(f'{k}={v}' for k, v in st.items() if v != 'ok'))
                code, log, report, output, seconds = run_build(vwin, vdir / name / 'strict', None)
                table.add('variant', f'{name}: a build of every group aborts without output', code != 0 and not output.exists(), f'exit {code}')
                gone = closure(groups, bad_group)
                request = [i for i in ids if i not in gone]
                code, log, report, output, seconds = run_build(vwin, vdir / name / 'partial', request, ['--selfcheck'])
                sc = selfcheck_of(report)
                table.add('variant', f'{name}: build without {bad_group} succeeds and passes selfcheck',
                          code == 0 and sc.get('ok') is True and sorted(report['applied']) == sorted(request), f'exit {code}, selfcheck {sc.get("ok")}')
                if not args.keep and output.exists():
                    output.unlink()

        table.add('original', f'{label}: the original file is unchanged', bw.sha256(original) == sha_before)

    failed = [r for r in table.rows if not r['ok']]
    out = args.work / 'matrix.md'
    lines = ['| result | section | check | note |', '| --- | --- | --- | --- |']
    for r in table.rows:
        lines.append(f"| {'PASS' if r['ok'] else 'FAIL'} | {r['section']} | {r['name']} | {r['note'].replace('|', '/')} |")
    out.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    (args.work / 'matrix.json').write_text(json.dumps(table.rows, indent=1, ensure_ascii=False), encoding='utf-8')
    print(f'\n{len(table.rows) - len(failed)} passed, {len(failed)} failed -> {out}')
    sys.exit(0 if not failed else 1)


if __name__ == '__main__':
    main()
