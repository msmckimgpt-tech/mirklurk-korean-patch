"""Test tool (not shipped): the translation merge written a second time, in Python, to check the installer.

Given the English files of a game build (as extracted from its data.win) it computes what the installer
must put into Languages/Korean: the bundled translation (translation/ko) merged with that English by the
rules of design section 3, in the format of tools/mlini.py. The result and the counts are compared with
what the installer wrote (tools/test-installer.ps1 calls this).

Usage: python -I -X utf8 tools/check_merge.py --english DIR --out DIR [--counts FILE]
"""
import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mlini  # noqa: E402

TOKENS = ['FFF', 'LLL', 'RRR', 'SSS', 'UUU', 'EEE', 'XXX', 'KKK', 'QQQ', 'DDD', 'CCC', "''", '*']
JOSA = re.compile(r'(FFF|LLL|RRR|SSS|UUU|EEE|XXX|KKK)\{(을/를|이/가|은/는|과/와|으로/로|이나/나)\}')


def mismatch(english, korean):
    if any(english.count(t) != korean.count(t) for t in TOKENS):
        return True
    stripped = JOSA.sub(r'\1', korean)
    return '{' in stripped or '}' in stripped


def merge(english, korean, hashes):
    counts = {'translated': 0, 'kept': [], 'english': [], 'new': [], 'removed': [], 'unwritable': [], 'total': 0}
    out = {}
    for name in mlini.FILES:
        ko_flat = {f'{name}|{s}|{k}': v for s, kv in korean[name].items() for k, v in kv.items()}
        seen = set()
        out[name] = {}
        for section, kv in english[name].items():
            out[name][section] = {}
            for key, en in kv.items():
                kid = f'{name}|{section}|{key}'
                seen.add(kid)
                counts['total'] += 1
                value = en
                ko = ko_flat.get(kid)
                if ko is None or ko.strip().lower() == 'unknown':
                    counts['new'].append(kid)
                elif hashes.get(kid) == mlini.source_hash(en):
                    counts['translated'] += 1
                    value = ko
                elif mismatch(en, ko):
                    counts['english'].append(kid)
                else:
                    counts['kept'].append(kid)
                    value = ko
                if '"' in value:
                    # The game cannot read a double quote inside a value: that key is left out and reported.
                    counts['unwritable'].append(kid)
                    continue
                out[name][section][key] = value
        counts['removed'] += sorted(k for k in ko_flat if k not in seen)
    return out, counts


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--english', type=Path, required=True)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--counts', type=Path)
    args = parser.parse_args()
    english = mlini.load_lang(args.english)
    korean = mlini.load_lang(mlini.KO_DIR)
    merged, counts = merge(english, korean, mlini.load_hashes())
    for name, data in merged.items():
        mlini.write(args.out / name, data)
    summary = {k: (len(v) if isinstance(v, list) else v) for k, v in counts.items()}
    summary['keys'] = counts
    if args.counts:
        args.counts.write_text(json.dumps(summary, ensure_ascii=False, indent=1), encoding='utf-8')
    print(json.dumps({k: v for k, v in summary.items() if k != 'keys'}))


if __name__ == '__main__':
    main()
