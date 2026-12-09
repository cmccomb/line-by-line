#!/usr/bin/env python3
"""Install a managed release as the current macOS user."""

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
from tempfile import mkdtemp
from zipfile import ZipFile

BUNDLE_ID = 'com.linebyline.poetry.saver'
ENTRIES = ('LineByLine', 'Info.plist', 'thumbnail.png', 'catalog.json', 'Poems.json')


def write_json(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, separators=(',', ':')) + '\n', encoding='utf-8')


def swap(left, right):
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if rename(os.fsencode(left), os.fsencode(right), 2):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def use_catalog(resources, old, release, poems, checksum):
    existing = []
    offset = cached = 0
    manifest = {
        'seconds': 10, 'transitionSeconds': 3.2, 'transitionFrames': 77,
        'annotationFormat': 1, 'assetFormatVersion': 1,
    }
    if old:
        cached = old.get('cachedLineCount', old['count'])
        if cached:
            for entry, length in zip(old['poems'], old['poemLengths']):
                if offset >= cached:
                    break
                existing.append((entry, length))
                offset += length
            if offset != cached or not (resources / 'Poems.json').is_file():
                raise ValueError('Cached verse does not match the installed catalog')
            manifest.update(old)
    release_entries = {entry['id']: entry for entry in release['poems']}
    for entry, _ in existing:
        if themes := release_entries.get(entry['id'], {}).get('themes'):
            entry['themes'] = themes
    installed_ids = {entry['id'] for entry, _ in existing}
    release_indices = []
    for index, entry in enumerate(release['poems']):
        if entry['id'] not in installed_ids:
            release_indices.append(index)
    additions = [poems[index] for index in release_indices]
    if not cached:
        write_json(resources / 'Poems.json', [])
    (resources / 'Additional Poems.json').unlink(missing_ok=True)
    offsets = []
    with (resources / 'Live Poems.jsonl').open('wb') as handle:
        for poem in additions:
            payload = json.dumps(poem, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
            offsets.append([handle.tell(), len(payload)])
            handle.write(payload)
            handle.write(b'\n')
    extra_catalog = [release['poems'][index] for index in release_indices]
    extra_lengths = [len(poem['lines']) for poem in additions]
    catalog = [entry for entry, _ in existing] + extra_catalog
    lengths = [length for _, length in existing] + extra_lengths
    variants = list(manifest.get('definitionVariants') or [0] * cached)[:cached]
    variants.extend(int(bool(line.get('other_callout'))) for poem in additions for line in poem['lines'])
    dwells = list(manifest.get('dwellSeconds') or [])[:cached]
    if dwells:
        dwells.extend([manifest['seconds'] - manifest['transitionSeconds']] * sum(extra_lengths))
    manifest.update(count=sum(lengths), cachedLineCount=cached, poems=catalog,
                    poemLengths=lengths, sceneOffsets=offsets, definitionVariants=variants, assetRevision=checksum,
                    annotationFormat=1, dwellSeconds=dwells)
    write_json(resources / 'frames.json', manifest)


def bundle_state(path):
    try:
        file_stat = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISDIR(file_stat.st_mode):
        raise ValueError('The screen saver path is not a regular bundle directory')
    contents = path / 'Contents'
    return (file_stat.st_dev, file_stat.st_ino, (contents / 'Info.plist').read_bytes(),
            (contents / 'Resources' / 'frames.json').read_bytes())


def install(args, library, *, keep_library=False):
    library.mkdir(parents=True, exist_ok=True)
    destination = library / 'Line by Line.saver'
    original = bundle_state(destination)
    preserve = keep_library and original is not None
    stage = Path(mkdtemp(prefix='.line-by-line-', dir=library))
    proposed = stage / destination.name
    contents = proposed / 'Contents'
    resources = contents / 'Resources'
    safe_cleanup = True
    try:
        old_manifest = None
        if original is not None:
            old_info = plistlib.loads(original[2])
            if old_info.get('CFBundleIdentifier') != BUNDLE_ID:
                raise ValueError('The installed bundle is not Line by Line')
            if int(old_info['CFBundleVersion']) > args.build:
                raise ValueError('A newer Line by Line release is already installed')
            old_manifest = json.loads(original[3])
            if old_manifest.get('assetFormatVersion', 1) != 1:
                raise ValueError('The installed library uses an unsupported asset format')
            if not preserve and old_manifest.get('annotationFormat') != 1:
                raise ValueError('Installed library has no reusable scene data')
            subprocess.run(['/bin/cp', '-cR', destination, stage], check=True)
        else:
            resources.mkdir(parents=True)
            (contents / 'MacOS').mkdir()

        with ZipFile(args.archive) as archive:
            for name in ENTRIES:
                if archive.namelist().count(name) != 1:
                    raise ValueError(f'Expected exactly one {name} in the archive')
            info = plistlib.loads(archive.read('Info.plist'))
            if (info.get('CFBundleIdentifier'), info.get('CFBundleShortVersionString'),
                    int(info.get('CFBundleVersion', 0))) != (BUNDLE_ID, args.version, args.build):
                raise ValueError('Release archive does not match its version pin')
            release = json.loads(archive.read('catalog.json'))
            poems = json.loads(archive.read('Poems.json'))
            if not poems or len(poems) != len(release['poems']) or [len(p['lines']) for p in poems] != release['poemLengths']:
                raise ValueError('Release catalog and verses disagree')
            (contents / 'Info.plist').write_bytes(archive.read('Info.plist'))
            (resources / 'thumbnail.png').write_bytes(archive.read('thumbnail.png'))
            binary = contents / 'MacOS' / 'LineByLine'
            binary.write_bytes(archive.read('LineByLine'))
            binary.chmod(0o755)
            # Older managed archives predate the combined license notice.
            if 'Notices.txt' in archive.namelist():
                notices = resources / 'Notices.txt'
                new_notices = archive.read('Notices.txt')
                if preserve and notices.exists() and notices.read_bytes() != new_notices:
                    notices = resources / 'Software Notices.txt'
                notices.write_bytes(new_notices)
            if not preserve:
                credits = resources / 'Corpus Credits.txt'
                if 'Corpus Credits.txt' in archive.namelist():
                    credits.write_bytes(archive.read('Corpus Credits.txt'))
                else:
                    credits.unlink(missing_ok=True)
                use_catalog(resources, old_manifest, release, poems, args.sha256)
                write_json(resources / 'Managed Release.json', dict(version=args.version, sha256=args.sha256))
        subprocess.run(['/usr/bin/xattr', '-cr', proposed], check=True)
        subprocess.run(['/usr/bin/codesign', '-f', '-s', '-', proposed], check=True)
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', proposed], check=True)
        if bundle_state(destination) != original:
            raise RuntimeError('Line by Line changed during staging. Rerun against the newly installed bundle.')
        if original is not None:
            safe_cleanup = False
            swap(destination, proposed)
            try:
                subprocess.run(['/usr/bin/codesign', '--verify', '--strict', destination], check=True)
            except BaseException:
                swap(destination, proposed)
                safe_cleanup = True
                raise
            safe_cleanup = True
        else:
            proposed.rename(destination)
        print(f'Installed signed Line by Line {args.version}')
    finally:
        if safe_cleanup:
            shutil.rmtree(stage)
        else:
            print(f'Previous bundle preserved at {proposed}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('version')
    parser.add_argument('build', type=int)
    parser.add_argument('sha256')
    parser.add_argument('--library', type=Path, default=Path.home() / 'Library' / 'Screen Savers')
    parser.add_argument('--keep-library', action='store_true', help='Keep installed poems and rendering assets during upgrades.')
    args = parser.parse_args()
    with args.archive.open('rb') as handle:
        if hashlib.file_digest(handle, 'sha256').hexdigest() != args.sha256:
            raise SystemExit('Release archive failed SHA-256 verification')
    install(args, args.library, keep_library=args.keep_library)


if __name__ == '__main__':
    main()
