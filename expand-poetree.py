#!/usr/bin/env python3
"""Build an offline poetry catalog from the English PoeTree v0.0.2 archive."""

import argparse
from collections import defaultdict, deque
import gzip
import hashlib
import json
from pathlib import Path
import re
from tempfile import TemporaryDirectory
from zipfile import ZipFile

from annotate import Lexicon
from generate import load_poems

HERE = Path(__file__).resolve().parent
SOURCE = 'https://zenodo.org/records/10907309'
SOURCE_MD5 = '19912a9e048744f6eea150a15d829c2f'
SERIAL = re.compile(r'^\s*(book|part|canto|act|scene|chapter|section)\b|^[\sIVXLCDM0-9.\-]+$', re.I)
EXCERPT = re.compile(
    r'\b(excerpt|extract|fragment|selection|preface|introduction|epigraph|prologue|'
    r'contents|appendix|footnotes?|transcriber)\b|^\s*from\s', re.I)
EDITORIAL = re.compile(r'https?://|\bproject gutenberg\b|\[(?:illustration|footnote)', re.I)


def normalize(text):
    return ''.join(character for character in text.casefold() if character.isalnum())


def poet_name(name):
    if ', ' in name:
        family, given = name.split(', ', 1)
        return f'{given} {family}'
    return name


def keys(poem):
    author = normalize(poem['author'])
    return (author, normalize(poem['title'])), (author, normalize(poem['first_line']))


def candidates(archive, reviewed):
    titles, openings = set(), set()
    for poem in reviewed:
        title, opening = keys(dict(poem, first_line=poem['lines'][0]['text']))
        titles.add(title)
        openings.add(opening)
    by_author = defaultdict(list)
    with ZipFile(archive) as entries:
        for name in sorted(entries.namelist()):
            if not name.endswith('.json'):
                continue
            record = json.loads(entries.read(name))
            source, author = record.get('source'), record.get('author')
            if record.get('duplicate') or not isinstance(source, dict) or not isinstance(author, dict):
                continue
            if source.get('corpus') != 'gutenberg' or not author.get('name') or author['name'].startswith('['):
                continue
            year = source.get('year_published')
            if not isinstance(year, int) or year > 1930:
                continue
            body = record.get('body') or []
            title = (record.get('title') or '').strip().rstrip('.')
            if not title or len(title) > 110 or SERIAL.search(title) or EXCERPT.search(title):
                continue
            if not 4 <= len(body) <= 48 or any(line.get('part') for line in body):
                continue
            rows = [line.get('text', '').strip() for line in body]
            if any(not row or len(row) > 80 or EDITORIAL.search(row) for row in rows):
                continue
            if not any(character.isalpha() for character in rows[0]):
                continue
            display_author = poet_name(author['name'])
            title_key, opening_key = keys(dict(title=title, author=display_author, first_line=rows[0]))
            if title_key in titles or opening_key in openings:
                continue
            titles.add(title_key)
            openings.add(opening_key)
            verses = []
            previous = body[0].get('stanza_id')
            for row, line in zip(rows, body):
                current = line.get('stanza_id')
                if current != previous:
                    verses.append('')
                verses.append(row)
                previous = current
            source_id = record['id']
            author_key = title_key[0]
            by_author[author_key].append((source_id, title, display_author, year, source['title'], verses))
    return by_author


def select(by_author, count):
    # Interleave authors at import time to give smaller collections the same first opportunity.
    queues = []
    for _, records in sorted(by_author.items()):
        records.sort(key=lambda item: hashlib.sha256(item[0].encode()).digest())
        queues.append(deque(records))
    selected = []
    while queues and len(selected) < count:
        remaining = []
        for queue in queues:
            if len(selected) == count:
                break
            selected.append(queue.popleft())
            if queue:
                remaining.append(queue)
        queues = remaining
    if len(selected) != count:
        raise ValueError(f'Only {len(selected)} poems satisfy the source and verse checks.')
    return selected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path, help='The English en.zip file from PoeTree v0.0.2.')
    parser.add_argument('output', type=Path, help='Destination for compressed catalog JSON.')
    parser.add_argument('--count', type=int, default=5000)
    args = parser.parse_args()
    if args.count < 1:
        parser.error('--count must be positive')
    with args.archive.open('rb') as handle:
        if hashlib.file_digest(handle, 'md5').hexdigest() != SOURCE_MD5:
            parser.error('The source archive differs from the pinned PoeTree release.')
    existing = []
    for name in ('reviewed-poems.json', 'keats-poems.json', 'additional-poems.json'):
        existing.extend(json.loads((HERE / name).read_text(encoding='utf-8')))
    by_author = candidates(args.archive, existing)
    print(f'{sum(map(len, by_author.values())):,} eligible poems from {len(by_author)} poets.', flush=True)
    chosen = select(by_author, args.count)
    lexicon = Lexicon()
    seeds = []
    for source_id, title, author, year, edition, verses in chosen:
        poem = lexicon.poem(title, author, verses)
        poem.update(id=f'poetree-en-{source_id}', year=year, edition=edition,
                    text_source_url=SOURCE, text_edition=f'{edition} ({year}). PoeTree en: {source_id}.',
                    rights='Public-domain source text. PoeTree attribution and adaptation: CC BY-SA 4.0.')
        seeds.append(poem)
    with TemporaryDirectory(prefix='line-by-line-poetree-') as folder:
        seed = Path(folder) / 'poems.json'
        seed.write_text(json.dumps(seeds, ensure_ascii=False), encoding='utf-8')
        settings = argparse.Namespace(text=None, from_poetrydb=None, collection=seed, wikipedia=None, context=None)
        poems = load_poems(settings)
    with args.output.open('wb') as handle, gzip.GzipFile(fileobj=handle, filename='', mode='wb', mtime=0) as output:
        output.write(json.dumps(poems, ensure_ascii=False, separators=(',', ':')).encode('utf-8'))
    print(f'{len(poems):,} poems, {len({p["author"] for p in poems})} poets, {sum(len(p["lines"]) for p in poems):,} lines.')


if __name__ == '__main__':
    main()
