#!/usr/bin/env python3
"""Run the public checkout's offline generator, browser and native playback checks."""

import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from capture import FrameCapture
from generate import CHROME


def chrome_executable():
    requested = os.environ.get('CHROME_BIN')
    executable = requested
    if not executable:
        executable = str(CHROME) if CHROME.is_file() else shutil.which('google-chrome') or shutil.which('chromium')
    if not executable or not Path(executable).is_file():
        raise RuntimeError('Install Chrome or Chromium, or set CHROME_BIN to its executable.')
    return Path(executable)


def generate(output, *args, check=True):
    result = subprocess.run([sys.executable, ROOT / 'generate.py', '--output', output, *args],
                            cwd=ROOT, capture_output=True, text=True)
    if check and result.returncode:
        raise AssertionError(f'Generator failed ({result.returncode}): {result.stderr}')
    return result


class PlaybackChecks(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.folder = Path(self.temp.name)

    def assert_notices(self, contents):
        for attribution in ('MIT License', 'WordNet 3.0 Copyright 2006', 'CC BY-SA 4.0'):
            self.assertIn(attribution, contents)

    def assert_portable_archive(self, archive):
        developer = subprocess.check_output(['xcode-select', '-p'], text=True).strip()
        paths = [ROOT, Path.home(), Path(tempfile.gettempdir()), Path(developer)]
        private_prefixes = [os.fsencode(path) + b'/' for path in paths if path != Path('/')]
        private_prefixes += [b'line-by-line-build-', b'line-by-line-managed-build-']
        for entry in archive.infolist():
            name = Path(entry.filename)
            self.assertFalse(name.is_absolute() or '..' in name.parts, 'Archive contains an absolute or parent path')
            contents = archive.read(entry)
            self.assertFalse(any(prefix in contents or prefix in os.fsencode(entry.filename)
                                 for prefix in private_prefixes), f'Build path embedded in {name.name}')

    def assert_universal_library(self, binary):
        arches = subprocess.check_output(['lipo', '-archs', binary], text=True).split()
        self.assertEqual(set(arches), {'arm64', 'x86_64'})
        for arch in arches:
            install_names = subprocess.check_output(['otool', '-arch', arch, '-D', binary], text=True).splitlines()[1:]
            self.assertTrue(install_names == ['@rpath/LineByLine'], f'Unexpected Mach-O install name for {arch}')

    def test_local_text_round_trip(self):
        source = self.folder / 'poem.txt'
        source.write_text('Rain taps the glass.\n\nA small leaf turns.\n', encoding='utf-8')
        out = self.folder / 'reading'
        generate(out, '--preview-only', '--text', source, '--title', 'Window', '--author', 'A Reader')
        poems = json.loads((out / 'poems.json').read_text(encoding='utf-8'))
        self.assert_notices((out / 'Line by Line.html').read_text(encoding='utf-8'))
        self.assertEqual([line['text'] for line in poems[0]['lines']], ['Rain taps the glass.', 'A small leaf turns.'])
        self.assertEqual(poems[0]['breaks'], [1])
        for line in poems[0]['lines']:
            self.assertEqual(len(line['pos']), 4)
            self.assertEqual(len(line['beats']), sum(group['count'] for group in line['word_groups']))
            self.assertTrue(line['beats'])
        rebuilt = self.folder / 'rebuilt'
        generate(rebuilt, '--preview-only', '--collection', out / 'poems.json')
        self.assertEqual(json.loads((rebuilt / 'poems.json').read_text(encoding='utf-8')), poems)

    def test_invalid_collection(self):
        source = self.folder / 'invalid.json'
        source.write_text('[]', encoding='utf-8')
        out = self.folder / 'reading'
        result = generate(out, '--preview-only', '--collection', source, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('at least one poem', result.stderr)
        self.assertFalse((out / 'Line by Line.html').exists())

    def test_browser_navigation(self):
        out = self.folder / 'reading'
        generate(out, '--preview-only')
        poems = json.loads((out / 'poems.json').read_text(encoding='utf-8'))
        with FrameCapture(chrome_executable(), self.folder) as browser:
            page = browser.request('Target.createTarget', url='about:blank')['targetId']
            browser.session = browser.request('Target.attachToTarget', targetId=page, flatten=True)['sessionId']
            browser.request('Emulation.setEmulatedMedia', features=[{'name': 'prefers-reduced-motion', 'value': 'reduce'}])
            browser.request('Page.navigate', url=(out / 'Line by Line.html').as_uri())
            deadline = time.monotonic() + 10
            while not browser.evaluate("document.querySelector('#poetry-figure')?.dataset.line === '0'"):
                if time.monotonic() > deadline:
                    self.fail('The generated preview did not render its opening line.')
                time.sleep(0.05)
            state = browser.evaluate("""(() => {
                const root = document.querySelector('#poetry-figure');
                const click = name => root.querySelector('[data-action="' + name + '"]').click();
                const title = () => root.querySelector('h2').textContent;
                const opening = title();
                click('next');
                const next = root.querySelector('.figure-live').textContent;
                click('back');
                const back = root.dataset.line;
                click('play');
                const playing = root.querySelector('[data-action="play"]').textContent;
                click('play');
                const paused = root.querySelector('[data-action="play"]').textContent;
                const menu = root.querySelector('select');
                menu.value = '1';
                menu.dispatchEvent(new Event('change'));
                return [opening, next, back, playing, paused, title(), root.dataset.line];
            })()""")
            self.assertEqual(state, [poems[0]['title'], f"{poems[0]['title']}, line 2. {poems[0]['lines'][1]['text']}",
                                     '0', 'Pause rotation', 'Play rotation', poems[1]['title'], '0'])

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires AppKit and the ScreenSaver framework')
    def test_native_rendering_and_rotation(self):
        for source, checks in [('PoemScene.swift', 'MotionChecks'), ('Rotation.swift', 'RotationChecks')]:
            binary = self.folder / checks
            subprocess.run(['xcrun', 'swiftc', '-O', source, f'tests/{checks}.swift', '-o', binary], cwd=ROOT, check=True)
            subprocess.run([binary], cwd=ROOT, check=True)

    @unittest.skipUnless(sys.platform == 'darwin', 'Requires macOS bundle signing and universal binaries')
    def test_native_package(self):
        source = self.folder / 'poem.txt'
        source.write_text('Rain taps the glass.\n', encoding='utf-8')
        out = self.folder / 'release'
        generate(out, '--text', source, '--title', 'Window', '--author', 'A Reader', '--chrome', chrome_executable())
        archive = out / 'Line by Line Screen Saver.zip'
        bundle_name = 'Line by Line.saver'
        with zipfile.ZipFile(archive) as package:
            self.assert_portable_archive(package)
            resources = f'{bundle_name}/Contents/Resources/'
            manifest = json.loads(package.read(resources + 'frames.json'))
            self.assertEqual(manifest['poemLengths'], [1])
            self.assertEqual(manifest['poems'][0]['title'], 'Window')
            self.assertTrue(package.read(resources + 'Frames/frame-00.png').startswith(b'\x89PNG\r\n\x1a\n'))
            self.assertEqual(package.read(resources + 'thumbnail.png'), (ROOT / 'assets/thumbnail.png').read_bytes())
            self.assertEqual(package.read(resources + 'Poems.json'), package.read('Poems and Sources.json'))
            self.assert_notices(package.read(resources + 'Notices.txt').decode('utf-8'))
        extract = self.folder / 'extracted'
        subprocess.run(['ditto', '-x', '-k', archive, extract], check=True)
        bundle = extract / bundle_name
        subprocess.run(['codesign', '--verify', '--strict', bundle], check=True)
        self.assert_universal_library(bundle / 'Contents/MacOS/LineByLine')

    @unittest.skipUnless(sys.platform == 'darwin' and sys.version_info >= (3, 11), 'Managed builds require macOS and Python 3.11+')
    def test_managed_release(self):
        archive = self.folder / 'release.zip'
        subprocess.run([sys.executable, ROOT / 'managed-release.py', archive], cwd=ROOT, check=True)
        with zipfile.ZipFile(archive) as package:
            self.assert_portable_archive(package)
            self.assertEqual(set(package.namelist()), {
                'LineByLine', 'Info.plist', 'thumbnail.png', 'install-managed.py', 'catalog.json', 'Poems.json',
                'Notices.txt',
            })
            self.assertEqual(package.read('thumbnail.png'), (ROOT / 'assets/thumbnail.png').read_bytes())
            info = plistlib.loads(package.read('Info.plist'))
            catalog = json.loads(package.read('catalog.json'))
            poems = json.loads(package.read('Poems.json'))
            self.assertEqual(catalog['poemLengths'], [len(poem['lines']) for poem in poems])
            self.assertEqual(len({p['id'] for p in catalog['poems']}), len(poems))
            notices = package.read('Notices.txt').decode('utf-8')
            self.assert_notices(notices)
            installer = package.extract('install-managed.py', self.folder)
        with archive.open('rb') as handle:
            digest = hashlib.file_digest(handle, 'sha256').hexdigest()
        args = SimpleNamespace(archive=archive, version=info['CFBundleShortVersionString'],
                               build=int(info['CFBundleVersion']), sha256=digest)
        # The installer's explicit library argument keeps the real Screen Savers folder untouched.
        library = self.folder / 'Test Screen Savers'
        runpy.run_path(installer)['install'](args, library)
        bundle = library / 'Line by Line.saver'
        resources = bundle / 'Contents/Resources'
        subprocess.run(['codesign', '--verify', '--strict', bundle], check=True)
        self.assert_universal_library(bundle / 'Contents/MacOS/LineByLine')
        self.assertEqual((resources / 'Notices.txt').read_text(encoding='utf-8'), notices)
        self.assertEqual((resources / 'thumbnail.png').read_bytes(), (ROOT / 'assets/thumbnail.png').read_bytes())
        manifest = json.loads((resources / 'frames.json').read_text(encoding='utf-8'))
        self.assertEqual(manifest['poems'], catalog['poems'])
        self.assertEqual(manifest['count'], sum(catalog['poemLengths']))
        with (resources / 'Live Poems.jsonl').open('rb') as live:
            for poem, (offset, length) in zip(poems, manifest['sceneOffsets'], strict=True):
                live.seek(offset)
                self.assertEqual(json.loads(live.read(length)), poem)

        # Give the installed index a local reading, along with its own artwork and credits.
        local = dict(poems[-1], id='local-reading', title='Local reading')
        manifest['poems'][-1].update(id=local['id'], title=local['title'])
        payload = json.dumps(local, ensure_ascii=False).encode('utf-8')
        start = manifest['sceneOffsets'][-1][0]
        with (resources / 'Live Poems.jsonl').open('r+b') as live:
            live.seek(start)
            live.write(payload + b'\n')
            live.truncate()
        manifest['sceneOffsets'][-1] = [start, len(payload)]
        # Reuse the first reading as a cached poem and keep the remainder indexed.
        cached = len(poems[0]['lines'])
        manifest['cachedLineCount'] = cached
        manifest['sceneOffsets'] = manifest['sceneOffsets'][1:]
        manifest['definitionVariants'][:cached] = [0] * cached
        (resources / 'frames.json').write_text(json.dumps(manifest))
        (resources / 'Poems.json').write_text(json.dumps([poems[0]]))
        frames = resources / 'Frames'
        frames.mkdir(exist_ok=True)
        pixel = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAACklEQVR4nGNgAAAAAgABSK+kcQAAAABJRU5ErkJggg==')
        for index in range(cached):
            (frames / f'frame-{index:02d}.png').write_bytes(pixel)
        (resources / 'Corpus Credits.txt').write_text('Local edition credits.')
        previous = {file.relative_to(resources): file.read_bytes() for file in resources.rglob('*') if file.is_file()}
        subprocess.run(['make', 'install', f'PYTHON={sys.executable}', f'SAVER_DIR={library}'], cwd=ROOT, check=True)
        for name, contents in previous.items():
            self.assertEqual((resources / name).read_bytes(), contents, name)
        subprocess.run(['codesign', '--verify', '--strict', bundle], check=True)


if __name__ == '__main__':
    unittest.main(verbosity=2)
