#!/usr/bin/env python3
"""Generate a local poetry reading and optional macOS ScreenSaver bundle."""

import argparse
import hashlib
from html import escape
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unicodedata
import uuid
import zipfile
from pathlib import Path
from urllib.error import URLError
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

from annotate import Lexicon, PRONOUNCED_ED, remove_line_length_note
from themes import poem_themes
from pos import ELIDED_ARTICLE, PartOfSpeech, WORD


HERE = Path(__file__).resolve().parent
CHROME = Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')


def read_json(url):
    request = Request(url, headers={'User-Agent':'LineByLinePoetryGenerator/2.0 (interactive local poetry reader)'})
    with urlopen(request, timeout=20) as response:
        return json.loads(response.read(5_000_000))


def poetrydb(title, author):
    url = f'https://poetrydb.org/title/{quote(title + ":abs", safe="")}'
    results = read_json(url)
    if not isinstance(results, list):
        results = []
    matches = [
        poem for poem in results
        if poem['title'].casefold() == title.casefold()
        and (not author or poem['author'].casefold() == author.casefold())
    ]
    if len(matches) != 1:
        names = ', '.join(sorted({poem['author'] for poem in matches}))
        hint = f' Specify --author. Matches: {names}.' if names else ''
        raise ValueError(f'PoetryDB returned {len(matches)} exact matches for {title!r}.{hint}')
    return matches[0], url


def wikipedia(title):
    query = urlencode({
        'action':'query', 'prop':'extracts', 'exintro':1, 'explaintext':1, 'exsentences':1,
        'redirects':1, 'titles':title, 'format':'json', 'formatversion':2,
    })
    pages = read_json(f'https://en.wikipedia.org/w/api.php?{query}').get('query', {}).get('pages', [])
    if not pages or not pages[0].get('extract', '').strip() or title.casefold() != pages[0]['title'].casefold() and 'disambiguation' in pages[0]['title'].casefold():
        raise ValueError(f'No usable Wikipedia introduction for {title!r}.')
    page = pages[0]
    words = page['extract'].split()
    statement = ' '.join(words[:23]) + ('…' if len(words) > 23 else '')
    return statement, 'Wikipedia · CC BY-SA', f'https://en.wikipedia.org/wiki/{quote(page["title"].replace(" ", "_"))}'


