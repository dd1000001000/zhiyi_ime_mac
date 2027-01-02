# Zhiyi IME for macOS (知意输入法)

**English** | [中文](README.md)

[![macOS 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime_mac?label=macOS&logo=apple)](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)
[![Windows 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime?label=Windows&logo=windows)](https://github.com/dd1000001000/zhiyi_ime)
[![Linux](https://img.shields.io/badge/Linux-community_port-FCC624?logo=linux&logoColor=black)](https://github.com/xinwf/zhiyi-ime-linux)
[![下载量](https://img.shields.io/github/downloads/dd1000001000/zhiyi_ime_mac/total?label=downloads)](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
[![Stars](https://img.shields.io/github/stars/dd1000001000/zhiyi_ime_mac?style=flat)](https://github.com/dd1000001000/zhiyi_ime_mac/stargazers)
[![License](https://img.shields.io/github/license/dd1000001000/zhiyi_ime_mac)](LICENSE)
[![Website](https://img.shields.io/badge/website-dd1000001000.github.io%2Fzhiyi__ime-blue)](https://dd1000001000.github.io/zhiyi_ime/)
[![Models](https://img.shields.io/badge/Models-Hugging_Face-6E40C9?logo=huggingface)](https://huggingface.co/zhiyi-ime)

**[⬇ Download the latest release](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)** · The Windows version is at [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime) · For Linux see [zhiyi-ime-linux](https://github.com/xinwf/zhiyi-ime-linux) (Fcitx 4 / 5), a community port made and maintained by [@xinwf](https://github.com/xinwf)

**About the Linux version**: it is a third-party community port, developed, released and maintained independently by its author, and not an official Zhiyi release. We have not reviewed or tested its code or packages, give no warranty for its function or security, and accept no liability for its use. Use it at your own discretion and report problems in [its repository](https://github.com/xinwf/zhiyi-ime-linux/issues).

> An open-source Chinese/English input method for macOS that picks candidates by the text before the
> caret, running on your own Mac

Zhiyi (知意) is a Chinese/English input method. This repository is its **macOS version**. It needs **macOS 14 or
later and Apple silicon**; Intel Macs are not supported. The current version is **1.9.6**
([release notes](docs/release-notes/1.9.6.en-US.md)), matching Windows 1.9.6.

## Installing

1. Download the `.pkg` from the [GitHub releases](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest) and open it.
2. macOS blocks it: the released application has **no Apple developer signature and is not notarized**, it is only
   signed with the project's own fixed certificate. If you trust where it came from, click "Open Anyway" in
   System Settings > Privacy & Security.
3. Log out when the installer asks, and log in again.
4. In System Settings > Keyboard > Text Input > Edit…, click "+", choose "Chinese, Simplified" and add "Zhiyi".
   Traditional Chinese is typed in Zhiyi too; there is nothing else to add.

The full steps, upgrading, the microphone permission and uninstalling are in
[Zhiyi IME for macOS](docs/macos/README.en.md). Only install a package from a source you trust, or
[build it yourself](docs/macos/build.md) (Chinese). **macOS 14, 15 and 26 have not been verified on real systems.**

## Features

**Typing**

- **Simplified Chinese**: full pinyin (initials and mixed input work too: `zgr` → 中国人, `wsyige` → 我是一个),
  shuangpin (Microsoft, Xiaohe, Ziranma, Sogou, Smart ABC, Shoudao, or [a scheme of your own](docs/schemes.md)) and
  Wubi 86. There is fuzzy pinyin, and English words can be typed straight into a pinyin sentence.
- **Traditional Chinese**: a native Traditional dictionary with Taiwan, Hong Kong or standard character forms. Pinyin,
  shuangpin, [Zhuyin](docs/zhuyin.md), [Jyutping](docs/jyutping.md), Wubi 86, Cangjie 5, Cangjie 3, Quick and Array 30.
- **English**: word completion and spelling correction, or letters only. While typing Chinese, hold Shift for the first letter to
  type one English word. In shuangpin, Shift+U and Shift+V open U and V mode; to type `U`, `V` or a word such as `Video`
  there, press Return to keep the letters exactly as typed. In Wubi 86 they type English: for U and V mode press the
  temporary-pinyin key (`` ` `` by default), then `u` or `v`.
- **[Shape-code tables](docs/shape-tables.md)**: import your own table (Rime, `.cin`, fcitx, ibus-table, Yong, Jidian,
  plain text). Each has its own settings, and words can be made automatically or by hand. With [sentence input](docs/shape-tables.md#整句输入)
  on, Simplified Wubi 86 takes several codes in a row and commits them together.
- **Switching**: tapping Shift cycles through the ticked languages, Control + ; through the ticked input methods of the
  language in use; both keys can be changed. Every input method has its own settings. The language and input method can be
  shared by all applications or [remembered per app](docs/settings-guide.md#切换).

**Candidates**

- **Recommendations by context**: a small model on your Mac reads the text before the caret, puts the best word first
  (or second, if you prefer) and writes whole sentences for long pinyin.
- **[Next words](docs/next-words.md)**: after a word, the likely next ones are listed.
- **[Order and correction](docs/candidate-ordering.md)**: words you use move up, and long words of your own appear when half typed; with one wrong
  key in pinyin, shuangpin, Zhuyin or Jyutping you still get the right word (`yinweo` → 因为); words with Latin letters are typed as pinyin (`upan` → U盘,
  `bzhan` → B站).
- **[Auxiliary codes](docs/aux-code.en.md)** (off by default): when many characters share a sound, a few letters for the
  parts, Wubi code or strokes pick one out. They work inside a sentence too, and you can go back and correct a single
  character.
- **Locking what is right**: with the "Tab key" set to "Lock the characters so far", Tab fixes the highlighted candidate
  without committing it, and you type on.

**More**

- **[Learning mode](docs/learning-mode.md)**: candidates show their meaning in another language; a translation model on
  your Mac can translate whole sentences, or everything, without language packs.
- **[Voice input](docs/voice-input.md)** (off by default): recognised on your Mac, with models downloaded in Settings.
  After you record a voice sample it can take only your own voice.
- Typing 下周二 (next Tuesday) offers the date; [date and expression templates](docs/custom-phrases.md#日期模板) give several forms
  for one code; [word alternatives](docs/custom-phrases.md#跟词候选) put texts of yours after a word, each to be picked on its own.
- **[Custom phrases](docs/custom-phrases.md)**, **[word lists](docs/user-dictionary.md)**,
  **[custom punctuation](docs/punctuation.md)**, **[U and V modes](docs/uv-mode.md)** for sums, dates, symbols and more, and
  `/` for the symbol and emoji menu.
- **[Skins](docs/skins.en.md)**: change the colours, fonts and pictures of the candidate box, with the same skin
  packages as on Windows.
- **[Model plugins](docs/model-plugins.en.md)** (none used by default): use your own model, such as DeepSeek or Ollama, for word
  choice, sentences, next words, translation, voice and the features of the advanced model. A plugin is a program you install; it receives what you type, the text before the caret or your
  recordings and is not sandboxed, so only install ones you trust.
- **[Advanced model](docs/settings-guide.md#高级模型)** (off by default; the guide is in Chinese): turned on on the
  Playground page, in two sizes, 0.5B and 1.7B, downloaded when first needed and run on your Mac. Type pinyin, English and numbers in one line and turn it into a sentence, correct
  text, get better word choice and next words, and write down names, your work and the like for it to use.
- **[Let AI change settings](docs/settings-mcp.en.md)** (off by default): once turned on on the Advanced page, an AI app that supports MCP can see and change
  Zhiyi's settings; you choose the methods it may use.
- **Backup**: export settings, lexicon, learning records, schemes, tables, skins and the voice sample to one file (not
  encrypted) and import it on another computer.
- **Profile**: a typing heatmap, characters typed and streaks; only numbers per day are kept, and it can be turned off.
- Settings in Simplified Chinese, Traditional Chinese and English. How to use each page is in the
  [Settings guide](docs/settings-guide.md) (Chinese).

The pages on schemes, Zhuyin, Jyutping, tables, next words, candidate order, learning mode, voice input, phrases, word
lists, punctuation and U / V modes are in Chinese.

## Privacy

Typing, recommendations, translation, speech recognition and the advanced model all run on your Mac; the input method itself uploads
nothing you type. The settings program goes online to check for updates and download models; the automatic check can be
turned off. The user experience program is off by default, and its records stay on your Mac. Model plugins you choose
and AI apps you connect may go online. See the [privacy notes](docs/privacy.en.md).

## User group

There is a QQ group (in Chinese), number **477643111**: scan the code or search for the number in QQ.

<img src="docs/media/qq-group.png" alt="QR code of the Zhiyi QQ group, number 477643111" width="240">

## Documents

- [Zhiyi IME for macOS](docs/macos/README.en.md): installing, keys, the Settings pages, uninstalling, where the data is, and
  the [differences from Windows](docs/macos/README.en.md#differences-from-windows)
- In Chinese: [building from source](docs/macos/build.md) · [building and releasing](docs/macos/release.md) ·
  [licence inventory](docs/macos/licenses.md)

## Relation to the Windows version

The Windows version is at [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime) and is the reference. This
repository carries the engine and dictionary data both versions share, and the few Windows settings program sources
that the macOS tests compare with; the shared code keeps its `#ifdef _WIN32` branches. The Windows text service,
candidate window and installer are not here.

**Paths such as `ui/src/…`, `tsf/src/…` or `settings/editor_*_panel.cc` in comments and documents name files of the
Windows repository.**

## Licence

Zhiyi IME is licensed under [GPL-3.0-only](LICENSE); the macOS version is a modified version of the Windows
version, and [NOTICE](NOTICE) says what was changed. The models Zhiyi trained itself, the word n-gram, the
voice models, the llama.cpp runtime and the other third-party components each have their own licences; the
full notices are in [NOTICE](NOTICE), [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) and the
[licence inventory](docs/macos/licenses.md).

## Credits

Zhiyi IME is a modified version of [CxxIME](https://github.com/deanxyuan/cxx-ime) (Apache License 2.0); the
Chinese pinyin dictionary and English word list come from [rime-ice](https://github.com/iDvel/rime-ice)
(GPL-3.0). Model inference uses [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT); offline
translation and the advanced model use [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT). Zhiyi trained the
advanced model further from [Qwen2.5-0.5B](https://huggingface.co/Qwen/Qwen2.5-0.5B) and
[Qwen3-1.7B-Base](https://huggingface.co/Qwen/Qwen3-1.7B-Base) (Apache-2.0). "Type only what I say" uses
[Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization) (OpenMDW-1.1). The word n-gram of Jyutping was made
from the Cantonese web pages of [FineWeb-2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2) (ODC-By 1.0) and the word
frequencies of rime-cantonese, and is released under [CC BY 4.0](data/licenses/CC-BY-4.0.txt). The sources and licences of the
models and training data behind recommendation, offline translation and voice recognition are in the notices
listed above; the models Zhiyi trained are on [Hugging Face](https://huggingface.co/zhiyi-ime) and in [zhiyi_models](https://github.com/dd1000001000/zhiyi_models) and
the language-pack word lists of learning mode in [zhiyi-glossary](https://github.com/dd1000001000/zhiyi-glossary).
The Traditional Chinese data comes from [OpenCC](https://github.com/BYVoid/OpenCC),
[rime-luna-pinyin](https://github.com/rime/rime-luna-pinyin), [libchewing-data](https://github.com/chewing/libchewing-data),
[rime-cantonese](https://github.com/rime/rime-cantonese) (CC BY 4.0), [words.hk](https://words.hk),
[rime-cangjie](https://github.com/rime/rime-cangjie), [ibus-table-chinese](https://github.com/mike-fabian/ibus-table-chinese)
and [rime-array](https://github.com/rime/rime-array); their licences are in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt).
The rules of shuangpin aux codes and the gather key follow [Wanxiang Pinyin](https://github.com/amzxyz/rime-wanxiang) and the
Shuishan and Qingjian input methods (none of their code is used).
The word lists that split mixed typing into words come from [jieba](https://github.com/fxsjy/jieba) and
[jieba-tw](https://github.com/APCLab/jieba-tw) (MIT), the Cantonese words from rime-cantonese.

Thanks to the people who contributed code to the macOS version:

- [@ZSGe](https://github.com/ZSGe): fixed the candidate box vanishing while typing pinyin in QQ and other Electron
  programs ([#2](https://github.com/dd1000001000/zhiyi_ime_mac/pull/2), 1.8.3)

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=dd1000001000/zhiyi_ime_mac&type=Date)](https://www.star-history.com/#dd1000001000/zhiyi_ime_mac&Date)
