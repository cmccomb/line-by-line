# Line by Line

[![Tests](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml/badge.svg?branch=main)](https://github.com/cmccomb/line-by-line/actions/workflows/tests.yml)
[![macOS 13 and later](https://img.shields.io/badge/macOS-13%2B-30363d)](#install-on-macos)
[![Code license MIT](https://img.shields.io/badge/code_license-MIT-28613c)](LICENSE)

Read a poem one line at a time on your Mac’s idle screen. Each line glides into focus, with stress marks above the verse and word meanings below.

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/reading-still.png">
  <img src="docs/reading.gif" alt="Robert Louis Stevenson’s Happy Thought in the screen saver, with stress marks, parts of speech, and a word definition.">
</picture>

## Install on macOS

[Download the Mac screen saver](https://github.com/cmccomb/line-by-line/releases/download/v0.1.0/Line-by-Line-0.1.0-macOS.zip), unzip it, and open **Line by Line.saver**. Choose **Line by Line** in Screen Saver settings to start reading from 99 poems.

With Python 3.11+ and the Xcode command-line tools, you can install from source in one command.

```sh
git clone https://github.com/cmccomb/line-by-line.git && make -C line-by-line install
```

[Download the offline browser preview](https://github.com/cmccomb/line-by-line/releases/download/v0.1.0/Line-by-Line.html) · [Read your own poems](docs/collections.md#read-your-own-poem) · [Mac options](SAVER-README.md) · [Credits](THIRD_PARTY_NOTICES.md)
