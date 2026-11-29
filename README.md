# Line by Line

Read a poem one line at a time on your Mac’s idle screen. Each line glides into focus, with stress marks above the verse and word meanings below.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/reading-still.png">
  <img src="docs/reading.gif" alt="Robert Louis Stevenson’s Happy Thought in the screen saver, with stress marks, parts of speech, and a word definition.">
</picture>

## Install on macOS

Run this from the downloaded source folder with Python 3.11+ and the Xcode command-line tools installed.

```sh
make install
```

Choose **Line by Line** in your Mac’s screen saver settings. A fresh install includes 99 poems.

For an offline browser preview, run `python3 generate.py --preview-only`, then open **generated-poetry/Line by Line.html**.

[Read your own poems](docs/collections.md#read-your-own-poem) | [Mac options and builds](SAVER-README.md) | [Source credits](THIRD_PARTY_NOTICES.md)

[![Tests](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml)
[![macOS 13 and later](https://img.shields.io/badge/macOS-13%2B-30363d)](#install-on-macos)
[![Code license MIT](https://img.shields.io/badge/code_license-MIT-28613c)](LICENSE)
