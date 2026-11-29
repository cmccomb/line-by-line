"""Local theme metadata for the poem draw."""

import re

# Title evidence can stand alone. Body evidence distinguishes a sustained theme from a passing word.
RULES = {
    'morning': (r'dawn|sunrise|morning|morn|daybreak|cockcrow|aubade',
                r'dawn(?:ing)?|sunrise|daybreak|morning light|early morn(?:ing)?|break of day|before breakfast'),
    'midday': (r'noon(?:day|tide)?|midday|high noon|meridian',
               r'noon(?:day|tide)?|midday|zenith|sun overhead|noon.day sun'),
    'evening': (r'evening|twilight|sunset|vespers|dusk|sundown|eventide',
                r'twilight|sunset|sundown|dusk|eventide|evening star|evening light'),
    'night': (r'night(?:fall|time)?|midnight|moon(?:light)?|nocturne|starlight',
              r'midnight|moonlight|starlight|night sky|the moon|the stars|in the night|after dark|sleepless'),
    'spring': (r'spring(?:time)?|primrose|daffodils?|april',
               r'springtime|vernal|in spring|spring flowers?|spring buds?|daffodils?|primroses?'),
    'summer': (r'summer(?:time)?|midsummer|dog days',
               r"summertime|midsummer|summer(?:'s)? (?:light|heat|day|night|sun)|in summer|dog days"),
    'autumn': (r'autumn(?:al)?|harvest|the fall|november|october',
               r'autumn(?:al)?|fallen leaves|falling leaves|after harvest|stubble fields?|harvest moon|russet leaves'),
    'winter': (r'winter(?:time)?|midwinter|snow(?:fall|storm)?|frost|december',
               r'snow(?:fall|flakes?|storm|drifts?)?|midwinter|in winter|wintry|frozen (?:ground|pond|lake)'),
    'spring-equinox': (r'vernal equinox|spring equinox|early spring|first day of spring|first signs of spring',
                       r'vernal equinox|spring equinox|first day of spring|first flowers? of spring'),
    'summer-solstice': (r'summer solstice|midsummer|longest day|summer sun',
                        r'summer solstice|midsummer|longest day|shortest night'),
    'autumn-equinox': (r'autumn(?:al)? equinox|fall equinox|early autumn|autumn change',
                       r'autumn(?:al)? equinox|fall equinox|first day of autumn|early autumn'),
    'winter-solstice': (r'winter solstice|midwinter|shortest day|longest night|lucy.s day',
                        r'winter solstice|midwinter|shortest day|longest night'),
    'new-year': (r'new year(?:[’\']s)?|year.s end|auld lang syne', r'new year[’\']s (?:day|eve)|ring in the year'),
    'valentines': (r'(?:st\.? )?valentines?|love song|love sonnet|to my love|a love letter',
                   r'valentine|my beloved|my sweetheart|darling love'),
    'memorial': (r'decoration day|memorial day|war dead|soldier.s grave|fallen soldiers?',
                 r'fallen soldiers?|soldiers?[’\']? graves?'),
    'independence': (r'fourth of july|july fourth|independence day|star.spangled banner|america the beautiful',
                     r'fourth of july|independence day|star.spangled banner'),
    'halloween': (r"hallowe['’]?en|all hallows|witch(?:es|craft)?|phantom|haunted|goblins?|spectr(?:e|al)|ghosts?",
                  r"hallowe['’]?en|all hallows|witchcraft|cauldron|haunted|goblins?|phantoms?|spectr(?:e|al)|apparition"),
    'thanksgiving': (r'thanksgiving|a harvest home', r'thanksgiving day|harvest home'),
    'christmas': (r'christmas|nativity|bethlehem|in the bleak midwinter',
                  r'christmas|manger|christ child|babe of bethlehem|wise men'),
    'easter': (r'easter|resurrection|christ is risen',
               r'easter|christ is risen|empty tomb'),
    'good-friday': (r'good friday|crucifixion|golgotha|calvary', r'good friday|golgotha|christ on the cross'),
    'rosh-hashanah': (r'rosh ha(?:s|sh)hanah', r'rosh ha(?:s|sh)hanah'),
    'yom-kippur': (r'yom kippur|day of atonement', r'yom kippur|day of atonement'),
    'sukkot': (r'sukkot|feast of tabernacles', r'sukkot|feast of tabernacles'),
    'hanukkah': (r'(?:c?h)anukkah|chanukah', r'(?:c?h)anukkah|chanukah'),
    'passover': (r'passover|pesach', r'passover|pesach'),
    'ramadan': (r'ramad[aā]n|ramaz[aā]n', r'ramad[aā]n|ramaz[aā]n'),
    'eid-fitr': (r'eid(?: al)?[ -]fitr', r'eid(?: al)?[ -]fitr'),
    'eid-adha': (r'eid(?: al)?[ -]adha', r'eid(?: al)?[ -]adha'),
}
RULES = {
    key: (re.compile(rf'\b(?:{title})\b', re.I), re.compile(rf'\b(?:{body})\b', re.I))
    for key, (title, body) in RULES.items()
}


REVIEWED_MATCHES = {
    ('to autumn', 'John Keats'): {'autumn-equinox': 1},
    ('march', 'Helen Hunt Jackson'): {'spring-equinox': 1},
    ('june', 'Helen Hunt Jackson'): {'summer-solstice': 1},
    ('september', 'Helen Hunt Jackson'): {'autumn-equinox': 1},
    ('december', 'Helen Hunt Jackson'): {'winter-solstice': 1},
    ('concord hymn', 'Ralph Waldo Emerson'): {'independence': 1, 'memorial': 1},
}


def poem_themes(poem):
    title = poem['title'].replace('’', "'")
    body = '\n'.join(line['text'] for line in poem['lines'])
    scores = {}
    for theme, (title_pattern, body_pattern) in RULES.items():
        if title_pattern.search(title):
            scores[theme] = 0.9
            continue
        first = body_pattern.search(body)
        if not first:
            continue
        second = body_pattern.search(body, first.end())
        if second or len(poem['lines']) <= 8:
            scores[theme] = 0.55 if second else 0.30
    scores.update(REVIEWED_MATCHES.get((title.casefold(), poem['author']), {}))
    scores.update(poem.get('themes') or {})
    return scores
