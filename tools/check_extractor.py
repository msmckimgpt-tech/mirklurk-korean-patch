"""Development check of patch/support/extract-english.csx (not shipped).

For the previous and the new game build it extracts the five English INI files from data.win alone
and compares them with the files the game itself wrote when it was booted (key by key and byte by
byte). Then it feeds deliberately damaged copies of the bytecode (changed in memory only, nothing is
saved) to the extractor and checks that it declares the result incomplete.

Usage:
  python -I -X utf8 tools/check_extractor.py [--work DIR] [--utmt UndertaleModCli.exe]
         [--old-win PATH --old-ini DIR] [--new-win PATH --new-ini DIR --new-base-ini DIR]

The new build's boot output was made on top of the previous build's English files (the game keeps
existing keys where they are and appends new ones), so for that build the comparison is also made
after overlaying the extraction on the previous files.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAIN = Path(r'G:\dev\tran\Mirklurk\.work')
DEFAULT_UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0' / 'UndertaleModCli.exe'
FILES = ['UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini']
EXTRACT = ROOT / 'patch' / 'support' / 'extract-english.csx'

# In-memory damage to the bytecode of gml_Room_rm_int_Create (the file is never saved).
MUTATE = r'''
using System; using System.Linq; using System.Collections.Generic; using UndertaleModLib.Models;
EnsureDataLoaded();
string mode = Environment.GetEnvironmentVariable("MUTATE_MODE");
var code = Data.Code.ByName("gml_Room_rm_int_Create");
var ins = code.Instructions;
// a variable push that the extractor cannot evaluate (the loop variable of the language-folder scan)
var proto = ins.First(i => i.Kind.ToString() == "PushLoc" && i.Type1.ToString() == "Variable" && i.ValueVariable?.Name?.Content == "FF");
UndertaleInstruction Clone() => proto;
int Prev(int i) { int j = i - 1; while (j > 0 && ins[j].Kind.ToString() == "Conv") j--; return j; }
bool IsWrite(int i) => ins[i].Kind.ToString() == "Call" && ins[i].ValueFunction?.Name?.Content == "ini_write_string";
if (mode == "arg")
{
    // the section argument of the 100th write that has a constant section becomes unknown
    int seen = 0;
    for (int i = 1; i < ins.Count; i++)
        if (IsWrite(i) && ins[Prev(i)].Kind.ToString() == "Push" && ins[Prev(i)].Type1.ToString() == "String" && ++seen == 100) { ins[Prev(i)] = Clone(); break; }
    Console.WriteLine("mutate: section argument replaced (write #100)");
}
else if (mode == "open")
{
    // the path argument of the English UI.ini ini_open becomes unknown
    for (int i = 1; i < ins.Count; i++)
        if (ins[i].Kind.ToString() == "Call" && ins[i].ValueFunction?.Name?.Content == "ini_open" && ins[Prev(i)].Kind.ToString() == "Push" && ins[Prev(i)].Type1.ToString() == "String" && ins[Prev(i)].ValueString.Resource.Content == "Languages/English/UI.ini")
        { ins[Prev(i)] = Clone(); break; }
    Console.WriteLine("mutate: ini_open path replaced");
}
else if (mode == "rename")
{
    // the Keys.ini file is written under another name: an expected file is missing
    foreach (var i in ins.Where(x => x.Kind.ToString() == "Push" && x.Type1.ToString() == "String" && x.ValueString?.Resource?.Content == "Languages/English/Keys.ini").ToList())
        i.ValueString.Resource = Data.Strings.MakeString("Languages/English/Keyz.ini");
    Console.WriteLine("mutate: Keys.ini renamed");
}
'''


def run_utmt(utmt, win, scripts, env_extra, timeout=300):
    env = dict(os.environ)
    env.update(env_extra)
    command = [str(utmt), 'load', str(win)]
    for script in scripts:
        command += ['-s', str(script)]
    result = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout, env=env)
    return (result.stdout + result.stderr).decode('utf-8', errors='replace')


def parse_ini(data):
    """-> ordered {section: ordered {key: value}} from raw bytes (GameMaker style: key="value")."""
    text = data.decode('utf-8')
    out = {}
    section = None
    for line in text.split('\r\n'):
        if line == '':
            continue
        if line.startswith('[') and line.endswith(']'):
            section = line[1:-1]
            out.setdefault(section, {})
        else:
            key, _, value = line.partition('=')
            assert value.startswith('"') and value.endswith('"'), line
            out[section][key] = value[1:-1]
    return out


def write_ini(tree):
    parts = []
    for section, keys in tree.items():
        parts.append(f'[{section}]\r\n')
        for key, value in keys.items():
            parts.append(f'{key}="{value}"\r\n')
    return ''.join(parts).encode('utf-8')


def overlay(base, extracted):
    """What the game writes when it boots on top of an existing file: existing keys keep their
    place, new keys go to the end of their section, new sections to the end of the file."""
    tree = {s: dict(k) for s, k in base.items()}
    for section, keys in extracted.items():
        for key, value in keys.items():
            tree.setdefault(section, {})[key] = value
    return tree


class Checks:
    def __init__(self):
        self.rows = []

    def add(self, name, ok, note=''):
        self.rows.append((name, bool(ok), note))
        print(('PASS ' if ok else 'FAIL ') + name + (' - ' + note if note else ''))

    @property
    def ok(self):
        return all(r[1] for r in self.rows)


def check_format(name, data, checks):
    ok = (not data.startswith(b'\xef\xbb\xbf') and data.endswith(b'\r\n') and b'\r\n\r\n' not in data
          and b'\n' not in data.replace(b'\r\n', b''))
    checks.add(f'{name} format (CRLF, no BOM, no blank lines)', ok)


def compare_build(label, win, disk, base_disk, utmt, work, checks):
    out = work / label
    report = work / f'{label}.report.json'
    for stale in out.glob('*') if out.exists() else []:
        stale.unlink()
    if report.exists():
        report.unlink()
    log = run_utmt(utmt, win, [EXTRACT], {'KOPATCH_OUT': str(out), 'KOPATCH_REPORT': str(report)})
    (work / f'{label}.log').write_text(log, encoding='utf-8')
    line = next((l for l in log.splitlines() if l.startswith('KOPATCH-ENGLISH complete=')), '')
    data = json.loads(report.read_text(encoding='utf-8')) if report.exists() else {}
    checks.add(f'{label}: extractor reports complete', 'complete=true' in line and data.get('extractionComplete') is True, line)
    for name in FILES:
        got_path = out / name
        want_path = disk / name
        if not got_path.exists():
            checks.add(f'{label} {name}: extracted', False, 'file missing')
            continue
        got = got_path.read_bytes()
        want = want_path.read_bytes()
        check_format(f'{label} {name}', got, checks)
        got_tree, want_tree = parse_ini(got), parse_ini(want)
        flat_got = {(s, k): v for s, kv in got_tree.items() for k, v in kv.items()}
        flat_want = {(s, k): v for s, kv in want_tree.items() for k, v in kv.items()}
        only_got = sorted(set(flat_got) - set(flat_want))
        only_want = sorted(set(flat_want) - set(flat_got))
        different = sorted(k for k in set(flat_got) & set(flat_want) if flat_got[k] != flat_want[k])
        checks.add(f'{label} {name}: keys and values equal ({len(flat_got)} keys)',
                   not only_got and not only_want and not different,
                   f'only extracted {only_got[:3]}, only boot output {only_want[:3]}, different {different[:3]}')
        if got == want:
            checks.add(f'{label} {name}: byte identical to the boot output', True)
        elif base_disk is not None and name != 'Items.ini':
            # Items.ini is deleted by the game before it is written; the others keep an older file.
            merged = write_ini(overlay(parse_ini((base_disk / name).read_bytes()), got_tree))
            checks.add(f'{label} {name}: byte identical to the boot output after overlay on the previous build files',
                       merged == want)
        else:
            checks.add(f'{label} {name}: byte identical to the boot output', False)
    return data


def incomplete_tests(win, utmt, work, checks):
    mutate = work / 'mutate.csx'
    mutate.write_text(MUTATE, encoding='utf-8')
    cases = [
        ('arg', 'unresolved ini_write_string', ['could not be evaluated']),
        ('open', 'ini_open with an unknown path', ['cannot be evaluated']),
        ('rename', 'an expected file is missing', ['expected file is missing or empty: Keys.ini']),
    ]
    for mode, label, expect in cases:
        out = work / f'mut-{mode}'
        report = work / f'mut-{mode}.report.json'
        for stale in out.glob('*') if out.exists() else []:
            stale.unlink()
        if report.exists():
            report.unlink()
        log = run_utmt(utmt, win, [mutate, EXTRACT], {'KOPATCH_OUT': str(out), 'KOPATCH_REPORT': str(report), 'MUTATE_MODE': mode})
        data = json.loads(report.read_text(encoding='utf-8')) if report.exists() else {}
        reasons = ' | '.join(data.get('extractionReasons', []))
        ok = ('mutate:' in log and 'complete=false' in log and data.get('extractionComplete') is False
              and all(e in reasons for e in expect))
        checks.add(f'incomplete is declared: {label}', ok, reasons[:160])


def main():
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding='utf-8', errors='replace')
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--utmt', type=Path, default=DEFAULT_UTMT)
    parser.add_argument('--work', type=Path, default=ROOT / '.work' / 'a1' / 'check-extractor')
    parser.add_argument('--old-win', type=Path, default=MAIN / 'origgame' / 'data.win')
    parser.add_argument('--old-ini', type=Path, default=MAIN / 'origgame' / 'Languages' / 'English')
    parser.add_argument('--new-win', type=Path, default=MAIN / 'newbuild-27081425' / 'data.win')
    parser.add_argument('--new-ini', type=Path, default=MAIN / 'newiso' / 'game' / 'Languages' / 'English')
    args = parser.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    checks = Checks()
    compare_build('old', args.old_win, args.old_ini, None, args.utmt, args.work, checks)
    new_report = compare_build('new', args.new_win, args.new_ini, args.old_ini, args.utmt, args.work, checks)
    old_report = json.loads((args.work / 'old.report.json').read_text(encoding='utf-8'))
    for label, rep in (('old', old_report), ('new', new_report)):
        eng = rep.get('english', {})
        checks.add(f'{label}: no unresolved write, none dynamic into English', eng.get('unresolved') == 0, str(eng.get('writes')))
    incomplete_tests(args.old_win, args.utmt, args.work, checks)
    failed = [r for r in checks.rows if not r[1]]
    print(f'\n{len(checks.rows) - len(failed)} passed, {len(failed)} failed')
    sys.exit(0 if checks.ok else 1)


if __name__ == '__main__':
    main()
