# 知意输入法 macOS 版（Zhiyi IME for macOS）

[English](README_EN.md) | **中文**

[![macOS 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime_mac?label=macOS&logo=apple)](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)
[![Windows 版本](https://img.shields.io/github/v/release/dd1000001000/zhiyi_ime?label=Windows&logo=windows)](https://github.com/dd1000001000/zhiyi_ime)
[![Linux](https://img.shields.io/badge/Linux-社区移植版-FCC624?logo=linux&logoColor=black)](https://github.com/xinwf/zhiyi-ime-linux)
[![下载量](https://img.shields.io/github/downloads/dd1000001000/zhiyi_ime_mac/total?label=downloads)](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
[![Stars](https://img.shields.io/github/stars/dd1000001000/zhiyi_ime_mac?style=flat)](https://github.com/dd1000001000/zhiyi_ime_mac/stargazers)
[![License](https://img.shields.io/github/license/dd1000001000/zhiyi_ime_mac)](LICENSE)
[![官网](https://img.shields.io/badge/%E5%AE%98%E7%BD%91-dd1000001000.github.io%2Fzhiyi__ime-blue)](https://dd1000001000.github.io/zhiyi_ime/)
[![Models](https://img.shields.io/badge/Models-Hugging_Face-6E40C9?logo=huggingface)](https://huggingface.co/zhiyi-ime)

**[⬇ 下载最新版](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest)** · Windows 版在 [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime) · Linux 版见 [@xinwf](https://github.com/xinwf) 移植并维护的 [zhiyi-ime-linux](https://github.com/xinwf/zhiyi-ime-linux)（社区移植版，支持 Fcitx 4 / 5）

**关于 Linux 版**：它是第三方的社区移植，由原作者独立开发、发布和维护，不是知意官方版本。我们没有审核或测试它的代码和安装包，不对其功能、安全性和使用后果作任何保证，也不承担责任；请自行判断后使用，问题请到[它的仓库](https://github.com/xinwf/zhiyi-ime-linux/issues)反馈。

> 根据光标前的文字推荐候选的 macOS 中英文输入法，开源，在本机运行

知意（Zhiyi）是一个中英文输入法。本仓库是它的 **macOS 版**，需要 **macOS 14 或更新的系统和 Apple 芯片**，不支持 Intel Mac。
当前版本 **1.9.6**（[版本说明](docs/release-notes/1.9.6.zh-CN.md)），功能对应 Windows 版 1.9.6。

## 安装

1. 从 [GitHub Release](https://github.com/dd1000001000/zhiyi_ime_mac/releases/latest) 下载 `.pkg` 并打开。
2. macOS 会拦住它：发布的应用**没有 Apple 开发者签名，也没有公证**，只用项目自己的固定证书签名。确认来源可信后，到
   “系统设置 > 隐私与安全性”里点“仍要打开”。
3. 装完按提示注销，重新登录。
4. 在“系统设置 > 键盘 > 文字输入 > 编辑…”里点“+”，选“简体中文”，添加“知意”。繁体中文也在“知意”里打，不用另外添加。

详细步骤、升级、麦克风权限和卸载见 [macOS 版说明](docs/macos/README.md)。只安装你信任来源的安装包，也可以[从源码构建](docs/macos/build.md)。
**macOS 14、15 和 26 还没有在真实系统上验证过。**

## 功能

**输入**

- **简体中文**：全拼（也认简拼和混拼：`zgr` → 中国人，`wsyige` → 我是一个）、双拼（微软、小鹤、自然码、搜狗、智能ABC、首道，也可以导入
  [自己的方案](docs/schemes.md)）、五笔 86。有模糊音，拼音整句里可以直接夹英文单词。
- **繁体中文**：原生繁体词库，字形可选台湾、香港或通用。有拼音、双拼、[注音](docs/zhuyin.md)、[粤拼](docs/jyutping.md)、五笔 86、
  倉頡五代、倉頡三代、速成和行列 30。
- **英文**：单词补全和拼写纠错，也可以设成只打字母。打中文时按住 Shift 打一个字母，就能直接打一个英文单词。双拼里 Shift+U、Shift+V 打开 U 模式和 V 模式，要打 `U`、`V` 或 `Video` 这样的词，按回车原样上屏；
  五笔 86 里它们打英文，要用这两个模式，先按临时拼音引导键（默认 `` ` ``）再打 `u` 或 `v`。
- **[形码码表](docs/shape-tables.md)**：导入自己的码表（Rime、`.cin`、fcitx、ibus-table、小小、极点、纯文本），每张表各有设置，可以自动或手动造词。简体五笔 86 可以打开[整句输入](docs/shape-tables.md#整句输入)，连打几组编码再一起上屏。
- **切换**：轻按 Shift 在勾选的语言之间轮换，Control + ; 在这种语言勾选的输入方式之间轮换，两个键都可以改。每种输入方式各有一份设置。语言和输入方式可以所有软件共用，也可以[按软件记忆](docs/settings-guide.md#切换)。

**候选**

- **按上文推荐**：本机的小模型读取光标前的文字，把最合适的词排在第一位（也可以放第二位），打长拼音时写出整句。
- **[联想](docs/next-words.md)**：打完一个词后，列出接下来可能打的词。
- **[排序和纠错](docs/candidate-ordering.md)**：常用的词自动往前排，你自己的长词打到一半就出来；拼音、双拼、注音和粤拼打错一个键也能出对的词（`yinweo` → 因为）；`upan` → U盘、
  `bzhan` → B站 这类带字母的词直接用拼音打。
- **[辅助码](docs/aux-code.md)**（默认关）：同音字多时，再打几个部件、五笔或笔画的字母选出那个字。句子中间的字也能用，打完还能回头只改一个字。
- **锁定前面的字**：把“Tab 键”改成“锁定前面的字”后，按 Tab 先定下高亮的候选、不上屏，接着打后面的。

**更多**

- **[学习模式](docs/learning-mode.md)**：候选旁边显示外语意思，可以用本机的翻译模型翻译整句，也可以不用语言包、全部交给模型。
- **[语音输入](docs/voice-input.md)**（默认关）：在本机识别，模型在设置里下载。录一段声音样本后，可以只输入你自己的声音。
- 打“下周二”直接出日期，[日期和表达式模板](docs/custom-phrases.md#日期模板)一个编码给出几种写法，[跟词](docs/custom-phrases.md#跟词候选)让一个词后面带上能单独选的内容。
- **[快捷短语](docs/custom-phrases.md)**、**[自定义词表](docs/user-dictionary.md)**、**[自定义标点](docs/punctuation.md)**，
  算式、日期、符号等用 **[U 模式和 V 模式](docs/uv-mode.md)**，按 `/` 打开符号和 emoji 菜单。
- **[皮肤](docs/skins.md)**：换候选框的颜色、字体和图片，和 Windows 版用同一种皮肤包。
- **[模型插件](docs/model-plugins.md)**（默认不用）：选词、组句、联想、翻译、语音和高级模型的各项功能都可以换成你自己的模型，
  例如 DeepSeek、Ollama。插件是你自己装的程序，会收到你打的字、光标前的文字或录音，
  不在沙盒里运行，只装你信任的。
- **[高级模型](docs/settings-guide.md#高级模型)**（默认关）：在“实验室”页打开，有 0.5B 和 1.7B 两种大小，用到时才下载，在本机运行。拼音、英文、数字混着打再转成整句，改错别字，
  更准的选词和联想，还可以记下名字、工作这类内容让它参考。
- **[让 AI 调设置](docs/settings-mcp.md)**（默认关）：在“高级”页打开后，支持 MCP 的 AI 软件可以查看和修改知意的设置，能用哪些方法由你选。
- **备份**：设置、词库、学习记录、方案、码表、皮肤和声音样本导出成一个文件（没有加密），在另一台电脑上导入。
- **个人主页**：打字热力图、打字数和连续天数，只按天记数字，可以关掉。
- 设置程序有简体中文、繁體中文和英文界面。各页的用法见[设置说明](docs/settings-guide.md)。

## 隐私

打字、推荐、翻译、语音识别和高级模型都在本机进行；输入法自己不上传你打的内容。设置程序会联网检查更新和下载模型，自动检查可以关掉。
用户体验改进计划默认关闭，打开后记录也只存在本机。你选用的模型插件和连上的 AI 软件可能联网。详见[隐私说明](docs/privacy.md)。

## 交流群

QQ 群“知意输入法交流群”，群号 **477643111**，扫码或搜索群号加入。

<img src="docs/media/qq-group.png" alt="知意输入法交流群的二维码，群号 477643111" width="240">

## 文档

- [macOS 版说明](docs/macos/README.md)：安装、按键、设置程序各页、卸载、数据位置，以及[与 Windows 版的差别](docs/macos/README.md#与-windows-版的差别)
- [从源码构建](docs/macos/build.md) · [构建与发布](docs/macos/release.md) · [许可证清单](docs/macos/licenses.md)

## 与 Windows 版的关系

Windows 版在 [dd1000001000/zhiyi_ime](https://github.com/dd1000001000/zhiyi_ime)，是参照版本。本仓库带着两个版本共用的引擎、词库数据，
以及 macOS 版的测试要对照的几份 Windows 设置程序源码；共用代码里保留了 `#ifdef _WIN32` 分支。Windows 版的输入法组件、候选窗口和安装程序不在这里。

**注释和文档里的 `ui/src/…`、`tsf/src/…`、`settings/editor_*_panel.cc` 这类路径，指的是 Windows 仓库里的文件。**

## 许可证

知意输入法按 [GPL-3.0-only](LICENSE) 发布，macOS 版是 Windows 版的修改版，修改说明见 [NOTICE](NOTICE)。
知意自己训练的模型、词语 n-gram，以及语音模型、llama.cpp 运行库等第三方组件各有各的许可，
完整声明见 [NOTICE](NOTICE)、[THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt) 和 [许可证清单](docs/macos/licenses.md)。

## 致谢

知意输入法基于 [CxxIME](https://github.com/deanxyuan/cxx-ime) 修改而来（Apache License 2.0），中文拼音词库和英文词表来自
[rime-ice（雾凇拼音）](https://github.com/iDvel/rime-ice)（GPL-3.0）。模型推理用 [ONNX Runtime](https://github.com/microsoft/onnxruntime)（MIT），
离线翻译和高级模型用 [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT）；高级模型由知意在
[Qwen2.5-0.5B](https://huggingface.co/Qwen/Qwen2.5-0.5B) 和 [Qwen3-1.7B-Base](https://huggingface.co/Qwen/Qwen3-1.7B-Base)（Apache-2.0）上微调。
“只输入我自己说的话”用 [Nemotron 3 Diarization](https://huggingface.co/nvidia/Nemotron-3-Diarization)（OpenMDW-1.1）；粤拼的词语 n-gram 用 [FineWeb-2](https://huggingface.co/datasets/HuggingFaceFW/fineweb-2)（ODC-By 1.0）的粤语网页和 rime-cantonese 的词频做成，按 [CC BY 4.0](data/licenses/CC-BY-4.0.txt) 发布。上文推荐、离线翻译和语音识别用到的模型与训练数据，
它们的来源和许可见上面列出的各份声明；知意自己训练的模型见 [Hugging Face](https://huggingface.co/zhiyi-ime) 和 [zhiyi_models](https://github.com/dd1000001000/zhiyi_models)，
学习模式的语言包词表在 [zhiyi-glossary](https://github.com/dd1000001000/zhiyi-glossary)。
繁体中文的数据来自 [OpenCC](https://github.com/BYVoid/OpenCC)、[rime-luna-pinyin](https://github.com/rime/rime-luna-pinyin)、
[libchewing-data](https://github.com/chewing/libchewing-data)、[rime-cantonese](https://github.com/rime/rime-cantonese)（CC BY 4.0）、
[words.hk](https://words.hk)、[rime-cangjie](https://github.com/rime/rime-cangjie)、[ibus-table-chinese](https://github.com/mike-fabian/ibus-table-chinese)
和 [rime-array](https://github.com/rime/rime-array)，各自的许可见 [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)。
双拼三码辅助码和聚拢键的规则参考了 [万象拼音](https://github.com/amzxyz/rime-wanxiang)、水杉输入法和青简输入法（没有使用它们的代码）。
混输分词用的词表来自 [jieba](https://github.com/fxsjy/jieba) 和 [jieba-tw](https://github.com/APCLab/jieba-tw)（MIT），粤语词来自 rime-cantonese。

感谢为 macOS 版贡献代码的朋友：

- [@ZSGe](https://github.com/ZSGe)：修复 QQ 等 Electron 程序里打拼音时候选框自己消失的问题（[#2](https://github.com/dd1000001000/zhiyi_ime_mac/pull/2)，1.8.3）

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=dd1000001000/zhiyi_ime_mac&type=Date)](https://www.star-history.com/#dd1000001000/zhiyi_ime_mac&Date)
