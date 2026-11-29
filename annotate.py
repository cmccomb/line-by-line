"""Deterministic English pronunciation and dictionary annotations."""

import gzip
import json
import re
import string
import unicodedata
from collections import Counter
from functools import lru_cache
from pathlib import Path
from pos import ELIDED_ARTICLE, WORD


DATA = Path(__file__).resolve().parent / 'data'
FUNCTION_WORDS = set("""
    a an the and or but nor of in on to as at for from by than that if it its this these those
    is am was were are be been being can could may might must shall should will would do does did
    have has had with into upon so yet no not their there then while which who whom whose where
    what when why how i me my you your he him his she her we us our they them some any
""".split())
COMMON_POLYSEMY = set("""
    bank bark bear bound bow break cast draw fall fine grave ground heart leave light
    match mean mine pine present raise ring rose round save scale shade sound spring
    still strike watch well wild wind wonder
""".split())
DETERMINERS = set('a an the this that these those my your his her its our their each every'.split())
DICTIONARY_POS = {'NOUN': 'noun', 'VERB': 'verb', 'ADJ': 'adj', 'ADV': 'adv'}
VOWEL_SPELLINGS = {
    'AA': 'a o au ah', 'AE': 'a ai', 'AH': 'a e i o u y ou io', 'AO': 'o au aw al or ough',
    'AW': 'ou ow', 'AY': 'i y ie igh uy ai', 'EH': 'e ea ai a', 'ER': 'er ir ur or ar ear re',
    'EY': 'a ay ai ei ey ea', 'IH': 'i y e u ui', 'IY': 'e ee ea ie i y ei',
    'OW': 'o oa ow oe ough ou', 'OY': 'oy oi', 'UH': 'u oo ou o', 'UW': 'u oo ew ue ui ou o eau',
}
SPELLED_VOWELS = set('aeiouy')
PRONOUNCED_ED = re.compile(r"èd\b", re.IGNORECASE)
REVIEWED_TAGS = {"And full intonèd syllable;": {"intonèd": "ADJ", "syllable": "NOUN"}}
VOWEL_CLUSTERS = set('ai au aw ay ea ee ei eo eu ew ey ie oa oe oi oo ou ow oy ue ui'.split())


def content_words(text):
    return set(WORD.findall(text.casefold())) - FUNCTION_WORDS


def read_data(name):
    with gzip.open(DATA / f'{name}.json.gz', 'rt', encoding='utf-8') as source:
        return json.load(source)


def remove_line_length_note(line):
    if line.get('word') != 'Line length' or not line.get('reading_note'):
        return False
    for field in ('reading_note', 'reading_source', 'reading_url'):
        line.pop(field, None)
    if not line.get('definition'):
        line.pop('word')
    return True


def normalize(word):
    return word.casefold().replace('’', "'")


@lru_cache(maxsize=4096)
def syllable_nuclei(word, phones, count):
    """Pair spoken vowels with approximate positions in the written word."""
    spelling = ''.join(unicodedata.normalize('NFD', letter)[0].lower() for letter in word)
    vowels = [(index, phone[:-1]) for index, phone in enumerate(phones) if phone[-1].isdigit()]
    if len(vowels) == count:
        targets = []
        for index, sound in vowels:
            tail = phones[index + 1:]
            ending = tail[0].lower() if sound == 'AH' and 1 <= len(tail) <= 2 and tail[0] in {'L', 'M', 'N'} else ''
            targets.append(((index + .5) * len(spelling) / len(phones), sound, ending))
    else:
        targets = [((index + .5) * len(spelling) / count, '', '') for index in range(count)]

    options = []
    for position, sound, syllabic_ending in targets:
        preferred = VOWEL_SPELLINGS.get(sound, '').split()
        spans = []
        for start in range(len(spelling)):
            for end in range(start + 1, min(start + 4, len(spelling)) + 1):
                letters = spelling[start:end]
                if letters in preferred:
                    weight = 3 + .18 * (end - start - 1)
                elif syllabic_ending and end >= len(spelling) - 2 and letters in {syllabic_ending, syllabic_ending + 'e'}:
                    weight = 2
                elif letters in VOWEL_CLUSTERS:
                    weight = 1
                elif letters in SPELLED_VOWELS:
                    weight = .8 - (letters == 'e' and end == len(spelling)) * .45
                else:
                    continue
                center = (start + end) / 2
                spans.append((start, end, weight - abs(center - position) * .42))
        options.append(spans)

    @lru_cache(maxsize=None)
    def align(index, minimum):
        if index == count:
            return 0, ()
        best = None
        for start, end, weight in options[index]:
            if start >= minimum and (rest := align(index + 1, end)) is not None:
                score = weight + rest[0]
                if best is None or score > best[0]:
                    best = score, ((start, end), *rest[1])
        return best

    result = align(0, 0)
    return result[1] if result else ()


