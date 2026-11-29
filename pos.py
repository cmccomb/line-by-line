"""Local English part-of-speech tagging, using the bundled NLTK data."""

import json
import re
from collections import defaultdict
from pathlib import Path
from zipfile import ZipFile


WORD = re.compile(r"[^\W_]+(?:['’][^\W_]+)*")
TOKEN = re.compile(WORD.pattern + r"|[^\w\s]")
ELIDED_ARTICLE = re.compile(r"(?<![\w'’‘])th['’](?=\s|$)", re.IGNORECASE)
MODEL = Path(__file__).resolve().parent / 'data' / 'pos-model.zip'
NAME = 'averaged_perceptron_tagger_eng'
START = ('-START-', '-START2-')
END = ('-END-', '-END2-')
PENN = {
    'CC': 'CCONJ', 'CD': 'NUM', 'DT': 'DET', 'EX': 'PRON', 'FW': 'X',
    'IN': 'ADP', 'LS': 'X', 'MD': 'AUX', 'PDT': 'DET', 'POS': 'PART',
    'PRP': 'PRON', 'PRP$': 'DET', 'RP': 'PART', 'SYM': 'SYM',
    'UH': 'INTJ', 'WDT': 'DET', 'WP': 'PRON', 'WP$': 'DET', 'WRB': 'ADV',
}
COPULAS = set('am are be been being is was were'.split())
HAVE_DO = set('have has had having do does did done doing'.split())
SUBORDINATORS = set('although because if once though unless until whereas whether while'.split())


def normalized(token):
    if '-' in token[1:]:
        return '!HYPHEN'
    if token.isdecimal() and len(token) == 4:
        return '!YEAR'
    if token[0].isdigit():
        return '!DIGITS'
    return token.lower()


def coarse_tag(token, tag, coming):
    word = token.lower()
    if word.isdecimal():
        return 'NUM'
    if tag.startswith('NNP'):
        return 'PROPN'
    if tag.startswith('NN'):
        return 'NOUN'
    if tag.startswith('JJ'):
        return 'ADJ'
    if tag.startswith('RB'):
        return 'ADV'
    if tag.startswith('VB'):
        auxiliary = word in COPULAS or (word in HAVE_DO and any(after in ('VB', 'VBD', 'VBG', 'VBN') for after in coming))
        return 'AUX' if auxiliary else 'VERB'
    if tag == 'IN' and word in SUBORDINATORS:
        return 'SCONJ'
    if tag == 'TO':
        return 'PART' if coming[:1] == ['VB'] else 'ADP'
    return PENN.get(tag, 'X')


class PartOfSpeech:
    def __init__(self):
        with ZipFile(MODEL) as model:
            self.weights, self.dictionary, self.classes = (
                json.loads(model.read(f'{NAME}/{NAME}.{part}.json'))
                for part in ('weights', 'tagdict', 'classes')
            )

    def predict(self, tokens):
        tags = []
        context = [*START, *map(normalized, tokens), *END]
        previous, previous_two = START
        for i, (token, word) in enumerate(zip(tokens, context[2:]), 2):
            label = self.dictionary.get(token)
            if not label:
                before = context[i - 1]
                after = context[i + 1]
                keys = (
                    'bias', f'i suffix {token[-3:]}', f'i pref1 {token[0]}',
                    f'i-1 tag {previous}', f'i-2 tag {previous_two}',
                    f'i tag+i-2 tag {previous} {previous_two}', f'i word {word}',
                    f'i-1 tag+i word {previous} {word}', f'i-1 word {before}',
                    f'i-1 suffix {before[-3:]}', f'i-2 word {context[i - 2]}',
                    f'i+1 word {after}', f'i+1 suffix {after[-3:]}',
                    f'i+2 word {context[i + 2]}',
                )
                scores = defaultdict(float)
                for key in keys:
                    for tag, weight in self.weights.get(key, {}).items():
                        scores[tag] += weight
                label = max(self.classes, key=lambda tag: (scores[tag], tag))
            tags.append(label)
            previous_two, previous = previous, label
        return tags

    def poem(self, lines):
        """Tag across verse lines, keeping punctuation for model context."""
        output = [[] for _ in lines]
        sentence = []

        def flush():
            raw = [token for _, token in sentence]
            tags = self.predict(raw)
            for index, (line_index, token) in enumerate(sentence):
                if WORD.fullmatch(token):
                    output[line_index].append(coarse_tag(token, tags[index], tags[index + 1:index + 4]))
            sentence.clear()

        for index, line in enumerate(lines):
            text = ELIDED_ARTICLE.sub('the', line['text'])
            text = re.sub(r'([èÈ])([dD])\b', lambda match: ('E' if match[1].isupper() else 'e') + match[2], text)
            for token in TOKEN.findall(text.replace('’', "'")):
                sentence.append((index, token))
                if token in ('.', '?', '!'):
                    flush()
        flush()
        return output