def load_poems(args):
    lexicon = None
    if args.text:
        if not args.author or not args.title:
            raise ValueError('--text requires --title and --author.')
        raw = args.text.read_text(encoding='utf-8-sig')
        lexicon = Lexicon()
        poems = [lexicon.poem(args.title, args.author, raw.splitlines())]
    elif args.from_poetrydb:
        source, url = poetrydb(args.from_poetrydb, args.author)
        lexicon = Lexicon()
        poem = lexicon.poem(source['title'], source['author'], source['lines'])
        poem.update(edition='PoetryDB · CC BY 4.0', text_source_url=url, text_edition=source.get('source'))
        poems = [poem]
    else:
        poems = json.loads((args.collection or HERE / 'example-poems.json').read_text(encoding='utf-8'))
    if not isinstance(poems, list) or not poems:
        raise ValueError('Provide a JSON array with at least one poem.')
    complete = [poem for poem in poems if not (
        poem.get('is_excerpt') or re.search(r'\bexcerpt\b', poem.get('edition') or '', re.IGNORECASE)
    )]
    if not complete:
        raise ValueError('This collection contains only entries marked as excerpts.')
    if len(complete) != len(poems):
        print(f'Skipped {len(poems) - len(complete)} excerpt entries.')
    poems = complete
    if args.wikipedia and args.context:
        raise ValueError('Use either --wikipedia or --context.')
    if args.wikipedia or args.context:
        if len(poems) != 1:
            raise ValueError('Context options apply to a single poem. For a collection, add context to each poem in JSON.')
        value = wikipedia(args.wikipedia) if args.wikipedia else (args.context, args.context_source or '', args.context_url or '')
        poems[0].update(zip(('context', 'context_name', 'context_url'), value))
    tagger = None
    for poem in poems:
        if not all(poem.get(key) for key in ('title', 'author', 'lines')) or poem.get('mode') not in ('stress', 'morae', 'phrasing'):
            raise ValueError('Each poem needs a title, author, supported mode, and at least one line.')
        for line in poem['lines']:
            remove_line_length_note(line)
            if not line.get('text', '').strip():
                raise ValueError('Use break indexes for stanza breaks and reserve lines for text.')
            if poem['mode'] == 'morae':
                group = line.get('group')
                if not isinstance(group, int) or not 0 <= group < len(poem.get('groups', [])):
                    raise ValueError('Morae need poem-level groups and a valid group index on each line.')
                if 'morae_by_character' in line:
                    counts = line['morae_by_character']
                    source = line['text'] if line.get('translation') else line.get('original') or ''
                    original = unicodedata.normalize('NFC', source)
                    if (
                        not isinstance(counts, list) or not original or any(char.isspace() for char in original)
                        or len(counts) != len(original) or not all(type(count) is int and count >= 0 for count in counts)
                        or sum(counts) != len(poem['groups'][group])
                    ):
                        raise ValueError('Mora alignment needs one count per original character and must cover every mora.')
            if poem['mode'] != 'phrasing' and (not isinstance(line.get('sounds'), list) or not isinstance(line.get('beats'), list)):
                if poem['mode'] == 'morae' or line.get('original'):
                    if lexicon is None:
                        lexicon = Lexicon()
                    inferred = lexicon.annotate_line(line['text'])
                    for field in ('sounds', 'beats', 'word_groups'):
                        line[field] = inferred[field]
                    line['rhythm_label'] = 'Estimated English stress'
                else:
                    raise ValueError('Stress lines need beats and sounds lists.')
            if poem['mode'] == 'phrasing' and not line.get('phrases'):
                raise ValueError('Phrasing lines need a phrases list.')
            if poem['mode'] != 'phrasing' and not line.get('analysis') and (
                None in line.get('beats', []) or ('word_groups' not in line and line.get('sounds'))
            ):
                if lexicon is None:
                    lexicon = Lexicon()
                lexicon.recover_stress(line)
            if ELIDED_ARTICLE.search(line['text']):
                if lexicon is None:
                    lexicon = Lexicon()
                lexicon.repair_elided_articles(line)
            if poem['mode'] != 'phrasing' and isinstance(line.get('word_groups'), list):
                if lexicon is None:
                    lexicon = Lexicon()
                lexicon.align_syllables(line['word_groups'])
            if poem.get('require_anchored_reading') and poem['mode'] == 'phrasing':
                phrasing = ' '.join(line['phrases'])
                emphasis = bool(re.search(r'\b[A-Z]{2,}\b', phrasing))
                covers_line = ' '.join(phrasing.casefold().split()) == ' '.join(line['text'].casefold().split())
                anchor = line.get('focus') in WORD.findall(line['text'])
                if not (emphasis and covers_line and anchor and (line.get('definition') or line.get('reading_note'))):
                    raise ValueError(f'{poem["title"]}: {line["text"]!r} needs marked emphasis and a word-level callout.')
            if 'pos' in line:
                tags = line['pos']
                if not isinstance(tags, list) or len(tags) != (len(line['analysis']) if line.get('analysis') else len(WORD.findall(line['text']))):
                    raise ValueError(f'{poem["title"]}: {line["text"]!r} needs one POS tag per word.')
        if any('pos' not in line for line in poem['lines']):
            if tagger is None:
                tagger = PartOfSpeech()
            for line, tags in zip(poem['lines'], tagger.poem(poem['lines'])):
                line.setdefault('pos', tags)
        for line in poem['lines']:
            if PRONOUNCED_ED.search(line['text']):
                if lexicon is None:
                    lexicon = Lexicon()
                lexicon.repair_pronounced_ed(line)
        blanks = [line for line in poem['lines'] if not line.get('definition') and not line.get('reading_note')]
        if (args.text or args.from_poetrydb) and poem.get('context'):
            for line in blanks:
                if candidate := lexicon.preferred_callout(line):
                    line.update(candidate)
            blanks = [line for line in blanks if not line.get('definition')]
        if poem.get('context'):
            blanks = blanks[1:]
        for line in blanks:
            if lexicon is None:
                lexicon = Lexicon()
            if candidate := lexicon.preferred_callout(line) or lexicon.fallback_callout(line):
                line.update(candidate)
        if poem['mode'] == 'stress':
            for line in poem['lines']:
                focus = line.get('focus')
                if not line.get('definition') or focus not in WORD.findall(line['text']) or line.get('translation') or line.get('original') or line.get('romanization'):
                    continue
                if 'other_callout' in line:
                    override = line['other_callout']
                    if override is None:
                        continue
                    if (
                        not isinstance(override, dict) or not isinstance(override.get('definition'), str)
                        or not override['definition'].strip() or override.get('focus') not in WORD.findall(line['text'])
                        or override['focus'].casefold() == focus.casefold()
                    ):
                        raise ValueError(f'{poem["title"]}: an alternative callout needs a definition and a different word in the line.')
                    continue
                if lexicon is None:
                    lexicon = Lexicon()
                line['other_callout'] = lexicon.preferred_callout(line, excluded=focus)
    return poems


