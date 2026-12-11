"""Static checks for the Korean language files.

Usage: python -I tools/validate.py [--english DIR] [--pairs pairs.json ...]
  Without --pairs, checks translation/ko against the English INI of the installed game.
  With --pairs, checks work files shaped {file: {section: {key: korean}}} (partial coverage allowed).
Exit code 1 if any error is found.
"""
import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mlini  # noqa: E402

TOKENS = ['FFF', 'LLL', 'RRR', 'SSS', 'UUU', 'EEE', 'XXX', 'KKK', 'QQQ', 'DDD', 'CCC']
# Latin runs that are allowed to stay in Korean text.
LATIN_OK = set(TOKENS) | {'XP', 'AP', 'HP', 'FPS', 'UI', 'Steam', 'Discord', 'Delete', 'Enter', 'Esc',
                          'Alpha', 'KG', 'kg', 'x', 'X', 'Mattias', 'Myde', 'EDYM', 'PIXELS', 'Edym', 'Pixels',
                          'Mirklurk', 'WASD', 'Shift', 'Ctrl', 'Tab', 'Space', 'LVL', 'A', 'B'}
# English word -> Korean text that must appear (user-approved core terms).
CORE_TERMS = [
    (r'\bUnwanted\b', '버림받은'),
    (r'\bMirk\b', '어둠늪'),
    (r'\b(Magus|[Mm]agi)\b', '마구스'),
    (r'\b[Ww]ellbeing\b', '안정도'),
    (r'\bTerror\b', '공포'),
]
# fnt_gui after injection: original 161 glyphs + Hangul syllables + compatibility jamo.


def allowed_chars():
    path = mlini.ROOT / 'assets' / 'font' / 'charset.txt'
    codes = {int(x) for x in path.read_text(encoding='ascii').split()}
    return codes


# Particle markers {withBatchim/withoutBatchim} work only directly after a key token in these keys.
JOSA_SECTIONS = ('UI.ini|TTgen|', 'UI.ini|TThelper|', 'UI.ini|Tutorial|', 'UI.ini|Menus|PressEnter')
JOSA = re.compile(r'(FFF|LLL|RRR|SSS|UUU|EEE|XXX|KKK)\{(을/를|이/가|은/는|과/와|으로/로|이나/나)\}')


def check_format(key_id, english, korean):
    """Value shapes required by patch/FORMAT.md."""
    errors = []
    stripped = JOSA.sub(r'\1', korean)
    if '{' in stripped or '}' in stripped:
        errors.append('braces are only allowed as a particle marker directly after a key token')
    if JOSA.search(korean) and not key_id.startswith(JOSA_SECTIONS):
        errors.append('particle marker used in a key that does not expand it')
    for m in re.finditer(r'(FFF|LLL|RRR|SSS|UUU|EEE|XXX|KKK)(?=[은는이가을를과와으로])', korean):
        errors.append(f'particle glued to key token {m.group(1)}; use the marker or the word 키')
    if key_id == 'UI.ini|Menus|UIscale' and not korean.endswith(': '):
        errors.append("UIscale must end with ': '")
    if key_id == 'UI.ini|TTgen|QuickKey' and ':' in korean:
        errors.append('QuickKey must not contain a colon')
    if key_id == 'UI.ini|Pops|ItemUsed' and ':' in korean:
        errors.append('ItemUsed must not contain a colon')
    if key_id == 'UI.ini|Pops|Dodge' and '!' in korean:
        errors.append('Dodge must not contain !')
    if key_id != 'UI.ini|Menus|UIscale' and korean != korean.strip() and english == english.strip():
        errors.append('leading or trailing space')
    return errors


