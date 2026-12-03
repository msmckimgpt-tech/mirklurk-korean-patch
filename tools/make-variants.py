"""Test tool (not shipped): makes the changed data.win files the installer tests use.

Every variant starts from the newer game build and is written with UndertaleModCli, so it is a real
data.win that loads. The English files of the variants that still load are extracted next to them
(<name>.english) so that tools/check_merge.py can compute the expected translation merge on its own.

  compat          nothing but the display name differs (a minor update: unknown hash, anchors and resources fine)
  eng-changed     two English sentences changed: one harmlessly, one with another key token
  new-key         one more English key
  key-removed     one English key less
  optional-broken an anchor of an optional group (helpbox) is gone
  important-broken an anchor of an important group (ime) is gone
  required-broken an anchor of a required group (keytoken) is gone
  incomplete      an English value the extractor cannot evaluate
  traces-patched  a file patched by this patch but not one the package knows (no record of ours)
  traces-fontonly only the font patch applied (Hangul glyphs present)
  truncated       the first 200 MB of the file
  text            a text file

Usage: python -I -X utf8 tools/make-variants.py --new-win <data.win> --out <folder> [--only name ...]
"""
import argparse
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0' / 'UndertaleModCli.exe'
SEP = '@@@@'

# Replaces text in the decompiled code of entries (first occurrence of each find text) and saves the file.
REPLACE_SCRIPT = r'''
using System; using System.Linq; using System.Collections.Generic;
using Underanalyzer.Decompiler; using UndertaleModLib.Compiler; using UndertaleModLib.Models;
EnsureDataLoaded();
var specs = Environment.GetEnvironmentVariable("VARIANT_SPECS").Split(new[] { "@@@@" }, StringSplitOptions.None);
var context = new GlobalDecompileContext(Data);
var texts = new Dictionary<string, string>();
foreach (var spec in specs)
{
    var parts = spec.Split(new[] { "|||" }, StringSplitOptions.None); // entry|||find|||replace
    if (!texts.ContainsKey(parts[0]))
    {
        var code = Data.Code.ByName(parts[0]);
        texts[parts[0]] = new DecompileContext(context, code, Data.ToolInfo.DecompilerSettings).DecompileToString().Replace("\r\n", "\n");
    }
    string text = texts[parts[0]];
    int first = text.IndexOf(parts[1], StringComparison.Ordinal);
    if (first < 0) throw new ScriptException("variant: text not found: " + parts[1]);
    texts[parts[0]] = text.Substring(0, first) + parts[2] + text.Substring(first + parts[1].Length);
}
var g = new CodeImportGroup(Data);
foreach (var kv in texts) g.QueueReplace(kv.Key, kv.Value);
g.Import();
Console.WriteLine("variant: changed " + string.Join(", ", texts.Keys));
'''

DISPLAY_SCRIPT = r'''
using System;
EnsureDataLoaded();
Data.GeneralInfo.DisplayName.Content = Data.GeneralInfo.DisplayName.Content + " (variant)";
Console.WriteLine("variant: display name changed");
'''

ROOM = 'gml_Room_rm_int_Create'
VARIANTS = {
    'eng-changed': [
        (ROOM, '"Menus", "Load game", "Load Game"', '"Menus", "Load game", "Load a Game"'),
        (ROOM, '"Menus", "PressEnter", "Press LLL here to', '"Menus", "PressEnter", "Press RRR here to'),
    ],
    'new-key': [
        (ROOM, 'ini_write_string("Menus", "Start", "Start");',
         'ini_write_string("Menus", "Start", "Start"); ini_write_string("Menus", "Brand new key", "A brand new sentence.");'),
    ],
    'key-removed': [
        (ROOM, 'ini_write_string("Menus", "Start", "Start");', ''),
    ],
    'optional-broken': [
        ('gml_Object_UI_Draw_64', 'var TTY = tty - (S * 3);', 'var TTY = tty - (S * 4);'),
    ],
    'important-broken': [
        ('gml_Object_cursor_Step_1', 'steam_update();', 'steam_update(); steam_update();'),
    ],
    'required-broken': [
        ('gml_GlobalScript_scr_text_related', 'var start = " ";', 'var start = "  ";'),
    ],
    'incomplete': [
        (ROOM, '"Menus", "Load game", "Load Game"', '"Menus", "Load game", "Load " + string(irandom(3))'),
    ],
}