def fragment(poems, seconds, capture=False, initial_poem=None, initial_line=0):
    data = json.dumps({'poems': poems, 'seconds': seconds, 'capture': capture,
                       'initialPoem': initial_poem, 'initialLine': initial_line}, ensure_ascii=False).replace('<', '\\u003c')
    return (HERE / 'template.html').read_text(encoding='utf-8').replace(
        '<!-- data -->', f'<script type="application/json" class="figure-data">{data}</script>',
    ).replace('<!-- script -->', '<script>\n' + (HERE / 'figure.js').read_text(encoding='utf-8') + '</script>')


def release_notices():
    files = [HERE / 'THIRD_PARTY_NOTICES.md', HERE / 'LICENSE', *sorted((HERE / 'data').glob('*-LICENSE.txt'))]
    sections = [path.read_text(encoding='utf-8').strip() for path in files]
    return '\n\n'.join(sections) + '\n'


def source_credits(poems):
    fields = ('edition', 'text_edition', 'text_source_url', 'original_edition', 'original_source_url',
              'translator', 'translation_note', 'rights', 'context_name', 'context_url')
    entries = []
    for poem in poems:
        details = dict.fromkeys(poem[key] for key in fields if isinstance(poem.get(key), str) and poem[key])
        entries.append('\n'.join([f"{poem['title']} — {poem['author']}", *details]))
    return '\n\n'.join(entries)


def document(poems, seconds, capture=False):
    layout = """
    :root {color-scheme: dark; font-family: Menlo, Consolas, monospace; background:#000; color:#fff}
    body:not(.figure-capture) {margin:20px auto; max-width:1480px; padding:0 14px}
    select, button {font:inherit; color:inherit; background:#000; border:1px solid #fff; padding:6px 9px}
    label select {display:block; margin-top:4px}
    .credits {margin-top:1rem; font-size:.8rem}
    .credits summary {cursor:pointer}
    .credits pre {white-space:pre-wrap; overflow-wrap:anywhere; max-width:90ch; line-height:1.5}
    .sr-only {position:absolute; width:1px; height:1px; padding:0; overflow:hidden; clip-path:inset(50%)}
    """
    mode = ' class="figure-capture"' if capture else ''
    credits = '' if capture else (
        '<details class="credits"><summary>Sources and licenses</summary>'
        f'<pre>{escape(source_credits(poems))}\n\n{escape(release_notices())}</pre></details>'
    )
    return f"""<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'">
<title>Line by Line</title><style>{layout}</style><body{mode}>
{fragment(poems, seconds, capture)}
{credits}
</body></html>
"""


