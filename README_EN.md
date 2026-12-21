# Zhiyi IME for macOS (知意输入法)

**English** | [中文](README.md)

[![macOS 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime_mac?label=macOS&logo=apple)](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)
[![Windows 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime?label=Windows&logo=windows)](https://github.com/dd1000001000/zhiyi_ime)
[![下载量](https://img.shields.io/github/downloads/dd1000001000/zhiyi_ime_mac/total?label=downloads)](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
[![Stars](https://img.shields.io/github/stars/dd1000001000/zhiyi_ime_mac?style=flat)](https://github.com/dd1000001000/zhiyi_ime_mac/stargazers)
[![License](https://img.shields.io/github/license/dd1000001000/zhiyi_ime_mac)](LICENSE)
[![Website](https://img.shields.io/badge/website-dd1000001000.github.io%2Fzhiyi__ime-blue)](https://dd1000001000.github.io/zhiyi_ime/)

**[⬇ Download the latest release](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)** · The Windows version is at [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime)

> Lightweight · Open source · Context-aware — a Chinese/English input method for macOS that picks
> candidates by the text before the caret

Zhiyi (知意) is a Chinese/English input method. This repository is its **macOS version**, for Macs with
**macOS 14 or later and Apple silicon (arm64)**; Intel Macs are not supported. The current version is **1.9.1**
([release notes](docs/release-notes/1.9.1.en-US.md)), matching Windows 1.9.1; 1.8.0 was the first macOS release that is not a beta.

## Status

- The first installation and setup, adding the input method without logging out, typing, next words,
  paging, the menu bar button, downloading the translation and voice models in Settings, translation of
  candidates and sentences, voice input with a real microphone, and typing in a browser, in Terminal, in
  WeChat and in a password field have been tried on a Mac with Apple silicon.
- **macOS 14, 15 and 26 have not been verified on real systems**, and uninstalling and upgrading from 1.7.4
  beta have not been tried either. Where a page says "unverified", it has not been tried.
- The skins, auxiliary codes, imported schemes and model plugins new in 1.8.0, and Traditional Chinese (with the
  "Zhiyi (Traditional)" input source), Zhuyin, Jyutping and the shape-code tables new in 1.9.0, and the import of
  aux-code tables and the shuangpin direct aux codes new in 1.9.1, have automated
  tests but have not been tried one by one in an installed application.
- The released application has **no Apple developer signature and is not notarized**; it is signed with the
  project's own fixed self-signed certificate, and macOS blocks such a package when it was downloaded.
  Only install a package from a source you trust, or build it yourself.

## Features

What a package holds depends on the files given to the build; a feature that was left out is greyed out
or empty in Settings. See [Zhiyi IME for macOS](docs/macos/README.en.md).

- **Input styles**: full pinyin (initials and mixed input work too: `zgr` → 中国人, `wsyige` → 我是一个), Wubi,
  shuangpin (the Microsoft, Xiaohe, Ziranma, Sogou, Smart ABC and Shoudao schemes) and English input, fuzzy pinyin,
  English words typed straight into a pinyin sentence; words you use move up (self-learning). While typing, the
  input style key (Control+; by default) cycles through the ticked styles of the language in use
- **Traditional Chinese**: a native Traditional dictionary (Taiwan, Hong Kong or general glyphs) with pinyin,
  shuangpin, [Zhuyin](docs/zhuyin.md) (six keyboards, Dachen, ETen and more), [Jyutping](docs/jyutping.md),
  Wubi 86 (Traditional), Cangjie 5, Cangjie 3, Quick and Array 30; the data comes with the package. Tick the
  languages you use on the "Languages & input" page of Settings, and a tapped Shift cycles through them (with only
  Chinese and English ticked it works as before); the input source "Zhiyi (Traditional)" can also be added under
  Traditional Chinese in the system (not added by default)
- **Shape-code tables**: import your own table (Rime `.dict.yaml`, `.cin`, fcitx, ibus-table, Yong, Jidian or plain
  text). Each table has its own code length, selection keys, push-out and more; single characters typed in a row
  are learned as words, and words can be added by hand ([shape-code tables](docs/shape-tables.md), Chinese)
- **Settings per input style**: full pinyin, shuangpin, Zhuyin, Jyutping and each table have their own panel, and
  "Copy from…" takes another style's settings; "Shift+letter" either starts English or types capital letters
- **Typo correction and letter words**: when one key of full pinyin is wrong, the corrected reading is offered
  among the candidates (`yinweo` → 因为), next to all the usual ones; words with Latin letters such as U盘
  (`upan`) and B站 (`bzhan`) are typed as pinyin ([candidate order](docs/candidate-ordering.md), Chinese)
- **Spaces around English words, the slash key**: with "auto space" on, an English word in Chinese text gets one
  space next to Chinese characters (`我用 python 写代码`); `/` outside a composition opens the symbol menu, or can be
  set to type a slash (`engine.slash_symbols`; [Settings guide](docs/settings-guide.md), Chinese)
- **Auxiliary codes and scheme packs**: after the pinyin, a lead key and a few letters of the character's shape
  (parts, Wubi or strokes) pick it out (off by default), and in shuangpin the code can follow without the lead key;
  shuangpin and aux code schemes of your own can be imported, and aux codes also straight from a code table
  file (`char=code`, Rime `.dict.yaml`, CSV and others) ([auxiliary codes](docs/aux-code.en.md), [scheme packs](docs/schemes.md), the latter in Chinese)
- **Context-aware recommendation** (needs the recommendation model in the package): a small model running on
  your computer reads the text before the caret and puts the most likely candidate first
- **Next words**: after a word, the likely next ones are listed at the caret ([details](docs/next-words.md), Chinese)
- **Skins**: change the colours, fonts and pictures of the candidate box, with the same skin packages as on Windows
  ([skins](docs/skins.en.md))
- **Model plugins (off by default)**: word choice, sentences, next words, translation and voice can
  be served by a program you install. It receives what you type and the text before the caret and is not
  sandboxed, so only install ones you trust ([model plugins](docs/model-plugins.en.md))
- **Learning mode (candidate translations)**: each candidate shows what it means in another language, from
  offline language packs; the on-device translation model is downloaded separately
  ([details](docs/learning-mode.md), Chinese)
- **Voice input** (needs the speech recognition program in the package; off by default): recognised on your
  computer, models downloaded in Settings ([details](docs/voice-input.md), Chinese)
- **Profile**: a year's typing heatmap, characters typed, streaks and how much each model helped; only numbers per
  day, kept on your Mac, and it can be turned off on the Privacy page ([privacy notes](docs/privacy.en.md#macos))
- **Custom phrases, U mode and V mode, custom punctuation (one table each for Simplified, Traditional and
  English), custom word lists**:
  [custom phrases](docs/custom-phrases.md), [U and V mode](docs/uv-mode.md),
  [custom punctuation](docs/punctuation.md), [user dictionary](docs/user-dictionary.md) (all in Chinese)
- **Your own switch keys** for the language cycle, input style, punctuation, full/half width and voice input
  ([Settings guide](docs/settings-guide.md), Chinese)
- **Backup and transfer**: export the settings, the lexicon, the learning records, and the imported schemes and
  tables, skins and model plugins to one file and import it
- **Downloads**: language packs and models are on both GitHub and ModelScope; when one is slow or unreachable the
  other is used
- **Interface languages**: Settings in Simplified Chinese, Traditional Chinese and English
- **Privacy**: an optional user experience program, off by default, with records kept on your computer only;
  see the [privacy notes](docs/privacy.en.md)

How the macOS version differs from the Windows version in keys, interface and features (for example: no
start-at-sign-in switch, voice recognition on the CPU only) is listed in
[Zhiyi IME for macOS](docs/macos/README.en.md).

## Building, installing and uninstalling

- Requirements, what a package holds, installing, adding the input method, the Settings pages, differences
  from Windows, microphone permission and uninstalling: [Zhiyi IME for macOS](docs/macos/README.en.md)
  ([中文](docs/macos/README.md))
- Building from source: [build.md](docs/macos/build.md) (Chinese)
- Building and releasing: [release.md](docs/macos/release.md) (Chinese)
- Licence inventory: [docs/macos/licenses.md](docs/macos/licenses.md) (Chinese)
- The packages of the releases are on the [GitHub releases of this repository](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
  (tags `mac-v<version>`)

## Relation to the Windows version

The Windows version of Zhiyi lives in another repository, [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime),
and is the reference. This repository carries what both versions share: the engine, the dictionary data,
and the Windows settings program sources that the macOS parity tests read. The Windows program itself (the
text service, the candidate window, the installer and so on) is not in this repository. The shared code keeps
its `#ifdef _WIN32` branches.

**Paths such as `ui/src/…` or `tsf/src/…` in comments and documents here name files of the Windows
repository; they are not in this repository.** The same goes for Windows program files named in the shared
feature documents under `docs/` (for example `settings/editor_*_panel.cc`).

## Licence

Zhiyi IME is licensed under [GPL-3.0-only](LICENSE); the macOS version is a modified version of the Windows
version, and [NOTICE](NOTICE) says what was changed. The models Zhiyi trained itself, the word n-gram, the
voice models, the llama.cpp runtime and the other third-party components each have their own licences; the
full notices are in [NOTICE](NOTICE), [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) and
[docs/macos/licenses.md](docs/macos/licenses.md).

## Credits

Zhiyi IME is a modified version of [CxxIME](https://github.com/deanxyuan/cxx-ime) (Apache License 2.0); the
Chinese pinyin dictionary and English word list come from [rime-ice](https://github.com/iDvel/rime-ice)
(GPL-3.0). Model inference uses [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT) and offline
translation uses [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). The sources and licences of the
models and training data behind recommendation, offline translation and voice recognition are in the notices
listed above; the models Zhiyi trained are in [zhiyi_models](https://github.com/dd1000001000/zhiyi_models) and
the language-pack word lists of learning mode in [zhiyi-glossary](https://github.com/dd1000001000/zhiyi-glossary).
The Traditional Chinese data comes from [OpenCC](https://github.com/BYVoid/OpenCC),
[rime-luna-pinyin](https://github.com/rime/rime-luna-pinyin), [libchewing-data](https://github.com/chewing/libchewing-data),
[rime-cantonese](https://github.com/rime/rime-cantonese) (CC BY 4.0), [words.hk](https://words.hk),
[rime-cangjie](https://github.com/rime/rime-cangjie), [ibus-table-chinese](https://github.com/mike-fabian/ibus-table-chinese)
and [rime-array](https://github.com/rime/rime-array); their licences are in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).

Thanks to the people who contributed code to the macOS version:

- [@ZSGe](https://github.com/ZSGe): fixed the candidate box vanishing while typing pinyin in QQ and other Electron
  programs ([#2](https://github.com/dd1000001000/zhiyi_ime_mac/pull/2), 1.8.3)

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=dd1000001000/zhiyi_ime_mac&type=Date)](https://www.star-history.com/#dd1000001000/zhiyi_ime_mac&Date)
