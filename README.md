# 知意输入法 macOS 版（Zhiyi IME for macOS）

[English](README_EN.md) | **中文**

[![macOS 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime_mac?label=macOS&logo=apple)](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)
[![Windows 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime?label=Windows&logo=windows)](https://github.com/dd1000001000/zhiyi_ime)
[![下载量](https://img.shields.io/github/downloads/dd1000001000/zhiyi_ime_mac/total?label=downloads)](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
[![Stars](https://img.shields.io/github/stars/dd1000001000/zhiyi_ime_mac?style=flat)](https://github.com/dd1000001000/zhiyi_ime_mac/stargazers)
[![License](https://img.shields.io/github/license/dd1000001000/zhiyi_ime_mac)](LICENSE)
[![官网](https://img.shields.io/badge/%E5%AE%98%E7%BD%91-dd1000001000.github.io%2Fzhiyi__ime-blue)](https://dd1000001000.github.io/zhiyi_ime/)

**[⬇ 下载最新版](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)** · Windows 版在 [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime)

> 轻量 · 开源 · 懂上文 —— 根据光标前的文字推荐候选的 macOS 中英文输入法

知意（Zhiyi）是一个中英文输入法。本仓库是它的 **macOS 版**，面向 **macOS 14 及更新、Apple 芯片（arm64）** 的 Mac，
不支持 Intel Mac。当前版本 **1.9.1**（[版本说明](docs/release-notes/1.9.1.zh-CN.md)），功能对应 Windows 版 1.9.1；1.8.0 是 macOS 版第一个不带 beta 的版本。

## 当前状态

- 首次安装和启用、不注销就添加输入法、打字、联想、翻页、菜单栏按钮、在设置里下载翻译模型和语音模型、候选和整句翻译、
  真实麦克风语音输入，以及在浏览器、终端、微信和密码框里输入，已经在 Apple 芯片的 Mac 上试过。
- **macOS 14、15 和 26 还没有在真实系统上验证过**；卸载和从 1.7.4 beta 升级也还没有试过。各页写着“未验证”的地方都没有试过。
- 1.8.0 新增的皮肤、辅助码、导入方案和模型插件，1.9.0 新增的繁體中文（含“知意（繁体）”输入源）、注音、粵拼和形码码表，以及 1.9.1 新增的
  辅码码表导入和双拼直接辅助码，
  有自动化测试，但没有在装好的应用上逐项试过。
- 发布的应用**没有 Apple 开发者签名，也没有公证**，用项目自己的固定自签名证书签名；macOS 会拦住从网上下载的安装包。
  只安装你信任来源的安装包，或者自己从源码构建。

## 功能简介

装进安装包的功能取决于构建时给了哪些文件，没带的功能在设置里是灰的或没有内容，详见 [macOS 版说明](docs/macos/README.md)。

- **输入方式**：全拼（也认简拼和混拼：`zgr` → 中国人，`wsyige` → 我是一个）、五笔、双拼（微软、小鹤、自然码、搜狗、
  智能ABC、首道六种方案）和英文输入，模糊音，拼音整句里直接夹英文单词；常用的词自动往前排（自学习）。打字时按
  “输入方式切换”键（默认 Control + ;）在这种语言勾选的方式间循环
- **繁體中文**：原生繁體词库（台灣、香港、通用三种字形），输入方式有拼音、双拼、[注音](docs/zhuyin.md)
  （大千、倚天等六种键盘）、[粵拼](docs/jyutping.md)、五笔 86（繁體）、倉頡五代、倉頡三代、速成、行列 30，数据随安装包带着。
  在设置的“语言与输入”页勾选要用的语言，轻按 Shift 在勾选的语言之间轮换（只勾中文和英文时和以前一样）；
  也可以在系统里另外添加输入源“知意（繁体）”（在“繁体中文”下，默认不添加）
- **形码码表**：导入自己的码表（Rime `.dict.yaml`、`.cin`、fcitx、ibus-table、小小、极点、纯文本），每张表有自己的码长、
  选字键、顶字等设置，连着打单字会自动造词，也能手动加词，见[形码码表](docs/shape-tables.md)
- **每种输入方式各一份设置**：全拼、双拼、注音、粵拼、每张码表都有自己的面板，可以“从…复制”另一种的设置；
  “Shift+字母”可选开始打英文或直接打出大写字母
- **拼音纠错和字母词**：全拼里打错一个键时，候选里另给改对后的结果（`yinweo` → 因为），原样的候选一个不少；
  `upan` → U盘、`bzhan` → B站 这类带字母的词直接用拼音打，见[候选排序](docs/candidate-ordering.md)
- **英文词前后的空格和斜杠键**：开着“自动添加空格”时，中文里的英文词和挨着的汉字之间加一个空格（`我用 python 写代码`）；
  没在打字时按 `/` 打开符号菜单，也可以设成直接打出斜杠（`engine.slash_symbols`），见[设置说明](docs/settings-guide.md)
- **辅助码和方案包**：拼音打完后按引导键用部件、五笔或笔画的形码选字（默认关），双拼还可以不按引导键直接打辅码；
  双拼和辅助码方案可以导入自己的，辅助码也能直接导入 `字=码`、Rime `.dict.yaml`、CSV 等码表文件，
  见[辅助码](docs/aux-code.md)、[输入方案包](docs/schemes.md)
- **懂上文的推荐**（需要带上推荐模型）：一个在本机运行的小模型读取光标前的文字，把最可能的候选放在第一位
- **联想**：打完一个词后在光标处列出接下来可能打的词，见[联想](docs/next-words.md)
- **皮肤**：换候选框的颜色、字体和图片，和 Windows 版用同一种皮肤包，见[皮肤](docs/skins.md)
- **模型插件（默认关闭）**：选词、组句、联想、翻译、语音可以换成你自己装的程序。插件会收到你打的字和光标前的
  文字，不在沙盒里，只装你信任的，见[模型插件](docs/model-plugins.md)
- **学习模式（候选翻译）**：候选后面显示外语意思，翻译来自离线语言包，本机翻译模型另行下载，见[学习模式](docs/learning-mode.md)
- **语音输入**（需要带上语音识别程序，默认关闭）：在本机识别，模型在设置里下载，见[语音输入](docs/voice-input.md)
- **个人主页**：一年的打字热力图、打字数和连续天数，每个模型帮了多少忙；只按天记数字，存在本机，可在“隐私”页关掉，
  见[隐私说明](docs/privacy.md#macos-版)
- **快捷短语、U 模式和 V 模式、自定义标点（简体、繁體、English 各一张表）、自定义词表**：见[快捷短语](docs/custom-phrases.md)、
  [U 模式和 V 模式](docs/uv-mode.md)、[自定义标点](docs/punctuation.md)、[用户词库](docs/user-dictionary.md)
- **自由设置切换键**：语言轮换、输入方式、标点、全角 / 半角、语音键，见[设置说明](docs/settings-guide.md)
- **备份与迁移**：把设置、词库、学习记录，以及导入的方案、码表、皮肤和模型插件导出成一个文件，再导入
- **下载**：语言包和模型同时放在 GitHub 和魔搭社区（ModelScope），一边慢或连不上时换另一边
- **界面语言**：设置程序有简体中文、繁體中文和英文界面
- **隐私**：可选的用户体验改进计划，默认关闭，记录只保存在本机，详见[隐私说明](docs/privacy.md)

macOS 版与 Windows 版在按键、界面和功能上的差别（比如没有“开机启动”开关、语音识别只用 CPU）
列在 [macOS 版说明](docs/macos/README.md#与-windows-版的差别)。

## 构建、安装和卸载

- 系统要求、安装包里有什么、安装、添加输入法、设置程序各页、与 Windows 版的差别、麦克风权限、卸载：
  [macOS 版说明](docs/macos/README.md)（[English](docs/macos/README.en.md)）
- 从源码构建：[从源码构建](docs/macos/build.md)
- 构建与发布：[构建与发布](docs/macos/release.md)
- 许可证清单：[docs/macos/licenses.md](docs/macos/licenses.md)
- 发布版的安装包放在本仓库的 [GitHub Release](https://github.com/dd1000001000/zhiyi_ime_mac/releases)（标签 `mac-v<版本>`）

## 与 Windows 版的关系

知意的 Windows 版在另一个仓库 [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime)，它是参照版本。
本仓库带着两个版本共用的部分：引擎、词库数据，以及 macOS 版的奇偶性测试要读取的几份 Windows 设置程序源码。
Windows 版的程序本身（输入法组件、候选窗口、安装程序等）不在本仓库里。共用代码里保留了它的 `#ifdef _WIN32` 分支。

**本仓库的注释和文档里出现的 `ui/src/…`、`tsf/src/…` 这类路径，指的是 Windows 仓库里的文件，不在本仓库中。**
同样，`docs/` 里共用的功能说明里提到的 Windows 程序文件（如 `settings/editor_*_panel.cc`），也在 Windows 仓库里。

## 许可证

知意输入法按 [GPL-3.0-only](LICENSE) 发布，macOS 版是 Windows 版的修改版，修改说明见 [NOTICE](NOTICE)。
知意自己训练的模型、词语 n-gram，以及语音模型、llama.cpp 运行库等第三方组件各有各的许可，
完整声明见 [NOTICE](NOTICE)、[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) 和 [docs/macos/licenses.md](docs/macos/licenses.md)。

## 致谢

知意输入法基于 [CxxIME](https://github.com/deanxyuan/cxx-ime) 修改而来（Apache License 2.0），中文拼音词库和英文词表来自
[rime-ice（雾凇拼音）](https://github.com/iDvel/rime-ice)（GPL-3.0）。模型推理用 [ONNX Runtime](https://github.com/microsoft/onnxruntime)（MIT），
离线翻译用 [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT）。上文推荐、离线翻译和语音识别用到的模型与训练数据，
它们的来源和许可见上面列出的各份声明；知意自己训练的模型在 [zhiyi_models](https://github.com/dd1000001000/zhiyi_models)，
学习模式的语言包词表在 [zhiyi-glossary](https://github.com/dd1000001000/zhiyi-glossary)。
繁體中文的数据来自 [OpenCC](https://github.com/BYVoid/OpenCC)、[rime-luna-pinyin](https://github.com/rime/rime-luna-pinyin)、
[libchewing-data](https://github.com/chewing/libchewing-data)、[rime-cantonese](https://github.com/rime/rime-cantonese)（CC BY 4.0）、
[words.hk](https://words.hk)、[rime-cangjie](https://github.com/rime/rime-cangjie)、[ibus-table-chinese](https://github.com/mike-fabian/ibus-table-chinese)
和 [rime-array](https://github.com/rime/rime-array)，各自的许可见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。

感谢为 macOS 版贡献代码的朋友：

- [@ZSGe](https://github.com/ZSGe)：修复 QQ 等 Electron 程序里打拼音时候选框自己消失的问题（[#2](https://github.com/dd1000001000/zhiyi_ime_mac/pull/2)，1.8.3）

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=dd1000001000/zhiyi_ime_mac&type=Date)](https://www.star-history.com/#dd1000001000/zhiyi_ime_mac&Date)
