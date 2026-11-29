# Line by Line

[![Tests](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml)
[![macOS 13 and later](https://img.shields.io/badge/macOS-13%2B-30363d)](#build-the-mac-screen-saver)
[![Python 3.10 and later](https://img.shields.io/badge/Python-3.10%2B-3776ab)](#try-it-in-a-browser)
[![Code license MIT](https://img.shields.io/badge/code_license-MIT-28613c)](LICENSE)

Line by Line is a poetry screen saver for macOS with a standalone browser player. One line comes into focus at a time. Stress marks and parts of speech appear as you read across the verse, then a definition or translation settles into place. The surrounding lines stay visible so you can follow the poem.

![The second line of Shakespeare’s Sonnet 18 in the native saver, with stress marks above the verse, grammar labels below, and a definition of “temperate.”](docs/sonnet-18.png)

Watch the closing lines of Frost’s poem give way to Bashō’s haiku in the [24-second native playback clip](docs/playback.mp4).

## Try it in a browser

From the repository directory, run the generator with Python 3.10 or later. It uses the Python standard library and the language data included here.

```sh
python3 generate.py --preview-only
```

Open **generated-poetry/Line by Line.html** in a modern browser. Choose Frost’s *Dust of Snow* or Bashō’s *An ancient pond!* and select **Play rotation**. **Previous** and **Next** let you read at your own pace. The generated page works offline.

For a larger selection, build the 35-poem collection. The output folder also contains an editable copy of the poem text and annotations in **poems.json**.

```sh
python3 generate.py --preview-only --collection reviewed-poems.json --output library-preview
```

## Build the Mac screen saver

On macOS, install the Xcode command-line tools and Google Chrome. From the repository directory, build the two-poem saver with this command.

```sh
python3 generate.py
```

The build renders playback assets and compiles a universal bundle for Apple silicon and Intel. Extract **generated-poetry/Line by Line Screen Saver.zip**, open **Line by Line.saver**, and choose it in System Settings. The build signs the bundle locally. See the [Mac installation guide](SAVER-README.md).

In **Options**, choose a palette, reading pace, poems, and which annotations to show. **Time and Season**, **Shuffle**, and **Library Order** control what plays next. Both players honor Reduce Motion by displaying the complete reading immediately.

## Read your own poem

Save your poem as UTF-8 text, with one verse line per line and a blank line between stanzas. This example reads **poem.txt** from the **work** folder, which Git ignores.

```sh
python3 generate.py --preview-only --text work/poem.txt \
  --title "My poem" --author "Poet name" --output my-reading
```

The generator estimates English lexical stress, parts of speech, and word senses. Edit **my-reading/poems.json** to change a reading, then rebuild it with `--collection my-reading/poems.json`. The [collection guide](docs/collections.md) covers bilingual readings, alternative definitions, public-domain imports, and larger libraries.

## Tests and contributions

Run the playback and packaging checks from the repository directory.

```sh
python3 tests/run.py
```

The suite uses Chrome or Chromium for browser playback. Set `CHROME_BIN` if the browser is in a nonstandard location. On macOS it also checks native motion, rotation and bundle packaging. The managed-library packaging check requires Python 3.11 or later. For a playback issue, include the poem, line, operating system, and Reduce Motion setting. Use a short example you have permission to share.

## License and source credits

The original software is available under the [MIT License](LICENSE). Poems, translations, pronunciation data, dictionary entries, frequency ranks, and the tagging model have separate credits and terms. See [third-party notices](THIRD_PARTY_NOTICES.md) and each poem’s source fields.
