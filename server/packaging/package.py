#!/usr/bin/env python3
"""Assemble le paquet du serveur Veille, prêt à lancer d'un double-clic.

    python package.py <bundle> <web> <windows|macos|linux> <sortie.zip>

<bundle> : dossier « bundle » produit par `dart build cli`
<web>    : build web Flutter (app/build/web)
"""
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

LAUNCHERS = {
    'windows': 'Lancer Veille.bat',
    'macos': 'Lancer Veille.command',
    'linux': 'lancer-veille.sh',
}


def main(bundle: str, web: str, system: str, output: str) -> None:
    here = Path(__file__).resolve().parent
    server = here.parent
    bundle_dir, web_dir = Path(bundle), Path(web)
    exe = bundle_dir / 'bin' / ('veille_server.exe' if system == 'windows' else 'veille_server')
    if not exe.is_file():
        sys.exit(f'Serveur compilé introuvable : {exe}')
    if not (web_dir / 'index.html').is_file():
        sys.exit(f'Build web introuvable : {web_dir}')

    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / 'Veille'
        shutil.copytree(bundle_dir, root)  # bin/ et lib/
        shutil.copytree(web_dir, root / 'web')
        (root / 'docs').mkdir()
        shutil.copy2(server.parent / 'docs' / 'outlook.md', root / 'docs' / 'outlook.md')
        shutil.copy2(server / '.env.example', root / '.env.example')
        shutil.copy2(here / 'LISEZMOI.txt', root / 'LISEZMOI.txt')
        launcher = root / LAUNCHERS[system]
        shutil.copy2(here / LAUNCHERS[system], launcher)
        for executable in (launcher, root / 'bin' / exe.name):
            executable.chmod(0o755)

        out = Path(output).resolve()
        out.unlink(missing_ok=True)
        # ZipFile.write keeps the Unix permissions, so the launcher and the
        # server stay executable once unzipped on macOS and Linux.
        with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for path in sorted(Path(tmp).rglob('*')):
                archive.write(path, path.relative_to(tmp).as_posix())
    print(f'{out} ({out.stat().st_size // 1024} Kio)')


if __name__ == '__main__':
    if len(sys.argv) != 5 or sys.argv[3] not in LAUNCHERS:
        sys.exit(__doc__)
    main(*sys.argv[1:])
