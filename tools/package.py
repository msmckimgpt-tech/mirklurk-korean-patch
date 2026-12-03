"""Build the release ZIP.

Usage:
  python -I -X utf8 tools/package.py --build STEAM_BUILD_ID ORIGINAL_data.win [ENGLISH_INI_DIR]
                                     [--build ...] [--skip-validate] [--work DIR]
                                     [--expect-patched STEAM_BUILD_ID=SHA256 ...]

Every --build is one verified build of the game: its Steam build number and the unmodified data.win
(Mirklurk.exe is read from the same folder). The English INI files of that build are extracted from
the data.win with patch/support/extract-english.csx (the same code the installer uses); an optional
ENGLISH_INI_DIR (the files the game itself wrote) must be byte for byte equal to the extraction.
The English files validate the translation and decide whether the bundled translation matches the
build exactly (translationExact). A read-only probe of the build records the fingerprints of the
code entries the patch edits (entryFingerprints) and the GEN8 identity; all groups must apply.
Each original is built twice by tools/build_win.py to record the expected patched SHA-256.
Nothing from the game (and no English text) goes into the archive.
"""
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'tools'))
import mlini  # noqa: E402
import build_win as bw  # noqa: E402

UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0'
DIST = ROOT / 'dist'
INI_NAMES = ['UI.ini', 'Items.ini', 'Bestiary.ini', 'Keys.ini', 'Nature.ini']
FORBIDDEN_SUFFIXES = {'.win', '.sav', '.save'}
FORBIDDEN_NAMES = {'mirklurk.exe', 'steam_api64.dll', 'steamworks_x64.dll', 'display_mouse_lock_x64.dll', 'steam_appid.txt'}


