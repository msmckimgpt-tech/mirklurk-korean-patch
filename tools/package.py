"""Build the release ZIP.

Usage: python -I -X utf8 tools/package.py ORIGINAL_data.win [--skip-validate]

The original data.win is read to compute the expected output hash; nothing from the game
(and no English text) goes into the archive.
"""
import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
UTMT = ROOT / '.work' / 'vendor' / 'utmt-0.9.2.0'
DIST = ROOT / 'dist'
STEAM_BUILD = '27081425'
ORIGINAL_SHA = 'E00D1FD83D94A6724B76BA3B06E2DE1ABA0A946374B299E7538DC45E6DC0A44A'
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


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('original', type=Path)
    parser.add_argument('--skip-validate', action='store_true')
    parser.add_argument('--english', type=Path, default=None,
                        help='English INI folder of THIS build for validation. The installed game keeps the previous '
                             "build's English INI until the game is started once, so pass a freshly generated one")
    parser.add_argument('--work', type=Path, default=ROOT / '.work' / 'package',
                        help='folder for the intermediate build (use another one while tests read the default)')
    args = parser.parse_args()

    version = (ROOT / 'VERSION').read_text(encoding='ascii').strip()
    if sha256(args.original) != ORIGINAL_SHA:
        raise SystemExit('the given data.win is not the supported original build')
    if not args.skip_validate:
        command = [sys.executable, '-I', '-X', 'utf8', str(ROOT / 'tools' / 'validate.py'), '--quiet-warnings']
        if args.english:
            command += ['--english', str(args.english)]
        subprocess.run(command, check=True)

    built = args.work.resolve() / 'data.win'
    subprocess.run([sys.executable, '-I', '-X', 'utf8', str(ROOT / 'tools' / 'build_win.py'), str(args.original),
                    str(built), '--check-deterministic'], check=True)
    patched_sha = sha256(built)

    name = f'mirklurk-korean-patch-v{version}'
    stage = DIST / name
    if stage.exists():
        shutil.rmtree(stage)
    for bat in ('한글패치 설치.bat', '원본 복구.bat'):
        copy(ROOT / 'installer' / bat, stage / bat)
    copy(ROOT / 'installer' / 'patcher.ps1', stage / 'installer' / 'patcher.ps1')
    readme = (ROOT / 'installer' / 'README.txt').read_text(encoding='utf-8-sig').replace('{VERSION}', version)
    (stage / 'README.txt').write_bytes(b'\xef\xbb\xbf' + readme.replace('\r\n', '\n').replace('\n', '\r\n').encode('utf-8'))
    for ini in INI_NAMES:
        copy(ROOT / 'translation' / 'ko' / ini, stage / 'payload' / 'Korean' / ini)
    scripts = sorted(p.name for p in (ROOT / 'patch').glob('*.csx'))
    for script in scripts:
        copy(ROOT / 'patch' / script, stage / 'patch' / script)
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
    previous_file = ROOT / 'installer' / 'previous-builds.json'
    previous = json.loads(previous_file.read_text(encoding='utf-8')) if previous_file.exists() else []
    manifest = {
        'version': version, 'appId': '3972980', 'steamBuildId': STEAM_BUILD,
        'originalSha256': ORIGINAL_SHA, 'patchedSha256': patched_sha,
        'previousPatchedSha256': [p for p in previous if p != patched_sha],
        'patchScripts': scripts, 'files': files,
    }
    (stage / 'manifest.json').write_text(json.dumps(manifest, indent=1, ensure_ascii=False) + '\n', encoding='utf-8')

    archive = DIST / f'{name}.zip'
    if archive.exists():
        archive.unlink()
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for path in sorted(stage.rglob('*')):
            if path.is_file():
                z.write(path, f'{name}/{path.relative_to(stage).as_posix()}')
    print('patched SHA-256', patched_sha)
    print('archive', archive, archive.stat().st_size, 'bytes')
    print('archive SHA-256', sha256(archive))


if __name__ == '__main__':
    main()
