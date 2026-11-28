"""Assemble translation/ko/*.ini from work files shaped {file: {section: {key: korean}}}.

The English INI of the installed game only provides the section and key order.
Usage: python -I -X utf8 tools/assemble.py group1.json group2.json ...
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mlini  # noqa: E402


def main(paths):
    english = mlini.load_lang(mlini.DEFAULT_GAME / 'Languages' / 'English')
    merged = {}
    for path in paths:
        work = json.loads(Path(path).read_text(encoding='utf-8'))
        for f, sections in work.items():
            for s, kv in sections.items():
                for k, v in kv.items():
                    key = (f, s, k)
                    if key in merged:
                        raise SystemExit(f'duplicate translation: {f}|{s}|{k} in {path}')
                    if k not in english.get(f, {}).get(s, {}):
                        raise SystemExit(f'unknown key: {f}|{s}|{k} in {path}')
                    merged[key] = v
    missing = [(f, s, k) for f in english for s in english[f] for k in english[f][s] if (f, s, k) not in merged]
    if missing:
        raise SystemExit(f'{len(missing)} keys missing, first: {missing[:10]}')
    for f in mlini.FILES:
        mlini.write(mlini.KO_DIR / f, {s: {k: merged[(f, s, k)] for k in kv} for s, kv in english[f].items()})
    print('assembled', len(merged), 'keys into', mlini.KO_DIR)


if __name__ == '__main__':
    main(sys.argv[1:])
