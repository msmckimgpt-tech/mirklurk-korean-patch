"""Mirklurk language INI reader/writer. All shipped files are `key="value"` lines."""
import hashlib
import json
import re
from pathlib import Path

FILES = ['UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini']
LINE = re.compile(r'^(.*?)="(.*)"$')
DEFAULT_GAME = Path(r'E:\SteamLibrary\steamapps\common\Mirklurk Every Step Matters')
ROOT = Path(__file__).resolve().parent.parent
KO_DIR = ROOT / 'translation' / 'ko'
HASHES = ROOT / 'translation' / 'source-hashes.json'


def parse(path):
    """Return {section: {key: value}} preserving file order. Reject anything unexpected."""
    data, section = {}, None
    for no, line in enumerate(Path(path).read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip():
            continue
        if line.startswith('[') and line.endswith(']'):
            section = line[1:-1]
            if section in data:
                raise ValueError(f'{path}:{no}: duplicate section {section}')
            data[section] = {}
            continue
        m = LINE.match(line)
        if not m or section is None:
            raise ValueError(f'{path}:{no}: unparsable line')
        if m.group(1) in data[section]:
            raise ValueError(f'{path}:{no}: duplicate key {m.group(1)}')
        data[section][m.group(1)] = m.group(2)
    return data


def write(path, data):
    out = []
    for section, entries in data.items():
        out.append(f'[{section}]')
        for key, value in entries.items():
            out.append(f'{key}="{value}"')
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    Path(path).write_bytes(('\r\n'.join(out) + '\r\n').encode('utf-8'))


def load_lang(directory):
    return {name: parse(Path(directory) / name) for name in FILES}


def source_hash(value):
    return hashlib.sha256(value.encode('utf-8')).hexdigest()[:16]


def hash_table(english):
    return {f'{f}|{s}|{k}': source_hash(v)
            for f, sections in english.items() for s, kv in sections.items() for k, v in kv.items()}


def load_hashes():
    return json.loads(HASHES.read_text(encoding='utf-8'))