class Lexicon:
    def __init__(self):
        self.pronunciations = read_data('pronunciations')
        self.poetic_stress = json.loads((DATA / 'poetic-stress.json').read_text(encoding='utf-8'))
        self.glosses = read_data('glosses')
        self.inflections = read_data('inflections')
        with gzip.open(DATA / 'frequency.txt.gz', 'rt', encoding='utf-8') as source:
            self.rank = {line.rsplit(maxsplit=1)[0]: n for n, line in enumerate(source, 1)}

    def pronunciation(self, word):
        key = normalize(word)
        if phones := self.pronunciations.get(key):
            return phones
        if key.endswith("'d"):
            stem = key[:-2]
            for ending in ('ed', 'd'):
                modern = stem + ending
                if phones := self.pronunciations.get(modern):
                    return phones
                if modern.startswith('un') and (phones := self.pronunciations.get(modern[2:])):
                    return ['AH0', 'N', *phones]
        if key.endswith("'st"):
            stem = key[:-3]
            for modern in (stem, stem + 'e'):
                if phones := self.pronunciations.get(modern):
                    return [*phones, 'S', 'T']
        return []

    def senses(self, word, nearby=(), preceding='', part_of_speech=None):
        """Rank short senses by context while retaining dictionary order for ties."""
        key = normalize(word)
        if len(key) < 3 or key in FUNCTION_WORDS:
            return []
        choices = self.glosses.get(key, {})
        if part_of_speech:
            order = (part_of_speech,)
        elif preceding in DETERMINERS:
            order = ('noun', 'adj', 'verb', 'adv')
        elif preceding == 'to':
            order = ('verb', 'noun', 'adj', 'adv')
        elif key.endswith('ly'):
            order = ('adv', 'adj', 'noun', 'verb')
        elif key.endswith(('ed', 'ing')):
            order = ('verb', 'adj', 'noun', 'adv')
        else:
            order = ('noun', 'adj', 'verb', 'adv')
        candidates = []
        for part in order:
            roots = self.inflections.get(key, {}).get(part, [])
            if part == 'verb' and key.endswith(('ed', 'es')):
                roots = [*roots, key[:-1], key[:-2]]
            elif part == 'verb' and key.endswith('s'):
                roots = [*roots, key[:-1]]
            if part == 'noun' and key.endswith('s'):
                roots = [*roots, key[:-1], key[:-2]]
            candidates.extend(choices.get(part, []))
            for root in roots:
                candidates.extend(self.glosses.get(root, {}).get(part, []))
        context = set(nearby) - FUNCTION_WORDS - {key}
        ranked = [
            (len(context.intersection(tokens)), key not in tokens, gloss)
            for gloss in dict.fromkeys(candidates)
            if (tokens := content_words(gloss))
        ]
        ranked.sort(key=lambda row: row[:2], reverse=True)
        return ranked

    def definition(self, word, nearby=()):
        senses = self.senses(word, nearby)
        return senses[0][2] if senses else None

    def annotation(self, word, nearby, preceding, part_of_speech):
        key = normalize(word)
        lookup = key.removesuffix("'s") if key.endswith("'s") and key not in self.glosses else key
        rank = self.rank.get(lookup, 50_001)
        senses = self.senses(lookup, nearby, preceding, part_of_speech=part_of_speech)
        if not senses:
            return None
        evidence, _, first = senses[0]
        first_terms = content_words(first) - {key}
        alternate = next(
            (gloss for _, _, gloss in senses[1:]
             if (terms := content_words(gloss) - {key}) and
             len(first_terms & terms) / max(1, min(len(first_terms), len(terms))) < .33
             and first.casefold() not in gloss.casefold() and gloss.casefold() not in first.casefold()),
            None,
        )
        rare = rank > 16_000
        known = key in COMMON_POLYSEMY or key.rstrip('s') in COMMON_POLYSEMY
        known = known or any(
            root in COMMON_POLYSEMY
            for roots in self.inflections.get(key, {}).values() for root in roots
        )
        if key.endswith('ed'):
            known = known or key[:-1] in COMMON_POLYSEMY or key[:-2] in COMMON_POLYSEMY
        multiple = alternate and (known or (evidence and len(senses) >= 4))
        if not rare and not multiple:
            return None
        result = dict(word=word, focus=word, definition=first, definition_source='Princeton WordNet',
                      definition_url='https://wordnet.princeton.edu/')
        if multiple:
            result['alternate_definition'] = alternate
        return (rare, evidence, rank), result

    def preferred_callout(self, line, excluded=''):
        words = WORD.findall(line['text'])
        nearby = [normalize(word) for word in words]
        candidates = []
        for index, (word, tag) in enumerate(zip(words, line['pos'])):
            part = DICTIONARY_POS.get(tag)
            if part and nearby[index] != normalize(excluded) and (index == 0 or not word[0].isupper()):
                preceding = nearby[index - 1] if index else ''
                if candidate := self.annotation(word, nearby, preceding, part):
                    candidates.append(candidate)
        return max(candidates, key=lambda entry: entry[0])[1] if candidates else None

    def fallback_callout(self, line):
        tokens = WORD.findall(line['text'])
        if not tokens:
            return dict(word='Punctuation', reading_note='This line is written entirely with punctuation.')

        tags = line['pos']
        nearby = [normalize(word) for word in tokens]
        for tag, part in (('NOUN', 'noun'), ('VERB', 'verb'), ('ADJ', 'adj'), ('ADV', 'adv')):
            for index, (word, actual_tag) in enumerate(zip(tokens, tags)):
                if actual_tag != tag:
                    continue
                if tag == 'NOUN' and tags[index + 1:index + 2] == ['NOUN']:
                    continue
                senses = self.senses(word, nearby, part_of_speech=part)
                if senses:
                    return dict(word=word, focus=word, definition=senses[0][2], definition_source='Princeton WordNet',
                                definition_url='https://wordnet.princeton.edu/')
        return None

    def pronounced_ed(self, word):
        """Respect the editorial grave accent on a sounded final -ed."""
        if not word.casefold().endswith('èd'):
            return None

        stem = word[:-2]
        plain = stem + 'ed'
        phones = ()
        for form in (plain, re.sub(r'lled$', 'led', plain, flags=re.IGNORECASE), stem + 'e', stem):
            if sounds := self.pronunciation(form):
                phones = tuple(sounds)
                break
        if phones[-2:] in (('IH0', 'D'), ('AH0', 'D')):
            phones = phones[:-2]
        # The vowel and /r/ in words like inspire can share one metrical beat.
        if phones[-1:] in (('D',), ('T',)):
            phones = phones[:-1]
        if len(phones) >= 2 and phones[-1] == 'ER0' and phones[-2][:-1] == 'AY':
            phones = phones[:-1]

        if phones:
            beats = [int(phone[-1] == '1') for phone in phones if phone[-1].isdigit()]
        else:
            beats = self.poetic_stress.get(normalize(word), {}).get('beats')
        if not beats:
            return None
        # Keep the printed è distinct from the stem vowels even when the
        # pronunciation dictionary uses a folded spelling.
        nuclei = syllable_nuclei(stem, phones, len(beats))
        return {'beats': [*beats, 0],
                'nuclei': [*map(list, nuclei), [len(stem), len(stem) + 1]] if nuclei else []}

    def stress_pattern(self, text, match):
        word = match.group()
        key = normalize(word)
        if key == 'th' and ELIDED_ARTICLE.match(text, match.start()):
            return []
        if key in {'lt', 'rt'} and match.start() and text[match.start() - 1] in "'’":
            return []
        if pattern := self.pronounced_ed(word) or self.poetic_stress.get(key):
            return list(pattern['beats'])
        sounds = [phone[-1] for phone in self.pronunciation(word) if phone[-1].isdigit()]
        if not sounds:
            return [None]
        if key in FUNCTION_WORDS and len(sounds) == 1:
            return [0]
        return [int(stress == '1') for stress in sounds]

    def stress_group(self, word, count):
        group = {'text': word, 'count': count}
        reading = self.pronounced_ed(word) or self.poetic_stress.get(normalize(word), {})
        if len(reading.get('nuclei', ())) == count and count > 1:
            group['nuclei'] = reading['nuclei']
        return group

    def annotate_line(self, text):
        text = unicodedata.normalize('NFC', text)
        line = {'text': text, 'beats': [], 'sounds': [], 'word_groups': [], 'rhythm_label': 'Estimated syllable stress'}
        for match in WORD.finditer(text):
            beats = self.stress_pattern(text, match)
            line['word_groups'].append(self.stress_group(match.group(), len(beats)))
            line['beats'].extend(beats)
        return line

    def recover_stress(self, line):
        if line.get('analysis'):
            return
        beats = line.get('beats', [])
        groups = line.get('word_groups')
        matches = list(WORD.finditer(line['text']))
        if groups is None and len(line.get('sounds', [])) == len(beats):
            sounds = line['sounds']
            groups = []
            cursor = 0
            for match in matches:
                word = match.group()
                joined = ''
                first = cursor
                nuclei = []
                while cursor < len(sounds) and len(joined) < len(word):
                    offset = len(joined)
                    joined += sounds[cursor]
                    nuclei.append([offset, len(joined)])
                    cursor += 1
                if normalize(joined) != normalize(word):
                    return
                group = {'text': word, 'count': cursor - first}
                if len(nuclei) > 1:
                    group['nuclei'] = nuclei
                groups.append(group)
            if cursor != len(beats):
                return
            line['word_groups'] = groups
        if not groups or len(groups) != len(matches) or sum(g['count'] for g in groups) != len(beats) or None not in beats:
            return
        fixed_beats = []
        fixed_groups = []
        start = 0
        for group, match in zip(groups, matches):
            end = start + group['count']
            slots = beats[start:end]
            if None in slots:
                replacement = self.stress_pattern(line['text'], match)
                if None not in replacement:
                    if all(slot is None for slot in slots):
                        slots = replacement
                        group = self.stress_group(match.group(), len(slots))
                    elif len(slots) == len(replacement):
                        slots = [reading if beat is None else beat for beat, reading in zip(slots, replacement)]
            fixed_beats.extend(slots)
            fixed_groups.append(group)
            start = end
        line['beats'], line['word_groups'] = fixed_beats, fixed_groups

    def repair_elided_articles(self, line):
        """Correct a stored annotation without replacing neighboring readings."""
        text = line['text']
        if line.get('analysis') or not ELIDED_ARTICLE.search(text):
            return
        words = list(WORD.finditer(text))
        elisions = {i for i, word in enumerate(words)
                    if normalize(word.group()) == 'th' and ELIDED_ARTICLE.match(text, word.start())}
        tags = line.get('pos')
        if tags is not None and len(tags) == len(words):
            for i in elisions:
                tags[i] = 'DET'

        beats = line.get('beats', [])
        if 'word_groups' not in line and line.get('sounds'):
            self.recover_stress(line)
            beats = line.get('beats', [])
        groups = line.get('word_groups', [])
        if len(groups) != len(words) or sum(group['count'] for group in groups) != len(beats):
            return
        if not any(groups[i]['count'] for i in elisions):
            return

        sounds = line.get('sounds', [])
        aligned_sounds = len(sounds) == len(beats)
        corrected_beats, corrected_sounds = [], []
        offset = 0
        for i, group in enumerate(groups):
            end = offset + group['count']
            if i in elisions:
                groups[i] = self.stress_group(words[i].group(), 0)
            else:
                corrected_beats.extend(beats[offset:end])
                if aligned_sounds:
                    corrected_sounds.extend(sounds[offset:end])
            offset = end
        line['beats'] = corrected_beats
        if aligned_sounds:
            line['sounds'] = corrected_sounds

    def repair_pronounced_ed(self, line):
        """Update older annotations for words whose spelling marks the ending."""
        text = line['text']
        if line.get('analysis') or not PRONOUNCED_ED.search(text):
            return
        words = WORD.findall(text)
        if tags := REVIEWED_TAGS.get(text):
            if len(line.get('pos', [])) == len(words):
                for i, word in enumerate(words):
                    if word in tags:
                        line['pos'][i] = tags[word]

        if 'word_groups' not in line and line.get('sounds'):
            self.recover_stress(line)
        groups = line.get('word_groups', [])
        beats = line.get('beats', [])
        if len(groups) != len(words) or sum(group['count'] for group in groups) != len(beats):
            return

        offset = 0
        corrected = []
        changed = False
        for i, (word, group) in enumerate(zip(words, groups)):
            end = offset + group['count']
            prior = beats[offset:end]
            if reading := self.pronounced_ed(word):
                old_nuclei = group.get('nuclei', [])
                suffix = [len(word) - 2, len(word) - 1]
                explicit_end = len(old_nuclei) == len(prior) and old_nuclei and old_nuclei[-1] == suffix
                if not explicit_end or len(prior) < len(reading['beats']):
                    current = reading['beats']
                    if len(prior) == len(current) - 1 and None not in prior:
                        current = [*prior, 0]
                    elif len(prior) == len(current) and None not in prior:
                        current = prior
                    groups[i] = self.stress_group(word, len(current))
                    prior = current
                    changed = True
            corrected.extend(prior)
            offset = end
        if changed:
            line['beats'] = corrected
            # The word groups now carry the exact written anchors.
            line['sounds'] = []

    def align_syllables(self, groups):
        for group in groups:
            if not isinstance(group, dict) or 'nuclei' in group:
                continue
            word = group.get('text', '')
            count = group.get('count', 0)
            if not isinstance(word, str) or type(count) is not int or not 1 < count <= len(word):
                continue
            if nuclei := syllable_nuclei(word, tuple(self.pronunciation(word)), count):
                group['nuclei'] = nuclei

    def rhyme(self, line):
        words = WORD.findall(line)
        if not words:
            return ()
        phones = self.pronunciation(words[-1])
        if not phones:
            return ()
        vowel_positions = [n for n, phone in enumerate(phones) if phone[-1] in '12']
        if not vowel_positions:
            vowel_positions = [n for n, phone in enumerate(phones) if phone[-1] == '0']
        if not vowel_positions:
            return ()
        return tuple(phone.rstrip('012') for phone in phones[vowel_positions[-1]:])

    def poem(self, title, author, raw_lines):
        lines = []
        breaks = []
        new_stanza = False
        for raw in raw_lines:
            text = raw.strip()
            if not text:
                new_stanza = bool(lines)
                continue
            if new_stanza:
                breaks.append(len(lines))
            new_stanza = False
            lines.append(self.annotate_line(text))
        rhymes = [self.rhyme(line['text']) for line in lines]
        counts = Counter(rhymes)
        groups = {}
        for line, rhyme in zip(lines, rhymes):
            if rhyme and counts[rhyme] > 1:
                if rhyme not in groups and len(groups) < 26:
                    groups[rhyme] = string.ascii_uppercase[len(groups)]
                if rhyme in groups:
                    line['rhyme'] = groups[rhyme]
        return {'id': 'imported', 'title': title, 'author': author, 'mode': 'stress', 'breaks': breaks, 'lines': lines}