def check_value(key_id, english, korean, charset):
    errors, warns = [], []
    if english.strip() and not korean.strip():
        errors.append('empty translation')
    if '"' in korean:
        errors.append('double quote inside value')
    if '\n' in korean or '\r' in korean or '\\n' in korean:
        errors.append('newline inside value')
    if korean.strip().lower() == 'unknown':
        errors.append("value is 'unknown'")
    for tok in TOKENS:
        if korean.count(tok) != english.count(tok):
            errors.append(f'token {tok}: english {english.count(tok)} / korean {korean.count(tok)}')
    if korean.count("''") != english.count("''"):
        errors.append(f"'' count: english {english.count(chr(39)*2)} / korean {korean.count(chr(39)*2)}")
    for m in re.finditer("''", korean):
        before = korean[:m.start()][-1:]
        after = korean[m.end():][:1]
        opens = before in ('', ' ')
        closes = after == '' or not (after.isalnum())
        if not opens and not closes:
            errors.append(f"'' glued on both sides near: {korean[max(0, m.start()-6):m.end()+6]}")
        if not opens and after.isalnum():
            errors.append(f"letters directly after closing '' near: {korean[max(0, m.start()-6):m.end()+6]}")
    if korean.count('*') != english.count('*'):
        errors.append('* count differs')
    for m in re.finditer(r'\*[^*]+\*', korean):
        before, after = korean[:m.start()][-1:], korean[m.end():][:1]
        if before not in ('', ' ') or after not in ('', ' ', ',', '.', '?', '!', "'"):
            errors.append(f'*word* must stand alone: {m.group(0)}')
    if key_id == 'UI.ini|Pops|ItemUsed' and re.search(r'\d', korean):
        errors.append('ItemUsed must not contain digits')
    errors.extend(check_format(key_id, english, korean))
    bad = sorted({c for c in korean if ord(c) not in charset})
    if bad:
        errors.append('characters missing from font: ' + ' '.join(f'{c}(U+{ord(c):04X})' for c in bad))
    if sorted(re.findall(r'\d+', english)) != sorted(re.findall(r'\d+', korean)):
        warns.append(f"numbers differ: {re.findall(r'[0-9]+', english)} / {re.findall(r'[0-9]+', korean)}")
    if english.count('%') != korean.count('%'):
        warns.append('% count differs')
    latin = [w for w in re.findall(r'[A-Za-z]+', korean) if w not in LATIN_OK]
    latin = [w for w in latin if not re.fullmatch(r'(' + '|'.join(TOKENS) + r')+', w)]
    if latin:
        warns.append('latin left: ' + ' '.join(latin))
    plain_en = english.replace("''", ' ')
    for pattern, ko in CORE_TERMS:
        if re.search(pattern, plain_en) and ko not in korean:
            warns.append(f'core term expected: {pattern} -> {ko}')
    return errors, warns


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--english', default=str(mlini.DEFAULT_GAME / 'Languages' / 'English'))
    ap.add_argument('--pairs', nargs='*')
    ap.add_argument('--quiet-warnings', action='store_true')
    args = ap.parse_args()
    english = mlini.load_lang(args.english)
    charset = allowed_chars()
    n_err = n_warn = n = 0
    items = []
    if args.pairs:
        for p in args.pairs:
            work = json.loads(Path(p).read_text(encoding='utf-8'))
            for f, sections in work.items():
                for s, kv in sections.items():
                    for k, v in kv.items():
                        if k not in english.get(f, {}).get(s, {}):
                            print(f'ERROR {f}|{s}|{k}: key not in English')
                            n_err += 1
                            continue
                        items.append((f'{f}|{s}|{k}', english[f][s][k], v))
    else:
        korean = mlini.load_lang(mlini.KO_DIR)
        for f in mlini.FILES:
            if list(korean[f]) != list(english[f]):
                print(f'ERROR {f}: section list/order differs')
                n_err += 1
            for s, kv in english[f].items():
                got = korean[f].get(s, {})
                if list(got) != list(kv):
                    missing = [k for k in kv if k not in got]
                    extra = [k for k in got if k not in kv]
                    print(f'ERROR {f}|{s}: key list/order differs missing={missing[:8]} extra={extra[:8]}')
                    n_err += 1
                items.extend((f'{f}|{s}|{k}', v, got[k]) for k, v in kv.items() if k in got)
    for key_id, en, ko in items:
        n += 1
        errors, warns = check_value(key_id, en, ko, charset)
        for e in errors:
            print(f'ERROR {key_id}: {e}')
        n_err += len(errors)
        n_warn += len(warns)
        if not args.quiet_warnings:
            for w in warns:
                print(f'warn  {key_id}: {w}')
    print(f'checked={n} errors={n_err} warnings={n_warn}')
    return 1 if n_err else 0


if __name__ == '__main__':
    sys.exit(main())
