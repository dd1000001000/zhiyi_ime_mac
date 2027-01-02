# 许可证清单（macOS）

[返回 macOS 版说明](README.md)

macOS 安装包里和设置程序下载的第三方软件与数据：每一项是什么许可、许可文本在哪里，以及使用或转发时
应当知道的限制。许可全文和署名以 [LICENSE](../../LICENSE)、[NOTICE](../../NOTICE)、
[THIRD_PARTY_NOTICES.txt](../../THIRD_PARTY_NOTICES.txt) 和 `data/licenses/` 为准。本页**不是法律意见**。
上游许可大多照仓库里这些文件的说法写，没有逐个到上游核对；从上游取过原文的几项列在
[从上游取得的许可原文](#从上游取得的许可原文)。

下面“包内”指应用的 `Contents/Resources/licenses/`（开发版应用是 `ZhiyiDev.app`）。

## 打包脚本放进应用和安装器的东西

每个应用的包内都有（清单在 `mac/package/license_files.sh`）：

- 仓库根的 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.txt`；
- `data/licenses/` 的全部文件（没带翻译的应用里也有 `llama-server` 里几段代码的许可原文）；
- `darts-clone-LICENSE.txt`、`sqlite-PUBLIC-DOMAIN.txt`、`nlohmann-json-LICENSE.txt`。

带 ONNX Runtime、`llama-server`、语音识别程序的应用另有它们和相应模型、语言包的声明（见下面的表）。
`build_app.sh` 和 `make_pkg.sh` 都检查，缺一个就失败。`make_pkg.sh` 把上面这些通用文件，以及翻译、语言包、语音模型和繁體 n-gram 的
声明，与仓库里的来源逐字节比较；ONNX Runtime 和 llama.cpp 的声明在给了 `LAYA_ORT_DIR`、`ZHIYI_LLAMA_DIR` 时
与来源比较（`mac/release/build_release.sh` 给了），没给时只要求非空。

安装器的许可页显示 `LICENSE`（GPL-3.0）。结束页只在 `mac/package/product.env` 设了 `SOURCE_URL` 时写出源码地址；
正式版（release）渠道没有它时 `make_pkg.sh` 拒绝出包，开发版照常出包、不写源码地址。构建脚本不检查那个地址上
有没有对应的源码。

## 再分发安装包

知意输入法整体按 GPL-3.0-only 分发（其中来自 CxxIME 的文件保留 Apache-2.0 声明）。把安装包给别人时，GPL-3.0 要求：

1. 随包附 GPL-3.0 全文，保留版权声明和无担保声明（第 4 节）。
2. 提供与这个二进制**对应的完整源码**，包括构建和安装用的脚本（第 1、6 节）。常见做法是在提供安装包的同一处
   提供同一版本的源码（第 6 节 d 项），并在下载页写明。所用的提交必须是公开的，打包时用到的文件都要已经提交。
   `llama-server` 的补丁在 `scripts/llama_server_pos/`；`llama-server-ThirdPartyNotices.txt` 写的补丁地址是
   `zhiyi_ime_mac` 仓库。
3. 写明做过修改和日期（第 5 节 a 项）：`NOTICE` 写明这是知意输入法的修改版（macOS 移植，2026-12-05 起），以及
   它基于 CxxIME 所做的修改。
4. 不附加额外限制。

其他组件各自的许可和署名要求见下面各节。

## 应用里总是带着的

| 内容 | 许可 | 许可文本 |
|---|---|---|
| 知意输入法的程序（输入法、设置程序、命令行工具、`zhiyi-mcp`） | GPL-3.0-only | 包内 `LICENSE` |
| CxxIME（引擎等的基础） | Apache-2.0 | 包内 `Apache-2.0.txt`、`NOTICE` |
| darts-clone v0.32h（它的头文件由构建时的词典索引生成器使用，`tools/topn_index/index_writer.cc`；引擎里读取索引的代码按它的单元格式写成） | BSD 2-Clause | 包内 `darts-clone-LICENSE.txt` |
| JSON for Modern C++ 3.11.3（编译进程序） | MIT | 包内 `nlohmann-json-LICENSE.txt` |
| SQLite 3.45.0（源码在仓库里，列在链接清单中；现在的代码没有调用它，应用的可执行文件里没有它） | 公有领域 | 包内 `sqlite-PUBLIC-DOMAIN.txt` |
| miniz 3.1.2（编译进程序） | MIT | 包内 `miniz-MIT.txt` |
| 拼音词典、英文词表和字母词（来自 rime-ice；字母词取自它的 `others/cn_en.txt`，见 `data/pinyin_letter_words.tsv`） | GPL-3.0-only | 包内 `rime-ice-GPL-3.0.txt` |
| 五笔词典和符号分类（rime-wubi86-jidian 4.3） | Apache-2.0 | 包内 `Apache-2.0.txt` |
| 混输的英文词频 `mixed_english.tsv`（从 FineWeb-2、CSL、LCCC、WildChat-1M 数出来的次数，不含原文） | 各来源：ODC-By 1.0、Apache-2.0、MIT | 署名在包内 `THIRD_PARTY_NOTICES.txt` |
| 混输的分词词表 `words.zh-Hans.tsv`、`words.zh-Hant.tsv`（由 jieba、jieba-tw、rime-cantonese 和知意的拼音词库生成） | 整体 GPL-3.0-only；jieba、jieba-tw 为 MIT，rime-cantonese 为 CC BY 4.0 | 包内 `jieba-MIT.txt`、`CC-BY-4.0.txt`、`rime-ice-GPL-3.0.txt`，署名在 `THIRD_PARTY_NOTICES.txt` |
| 英文词频（wordfreq） | CC BY-SA 4.0 | 署名在包内 `THIRD_PARTY_NOTICES.txt` |
| U 模式笔画（rime-stroke） | LGPL-3.0 | 包内 `LGPL-3.0.txt` |
| U 模式拆字（漢語拆字字典，開放詞典網） | CC BY 3.0 | 包内 `chaizi-CC-BY-3.0.txt` |
| U 模式读音（pinyin-data） | MIT | 包内 `pinyin-data-MIT.txt` |
| 辅助码方案包（部件、五笔、笔画的形码数据，构建时由上面的拆字、笔画、读音数据和 rime-wubi86-jidian、rime-ice 生成） | 整包 GPL-3.0-only；其中各部分许可不变 | `Contents/Resources/data/auxcode/` 里每个包旁的 `<包名>.LICENSE.txt` |
| Unicode 17.0 数据和 CLDR 48 emoji 标注 | Unicode-3.0 | 包内 `THIRD_PARTY_NOTICES.txt` |

macOS 版另外只使用系统自带的框架。设置程序不含第三方代码。

词库的源数据以压缩数据库的形式在仓库 `data/` 里，运行时文件由仓库里的脚本生成。

## 按构建选项带上的

| 内容 | 许可 | 许可文本 |
|---|---|---|
| 推荐模型（`laya.feather.onnx`、`next_rows.json`、`tokenizer.json`、`unified_vocab.json`） | 知意训练的权重：Apache-2.0（`NOTICE`）；分词表是 mmBERT-small 词表的子集（上游标注 MIT） | 包内 `Apache-2.0.txt`；mmBERT 的 MIT 原文、上游和训练数据署名见包内 `THIRD_PARTY_NOTICES.txt` |
| 词 n-gram `zh.ngram` | LGPL-2.1-or-later（见下文“词 n-gram 的来源与许可”） | 包内 `LGPL-2.1.txt`；说明和署名见包内 `THIRD_PARTY_NOTICES.txt` |
| ONNX Runtime 1.24.4（`libonnxruntime.dylib`） | MIT | 包内 `onnxruntime-LICENSE.txt`、`onnxruntime-ThirdPartyNotices.txt`（取自下载的 NuGet 包） |
| `llama-server`（llama.cpp b11480 加知意的补丁，静态链接） | MIT；补丁同。其中的第三方代码见下 | 包内 `llama.cpp-LICENSE.txt`、`llama-server-ThirdPartyNotices.txt`，另有下一段列出的文件 |
| 中英、英中语言包 | GPL-3.0-only | 包内 `glossary-NOTICE.txt` 和 `rime-ice-GPL-3.0.txt`；文本词表在 github.com/dd1000001000/zhiyi-glossary（版本 2 对应提交 c878e01067d7bcfa85a8523c88f7e9b8afb81372） |
| 语音识别程序 `zhiyi-asr-worker` | 知意代码，GPL-3.0-only | 同上“知意输入法的程序” |
| 繁體拼音词库 `pinyin-hant.*`、地区用词权重（发布的包都带，下同；由 rime-ice、OpenCC、rime-luna-pinyin、libchewing-data、words.hk 和知意繁體 n-gram 生成） | 整体 GPL-3.0-only；各来源：OpenCC Apache-2.0、rime-luna-pinyin LGPL-3.0、libchewing-data LGPL-2.1-or-later、words.hk 公有领域 | 包内 `rime-ice-GPL-3.0.txt`、`Apache-2.0.txt`、`LGPL-3.0.txt`、`LGPL-2.1.txt`，署名在 `THIRD_PARTY_NOTICES.txt` |
| 注音字调表 `zhuyin-tones.bin`（由 libchewing-data 生成） | LGPL-2.1-or-later | 包内 `LGPL-2.1.txt` |
| 粵拼词库 `jyutping.*`、`yue_colloquial.txt`（由 rime-cantonese、words.hk 生成；rime-cantonese 的地名文件是 ODbL，不用、不带） | CC BY 4.0（rime-cantonese） | 包内 `CC-BY-4.0.txt`，署名在 `THIRD_PARTY_NOTICES.txt` |
| OpenCC 转换表 `opencc/` | Apache-2.0 | 包内 `Apache-2.0.txt` |
| 五笔 86（繁體）`wubi86-hant.*`（由 rime-wubi86-jidian 和繁體拼音词库生成） | GPL-3.0-only | 包内 `rime-ice-GPL-3.0.txt`、`Apache-2.0.txt` |
| 倉頡五代（rime-cangjie）、倉頡三代和速成（ibus-table-chinese）、行列 30（rime-array） | 倉頡五代按 GPL-3.0 分发；倉頡三代、速成“可自由再分发”；行列 30 为 GPL-3.0 加行列输入法公共许可 | 包内 `rime-ice-GPL-3.0.txt`、`Array-Input-Method-Public-License.txt`，详情在 `THIRD_PARTY_NOTICES.txt` |
| 繁體词 n-gram `zh-Hant.ngram`（和推荐模型一起带） | Apache-2.0 | 包内 `Apache-2.0.txt`、`ngram-hant-NOTICE.txt`（含 jieba 的 MIT 许可），说明在 `THIRD_PARTY_NOTICES.txt` |
| 粵语词 n-gram `zh-yue.ngram`（粵拼用，和推荐模型一起带；由 FineWeb-2 粵语网页的计数、粵拼词库的权重和繁體 n-gram 合成，不含原文） | CC BY 4.0；网页计数的来源 FineWeb-2 为 ODC-By 1.0 | 包内 `CC-BY-4.0.txt`，来源和署名在 `THIRD_PARTY_NOTICES.txt` |

推荐模型现在是 zhen-feather-1225（1.9.5 起）。来历、训练数据和各版本的署名在 `THIRD_PARTY_NOTICES.txt` 的
“Laya decision model”一节，要点是：

- 这一系列模型登记的上游是 Laya（`convaiinnovations/laya`，Apache-2.0）；1121 起是知意自己的较小模型。
- 训练中用过 Qwen 系列模型（Apache-2.0）打分和出词，不含它们的权重。
- 训练文本来自 FineWeb-2、FineWeb（ODC-By 1.0）、LCCC（MIT，另见下文）、CSL（Apache-2.0）、SODA（CC BY 4.0）等，早期版本还用过 C4、SkyPile-150B、Tatoeba 和粤语维基百科。
- 读音和候选用过 pypinyin、OpenCC、rime-cantonese、rime-essay、rime-array 和 OpenVanilla 的大易码表等，它们只用来生成训练数据，
  不在模型里；大易码表不随应用分发。

与它有关、使用者应当知道的两点：

- mmBERT-small 的模型卡写明它的分词器是 Gemma 2 的分词器，包内的 `tokenizer.json` 是其词表的 32k 子集。Google 以
  “Gemma Terms of Use”（https://ai.google.dev/gemma/terms ）发布 Gemma；mmBERT 标注 MIT。
- `THIRD_PARTY_NOTICES.txt` 记载推荐模型和翻译模型的训练文本用过 LCCC。LCCC 的数据集标注 MIT，它的作者另外声明数据集仅限
  科研用途（见 https://github.com/thu-coai/CDial-GPT 的中文声明）。

`llama-server-ThirdPartyNotices.txt` 由 `mac/package/translation_files.py` 从所用的 llama.cpp 源码里摘出：
cpp-httplib、JSON for Modern C++（及其中的代码）、miniaudio、stb_image、subprocess.h、xxHash、SHA-1、SHA-256、
rotate-bits、base64、llamafile sgemm、YaRN、ggllm.cpp 分词代码。脚本只能发现带许可文件或脚本里列出的内容；
源文件里只写了“改编自”而没有许可文本的代码不会被发现。

下面按 b11480 在 macOS 上编译到的源文件和头文件（含内嵌的 Metal 着色器源码）里的来源注释整理，列出注明移植、改编、
抄自或基于别处代码的，以及需要署名的几处。没有写来源注释的代码不在其中；只写“参考”的地方见下文。
换 llama.cpp 版本时要重新查。补上的许可原文在 `data/licenses/`，随每个应用进包内：

| 代码（在 llama.cpp 里的位置） | 许可 | 包内文件 |
|---|---|---|
| 图像缩放，改编自 Pillow（`tools/mtmd/mtmd-image.cpp`） | MIT-CMU | `Pillow-MIT-CMU.txt` |
| 指数函数，改编自 Arm Optimized Routines（`ggml/src/ggml-cpu/vec.h`） | MIT 或 Apache-2.0 WITH LLVM-exception | `arm-optimized-routines-LICENSE.txt` |
| 半精度浮点转换，源码注明参照 FP16（`ggml/src/ggml-impl.h`） | MIT | `FP16-MIT.txt` |
| 音频处理，部分抄自 whisper.cpp（`tools/mtmd/mtmd-audio.cpp`） | MIT | `whisper.cpp-MIT.txt` |
| 分词代码，改编自 ggllm.cpp（上面的清单只摘到源码里的一行说明） | MIT | `ggllm.cpp-MIT.txt` |
| YaRN（上面的清单只摘到源码里的版权行） | MIT | `yarn-MIT.txt` |
| 对话模板引擎 `common/jinja`，llama.cpp 说明最初受 huggingface.js 的 Jinja 包启发，解析器和词法部分与之对应 | MIT | `HuggingFace-jinja-MIT.txt` |
| DeepSeek-V4-Flash-Vision 的图像预处理，源码注明移植自 DeepSeek 模型仓库的 `inference/image_processor.py`（`tools/mtmd/mtmd-image.cpp`，图像块排布在 `tools/mtmd/clip.cpp`） | MIT | `DeepSeek-MIT.txt` |

下面两项的上游是 Apache-2.0（原文就是包内的 `Apache-2.0.txt`，上游仓库没有 `NOTICE` 文件），版权行照上游文件写在
`THIRD_PARTY_NOTICES.txt`：

| 代码（在 llama.cpp 里的位置） | 上游和取版权行时的版本 |
|---|---|
| 几个图像处理器的尺寸计算：Idefics3、LFM2-VL、Muse Glimmer、Qwen2-VL 的 `smart_resize`（`tools/mtmd/mtmd-image.cpp`、`mtmd-image.h`） | github.com/huggingface/transformers：Idefics3、Qwen2-VL 取自 v5.0.0 `08810b1e278938278c50153ee1edfd7a20a759da`，LFM2-VL 取自 v5.1.0 `3fa4da70f5d1da3ab1a8304bd2339eab7004b157`，Muse Glimmer 取自 `61a74f023997861252da227d113bb57c18e03067` |
| Unigram 分词的 Viterbi，源码注明基于 SentencePiece 的算法（`src/llama-vocab.cpp`） | github.com/google/sentencepiece `217415c88106ccff2974c9100883cc9f74f6d9d9`（`src/unigram_model.cc`） |

`src/llama-sampler.cpp` 里另有一段注明改编自一份公有领域的 Z 算法实现，不需要署名。

`src/unicode-data.cpp` 的字符表由 Unicode 字符数据库生成，Unicode-3.0 原文在包内 `THIRD_PARTY_NOTICES.txt`。
源码里另外两处借用注明只在别的处理器上编译，不在 Apple 芯片版里：OpenVINO 的 SVE 函数（`vec.h`）和 xxHash 里来自
HighwayHash 的 VSX / AVX2 代码。

使用者应当知道的两点：

- `src/llama-sampler.cpp` 注明 DRY 采样的一部分移植自 KoboldCpp（原作者 pi6am）。KoboldCpp 仓库的 `LICENSE.md` 是
  AGPL-3.0，但 pi6am 已公开许可把他的 DRY 实现按 MIT 并入 llama.cpp（2024-10-18，
  https://github.com/ggml-org/llama.cpp/pull/9702#discussion_r1805786189 ；合并提交
  `ff252ea48e90e6552010fd74584334fb41bdd387`）。
- llama.cpp 里另有很多地方只在注释里指向参考实现（ref、see、implementation of、“和某某一致”等），例如 Hugging Face
  Transformers 的模型代码、OpenAI Whisper 的 `audio.py`、LLaVA-UHD 的切片逻辑（`tools/mtmd/mtmd-image.h`）、多个模型
  仓库的预处理代码、PyTorch、segment-anything、mamba、CompVis stable-diffusion。这些地方没有逐行与所指代码比对，
  所指项目的许可没有为它们另外附上。

ONNX Runtime 的 `ThirdPartyNotices.txt` 列出了它静态带入的多个组件。知意原样附上这个文件，没有逐项核对它是否
齐全、各组件的要求是什么。其中的 Eigen 是 MPL-2.0，`THIRD_PARTY_NOTICES.txt` 写明了它的源码在哪里取（ONNX Runtime
v1.24.4 的 `cmake/deps.txt` 指定的提交）。`cmake/deps.txt` 里的 FP16、FXdiv、psimd、pthreadpool 在
`ThirdPartyNotices.txt` 里没有提到；它们是否编进了这个动态库没有确定。

## 从上游取得的许可原文

下面的文件是各自上游仓库在所列提交上的 `LICENSE` 原样内容：

| 仓库内文件 | 上游和提交 |
|---|---|
| `data/licenses/Pillow-MIT-CMU.txt` | github.com/python-pillow/Pillow `665de8225ff98cd0702f2bd061dc376480bda8cc` |
| `data/licenses/arm-optimized-routines-LICENSE.txt` | github.com/ARM-software/optimized-routines `a90ee072f3c40d073bd6e6969771db165be01272` |
| `data/licenses/FP16-MIT.txt` | github.com/Maratyszcza/FP16 `782eea126dc5c755827be751a099eb01826175cf` |
| `data/licenses/whisper.cpp-MIT.txt` | github.com/ggml-org/whisper.cpp `45acbbae461c975622bdb6093176b6ddabd1b9ff` |
| `data/licenses/ggllm.cpp-MIT.txt` | github.com/cmp-nct/ggllm.cpp `0dc65eb735f90f82143ead9dedb66e73fa25d114` |
| `data/licenses/yarn-MIT.txt` | github.com/jquesnelle/yarn `995db5b575e75230b3384d658f8b944c9662f775` |
| `data/licenses/HuggingFace-jinja-MIT.txt` | github.com/huggingface/huggingface.js `9e6a8fa6b8d19e654250eadfb632d35543df9bce` |
| `data/licenses/DeepSeek-MIT.txt` | huggingface.co/deepseek-ai/DeepSeek-V4-Flash-Vision-Exp `6821d6ad3681a4b137b066b76094fa82ebd0a380` |
| `THIRD_PARTY_NOTICES.txt` 里 mmBERT 的 MIT 原文 | github.com/jhu-clsp/mmBERT `3c25f01713dc73a013f0a67c5d4336c42345fd07` |

知意的基础 CxxIME（提交 `afd39b0`）没有 `NOTICE` 文件。

## 词 n-gram 的来源与许可

`zh.ngram` 以 Youmo IME 的拼音语言模型为底。按 `THIRD_PARTY_NOTICES.txt`，这个底座混合了 libime 的 `lm_sc.arpa`
和在 FineWeb-2（ODC-By）、Common Crawl（适用它的使用条款）网页上统计的 n-gram；知意再混入在 CSL（Apache-2.0）、
SkyPile-150B 的科技类网页（Skywork Community License）、C4 中文部分（ODC-BY）和 FineWeb-2 上统计的 n-gram，
裁剪后按底座的许可以 LGPL-2.1-or-later 分发。仓库和安装包里没有 Common Crawl 使用条款和 Skywork Community License
的全文。

- 底座模型是公开的：libime（https://github.com/fcitx/libime）和 youmo-ime（https://github.com/Sraw/youmo-ime），
  `THIRD_PARTY_NOTICES.txt` 把两者记为 LGPL-2.1-or-later。
- 混合、裁剪用的转换脚本和模型训练代码不公开。
- `zh.ngram` 的文本（ARPA）版本放在
  [zhiyi_models 的 ngram-zh-1017 发布页](https://github.com/dd1000001000/zhiyi_models/releases/tag/ngram-zh-1017)：
  它是从发布的成品文件导出的，数据相同，不是当初生成它所用的输入文件。
- LGPL-2.1 第 4 节要求以目标码或可执行形式分发时附上对应的完整源码，或在同一处提供同等的获取方式（全文见
  包内 `LGPL-2.1.txt`）。安装包里是成品数据文件；如上所述，混合、裁剪它所用的脚本不公开。本页不判断现在公开的内容
  （含上面的文本版）是否满足这一条。不带它也能构建（不给 `ZHIYI_NGRAM_PATH`，见[从源码构建](build.md)）。

## 设置程序下载的

这些不在安装包里。

| 内容 | 许可 | 许可文本 |
|---|---|---|
| 其他语言包 | GPL-3.0-only | 应用内 `LICENSE`；应用内的 `glossary-NOTICE.txt` 只写了中英两个包 |
| 知意翻译模型 V5、V5-1226 | Apache-2.0（见 `NOTICE`）；底座 NiuTrans LMT-60-0.6B 标注 Apache-2.0；蒸馏所用译文来自 Hy-MT2，v5 另有 Qwen3.8-27B 写的译文，V5-1226 还有 Hy-MT3-7B 写的译文（均标注 Apache-2.0） | 下载不带许可文件；应用内有 `zhiyi-mt-NOTICE.txt` |
| SenseVoice-Small | FunASR Model Open Source License 1.1（仓库里只有链接） | 随下载的 `LICENSE-SenseVoice.txt`；应用内 `voice-models-NOTICE.txt` 有链接 |
| Qwen3-ASR-0.6B（知意导出为 ONNX 并量化） | Apache-2.0 | 随下载的 `LICENSE-Qwen3-ASR.txt` |
| Nemotron 3 Diarization（NVIDIA；onnx-community 导出的 int8 ONNX，权重未改，只在 `.onnx` 里给 MatMulNBits 节点设了 `accuracy_level=4`；“只输入我自己说的话”用） | OpenMDW 1.1 | 随下载的 `LICENSE-Nemotron-3-Diarization.txt` |
| 高级模型 0.5B（底座和各功能的 LoRA；知意在 Qwen2.5-0.5B 上继续训练，转成 GGUF 并量化） | Apache-2.0 | 随下载的 `LICENSE-Qwen2.5.txt` |
| 高级模型 1.7B（同上，在 Qwen3-1.7B-Base 上训练） | Apache-2.0 | 随下载的 `LICENSE-Qwen3.txt` |
| Silero VAD v4 | MIT | 应用内 `silero-vad-MIT.txt` 和 `voice-models-NOTICE.txt` 都有全文 |

按下载清单：SenseVoice 的下载带 `LICENSE-SenseVoice.txt` 和 `LICENSE-silero-vad.txt`；
Qwen3-ASR 的下载带 `LICENSE-Qwen3-ASR.txt`，其中的 Silero VAD 没有单独的许可文件，它的 MIT 原文在应用内。

翻译模型只下载模型文件，许可和署名在应用内的 `zhiyi-mt-NOTICE.txt`。

翻译模型的训练数据：随 V5-Preview 发布的 NOTICE（huggingface.co/zhiyi-ime/zhiyi-ime-translator-0.5B）写明被翻译的
原文取自 SkyPile-150B、LCCC、C4 与 mC4、FineWeb-2、粤语维基百科和 Tatoeba；带上文的译文由 Qwen3.8-27B 写成，强化学习时用
GlotLID 判断语种；应用下载的文件另带词性头，用 Qwen3.8-27B、GLM-5.3 的标注和 Universal Dependencies 2.18 树库训练。
LCCC 以 MIT 发布，它的作者另声明数据集仅限科研用途。`zhiyi-mt-NOTICE.txt` 和 `THIRD_PARTY_NOTICES.txt` 照此写。

## 只在构建时用、不进包

CMake、Xcode、Python，以及生成词典的脚本。