def run(command, env=None, timeout=900):
    result = subprocess.run([str(c) for c in command], stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout, env=env)
    return result.returncode, (result.stdout + result.stderr).decode('utf-8', errors='replace')


def utmt_variant(source, script_text, target, work, env_extra):
    script = work / 'variant.csx'
    script.write_text(script_text, encoding='utf-8')
    env = dict(os.environ)
    env.update(env_extra)
    code, log = run([UTMT, 'load', source, '-s', script, '-o', target], env)
    if code != 0 or not target.is_file() or target.stat().st_size == 0 or 'ScriptException' in log or 'Exception:' in log:
        raise SystemExit(f'variant build failed ({target.name}): {log[-600:]}')


def extract_english(win, folder, work):
    folder.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    for name in ('KOPATCH_MODE', 'KOPATCH_GROUPS', 'KOPATCH_REPORT', 'KOPATCH_RUN', 'KOPATCH_EXPECT_GROUPS'):
        env.pop(name, None)
    env['KOPATCH_OUT'] = str(folder)
    report = work / 'extract.json'
    env['KOPATCH_REPORT'] = str(report)
    if report.exists():
        report.unlink()
    code, log = run([UTMT, 'load', win, '-s', ROOT / 'patch' / 'support' / 'extract-english.csx'], env)
    return 'KOPATCH-ENGLISH complete=true' in log


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--new-win', type=Path, required=True)
    parser.add_argument('--patched-win', type=Path, help='a patched build that is NOT the package own patched file, e.g. the compat variant built by tools/build_win.py (for traces-patched)')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--only', nargs='*')
    args = parser.parse_args()
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    work = out / '_work'
    work.mkdir(exist_ok=True)
    wanted = set(args.only) if args.only else None

    def want(name):
        return wanted is None or name in wanted

    made = []
    if want('compat'):
        utmt_variant(args.new_win, DISPLAY_SCRIPT, out / 'compat.win', work, {})
        made.append('compat')
    for name, specs in VARIANTS.items():
        if not want(name):
            continue
        spec = SEP.join('|||'.join(s) for s in specs)
        utmt_variant(args.new_win, REPLACE_SCRIPT, out / f'{name}.win', work, {'VARIANT_SPECS': spec})
        made.append(name)
    if want('traces-patched') and args.patched_win:
        shutil.copyfile(args.patched_win, out / 'traces-patched.win')
        made.append('traces-patched')
    if want('traces-fontonly'):
        code, log = run([sys.executable, '-I', '-X', 'utf8', ROOT / 'tools' / 'build_win.py', args.new_win, out / 'traces-fontonly.win', '--only', '10-font.csx'])
        if code != 0:
            raise SystemExit('font-only build failed: ' + log[-400:])
        made.append('traces-fontonly')
    if want('truncated'):
        with open(args.new_win, 'rb') as src, open(out / 'truncated.win', 'wb') as dst:
            dst.write(src.read(200_000_000))
        made.append('truncated')
    if want('text'):
        (out / 'text.win').write_text('pretend this is a newer game build\n', encoding='ascii')
        made.append('text')
    for name in made:
        win = out / f'{name}.win'
        if name in ('truncated', 'text'):
            continue
        ok = extract_english(win, out / f'{name}.english', work)
        print(f'{name}: {win.stat().st_size} bytes, English extraction complete={ok}')
    shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    main()
