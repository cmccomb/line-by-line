# Working with poem collections

Start with the two examples in **example-poems.json** or the larger **reviewed-poems.json**. Each poem carries its verse lines, stanza breaks, author, source edition, and annotations. Use `--seconds` to set the baseline reading duration between 2 and 60 seconds. Use `--output` to keep different builds in separate folders.

## Read your own poem

Save your poem as **work/poem.txt** with one verse line per line and a blank line between stanzas. From the repository directory, generate a standalone reading with Python 3.10 or later.

```sh
python3 generate.py --preview-only --text work/poem.txt \
  --title "My poem" --author "Poet name" --output my-reading
```

Open **my-reading/Line by Line.html** in a browser. To edit the annotations, change **my-reading/poems.json** and rebuild with `--collection my-reading/poems.json`. To explore the 35-poem reviewed collection, run `python3 generate.py --preview-only --collection reviewed-poems.json --output library-preview`.

## Import a poem

The generator can fetch an exact title and author from PoetryDB and an optional short context extract from Wikipedia. These flags make requests to the named services. Local text and saved collections build offline.

```sh
python3 generate.py --preview-only --from-poetrydb Ozymandias \
  --author "Percy Bysshe Shelley" --wikipedia Ozymandias --output ozymandias
```

## English readings

- For English text, the generator uses the CMU Pronouncing Dictionary to estimate syllable count and mark primary lexical stress, with a small rule for light function words. It looks up forms such as `look’d` using their modern spellings. The installed collection resolves its pronunciation gaps with the full CMU dictionary, eSpeak NG, and editorial readings for older spellings, elisions, and names. [CMUdict](https://github.com/cmusphinx/cmudict) · [eSpeak NG](https://github.com/espeak-ng/espeak-ng) An end rhyme is suggested when the dictionary endings agree and recur. The reviewed Sonnet 18 uses one suggested iambic reading.
- The generator uses the bundled English averaged-perceptron model for part-of-speech estimates, mapped to compact tags such as NOUN, VERB, and ADP (adposition). The saved `pos` array can be edited one tag per word. The collection includes both edited labels and automatic estimates. [NLTK model](https://github.com/nltk/nltk_data/blob/gh-pages/index.xml) · [Universal POS tags](https://universaldependencies.org/u/pos/)
- Every line gets a callout. The generator favors uncommon words and useful alternate senses that match the estimated part of speech. A supplied context note fills the first available line. Other lines get a short offline dictionary gloss for a main noun or another content word. You can replace any automatic choice in the saved collection.
- For a hand-edited reading, change the saved JSON and rebuild with `--collection`. Set `focus` to the word in the verse that the `word` and `definition` callout describes. Use `alternate_definition` for a second sense of that word. To offer a different word on later visits, supply `other_callout` with its own `focus`, `word`, and `definition`. Stress values are `1` for stressed, `0` for light, and `null` for unknown. Supply exact syllable spellings in `sounds` to override automatic placement. Automatic placement aligns marks approximately over the letters of each vowel sound using the offline pronunciation dictionary. When a placement is unavailable, marks stay grouped above their word. The example also demonstrates grouped Japanese morae and manually marked phrasing. Blank lines in the text are stored as stanza breaks, using zero-based indexes.

For translated work, the original verse is the main line. Supply the English text in `translation` and the original's token and mark spans in `analysis`, using UTF-16 offsets. German readings use stress marks. Japanese readings use one dot per mora and part-of-speech labels under their grammatical groups. English th’ is tagged as a determiner and contributes no separate syllable. A grave accent on final -èd marks a separately pronounced syllable.

Use a complete poem when supplying local text. The generator skips collection entries explicitly marked as excerpts. The source credits and annotations appear in **reviewed-poems.json** and **example-poems.json**.

For older bilingual collections, set a line’s `original` to the source text in its original script and use `original_anchor` when its callout refers to a term in that text. For Japanese haiku, the original appears above the English verse at annotation size. One character gap is used across the poem, with room at the right edge. Set `morae_by_character` to specify how many morae belong to each character. The optional poem-level `original_language` sets the source script’s language, and `translation_note` appears in italics. The generator can infer stress for the English translation when you omit the stress fields. [Bashō’s Japanese text](https://content.ucpress.edu/catalogs/univ_california_press_f24.pdf) · [Japanese readings](https://takase.com/library/philology/furu-ike-ya-kawazu-tobikomu-mizu-no-oto) · [Aston’s translation](https://poets.org/poem/ancient-pond)

Set `require_anchored_reading` on a custom phrasing poem to require marked emphasis and a callout anchored to a specific word on every line. A callout may use a definition or a short `reading_note`.

## Build a larger Mac library

With Python 3.11 or later and the Xcode command-line tools, run
`python3 managed-release.py library.zip` on macOS to package the universal
saver and the included catalog. The archive also contains the per-user installer.

After building, run the installer from the checkout with the archive path,
version, build number, and SHA-256 printed or recorded for that build. The
version and build number are in **Info.plist**. Set `ARCHIVE_SHA256` to the checksum printed by the builder.

```sh
python3 install-managed.py library.zip 0.1.1 3332 "$ARCHIVE_SHA256"
```

The installer preserves cached poems and artwork from an existing compatible
installation and assembles the indexed portion of the library from the archive. Fresh installations render the public catalog directly.
*Hyperion* is in the default rotation. Choose *Endymion* in Options for a
dedicated reading. Set `default_rotation` to `false` in a poem’s catalog record
to reserve it for explicit selection.

### Time and seasonal rotation

The macOS **Time and Season** option starts from an equal draw across the
selected titles. At each poem boundary, it lowers the odds of recently played
titles and authors and raises the odds of relevant themes. Overlapping signals
multiply in a single weighted distribution. The total boost depends on the
time or proximity to the observance and the number of matching poems. Every
eligible title remains possible at launch, and between poems the immediate
repeat is excluded when at least one other title is eligible. **Shuffle** and
**Library Order** are available in the same menu.

The rotation uses the Mac’s local time, Northern Hemisphere seasons, and
U.S. civic holidays. Equinox and solstice instants from JPL DE421 are bundled
for 2025–2049 and converted to the local date. Hebrew dates use the system
calendar, with an evening lead-in. Islamic dates use the Umm al-Qura calendar
with windows for local moon-sighting differences. Easter uses the Western
date. The Hindu dates use a New York panchang for 2026–2030. The Buddhist
lunar dates use USC’s published 2027–2029 calendar. Those dates vary by
region and tradition. After the tables end, other context continues to work.
The screensaver performs no network requests.

The packaged seasonal collection credits its source editions and translations
in each entry. To add an editorial match, give the record a `themes` object
with the calendar’s theme key and a strength between 0 and 1. Reviewed tags
override the matching text rules. For example, Passover selects among the
Hallel psalms and Diwali draws on Tagore’s poems about lamps and light.

Calendar sources: [Skyfield and JPL DE421](https://rhodesmill.org/skyfield/almanac.html#the-seasons),
[US Naval Observatory](https://aa.usno.navy.mil/data/Earth_Seasons),
[New York panchang](https://panchang.com/new-york-city/festivals/2027),
[USC Buddhist calendar](https://orsl.usc.edu/life/buddhist-holy-days-calendar/).

### Extended public library

Use the pinned English `en.zip` from [PoeTree 0.0.2](https://zenodo.org/records/10907309)
to build the extended catalog offline:

```sh
python3 expand-poetree.py en.zip poetree-5000.json.gz
python3 managed-release.py Line-by-Line-0.1.1.zip --corpus poetree-5000.json.gz
```

The importer selects short, titled poems from Gutenberg editions published
through 1930, removes duplicate titles and openings, and filters out marked
excerpts and numbered sections. It adds local scansion, grammar tags, and
dictionary callouts. The native saver reads live poems by index and decodes
them as needed. Options includes search by author or poem title.

The bulk catalog adapts the English PoeTree corpus of Petr Plecháč and
contributors. The source text is public domain and the corpus adaptation is
distributed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
Every record keeps its PoeTree identifier, source volume, and publication year.
