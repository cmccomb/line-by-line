#!/usr/bin/env python3
"""Package the Line by Line screen saver and its indexed poem library."""

import argparse
import gzip
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile

if sys.version_info < (3, 11):
    raise SystemExit('Building the Mac screen saver requires Python 3.11 or later.')

from annotate import Lexicon, remove_line_length_note
from generate import poem_catalog, release_notices

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path, nargs='?', help='Optional path to keep the built release archive.')
    parser.add_argument('--install-to', type=Path, help='Install in this screen saver directory, preserving any existing library.')
    parser.add_argument('--corpus', type=Path, help='Include an annotated public-domain catalog.')
    args = parser.parse_args()
    if args.archive is None and args.install_to is None:
        parser.error('Provide an archive path or --install-to.')
    collections = [HERE / name for name in ('reviewed-poems.json', 'keats-poems.json', 'additional-poems.json', 'seasonal-poems.json')]
    if args.corpus:
        collections.append(args.corpus)
    poems = []
    for path in collections:
        with (gzip.open(path, 'rt', encoding='utf-8') if path.suffix == '.gz' else path.open(encoding='utf-8')) as source:
            poems.extend(json.load(source))
    lexicon = Lexicon()
    for poem in poems:
        for line in poem['lines']:
            remove_line_length_note(line)
            lexicon.repair_elided_articles(line)
            lexicon.repair_pronounced_ed(line)
            if poem['mode'] != 'phrasing' and None in line.get('beats', []):
                lexicon.recover_stress(line)
    catalog = poem_catalog(poems)
    lengths = [len(entry['lines']) for entry in poems]
    assert len({entry['id'] for entry in catalog}) == len(catalog)
    assert all(lengths)
    manifest = dict(poems=catalog, poemLengths=lengths)
    info = plistlib.loads((HERE / 'Info.plist').read_bytes())

    with TemporaryDirectory(prefix='line-by-line-managed-build-') as folder:
        temp = Path(folder)
        binaries = []
        for arch in ('arm64', 'x86_64'):
            binary = temp / arch
            subprocess.run(
                ['xcrun', 'swiftc', '-emit-library', '-O', '-module-name', 'LineByLine',
                 '-Xlinker', '-install_name', '-Xlinker', '@rpath/LineByLine',
                 '-target', f'{arch}-apple-macos13.0', '-framework', 'AppKit', '-framework', 'ScreenSaver',
                 HERE / 'LineByLineView.swift', HERE / 'PoemScene.swift', HERE / 'Rotation.swift', '-o', binary], check=True)
            binaries.append(binary)
        binary = temp / 'LineByLine'
        subprocess.run(['lipo', '-create', *binaries, '-output', binary], check=True)
        archive_path = args.archive or temp / 'library.zip'
        archive_path.parent.mkdir(parents=True, exist_ok=True)
        with ZipFile(archive_path, 'w', compression=ZIP_DEFLATED) as archive:
            archive.write(binary, 'LineByLine')
            archive.write(HERE / 'Info.plist', 'Info.plist')
            archive.write(HERE / 'assets' / 'thumbnail.png', 'thumbnail.png')
            archive.write(HERE / 'install-managed.py', 'install-managed.py')
            archive.writestr('Notices.txt', release_notices())
            archive.writestr('catalog.json', json.dumps(manifest, ensure_ascii=False, separators=(',', ':')))
            archive.writestr('Poems.json', json.dumps(poems, ensure_ascii=False, separators=(',', ':')))
            if any(poem.get('text_source_url') == 'https://zenodo.org/records/10907309' for poem in poems):
                archive.writestr('Corpus Credits.txt',
                    'PoeTree English corpus, Petr Plecháč and contributors.\n'
                    'Version 0.0.2 and full credits: https://zenodo.org/records/10907309\n'
                    'Public-domain Gutenberg text. Corpus adaptation: CC BY-SA 4.0.\n'
                    'https://creativecommons.org/licenses/by-sa/4.0/\n'
                    'Line by Line selected and deduplicated records and added offline annotations.\n')

        with archive_path.open('rb') as handle:
            checksum = hashlib.file_digest(handle, 'sha256').hexdigest()
        version = info['CFBundleShortVersionString']
        print(f'{version}, {len(poems)} poems, {sum(lengths)} lines, SHA-256 {checksum}', flush=True)
        if args.install_to is not None:
            subprocess.run([sys.executable, HERE / 'install-managed.py', archive_path, version,
                            info['CFBundleVersion'], checksum, '--library', args.install_to, '--keep-library'],
                           check=True)


if __name__ == '__main__':
    main()
