(() => {
  const root = document.getElementById('poetry-figure');
  const { poems, capture, seconds, initialPoem, initialLine = 0 } = JSON.parse(root.querySelector('.figure-data').textContent);
  const find = selector => root.querySelector(selector);
  const quote = find('blockquote');
  const verse = find('.figure-line');
  const stage = find('.figure-stage');
  const main = find('.figure-main');
  const turn = find('.figure-turn');
  const leader = find('.figure-leader');
  const leaderPath = leader.querySelector('path');
  const original = find('.figure-original');
  const originalRun = find('.figure-original-run');
  const sourceSide = find('.figure-source');
  const sourceNotes = find('.figure-source-notes');
  const englishNotes = find('.figure-english-notes');
  const surroundings = find('.figure-context');
  const titleCard = find('.figure-title');
  const title = titleCard.querySelector('h2');
  const author = find('.figure-author');
  const translatorNote = find('.figure-translation-note');
  const morae = find('.figure-morae');
  const moraRun = find('.figure-mora-run');
  const moraCount = morae.querySelector('small');
  const callout = find('.figure-callout');
  const credit = find('.figure-data-credit');
  const chooser = find('select');
  const play = find('[data-action="play"]');
  const frames = poems.flatMap((poem, index) => poem.lines.map((_, line) => ({index, line})));
  const poemFrames = poems.map(() => []);
  frames.forEach(({index}, frame) => poemFrames[index].push(frame));
  const readingNote = line => line.word === 'Line length' ? undefined : line.reading_note;
  const contextSlots = poems.map(poem => poem.lines.findIndex(line => !line.definition && !readingNote(line)));
  const sourceGraphemes = new Intl.Segmenter(undefined, {granularity:'grapheme'});
  const longestOriginals = new Map();
  const partsOfSpeech = {
    ADJ:'adjective', ADP:'adposition', ADV:'adverb', AUX:'auxiliary verb',
    CCONJ:'coordinating conjunction', DET:'determiner', INTJ:'interjection',
    NOUN:'noun', NUM:'numeral', PART:'particle', PRON:'pronoun', PROPN:'proper noun',
    SCONJ:'subordinating conjunction', SYM:'symbol', VERB:'verb', X:'unclassified',
  };
  let position = 0;
  let showingAlternate = false;
  let timer;
  let animation;
  let motion;
  let readAlong;
  let playing = false;
  let order;
  let pendingRoute;
  const visitChoices = new Map();
  const previousChoices = new Map();
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const period = seconds * 1000;
  const baselineTurn = frames.length > 1 ? Math.min(3200, period * .45) : 0;
  const duration = baselineTurn * (1800 / 3200);
  const poemTurnDuration = 7200;
  const departureEnd = .5;
  const arrivalStart = .5;
  const readingBudget = period - Math.min(2650, baselineTurn);
  const noteSlideEnd = 940;
  const languageLabelDuration = 250;
  const markInterval = 380;
  const wordInterval = 360;
  const annotationPause = 500;

  function make(tag, name, text) {
    const item = document.createElement(tag);
    item.className = name;
    if (text !== undefined) item.textContent = text;
    return item;
  }

  function setSource(container, label, url) {
    let link;
    try { link = new URL(url); } catch { /* Local notes can omit a URL. */ }
    if (capture || !link || link.protocol !== 'https:') {
      container.textContent = label;
      return;
    }
    const anchor = make('a', '', label);
    anchor.href = link.href;
    anchor.target = '_blank';
    anchor.rel = 'noopener noreferrer';
    container.replaceChildren(anchor);
  }

  let titledPoem;
  function setTitle(poem) {
    if (titledPoem === poem) return;
    title.textContent = poem.title;
    author.textContent = poem.author;
    const hasOriginal = poem.mode === 'morae' || poem.lines.some(line => line.translation || line.original || line.romanization);
    translatorNote.textContent = hasOriginal ? poem.translation_note || '' : '';
    translatorNote.hidden = !translatorNote.textContent;
    titledPoem = poem;
  }

  const stressMark = '´';
  const symbol = beat => beat === null ? '?' : beat ? stressMark : '˘';
  const words = text => [...text.matchAll(/[\p{L}\p{M}\p{N}]+(?:['’][\p{L}\p{M}\p{N}]+)*/gu)];
  let sizeCache = {width:0, room:0, sizes:new Map()};

  function fitQuote(index) {
    const width = stage.clientWidth;
    const room = verse.clientWidth * .97;
    if (width !== sizeCache.width || room !== sizeCache.room) {
      sizeCache = {width, room, sizes:new Map()};
    }
    const {sizes} = sizeCache;
    if (!sizes.has(index)) {
      const fitData = poems[index].lines.map(line => ({
        length: Array.from(line.text).length,
        labels: words(line.text).map(([word], i) => [Array.from(word).length, (line.pos?.[i] || 'X').length]),
      }));
      let min = 0;
      let max = .057 * width;
      for (let step = 0; step < 12; step++) {
        const size = (min + max) / 2;
        const glyph = .575 * size;
        const tag = Math.max(5, Math.min(.0105 * width, .32 * size));
        const fits = fitData.every(({length, labels}) =>
          glyph * length + labels.reduce((total, [count, label]) =>
            total + Math.max(0, .62 * tag * label - glyph * count), 0) <= room);
        if (fits) min = size;
        else max = size;
      }
      sizes.set(index, Math.max(1, Math.floor(10 * min) / 10));
    }
    main.style.setProperty('--quote-size', `${sizes.get(index)}px`);
  }
  function dwellFor({index, line}) {
    const poem = poems[index];
    const verse = poem.lines[line];
    const note = verse.definition || readingNote(verse)
      || (contextSlots[index] === line ? poem.context : '') || '';
    const sounds = poem.mode === 'morae' ? poem.groups[verse.group] : [];
    const sourceText = verse.translation || verse.original || verse.romanization || sounds.join(' ');
    const primaryWords = verse.analysis?.length || words(verse.text).length;
    const noteWords = words(note).length + words(verse.alternate_definition || '').length;
    const sourceLoad = sourceText ? 5 + [...sourceGraphemes.segment(sourceText)].length + .65 * sounds.length : 0;
    const total = primaryWords + .72 * noteWords + sourceLoad;
    const factor = Math.max(.75, Math.min(2.25, .70 + .022 * total));
    return Math.round(readingBudget * factor / 50) * 50;
  }

  function attachMarks(node, signs) {
    if (!signs) return;
    node.dataset.mark = signs;
    const group = make('span', 'figure-marks');
    group.setAttribute('aria-hidden', 'true');
    for (const sign of signs) {
      const mark = make('span', 'figure-mark');
      mark.dataset.sign = sign;
      group.append(mark);
    }
    node.append(group);
  }

  function wordNode(text, segments, focus) {
    const item = make('span', 'figure-word');
    if (focus) item.setAttribute('data-focus', '');
    if (text && typeof segments === 'string' && segments.length === 1) {
      segments = [{part:text, marks:segments}];
    }
    if (typeof segments === 'string') {
      item.textContent = text;
      attachMarks(item, segments);
    } else {
      for (const {part, marks} of segments) {
        const syllable = make('span', 'figure-segment', part);
        attachMarks(syllable, marks);
        if (/èd$/i.test(text.normalize('NFC')) && /^è$/i.test(part.normalize('NFC'))) {
          syllable.classList.add('figure-written-accent');
        }
        item.append(syllable);
      }
    }
    return item;
  }

  function markedText(text, decorate) {
    const parts = document.createDocumentFragment();
    let offset = 0;
    words(text).forEach((match, index) => {
      parts.append(text.slice(offset, match.index), decorate(match[0], index));
      offset = match.index + match[0].length;
    });
    parts.append(text.slice(offset));
    return parts;
  }

  function exactSegments(line) {
    if (line.sounds.length !== line.beats.length || !line.sounds.length) return null;
    let cursor = 0;
    const parsed = [];
    for (const match of words(line.text)) {
      const original = match[0];
      const segments = [];
      let consumed = 0;
      while (consumed < original.length) {
        const spelling = line.sounds[cursor]?.toLowerCase();
        if (!spelling || !original.toLowerCase().startsWith(spelling, consumed)) return null;
        const part = original.slice(consumed, consumed + spelling.length);
        segments.push({part, marks: symbol(line.beats[cursor])});
        consumed += spelling.length;
        cursor++;
      }
      parsed.push(segments);
    }
    return cursor === line.beats.length ? parsed : null;
  }

  function originalScansion(line) {
    const fragment = document.createDocumentFragment();
    let cursor = 0;
    for (const word of line.analysis) {
      fragment.append(line.text.slice(cursor, word.start));
      const segments = [];
      let position = word.start;
      for (const mark of word.marks) {
        if (mark.start > position) segments.push({part:line.text.slice(position, mark.start)});
        segments.push({part:line.text.slice(mark.start, mark.end), marks:mark.sign});
        position = mark.end;
      }
      if (position < word.end) segments.push({part:line.text.slice(position, word.end)});
      const text = line.text.slice(word.start, word.end);
      fragment.append(wordNode(text, segments, text === line.focus));
      cursor = word.end;
    }
    fragment.append(line.text.slice(cursor));
    return fragment;
  }

  function scansion(line) {
    if (line.analysis) return originalScansion(line);
    const exact = exactSegments(line);
    const groups = line.word_groups;
    let cursor = 0;
    const grouped = Array.isArray(groups) && groups.length === words(line.text).length
      && groups.every(group => Number.isInteger(group?.count) && group.count >= 0)
      && groups.reduce((total, group) => total + group.count, 0) === line.beats.length;
    if (exact || grouped) {
      return markedText(line.text, (word, index) => {
        if (exact) return wordNode(word, exact[index], word === line.focus);
        const {count, nuclei} = groups[index];
        const marks = line.beats.slice(cursor, cursor + count).map(symbol);
        cursor += count;
        return wordNode(word, syllableSegments(word, nuclei, marks) || marks.join(' '), word === line.focus);
      });
    }
    const unmatched = wordNode('', line.beats.map(symbol).join(' '), false);
    unmatched.className = 'figure-unsegmented';
    unmatched.append(markedText(line.text, word => wordNode(word, '', word === line.focus)));
    return unmatched;
  }

  function syllableSegments(word, nuclei, marks) {
    if (!Array.isArray(nuclei) || nuclei.length !== marks.length) return null;
    const letters = Array.from(word);
    const segments = [];
    let cursor = 0;
    for (const [index, span] of nuclei.entries()) {
      if (!Array.isArray(span)) return null;
      const [start, end] = span;
      if (!Number.isInteger(start) || !Number.isInteger(end) || start < cursor || end <= start || end > letters.length) return null;
      if (start > cursor) segments.push({part:letters.slice(cursor, start).join('')});
      segments.push({part:letters.slice(start, end).join(''), marks:marks[index]});
      cursor = end;
    }
    if (cursor < letters.length) segments.push({part:letters.slice(cursor).join('')});
    return segments;
  }

  function phrasing(line) {
    const original = line.text;
    const parts = document.createDocumentFragment();
    let cursor = 0;
    for (const phrase of line.phrases) {
      const start = original.toLowerCase().indexOf(phrase.toLowerCase(), cursor);
      if (start < 0) return markedText(original, word => wordNode(word, '', word === line.focus));
      parts.append(markedText(original.slice(cursor, start), word => wordNode(word, '', word === line.focus)));
      const row = make('span', 'figure-phrase');
      const emphasizes = words(phrase).map(match => /[A-Z]{2}/.test(match[0]));
      row.append(markedText(original.slice(start, start + phrase.length), (word, i) =>
        wordNode(word, emphasizes[i] ? stressMark : '', word === line.focus)));
      parts.append(row);
      cursor = start + phrase.length;
    }
    parts.append(markedText(original.slice(cursor), word => wordNode(word, '', word === line.focus)));
    return parts;
  }

  function textBounds(node) {
    const walker = document.createTreeWalker(node, NodeFilter.SHOW_TEXT);
    const range = document.createRange();
    let left = Infinity, top = Infinity, right = -Infinity, bottom = -Infinity;
    for (let text = walker.nextNode(); text; text = walker.nextNode()) {
      if (!text.textContent.trim()) continue;
      range.selectNodeContents(text);
      const box = range.getBoundingClientRect();
      left = Math.min(left, box.left);
      top = Math.min(top, box.top);
      right = Math.max(right, box.right);
      bottom = Math.max(bottom, box.bottom);
    }
    return Number.isFinite(left) ? new DOMRect(left, top, right - left, bottom - top) : node.getBoundingClientRect();
  }

  let leaderLength = 0;
  function placeCallout() {
    leader.setAttribute('hidden', '');
    if (callout.hidden || callout.classList.contains('is-context')) return;
    const source = callout.parentElement === sourceNotes;
    const targetLine = source ? original : quote;
    const focalPoint = targetLine.querySelector('[data-focus]');
    const box = targetLine.getBoundingClientRect();
    if (!focalPoint || !box.width) return;
    const glyph = textBounds(focalPoint);
    const wordBox = focalPoint.getBoundingClientRect();
    const pos = focalPoint.dataset.pos;
    const font = pos ? parseFloat(getComputedStyle(focalPoint, '::after').fontSize) : 0;
    const labelRight = wordBox.x + wordBox.width / 2 + (pos?.length || 0) * font * .32;
    const fromX = source ? glyph.right + Math.max(2, glyph.height * .13)
      : glyph.right - Math.min(4, glyph.width * .08);
    const guideClearance = Math.max(8, glyph.height * .27);
    const moraIndex = source ? [...originalRun.children].indexOf(focalPoint) : -1;
    const moraEdge = moraIndex >= 0 && moraRun.classList.contains('is-aligned')
      ? moraRun.children[moraIndex].getBoundingClientRect().right + guideClearance
      : 0;
    const outsideTag = source ? Math.max(fromX + guideClearance, moraEdge)
      : Math.max(fromX, labelRight + 3);
    const pin = Math.min(.99, Math.max(.01, (outsideTag - box.x) / box.width));
    callout.style.setProperty('--pin', `${pin * 100}%`);
    callout.style.setProperty('--available', `${Math.max(pin, 1 - pin) * 100}%`);
    callout.classList.toggle('right', pin > 0.5);
    const origin = leader.parentElement.getBoundingClientRect();
    const label = callout.firstElementChild;
    const note = label.getBoundingClientRect();
    const noteTop = callout.getBoundingClientRect().top + label.offsetTop;
    const snap = value => Math.floor(value) + .5;
    const x = snap(fromX) - origin.left;
    const endX = snap(pin > .5 ? note.right : note.left) - origin.left;
    const fromY = snap(glyph.bottom - glyph.height * (source ? .5 : .12)) - origin.top;
    const endY = snap(noteTop + note.height) - origin.top;
    let route = `M ${x} ${fromY} H ${endX}`;
    const lastWord = [...targetLine.querySelectorAll('.figure-word')].at(-1);
    if (lastWord && wordBox.bottom < lastWord.getBoundingClientRect().bottom - 4) {
      const edge = (pin > .5 ? box.right + 6 : box.left - 6) - origin.left;
      const hinge = noteTop - origin.top - 5;
      route += ` V ${wordBox.bottom - origin.top + 2} H ${edge} V ${hinge} H ${endX}`;
    }
    leaderPath.setAttribute('d', `${route} V ${endY}`);
    leader.removeAttribute('hidden');
    leaderLength = leaderPath.getTotalLength();
  }

  function setOriginal(poem, line) {
    sourceSide.style.removeProperty('--source-offset');
    sourceSide.style.removeProperty('--source-opacity');
    const phrase = poem.mode === 'morae' && !line.translation ? poem.groups[line.group] : [];
    const text = line.translation || line.original || line.romanization || phrase.join(' ');
    sourceSide.hidden = !text;
    sourceSide.classList.toggle('is-translation', Boolean(line.translation));
    sourceSide.classList.toggle('is-annotation', Boolean(line.translation) || (poem.mode === 'morae' && Boolean(line.original)));
    original.lang = line.translation ? 'en' : line.original ? (poem.original_language || '') : '';
    const anchor = line.original_anchor || (!line.original && phrase.includes(line.word) ? line.word : '');
    const offset = anchor ? text.indexOf(anchor) : -1;
    const cjk = !line.translation && !/\s/.test(text) && /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]/u.test(text);
    originalRun.classList.toggle('is-haiku', cjk && poem.mode === 'morae');
    const units = cjk
      ? Array.from(sourceGraphemes.segment(text), ({segment, index}) => ({text:segment, index}))
      : Array.from(text.matchAll(/\S+|\s+/g), match => ({text:match[0], index:match.index}));
    const content = document.createDocumentFragment();
    for (const unit of units) {
      if (!unit.text.trim()) {
        content.append(unit.text);
        continue;
      }
      const span = make('span', '', unit.text);
      if (offset >= 0 && unit.index <= offset && offset < unit.index + unit.text.length) {
        span.setAttribute('data-focus', '');
      }
      content.append(span);
    }
    originalRun.replaceChildren(content);
    morae.hidden = phrase.length === 0 || !line.original;
    const counts = line.morae_by_character;
    const mapped = counts?.length === originalRun.children.length && counts.length > 0;
    let offsetInPhrase = 0;
    const reading = mapped ? counts.map(count => {
      const group = make('span', 'figure-mora-group');
      group.append(...phrase.slice(offsetInPhrase, offsetInPhrase + count).map(sound => make('span', '', sound)));
      offsetInPhrase += count;
      return group;
    }) : phrase.map(sound => make('span', '', sound));
    moraRun.replaceChildren(...reading);
    moraCount.textContent = `${phrase.length} MORAE`;
    return offset >= 0;
  }

  function alignOriginal() {
    if (sourceSide.hidden) return;
    const lineBox = quote.getBoundingClientRect();
    const ink = textBounds(quote);
    const span = Math.max(0, Math.min(lineBox.width, ink.right - lineBox.left));
    originalRun.style.setProperty('--reading-span', `${span}px`);
    if (originalRun.classList.contains('is-haiku')) {
      const index = frames[position].index;
      if (!longestOriginals.has(index)) {
        const longest = poems[index].lines.reduce((length, line) =>
          Math.max(length, line.original ? Array.from(sourceGraphemes.segment(line.original)).length : 0), 0);
        longestOriginals.set(index, longest);
      }
      const longest = longestOriginals.get(index);
      const fontSize = parseFloat(getComputedStyle(original).fontSize);
      const gap = Math.max(0, Math.min(fontSize * 1.9, (lineBox.width * .88 - longest * fontSize) / Math.max(1, longest - 1)));
      originalRun.style.setProperty('--haiku-gap', `${gap}px`);
    }
    sourceSide.style.setProperty('--source-span', `${originalRun.getBoundingClientRect().width}px`);
    const glyphs = Array.from(originalRun.children, glyph => glyph.getBoundingClientRect());
    const mapped = moraRun.firstElementChild?.classList.contains('figure-mora-group');
    const singleRow = glyphs.length > 0 && Math.abs(glyphs[0].top - glyphs.at(-1).top) < 2;
    moraRun.classList.toggle('is-aligned', Boolean(mapped && singleRow && !morae.hidden));
    if (mapped && singleRow && !morae.hidden) {
      const bounds = root.getBoundingClientRect();
      const start = moraRun.getBoundingClientRect().left;
      Array.from(moraRun.children).forEach((group, index) => {
        const glyph = glyphs[index];
        const radius = group.getBoundingClientRect().width / 2;
        const center = Math.max(bounds.left + radius + 2, Math.min(bounds.right - radius - 2, glyph.left + glyph.width / 2));
        group.style.setProperty('--mora-center', `${center - start}px`);
      });
    }
  }

  function setLine(poem, index, useContext, alternate) {
    const base = poem.lines[index];
    const line = alternate && base.other_callout ? {
      ...base, word: undefined, alternate_definition: undefined, definition_source: undefined, definition_url: undefined,
      ...base.other_callout,
    } : base;
    const originalFocus = setOriginal(poem, line);
    quote.lang = line.translation ? poem.original_language || '' : 'en';
    const reading = find('.figure-reading');
    if (poem.mode !== 'phrasing') {
      quote.replaceChildren(scansion(line));
      reading.textContent = line.translation && poem.mode === 'morae'
        ? line.rhythm_label
        : (line.rhythm_label || 'Suggested scansion') + ': ' + line.beats.map(beat => beat === null ? 'unknown' : beat ? 'stressed' : 'light').join(', ');
    } else {
      quote.replaceChildren(phrasing(line));
      reading.textContent = 'Suggested phrasing: ' + line.phrases.join(' | ');
    }

    const tags = Array.from(quote.querySelectorAll('.figure-word'), (node, i) => {
      const pos = line.pos?.[i] || 'X';
      node.dataset.pos = pos;
      node.style.setProperty('--pos-chars', pos.length);
      node.title = partsOfSpeech[pos] || pos;
      return `${node.textContent}: ${node.title}`;
    });
    reading.textContent += '. Parts of speech: ' + tags.join(', ');
    alignOriginal();

    const context = useContext ? poem.context : '';
    const explanation = line.definition || readingNote(line);
    const noteBox = originalFocus || (context && !sourceSide.hidden) ? sourceNotes : englishNotes;
    if (callout.parentElement !== noteBox) noteBox.append(callout, credit);
    callout.hidden = !explanation && !context;
    callout.classList.toggle('is-context', Boolean(context));
    callout.classList.remove('right');
    callout.style.removeProperty('--pin');
    callout.style.removeProperty('--available');
    leader.setAttribute('hidden', '');
    const source = context ? poem.context_name : (line.definition_source || line.reading_source);
    const url = context ? poem.context_url : (line.definition_url || line.reading_url);
    credit.hidden = !source || callout.hidden;
    credit.classList.toggle('is-dictionary-credit', source === 'Princeton WordNet');
    if (!credit.hidden) setSource(credit, source, url);
    if (context || explanation) {
      const frame = make('span', '');
      const window = make('span', 'figure-note-window');
      const contents = make('span', 'figure-note-content');
      if (context) {
        contents.textContent = context;
      } else {
        contents.append(make('b', '', line.word || line.focus), ` · ${explanation}`);
        if (line.alternate_definition) contents.append(make('span', 'figure-sense', `also · ${line.alternate_definition}`));
      }
      window.append(contents);
      frame.append(window);
      callout.replaceChildren(frame);
      if (!context) placeCallout();
    }
  }

  function setContext(poem, line) {
    const region = main.getBoundingClientRect();
    const core = verse.getBoundingClientRect();
    const size = parseFloat(getComputedStyle(quote).fontSize);
    const height = 1.2 * size;
    const gap = Math.max(20, .76 * size);
    const edge = Math.max(14, region.width * .025);
    const contextRows = [];
    for (const direction of [-1, 1]) {
      let y = direction < 0 ? core.top - region.top - gap - height : core.bottom - region.top + gap;
      for (let i = line + direction; i >= 0 && i < poem.lines.length; i += direction) {
        if (y < edge || y + height > region.height - edge) break;
        const row = make('p', 'figure-shadow', poem.lines[i].text);
        if (poem.lines[i].translation) row.lang = poem.original_language || '';
        row.dataset.line = i;
        row.style.setProperty('--context-y', `${y}px`);
        row.style.setProperty('--context-opacity', Math.max(.14, .46 * .72 ** (Math.abs(i - line) - 1)));
        contextRows.push(row);
        y += direction * height;
      }
    }
    surroundings.replaceChildren(...contextRows);
  }

  function render(next, announce = false, alternate = false) {
    position = next;
    showingAlternate = alternate;
    const {index, line: lineIndex} = frames[position];
    const poem = poems[index];
    chooser.value = String(index);
    root.dataset.poem = String(index);
    root.dataset.line = lineIndex;
    setTitle(poem);
    const remaining = poem.lines.length - 1 - lineIndex;
    const bias = (Math.min(2, lineIndex) - Math.min(2, remaining)) / 2;
    verse.style.setProperty('--edge-bias', bias);
    fitQuote(index);
    setLine(poem, lineIndex, contextSlots[index] === lineIndex, alternate);
    setContext(poem, lineIndex);
    readAlong = prepareReadAlong();
    if (announce) find('.figure-live').textContent = `${poem.title}, line ${lineIndex + 1}. ${poem.lines[lineIndex].text}`;
  }

  const wrap = index => (index + frames.length) % frames.length;
  const mix = (from, to, fraction) => from + (to - from) * fraction;
  function shufflePoems(first, avoid) {
    const shuffled = poems.map((_, index) => index).filter(index => index !== first);
    for (let i = shuffled.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [shuffled[i], shuffled[j]] = [shuffled[j], shuffled[i]];
    }
    if (first !== undefined) shuffled.unshift(first);
    if (shuffled.length > 1 && shuffled[0] === avoid) {
      const j = 1 + Math.floor(Math.random() * (shuffled.length - 1));
      [shuffled[0], shuffled[j]] = [shuffled[j], shuffled[0]];
    }
    order = shuffled.flatMap(index => poemFrames[index]);
    visitChoices.clear();
  }

  function chooseDefinition(frame) {
    const {index, line} = frames[frame];
    if (!poems[index].lines[line].other_callout) return false;
    if (!visitChoices.has(frame)) {
      const alternate = previousChoices.has(frame) ? !previousChoices.get(frame) : Math.random() < .5;
      visitChoices.set(frame, alternate);
      previousChoices.set(frame, alternate);
    }
    return visitChoices.get(frame);
  }

  function nextFrame(from, direction) {
    if (!order) return wrap(from + direction);
    const offset = order.indexOf(from);
    if (direction > 0 && offset === order.length - 1) {
      shufflePoems(undefined, frames[from].index);
      return order[0];
    }
    return order[wrap(offset + direction)];
  }
  function ease(value, begin, end) {
    const fraction = Math.max(0, Math.min(1, (value - begin) / (end - begin)));
    return fraction * fraction * (3 - 2 * fraction);
  }

  function prepareReadAlong() {
    let at = 260;
    const cues = [];
    let last = 0;
    const addMarks = (node, start) => {
      let count = 0;
      for (const mark of node.querySelectorAll(':scope > .figure-marks > .figure-mark')) {
        if (!mark.dataset.sign.trim()) continue;
        const starts = start + count * markInterval;
        cues.push({node:mark, property:'--beat-reveal', starts});
        last = Math.max(last, starts);
        count++;
      }
      return count;
    };
    const unmatched = quote.querySelector('.figure-unsegmented[data-mark]');
    if (unmatched) addMarks(unmatched, at);
    for (const word of quote.querySelectorAll('.figure-word')) {
      if (word.dataset.pos) {
        cues.push({node:word, property:'--pos-reveal', starts:at});
        last = Math.max(last, at);
      }
      let count = word.dataset.mark ? addMarks(word, at) : 0;
      for (const segment of word.querySelectorAll('[data-mark]')) {
        count += addMarks(segment, at + count * markInterval);
      }
      at += wordInterval + Math.max(0, count - 1) * markInterval;
    }
    const hasNote = !callout.hidden || !sourceSide.hidden;
    const delay = hasNote ? languageLabelDuration + annotationPause : 300;
    const noteAt = last ? last + delay : hasNote ? 260 : 0;
    const size = parseFloat(getComputedStyle(quote).fontSize);
    const sourceLift = sourceSide.hidden ? 0 : quote.offsetTop - sourceSide.offsetTop;
    return {cues, noteAt, size, sourceLift, total:noteAt + (hasNote ? noteSlideEnd : 0)};
  }

  function showReadAlong(elapsed) {
    for (const cue of readAlong.cues) {
      const {node, property, starts} = cue;
      const fraction = ease(elapsed, starts, starts + languageLabelDuration);
      if (fraction === cue.fraction) continue;
      cue.fraction = fraction;
      const travel = property === '--beat-reveal' ? .58 : .48;
      node.style.setProperty(property, fraction);
      node.style.setProperty('--unpack-shift', `${(1 - fraction) * readAlong.size * travel}px`);
    }
    const after = Math.max(0, elapsed - readAlong.noteAt);
    if (after === readAlong.noteProgress) return;
    readAlong.noteProgress = after;
    const stem = ease(after, 0, 360);
    const noteFold = 1 - ease(after, 300, noteSlideEnd);
    applyAnnotationMotion(noteFold, stem, 0, 0);
    callout.style.opacity = stem;
    if (!sourceSide.hidden && sourceSide.classList.contains('is-translation')) {
      sourceSide.style.setProperty('--translation-stem', ease(after, 0, 280));
      original.style.setProperty('--translation-fold', 1 - ease(after, 240, 860));
    } else if (!sourceSide.hidden) {
      const fold = 1 - ease(after, 0, 460);
      sourceSide.style.translate = `0 ${fold * readAlong.sourceLift * .8}px`;
      sourceSide.style.opacity = 1 - fold;
    }
  }

  function clearMotion() {
    motion = undefined;
    resetMotionStyles();
  }

  function resetMotionStyles() {
    turn.hidden = true;
    turn.replaceChildren();
    stage.classList.remove('is-poem-changing');
    main.style.translate = titleCard.style.translate = '';
    for (const detail of [author, translatorNote]) detail.style.translate = detail.style.opacity = '';
    if (readAlong) readAlong.noteProgress = undefined;
    for (const cue of readAlong?.cues || []) {
      const {node, property} = cue;
      cue.fraction = undefined;
      node.style.removeProperty(property);
      node.style.removeProperty('--unpack-shift');
    }
    sourceSide.style.opacity = sourceSide.style.translate = '';
    sourceSide.style.removeProperty('--translation-stem');
    sourceSide.style.removeProperty('--translation-trim');
    original.style.removeProperty('--translation-fold');
    callout.style.removeProperty('--note-fold');
    callout.style.removeProperty('--context-stem');
    verse.style.translate = '';
    leader.style.translate = quote.style.opacity = surroundings.style.visibility = '';
    for (const property of ['--pack-pos', '--pack-stress', '--annotation-opacity']) {
      verse.style.removeProperty(property);
    }
    quote.style.color = '';
    sourceSide.style.removeProperty('--source-offset');
    sourceSide.style.removeProperty('--source-opacity');
    morae.style.transform = morae.style.opacity = '';
    callout.style.opacity = credit.style.opacity = '';
    leader.style.opacity = '';
    leaderPath.style.strokeDasharray = leaderPath.style.strokeDashoffset = '';
  }

  function getSlots() {
    const region = stage.getBoundingClientRect();
    const copy = (element, opacity) => {
      const box = element.getBoundingClientRect();
      const style = getComputedStyle(element);
      const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT);
      const range = document.createRange();
      let ink = box;
      for (let text = walker.nextNode(); text; text = walker.nextNode()) {
        if (!text.textContent.trim()) continue;
        range.selectNodeContents(text);
        ink = range.getBoundingClientRect();
        break;
      }
      return {
        node:element, x:ink.left - region.left, y:ink.top - region.top, opacity,
        inkOffsetX:ink.left - box.left, inkOffsetY:ink.top - box.top,
        width:box.width, fontSize:parseFloat(style.fontSize), lineHeight:parseFloat(style.lineHeight),
      };
    };
    const active = copy(quote, 1);
    const index = frames[position].line;
    const lines = new Map([[index, active]]);
    const block = verse.getBoundingClientRect();
    const pitch = 1.2 * active.fontSize;
    const gap = Math.max(20, .76 * active.fontSize);
    let ghostInk = active.inkOffsetY - (active.lineHeight - pitch) / 2;
    for (const row of surroundings.children) {
      const slot = copy(row, parseFloat(getComputedStyle(row).opacity));
      ghostInk = slot.inkOffsetY;
      lines.set(Number(row.dataset.line), slot);
    }
    const upper = block.top - region.top - gap + ghostInk;
    const lower = block.bottom - region.top + gap - pitch + ghostInk;
    const shadowY = (line, above) => (above ? upper : lower) + (line - index) * pitch;
    const sourceLift = sourceSide.hidden ? 0 : quote.offsetTop - sourceSide.offsetTop;
    return {active, lines, index, pitch, shadowY, sourceLift};
  }

  function makeMotion(route) {
    const {from, to, direction, fromAlternate, toAlternate} = route;
    if (poemBoundary(from, to, direction)) return {route, poemChange:true};
    if (from !== position || fromAlternate !== showingAlternate) render(from, false, fromAlternate);
    const outgoing = getSlots();
    render(to, false, toAlternate);
    const incoming = getSlots();
    // The live verse carries its annotations as it leaves. Only the arriving verse needs a copy.
    incoming.active.node = quote.cloneNode(true);
    render(from, false, fromAlternate);
    const actors = [];
    for (const index of new Set([...outgoing.lines.keys(), ...incoming.lines.keys()])) {
      const source = outgoing.lines.get(index);
      const target = incoming.lines.get(index);
      const closing = index === outgoing.index;
      const layout = (index === incoming.index ? target : source) || target;
      const ahead = (index - outgoing.index) * direction > 0;
      const above = direction > 0 ? !ahead : ahead;
      const start = source ? source.y
        : direction * Math.max(outgoing.shadowY(index, above) * direction, target.y * direction);
      const end = target ? target.y
        : direction * Math.min(incoming.shadowY(index, above) * direction, start * direction);
      if (!closing) {
        const {node, width, fontSize, lineHeight} = layout;
        node.classList.add('figure-turn-actor');
        node.dataset.line = index;
        Object.assign(node.style, {width:`${width}px`, fontSize:`${fontSize}px`, lineHeight:`${lineHeight}px`});
        node.style.setProperty('--annotation-opacity', 0);
        turn.append(node);
      }
      actors.push({layout, source, target, start, end, closing});
    }
    return {route, actors, outgoing};
  }

  function poemBoundary(from, to, direction) {
    return frames[from].index !== frames[to].index || frames[from].line + direction !== frames[to].line;
  }

  function poemPartLayout(incoming) {
    const stageBox = stage.getBoundingClientRect();
    const ink = document.createRange();
    ink.selectNodeContents(title);
    const titleTravel = stageBox.right - ink.getBoundingClientRect().left + 6;
    const details = [author, translatorNote].map(node => ({
      node, lift: title.getBoundingClientRect().bottom - node.getBoundingClientRect().top,
    }));
    const canvasTravel = stage.clientHeight + 24;
    const {active, lines, index} = getSlots();
    const poem = poems[frames[position].index];
    const fixedShadows = incoming ? index === 0 : index === poem.lines.length - 1;
    const neighbor = fixedShadows ? lines.get(index + (incoming ? 1 : -1)) : undefined;
    const pitch = active.fontSize * 1.2;
    let lift = incoming ? active.fontSize * .18 : 0;
    if (fixedShadows) {
      if (incoming && neighbor) lift = Math.max(0, neighbor.y - pitch - active.y);
      if (!incoming && neighbor) lift = Math.min(0, neighbor.y + pitch - active.y);
    }
    let top = active.y + lift;
    let bottom = textBounds(quote).bottom - stageBox.top + lift;
    for (const [line, slot] of lines) {
      if (line === index) continue;
      top = Math.min(top, slot.y);
      bottom = Math.max(bottom, slot.y + pitch);
    }
    const travel = incoming ? canvasTravel - top : bottom + 24;
    const span = .64 * travel / canvasTravel;
    return {
      titleTravel, details, travel, landing:incoming ? Math.min(.84, .16 + span) : .85, lift, fixedShadows,
      rollStart: incoming ? .16 : Math.max(.12, .85 - span),
      fontSize: active.fontSize,
      sourceLift: quote.getBoundingClientRect().top - sourceSide.getBoundingClientRect().top,
    };
  }

  function showPoemPart(incoming, progress, layout) {
    stage.classList.add('is-poem-changing');
    const {rollStart, landing} = layout;
    const travel = layout.travel * ease(progress, rollStart, landing);
    const liftEnd = .97;
    const joinStart = rollStart * (layout.fixedShadows ? .72 : .68);
    const packed = incoming ? 1 - ease(progress, landing, liftEnd)
      : ease(progress, joinStart, rollStart);
    verse.style.translate = `0 ${layout.lift * packed}px`;
    const shade = Math.round(mix(255, 117, packed));
    quote.style.color = `rgb(${shade} ${shade} ${shade})`;

    const foldEnd = layout.fixedShadows ? joinStart : rollStart;
    const roll = incoming ? 1 : ease(progress, 0, foldEnd * .40);
    const growth = incoming ? 0 : 1 - ease(progress, foldEnd * .40, foldEnd * .62);
    const packing = incoming ? 1 : ease(progress, foldEnd * .62, foldEnd * .89);
    const sourceFold = incoming ? 1 : ease(progress, foldEnd * .81, foldEnd);
    packAnnotations(roll, growth, packing, layout.fontSize);
    if (!sourceSide.hidden && !sourceSide.classList.contains('is-translation')) {
      sourceSide.style.translate = `0 ${sourceFold * layout.sourceLift * .8}px`;
      sourceSide.style.opacity = 1 - sourceFold;
    }

    const slide = incoming ? 1 - ease(progress, 0, .27) : ease(progress, .65, 1);
    const expand = incoming ? ease(progress, .12, .40) : 1 - ease(progress, .54, .80);
    titleCard.style.translate = `${layout.titleTravel * slide}px 0`;
    layout.details.forEach(({node, lift}, index) => {
      const reveal = ease(expand, index * .15, 1);
      node.style.translate = `0 ${lift * (1 - reveal)}px`;
      node.style.opacity = reveal;
    });
    main.style.translate = `0 ${incoming ? layout.travel - travel : -travel}px`;
  }

  function showPoemTurn(route, progress) {
    const incoming = progress >= departureEnd;
    const frame = incoming ? route.to : route.from;
    const alternate = incoming ? route.toAlternate : route.fromAlternate;
    if (motion.incoming !== incoming) {
      resetMotionStyles();
      render(frame, false, alternate);
      motion.incoming = incoming;
      motion.layout = poemPartLayout(incoming);
    }
    const phase = incoming ? (progress - arrivalStart) / (1 - arrivalStart) : progress / departureEnd;
    showPoemPart(incoming, phase, motion.layout);
  }

  function showMotion(route, progress) {
    const {from, to, fromAlternate, toAlternate} = route;
    if (progress <= 0 || progress >= 1 || frames.length < 2) {
      clearMotion();
      const index = progress >= 1 ? to : from;
      const alternate = progress >= 1 ? toAlternate : fromAlternate;
      if (index !== position || alternate !== showingAlternate) render(index, false, alternate);
      return;
    }
    if (motion?.route !== route) {
      clearMotion();
      motion = makeMotion(route);
    }
    if (motion.poemChange) {
      showPoemTurn(route, progress);
      return;
    }
    const glide = ease(progress, .03, .97);
    surroundings.style.visibility = 'hidden';
    turn.hidden = false;
    for (const {layout, source, target, start, end, closing} of motion.actors) {
      let y = mix(start, end, glide);
      let opacity = mix(source?.opacity ?? 0, target?.opacity ?? 0, glide);
      // A tall definition can uncover a row behind the direction of travel.
      // Fade between its slots rather than briefly reversing the scroll.
      if ((end - start) * route.direction > 0) {
        const leaving = progress < .5;
        y = leaving ? start : end;
        opacity = leaving ? source.opacity * (1 - ease(progress, .05, .47)) : target.opacity * ease(progress, .53, .95);
      }
      if (closing) {
        const shift = `0 ${y - start}px`;
        verse.style.translate = leader.style.translate = shift;
        quote.style.opacity = opacity;
      } else {
        const x = mix(source?.x ?? layout.x, target?.x ?? layout.x, glide);
        layout.node.style.transform = `translate(${x - layout.inkOffsetX}px, ${y - layout.inkOffsetY}px)`;
        layout.node.style.opacity = opacity;
      }
    }
    if (motion.annotationsPacked && progress >= .24) return;
    motion.annotationsPacked = progress >= .24;
    const fold = ease(progress, 0, .20);
    const stem = 1 - ease(progress, .08, .24);
    const packing = ease(progress, 0, .24);
    packAnnotations(fold, stem, packing, motion.outgoing.active.fontSize);
    if (motion.outgoing.sourceLift > 0 && !sourceSide.classList.contains('is-translation')) {
      sourceSide.style.setProperty('--source-offset', `${fold * motion.outgoing.sourceLift * .8}px`);
      sourceSide.style.setProperty('--source-opacity', 1 - fold);
    }
  }

  function packAnnotations(fold, stem, packing, verseSize) {
    applyAnnotationMotion(fold, stem, packing, verseSize);
    if (sourceSide.classList.contains('is-translation')) {
      original.style.setProperty('--translation-fold', fold);
      sourceSide.style.setProperty('--translation-trim', 1 - stem);
    }
  }

  function applyAnnotationMotion(fold, growth, packing, verseSize) {
    callout.style.setProperty('--note-fold', fold);
    callout.style.setProperty('--context-stem', growth);
    credit.style.opacity = 1 - fold;
    if (!leader.hasAttribute('hidden')) {
      leaderPath.style.strokeDasharray = growth === 1 ? '' : `${leaderLength}px ${leaderLength}px`;
      leaderPath.style.strokeDashoffset = growth === 1 ? '' : `${leaderLength * (1 - growth)}px`;
      leader.style.opacity = growth > 0 ? 1 : 0;
    }
    verse.style.setProperty('--pack-pos', `${-packing * verseSize * .38}px`);
    verse.style.setProperty('--pack-stress', `${packing * verseSize * .68}px`);
    verse.style.setProperty('--annotation-opacity', 1 - ease(packing, .25, 1));
    morae.style.transform = `translateY(${-packing * .9}em)`;
    morae.style.opacity = 1 - ease(packing, .25, 1);
  }

  function finishMotion() {
    cancelAnimationFrame(animation);
    const route = pendingRoute;
    pendingRoute = undefined;
    clearMotion();
    if (route) render(route.to, false, route.toAlternate);
  }

  function runAnimation(length, draw, finish) {
    const started = performance.now();
    const tick = now => {
      const elapsed = now - started;
      if (elapsed >= length || reducedMotion.matches) finish();
      else {
        draw(elapsed);
        animation = requestAnimationFrame(tick);
      }
    };
    draw(0);
    animation = requestAnimationFrame(tick);
  }

  function revealThen(finish) {
    if (reducedMotion.matches || !readAlong.total) {
      finish();
      return;
    }
    runAnimation(readAlong.total, showReadAlong, () => {
      resetMotionStyles();
      finish();
    });
  }

  function move(direction, manual = false, finish = () => {}) {
    finishMotion();
    const from = position;
    const to = nextFrame(from, direction);
    const toAlternate = chooseDefinition(to);
    if (reducedMotion.matches || from === to) {
      render(to, manual, toAlternate);
      finish();
      return;
    }
    const route = {from, to, direction, fromAlternate:showingAlternate, toAlternate};
    pendingRoute = route;
    const boundary = poemBoundary(from, to, direction);
    function arrive() {
      pendingRoute = undefined;
      clearMotion();
      render(to, manual, toAlternate);
      if (manual) finish();
      else revealThen(finish);
    }
    if (manual && boundary) {
      arrive();
      return;
    }
    const turnTime = boundary ? poemTurnDuration : duration;
    const length = manual ? Math.min(turnTime, 420) : turnTime;
    // Measure both endpoints before starting the clock so layout work cannot skip the first frames.
    motion = makeMotion(route);
    runAnimation(length, elapsed => {
      if (elapsed > 0) showMotion(route, elapsed / length);
    }, arrive);
  }

  function stop() {
    clearTimeout(timer);
    playing = false;
    finishMotion();
    play.textContent = 'Play rotation';
  }

  function schedule() {
    if (!playing) return;
    const dwell = dwellFor(frames[position]);
    timer = setTimeout(() => {
      if (!playing) return;
      if (document.hidden) schedule();
      else move(1, false, schedule);
    }, dwell);
  }

  chooser.append(...poems.map((poem, index) => {
    const option = make('option', '', poem.title);
    option.value = String(index);
    return option;
  }));
  if (capture) {
    globalThis.figureFrames = frames.length;
    globalThis.figureTransitionSeconds = duration / 1000;
    globalThis.figureDwellSeconds = frames.map(frame => dwellFor(frame) / 1000);
    globalThis.figurePoemTransition = {
      seconds:poemTurnDuration / 1000, departureEnd, arrivalStart,
    };
    globalThis.figurePoemStarts = poemFrames.map(entries => entries[0]);
    globalThis.figurePoemEnds = poemFrames.map(entries => entries.at(-1));
    globalThis.figureDefinitionFrames = frames.flatMap(({index, line}, frame) =>
      poems[index].lines[line].other_callout ? [frame] : []);
    let lastPart;
    globalThis.renderFigurePoemPart = (index, progress, incoming, alternate = false) => {
      if (!lastPart || index !== lastPart.index || incoming !== lastPart.incoming ||
          alternate !== lastPart.alternate || !stage.classList.contains('is-poem-changing')) {
        clearMotion();
        render(index, false, alternate);
        lastPart = {index, incoming, alternate, layout:poemPartLayout(incoming)};
      }
      showPoemPart(incoming, progress, lastPart.layout);
    };
    let lastRoute;
    globalThis.renderFigureFrame = (index, progress = 0, direction = 1, alternate = -1, secondAlternate = -1) => {
      if (index < 0 || index >= frames.length) throw new RangeError('Invalid verse frame');
      if (lastRoute?.from !== index || lastRoute.direction !== direction ||
          lastRoute.alternate !== alternate || lastRoute.secondAlternate !== secondAlternate) {
        const to = wrap(index + direction);
        lastRoute = {
          from:index, to, direction, alternate, secondAlternate,
          fromAlternate:index === alternate || index === secondAlternate,
          toAlternate:to === alternate || to === secondAlternate,
        };
      }
      if (lastPart) {
        clearMotion();
        render(index, false, lastRoute.fromAlternate);
        lastPart = null;
      }
      showMotion(lastRoute, progress);
      return position;
    };
    globalThis.renderFigureReveal = (index, elapsed, alternate = false) => {
      clearMotion();
      render(index, false, alternate);
      showReadAlong(elapsed);
      return {duration:readAlong.total, noteAt:readAlong.noteAt};
    };
    globalThis.figureFrameGeometry = () => {
      const rect = node => {
        const {x, y, width, height} = node.getBoundingClientRect();
        return [x, y, width, height];
      };
      return JSON.stringify([rect(main), rect(verse), rect(quote), rect(original), ...Array.from(surroundings.children, rect)]);
    };
    render(Number(new URLSearchParams(location.search).get('frame')) || 0);
  } else {
    chooser.addEventListener('change', () => {
      const selected = Number(chooser.value);
      stop();
      order = undefined;
      visitChoices.clear();
      const start = poemFrames[selected][0];
      render(start, true, chooseDefinition(start));
    });
    find('[data-action="back"]').addEventListener('click', () => { stop(); move(-1, true); });
    find('[data-action="next"]').addEventListener('click', () => { stop(); move(1, true); });
    play.addEventListener('click', () => {
      if (playing) {
        stop();
        return;
      }
      finishMotion();
      playing = true;
      play.textContent = 'Pause rotation';
      if (!order) shufflePoems(frames[position].index);
      schedule();
    });
    let stageSize;
    const stageObserver = new ResizeObserver(([entry]) => {
      const {width, height} = entry.contentRect;
      const size = `${width}x${height}`;
      if (size === stageSize) return;
      stageSize = size;
      if (motion) clearMotion();
      const {index, line} = frames[position];
      fitQuote(index);
      alignOriginal();
      placeCallout();
      setContext(poems[index], line);
    });
    stageObserver.observe(stage);
    const selected = frames.findIndex(frame => poems[frame.index].id === initialPoem && frame.line === initialLine);
    render(selected >= 0 ? selected : 0);
  }
})();