def sign_saver(bundle):
    for attempt in range(3):
        subprocess.run(['xattr', '-cr', bundle], check=True)
        try:
            subprocess.run(['codesign', '--force', '--sign', '-', bundle], check=True, capture_output=True, text=True)
            subprocess.run(['codesign', '--verify', '--strict', bundle], check=True, capture_output=True, text=True)
        except subprocess.CalledProcessError as error:
            if attempt == 2 or 'resource fork, Finder information' not in error.stderr:
                raise ValueError(error.stderr.strip()) from error
        else:
            return


def capture_turn_variants(browser, frames, index, phases, outgoing, incoming, *, include_existing=True):
    for number, progress in enumerate(phases):
        # Both endpoint layouts determine every position along the continuous glide.
        # A text-only alternate affects the departing annotation until it retracts.
        out = outgoing == 2 or (outgoing == 1 and progress < 0.24)
        into = incoming == 2
        if out and (outgoing == 2 or include_existing):
            browser.evaluate(f'renderFigureFrame({index}, {progress}, 1, {index})')
            browser.write(frames / f'turn-{index:02d}-{number:02d}-alt-out.png')
        if into:
            browser.evaluate(f'renderFigureFrame({index}, {progress}, 1, {index + 1})')
            browser.write(frames / f'turn-{index:02d}-{number:02d}-alt-in.png')
        if out and into:
            browser.evaluate(f'renderFigureFrame({index}, {progress}, 1, {index}, {index + 1})')
            browser.write(frames / f'turn-{index:02d}-{number:02d}-alt-both.png')


def capture_collection(chrome, presentation, frames, temp, count):
    from capture import FrameCapture

    workers = min(count, os.cpu_count() or 1, 6)

    def render_partition(worker):
        profile = temp / f'chrome-{worker}'
        profile.mkdir()
        with FrameCapture(chrome, profile) as browser:
            if browser.open(presentation.as_uri()) != count:
                raise ValueError('The renderer and the poem collection disagree on the line count.')
            duration = browser.evaluate('globalThis.figureTransitionSeconds') if count > 1 else 0
            dwells = browser.evaluate('globalThis.figureDwellSeconds')
            starts = set(browser.evaluate('globalThis.figurePoemStarts'))
            endings = set(browser.evaluate('globalThis.figurePoemEnds'))
            poem_transition = browser.evaluate('globalThis.figurePoemTransition')
            if count > 1 and poem_transition['seconds'] > 0:
                seconds = poem_transition['seconds']
                poem_transition.update(
                    exitFrames=math.ceil(seconds * poem_transition['departureEnd'] * 24),
                    entryFrames=math.ceil(seconds * (1 - poem_transition['arrivalStart']) * 24),
                )
            else:
                poem_transition = None
            alternatives = set(browser.evaluate('globalThis.figureDefinitionFrames'))
            transition_frames = math.ceil(duration * 24)
            phases = [(n + 1) / (transition_frames + 1) for n in range(transition_frames)]
            own_indices = range(worker, count, workers)
            variants = {}
            for index in sorted(alternatives):
                if index not in own_indices and index - 1 not in own_indices:
                    continue
                browser.evaluate(f'renderFigureFrame({index})')
                geometry = browser.evaluate('figureFrameGeometry()')
                browser.evaluate(f'renderFigureFrame({index}, 0, 1, {index})')
                variants[index] = 1 if browser.evaluate('figureFrameGeometry()') == geometry else 2
                if index in own_indices:
                    browser.write(frames / f'frame-{index:02d}-alt.png')
            for index in own_indices:
                browser.evaluate(f'renderFigureFrame({index})')
                browser.write(frames / f'frame-{index:02d}.png')
                if index not in endings:
                    for number, progress in enumerate(phases):
                        browser.evaluate(f'renderFigureFrame({index}, {progress})')
                        browser.write(frames / f'turn-{index:02d}-{number:02d}.png')
                    capture_turn_variants(browser, frames, index, phases, variants.get(index, 0), variants.get(index + 1, 0))
                if poem_transition:
                    boundaries = (
                        (index in starts, 'entry', poem_transition['entryFrames'], 'true'),
                        (index in endings, 'exit', poem_transition['exitFrames'], 'false'),
                    )
                    for present, role, samples, incoming in boundaries:
                        if not present:
                            continue
                        for alternate in (False, True) if index in alternatives else (False,):
                            suffix = '-alt' if alternate else ''
                            use_alt = 'true' if alternate else 'false'
                            for sample in range(samples):
                                progress = (sample + 1) / samples
                                browser.evaluate(f'renderFigurePoemPart({index}, {progress}, {incoming}, {use_alt})')
                                browser.write(frames / f'poem-{role}-{index:02d}-{sample:02d}{suffix}.png')
        return duration, transition_frames, dwells, variants, poem_transition

    with ThreadPoolExecutor(max_workers=workers) as pool:
        settings = list(pool.map(render_partition, range(workers)))
    duration, transition_frames, dwells, _, poem_transition = settings[0]
    variants = [0] * count
    for _, _, _, partition, _ in settings:
        for index, kind in partition.items():
            variants[index] = kind
    return duration, transition_frames, dwells, variants, poem_transition