def sha256(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest().upper()


def copy(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(source, target)


def python(*args):
    return [sys.executable, '-I', '-X', 'utf8', *map(str, args)]


def probe(build_id, data_win, work):
    """Read-only probe of a verified build plus the English extraction. Returns (report, english_dir)."""
    scripts = sorted((ROOT / 'patch').glob('*.csx'), key=lambda p: p.name) + [ROOT / 'patch' / 'support' / 'extract-english.csx']
    folder = work.resolve() / build_id / 'probe'
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    report = folder / 'report.json'
    english = folder / 'English'
    env = bw.utmt_env('probe', None, report)
    env['KOPATCH_OUT'] = str(english)
    bw.run_utmt(bw.DEFAULT_UTMT, data_win, scripts, None, 600, env, quiet=True)
    data = json.loads(report.read_text(encoding='utf-8'))
    bad = [f"{g['id']}={g['status']}" for g in data['groups'] if g['status'] != 'ok']
    if bad:
        raise SystemExit(f'build {build_id}: groups that cannot be applied: {bad}')
    if not data.get('extractionComplete'):
        raise SystemExit(f"build {build_id}: English extraction is incomplete: {data.get('extractionReasons')}")
    return data, english


def translation_match(english_dir):
    """Compare the bundled translation's source hashes with this build's English."""
    bundled = mlini.load_hashes()
    actual = mlini.hash_table(mlini.load_lang(english_dir))
    new = sorted(k for k in actual if k not in bundled)
    removed = sorted(k for k in bundled if k not in actual)
    changed = sorted(k for k in actual if k in bundled and bundled[k] != actual[k])
    return new, changed, removed


def validate(english_dir, exact, label):
    result = subprocess.run(python(ROOT / 'tools' / 'validate.py', '--quiet-warnings', '--english', english_dir),
                            capture_output=True, text=True, encoding='utf-8', errors='replace')
    print(result.stdout.rstrip())
    if result.returncode == 0:
        return
    errors = [line for line in result.stdout.splitlines() if line.startswith('ERROR')]
    # The English files extracted from data.win are in the order the game's code writes them. A key the
    # game added later can sit elsewhere in the bundled files (the game appends it when it updates old
    # files). Only the order differs then; the game reads keys by name, so this is accepted.
    errors = [line for line in errors if not re.search(r'key list/order differs missing=\[\] extra=\[\]', line)]
    if not errors:
        print(f'validate: build {label}: only the key order differs from the extracted English files (allowed)')
        return
    if exact:
        raise SystemExit(f'validation failed for build {label}')
    # A build the translation does not match exactly may lack the keys that were added later.
    # Only "extra keys in the translation" is acceptable there; anything else is a real error.
    other = [line for line in errors if not re.search(r'key list/order differs missing=\[\]', line)]
    if other:
        raise SystemExit(f'validation failed for build {label}: {other[:3]}')
    print(f'validate: build {label} differs from the translation only by keys the translation added later (allowed)')


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('--build', nargs='+', action='append', required=True, metavar='ID DATA_WIN [ENGLISH_DIR]')
    parser.add_argument('--expect-patched', action='append', default=[], metavar='ID=SHA256',
                        help='fail unless the patched data.win of that build has this SHA-256')
    parser.add_argument('--skip-validate', action='store_true')
    parser.add_argument('--work', type=Path, default=ROOT / '.work' / 'package',
                        help='folder for the intermediate builds (use another one while tests read the default)')
    args = parser.parse_args()

    version = (ROOT / 'VERSION').read_text(encoding='ascii').strip()
    previous_file = ROOT / 'installer' / 'previous-builds.json'
    previous = {}
    if previous_file.exists():
        for entry in json.loads(previous_file.read_text(encoding='utf-8')).get('builds', []):
            previous[str(entry['steamBuildId'])] = list(entry.get('previousPatchedSha256', []))

    seen = set()
    inputs = []
    for given in args.build:
        if len(given) not in (2, 3):
            raise SystemExit('--build takes ID DATA_WIN [ENGLISH_DIR]')
        build_id, data_win = given[0], Path(given[1])
        reference = Path(given[2]) if len(given) == 3 else None
        if build_id in seen:
            raise SystemExit(f'build {build_id} given twice')
        seen.add(build_id)
        exe = data_win.parent / 'Mirklurk.exe'
        for path in (data_win, exe) + ((reference / 'UI.ini',) if reference else ()):
            if not path.is_file():
                raise SystemExit(f'not found: {path}')
        inputs.append((build_id, data_win, exe, reference))
    expected = dict(item.split('=', 1) for item in args.expect_patched)
    inputs.sort(key=lambda item: int(item[0]))

    builds = []
    for build_id, data_win, exe, reference in inputs:
        report, english = probe(build_id, data_win, args.work)
        if reference is not None:
            for name in INI_NAMES:
                if (reference / name).read_bytes() != (english / name).read_bytes():
                    raise SystemExit(f'build {build_id}: extracted {name} differs from the reference file')
            print(f'build {build_id}: extraction equals the reference English files')
        new, changed, removed = translation_match(english)
        exact = not (new or changed or removed)
        if not args.skip_validate:
            validate(english, exact, build_id)
        built = args.work.resolve() / build_id / 'data.win'
        subprocess.run(python(ROOT / 'tools' / 'build_win.py', data_win, built, '--check-deterministic'), check=True)
        patched_sha = sha256(built)
        if build_id in expected and expected[build_id].upper() != patched_sha:
            raise SystemExit(f'build {build_id}: patched SHA-256 {patched_sha} is not the expected {expected[build_id].upper()}')
        if exact:
            note = '번들 번역이 이 빌드의 영어와 같은 기준입니다.'
        else:
            note = (f'번들 번역은 다른 빌드의 영어를 기준으로 합니다. 이 빌드와 비교해 이 빌드에만 있는 키 {len(new)}개, '
                    f'번들에만 있는 키 {len(removed)}개(이 빌드에서는 쓰이지 않음), 원문이 다른 키 {len(changed)}개.')
        builds.append({
            'steamBuildId': build_id, 'originalSha256': sha256(data_win), 'patchedSha256': patched_sha,
            'exeSha256': sha256(exe), 'translationExact': exact, 'note': note, 'gen8': report['gen8'],
            'entryFingerprints': {e['name']: e['origTextSha256'] for e in report['entries']},
            'previousPatchedSha256': [p for p in previous.get(build_id, []) if p != patched_sha],
        })
        print(f'build {build_id}: original {builds[-1]["originalSha256"]} -> patched {patched_sha} (translation exact: {exact})')
    if len({b['originalSha256'] for b in builds}) != len(builds):
        raise SystemExit('two builds have the same original SHA-256')

    name = f'mirklurk-korean-patch-v{version}'
    stage = DIST / name
    if stage.exists():
        shutil.rmtree(stage)
    for bat in ('한글패치 설치.bat', '원본 복구.bat'):
        copy(ROOT / 'installer' / bat, stage / bat)
    copy(ROOT / 'installer' / 'patcher.ps1', stage / 'installer' / 'patcher.ps1')
    readme = (ROOT / 'installer' / 'README.txt').read_text(encoding='utf-8-sig').replace('{VERSION}', version)
    readme = readme.replace('{BUILDS}', ', '.join(b['steamBuildId'] for b in builds))
    (stage / 'README.txt').write_bytes(b'\xef\xbb\xbf' + readme.replace('\r\n', '\n').replace('\n', '\r\n').encode('utf-8'))
    for ini in INI_NAMES:
        copy(ROOT / 'translation' / 'ko' / ini, stage / 'payload' / 'Korean' / ini)
    copy(ROOT / 'translation' / 'source-hashes.json', stage / 'translation' / 'source-hashes.json')
    scripts = sorted(p.name for p in (ROOT / 'patch').glob('*.csx'))
    for script in scripts:
        copy(ROOT / 'patch' / script, stage / 'patch' / script)
    # Group list and helper scripts (English extraction, self check, shared helpers); the scripts load them by relative path.
    copy(ROOT / 'patch' / 'groups.json', stage / 'patch' / 'groups.json')
    for support in sorted((ROOT / 'patch' / 'support').glob('*.csx')):
        copy(support, stage / 'patch' / 'support' / support.name)
    for rel in ('assets/font/hangul.png', 'assets/font/hangul.tsv', 'assets/images/pop_miss_ko.png', 'assets/images/flag_ko.png'):
        copy(ROOT / rel, stage / rel)
    shutil.copytree(UTMT, stage / 'tools' / 'utmt')
    copy(ROOT / 'LICENSE', stage / 'licenses' / 'patch-scripts-GPL-3.0.txt')
    copy(ROOT / 'assets' / 'font' / 'OFL-Galmuri.txt', stage / 'licenses' / 'Galmuri-OFL-1.1.txt')
    copy(UTMT / 'LICENSE.txt', stage / 'licenses' / 'UndertaleModTool-GPL-3.0.txt')
    copy(ROOT / 'installer' / 'THIRD-PARTY.txt', stage / 'licenses' / 'THIRD-PARTY.txt')

    files = {}
    for path in sorted(stage.rglob('*')):
        if not path.is_file():
            continue
        if path.suffix.lower() in FORBIDDEN_SUFFIXES or path.name.lower() in FORBIDDEN_NAMES:
            raise SystemExit(f'game file must not be packaged: {path}')
        files[path.relative_to(stage).as_posix()] = sha256(path)
    manifest = {
        'schema': 2, 'version': version, 'appId': '3972980', 'builds': builds,
        'patchScripts': scripts, 'supportScripts': sorted(f'support/{p.name}' for p in (ROOT / 'patch' / 'support').glob('*.csx')),
        'groupsFile': 'patch/groups.json', 'englishHashes': 'translation/source-hashes.json', 'files': files,
    }
    (stage / 'manifest.json').write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + '\n', encoding='utf-8')

    archive = DIST / f'{name}.zip'
    if archive.exists():
        archive.unlink()
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for path in sorted(stage.rglob('*')):
            if path.is_file():
                z.write(path, f'{name}/{path.relative_to(stage).as_posix()}')
    for b in builds:
        print(f'build {b["steamBuildId"]} patched SHA-256', b['patchedSha256'])
    print('archive', archive, archive.stat().st_size, 'bytes')
    print('archive SHA-256', sha256(archive))


if __name__ == '__main__':
    main()
