# Line by Line for Mac

If you have a built ZIP, extract it and open **Line by Line.saver**.

## Install from source

Run `make install` from the extracted source folder on macOS 13 or later with Python 3.11+ and the Xcode command-line tools installed. A fresh install includes 99 poems. Running the command again updates the saver and keeps your installed poem library. Choose **Line by Line** in System Settings. On recent macOS releases, look under **Wallpaper → Screen Saver → Custom**. [Apple screen saver settings](https://support.apple.com/en-euro/guide/mac-help/mchl4b68853d/mac)

## Reading options

![Shakespeare’s Sonnet 18 in the native saver](docs/sonnet-18.png)

The current line is bright, with surrounding lines dimmed above and below it. A title and byline sit in the upper right. Stress marks appear above the verse and grammar labels below each word. In Bashō’s haiku, the Japanese is the main verse, dots mark its morae, and the English translation appears alongside the annotations. Each poem includes its source credits.

The next line comes into focus in one upward glide. Its stress marks and grammar labels appear word by word, then its definition or translation settles into place for reading. At a poem change, the closing verse leaves the screen and the next title introduces the opening verse. Reduce Motion shows each complete reading immediately. [Watch the transition from Frost to Bashō](docs/playback.mp4).

Options lets you choose a palette, set the reading pace, select poems or authors, and switch definitions, context notes, scansion and parts of speech on or off. Changing the palette, pace or annotations keeps your place. Time and Season, Shuffle and Library Order control which poem comes next.

## Build a custom saver

With Google Chrome and the Xcode command-line tools installed, run `python3 generate.py` to build the two-poem example or pass `--collection` to build your own. Extract **generated-poetry/Line by Line Screen Saver.zip** and open **Line by Line.saver**. The ZIP includes **Poems and Sources.json**. The locally signed bundle supports Apple silicon and Intel and runs offline.

## Run the tests

From the repository directory, run `python3 tests/run.py`. The browser checks use Chrome or Chromium. Set `CHROME_BIN` if the browser is in a nonstandard location. On macOS the suite also tests native motion, rotation, signing, and packaging. When reporting a playback issue, include the poem, line, OS version, and Reduce Motion setting.

Automated dictionary senses are from [Princeton WordNet 3.0](https://wordnet.princeton.edu/). Pronunciation and end-rhyme estimates use [CMUdict](https://github.com/cmusphinx/cmudict). The optional poem import credits [PoetryDB](https://github.com/thundercomb/poetrydb#license).