def poem_catalog(poems):
    def stable_id(*fields):
        normalized = '\x1f'.join(unicodedata.normalize('NFC', field).casefold() for field in fields)
        return hashlib.sha256(normalized.encode()).hexdigest()

    items = []
    for poem in poems:
        author, title = poem['author'], poem['title']
        poem_id = poem.get('id')
        if not isinstance(poem_id, str) or poem_id in ('', 'imported'):
            poem_id = stable_id(author, title)
        author_id = poem.get('author_id') or stable_id(author)
        item = {'id': poem_id, 'title': title, 'author': author, 'authorID': author_id}
        if 'default_rotation' in poem:
            item['defaultRotation'] = poem['default_rotation']
        themes = poem_themes(poem)
        if themes:
            item['themes'] = themes
        items.append(item)
    if len({item['id'] for item in items}) != len(items):
        raise ValueError('Each poem needs a unique ID in the library.')
    return items


def make_saver(poems, seconds, output, chrome):
    if sys.platform != 'darwin':
        raise ValueError('Native screen saver builds require macOS. Use --preview-only for HTML elsewhere.')
    if not chrome.is_file():
        raise ValueError('Install Google Chrome or provide its executable with --chrome.')
    catalog = poem_catalog(poems)
    count = sum(len(poem['lines']) for poem in poems)
    # Build and sign away from sync folders, which can attach Finder metadata to bundles.
    with (
        tempfile.TemporaryDirectory(prefix='line-by-line-build-') as folder,
        tempfile.TemporaryDirectory(prefix='.line-by-line-package-', dir=output) as package_folder,
    ):
        temp = Path(folder)
        presentation = temp / 'capture.html'
        presentation.write_text(document(poems, seconds, capture=True), encoding='utf-8')
        bundle = temp / 'Line by Line.saver'
        contents = bundle / 'Contents'
        frames = contents / 'Resources' / 'Frames'
        frames.mkdir(parents=True)
        binary = contents / 'MacOS' / 'LineByLine'
        binary.parent.mkdir()
        shutil.copyfile(HERE / 'Info.plist', contents / 'Info.plist')
        shutil.copyfile(HERE / 'assets' / 'thumbnail.png', frames.parent / 'thumbnail.png')
        duration, transition_frames, dwells, variants, poem_transition = capture_collection(chrome, presentation, frames, temp, count)
        manifest = {'count': count, 'seconds': seconds, 'dwellSeconds': dwells,
                    'transitionSeconds': duration,
                    'transitionFrames': transition_frames,
                    'poemTransition': poem_transition,
                    'poemLengths': [len(poem['lines']) for poem in poems],
                    'definitionVariants': variants, 'layoutVariantTurns': True, 'continuousLineTurns': True,
                    'poems': catalog,
                    'assetFormatVersion': 1, 'assetRevision': uuid.uuid4().hex, 'annotationFormat': 1}
        (frames.parent / 'frames.json').write_text(json.dumps(manifest))
        (frames.parent / 'Notices.txt').write_text(release_notices(), encoding='utf-8')
        shutil.copyfile(output / 'poems.json', frames.parent / 'Poems.json')
        architectures = ('arm64', 'x86_64')
        binaries = []
        for architecture in architectures:
            compiled = temp / f'LineByLine-{architecture}'
            subprocess.run(['xcrun', 'swiftc', '-emit-library', '-O', '-module-name', 'LineByLine',
                            '-Xlinker', '-install_name', '-Xlinker', '@rpath/LineByLine',
                            '-target', f'{architecture}-apple-macos13.0', '-framework', 'AppKit',
                            '-framework', 'ScreenSaver', str(HERE / 'LineByLineView.swift'), str(HERE / 'PoemScene.swift'), str(HERE / 'Rotation.swift'), '-o', str(compiled)], check=True)
            binaries.append(compiled)
        subprocess.run(['lipo', '-create', *binaries, '-output', binary], check=True)
        sign_saver(bundle)
        archive = Path(package_folder) / 'Line by Line Screen Saver.zip'
        with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_DEFLATED) as package:
            for file in sorted(bundle.rglob('*')):
                if file.is_file():
                    package.write(file, file.relative_to(temp))
            package.write(HERE / 'SAVER-README.md', 'Read Me.md')
            package.write(output / 'poems.json', 'Poems and Sources.json')
            for license_file in sorted((HERE / 'data').glob('*-LICENSE.txt')):
                package.write(license_file, f'Data credits/{license_file.name}')
        os.replace(archive, output / archive.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    input_mode = parser.add_mutually_exclusive_group()
    input_mode.add_argument('--text', type=Path, help='Read a UTF-8 poem with blank lines between stanzas.')
    input_mode.add_argument('--collection', type=Path, help='Use a saved or hand-annotated JSON collection.')
    input_mode.add_argument('--from-poetrydb', help='Fetch an exact public-domain title from PoetryDB.')
    parser.add_argument('--title')
    parser.add_argument('--author')
    parser.add_argument('--wikipedia', help='Optionally fetch a short credited opening extract for this Wikipedia title.')
    parser.add_argument('--context', help='Use your own context sentence.')
    parser.add_argument('--context-source')
    parser.add_argument('--context-url')
    parser.add_argument('--seconds', type=int, default=8, choices=range(2, 61), metavar='2–60')
    parser.add_argument('--preview-only', action='store_true', help='Write editable JSON and standalone HTML without Chrome or Xcode.')
    parser.add_argument('--chrome', type=Path, default=CHROME)
    parser.add_argument('--output', type=Path, default=Path('generated-poetry'))
    args = parser.parse_args()
    try:
        poems = load_poems(args)
        output = args.output.resolve()
        output.mkdir(parents=True, exist_ok=True)
        (output / 'poems.json').write_text(json.dumps(poems, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        (output / 'Line by Line.html').write_text(document(poems, args.seconds), encoding='utf-8')
        if not args.preview_only:
            make_saver(poems, args.seconds, output, args.chrome.resolve())
        print(f'Wrote poetry assets to {output}')
    except (OSError, ValueError, KeyError, TypeError, URLError, subprocess.SubprocessError) as error:
        parser.exit(1, f'Line by Line: {error}\n')


if __name__ == '__main__':
    main()
