# 词典数据与构建工具

`data/` 是知意输入法的词典源数据、出厂配置和数据工具。运行时的二进制词典由这里生成，不提交，也不要手改。
打包的脚本见 [`scripts/README.md`](../scripts/README.md)，文件格式见[词典系统设计](../docs/dictionary.md)。

## 文件

### 词典源数据

“工具”一栏的脚本在 `data/tools/`，只在更新来源时运行；写着“手工”的可以直接编辑。

| 文件 | 内容 | 工具 |
|---|---|---|
| `pinyin.dict.db.zip` | 简体拼音 | `fetch_pinyin_dictionary.py` |
| `pinyin_additions.tsv` | 补进拼音词典的词，每行“词、音节、权重” | 手工 |
| `pinyin_letter_words.tsv` | 字母词（U盘、B站、卡拉OK），格式同上 | `build_letter_words.py` |
| `wubi86.dict.db.zip` | 五笔 86 | `fetch_wubi_dictionary.py` |
| `wubi_ranking_overrides.json` | 五笔排序中单独指定的位置，写明原因 | 手工 |
| `pinyin-hant.dict.db.zip`、`pinyin-hant.regions.tsv` | 繁体拼音，台灣 / 香港的用词权重 | `build_hant_pinyin_dictionary.py` |
| `jyutping.dict.db.zip`、`yue_colloquial.txt` | 粤拼，粤语口语表 | `build_jyutping_dictionary.py` |
| `zhuyin-tones.bin` | 注音字调表 | `build_zhuyin_tones.py` |
| `english.words.tsv`、`english/` | 英文单词和词频，以及它的词表来源 | `build_english_dictionary.py` |
| `mixed_english.tsv` | 英文词在中文句子里出现的次数，混输用它判断一段字母是英文还是拼音。每行“词、制表符、次数”，词是小写 | —（不要手改） |
| `words.zh-Hans.tsv`、`words.zh-Hant.tsv` | 混输把句子分成词用的词和次数，简体、繁体各一份 | `build_word_lists.py` |
| `uv_chars.tsv` | U 模式的笔画和拆字 | `build_uv_data.py` |
| `symbol_catalog.json` | 符号分类清单 | 手工 |
| `symbols.json` | `/` 符号输入和跟随候选的数据 | `generate_symbols.py` |

### 规则和配置

| 文件 | 内容 |
|---|---|
| `schemas/`、`jyutping.schema.json` | 全拼、粤拼的拼写规则，见[说明](schemas/README.md) |
| `schemes/shuangpin/` | 六种内置双拼的方案包，格式见[方案包](../docs/schemes.md) |
| `zhuyin_layouts.json` | 六种注音键盘布局 |
| `opencc/` | OpenCC 1.4.2 的六张简繁转换表，原样不改 |
| `default.json`、`punctuation.json`、`themes.json` | 出厂设置、标点表、主题 |
| `settings_presets.json` | Windows 版的预设，macOS 版不打包 |
| `settings_catalog.json` | AI 软件经 `zhiyi-mcp` 能查看和修改的设置，见[让 AI 调设置](../docs/settings-mcp.md) |
| `ui.zh-CN.json`、`ui.zh-TW.json`、`ui.en-US.json` | 界面文字。只属于 macOS 的文字在 `mac/settings/Resources/ui.mac.*.json` |
| `skins/` | 皮肤的规范和模板。macOS 版打包的 `AGENTS.md` 在 `mac/package/skins/` |
| `unicode/` | Unicode 官方文件，见[说明](unicode/README.md) |
| `licenses/` | 第三方许可证全文 |

各来源固定的 commit 和 SHA-256 写在脚本里或 `mac/release/inputs.pins` 里；繁体、粤拼的来源下载到不提交的
`tools-cache/hant-sources/`、`tools-cache/jyutping-sources/`，混输词表的下载到 `tools-cache/word-list-sources/`。

## 各词典怎么来的

### 简体拼音

打包时在临时副本上：加入补充词和字母词（已有的词只在权重更高时提权）；`repair_pinyin_dictionary.py` 修正音节、给没有注音的词注音；
去掉纯符号；保留全部单字和权重不低于 100 的词（约 146 万条）。

补充词可能带来新的音节，例如“咯”的 `lo`。多数双拼方案里它和 `luo` 是同样的键，所以 `engine/src/shuangpin_compiler.cc` 的 `ignored_set()`
不让它进双拼，只在全拼里用。增减别的音节时，如果和已有音节同键，词典和六个内置方案的 `expected_collisions` 要一起改，否则内置双拼编译不过。

字母词的每个字母是一个单独的音节，写成小写（U盘 = `u:pan`）。

`engine/src/common_characters.inc` 是《通用规范汉字表》一级字 3500 个，`common_characters_hant.inc` 是 Big5 的 5401 个常用字及其标准字形，
用来判断生僻字。两者由 `generate_common_characters.py` 从 Unicode 17.0 的 Unihan 数据生成；Unihan.zip 不提交，下载地址和 SHA-256 在脚本里。

### 繁体拼音

主干是上面的简体词库，按词用 OpenCC 转成标准字形；一字对应多个繁体时，只留繁体来源里出现过的写法，并补进只有繁体来源才有的词（軟體、捷運）。
权重按繁体语料换算。

`pinyin-hant.regions.tsv` 每行“`tw` 或 `hk`、词、音节、权重”，表示在这种字形下改用这个更高的权重。通用字形不用它。

`check_hant_dictionary.py` 检查常用词、简体专用字、读音和各字形的首选。

### 五笔 86（繁体）

没有开放许可的繁体五笔码表，所以由 `build_hant_wubi.py` 推导，**不是王码的官方繁体版**。字码用极点五笔 86 里繁体字原有的码；
词取自繁体拼音词库，码用极点已有的，没有时按 86 的取码规则推出；推不出的不收。每次打包现做，不提交。

### 内置繁体码表

倉頡五代、倉頡三代、速成、行列 30 由 `build_builtin_tables.py` 从上游原文件编成，不提交。来源用
`mac/release/fetch_inputs.sh --only hant` 下载。标点行、含私用区字的条目不收。候选码短的在前；同码长时，倉頡和速成按字频，
行列按文件顺序。

### 注音和粤拼

注音字调表来自 libchewing-data 的 `tsi.csv`，台灣字形和标准字形各记一份。

粤拼来自 rime-cantonese 和 words.hk，音节不带声调。没有次数的单字当作生僻字，没有次数的词权重为 100。**不使用** rime-cantonese 里按 ODbL
发布的 maps 文件：脚本拒绝读它，打包时也检查包里没有它（`mac/package/data_checks.sh`）。`check_jyutping_dictionary.py`
检查常用读音、口语表和七对懒音。

繁体、注音、粤拼的数据都随 app 安装，不另外下载。清单里它们是可选的，发布时用
`verify_dictionary_bundle.py --require-hant` 确认齐全。

### 混输的词表

`words.*.tsv` 的词和次数来自 jieba 和 jieba-tw，补上自己拼音词库里的新词，繁体的再加粤语词；要补的词和门槛都写在脚本里。拼音词库改了以后要重新生成。
`#total` 一行是总次数，词按 UTF-8 字节排序；没有总数或顺序不对时，引擎不用这份词表。`mixed_english.tsv` 从 FineWeb-2（cmn_Hani）、CSL、LCCC 和
WildChat-1M 数出来，里面没有原文。

少了这三个文件，混输不会报错，只是分词变差，所以打包时会检查它们（`mac/package/data_checks.sh`）。

### 粤语 n-gram

粤拼的候选搜索用粤语词语 n-gram `zh-yue.ngram`（`laya.ngram_yue`，21 MB）。它不在仓库里，由 `scripts/fetch_model.py` 按固定的 SHA-256
下载，和另外两份 n-gram 一起装进 app。词只有粤拼词库的词，概率由 FineWeb-2 的粤语网页（yue_Hani）的计数、词库的权重和繁体 n-gram
合成，不含原文；生成它的脚本不公开。少了它，粤拼不报错，只是退回旧的候选顺序，所以打包时会检查。

## 数据授权

- **拼音词典**和**字母词**派生自 [rime-ice](https://github.com/iDvel/rime-ice)，按 GPL-3.0-only 发布（`licenses/rime-ice-GPL-3.0.txt`）。
- **五笔词典**和 `symbols.json` 派生自 [rime-wubi86-jidian](https://github.com/KyleBing/rime-wubi86-jidian)，按 Apache-2.0 发布。
  繁体五笔码表的字码也来自它，词来自繁体拼音词库，整个码表按 GPL-3.0-only 发布。
- **繁体拼音词库**派生自上面的 rime-ice 词库，按 GPL-3.0-only 发布。生成时还用到 [OpenCC](https://github.com/BYVoid/OpenCC) 1.4.2（Apache-2.0）、
  [rime-luna-pinyin](https://github.com/rime/rime-luna-pinyin)（LGPL-3.0）、
  [libchewing-data](https://github.com/chewing/libchewing-data) v2026.3.22 的 `tsi.csv`（LGPL-2.1-or-later）、
  知意的繁体 n-gram（ngram-ml-1024，Apache-2.0）；地区权重另用到 [words.hk 粵典](https://words.hk/faiman/analysis/)的词频（公有领域）。
- **注音字调表**派生自 libchewing-data 的 `tsi.csv`，作为独立数据文件按 LGPL-2.1-or-later 发布（`licenses/LGPL-2.1.txt`）。
- **粤拼词库**和**粤语口语表**派生自 [rime-cantonese](https://github.com/rime/rime-cantonese)（CC BY 4.0，已修改，`licenses/CC-BY-4.0.txt`）
  和 words.hk 的公有领域数据。
- **粤语 n-gram** `zh-yue.ngram` 按 CC BY 4.0 发布；统计用的网页来自 FineWeb-2（ODC-By 1.0）。
- **内置繁体码表**：倉頡五代来自 [rime-cangjie](https://github.com/rime/rime-cangjie)（码表头写“License: GPL”，没有写版本，按 GPL-3.0 分发；
  《五倉世紀》出自 www.chinesecj.com，方法是朱邦復的公有领域作品）；倉頡三代、速成来自
  [ibus-table-chinese](https://github.com/mike-fabian/ibus-table-chinese)（文件头写“Freely redistributable without restriction”，出自 chinesecj.com）；
  行列 30 来自 [rime-array](https://github.com/rime/rime-array)（GPL-3.0），以及发明人廖明德的 Array Input Method Public License
  （`licenses/Array-Input-Method-Public-License.txt`）。
- **混输的词表**来自 [jieba](https://github.com/fxsjy/jieba)、[jieba-tw](https://github.com/APCLab/jieba-tw)（MIT，`licenses/jieba-MIT.txt`）和
  rime-cantonese（CC BY 4.0，已修改），补了自己拼音词库里的词，整份按 GPL-3.0-only 发布。`mixed_english.tsv` 的来源和署名见 `THIRD_PARTY_NOTICES.txt`。
- **英文词表**来自 rime-ice（GPL-3.0-only），词频来自 [wordfreq](https://github.com/rspeer/wordfreq)（数据 CC BY-SA 4.0，只在生成时使用）。
- **`uv_chars.tsv`**：笔画来自 rime-stroke（LGPL-3.0），拆字来自 chaizi（CC BY 3.0），读音来自 pinyin-data（MIT）。
- **`opencc/`** 是 OpenCC 1.4.2 的原文件（Apache-2.0）。
- **`zhuyin_layouts.json`** 只记键位，按 [libchewing](https://github.com/chewing/libchewing) v0.11.0 核对，没有复制它的代码。

出处、版本和署名见 `THIRD_PARTY_NOTICES.txt`。知意输入法整体按 GPL-3.0-only 发布，不改变上述数据各自的许可证。

## 工具

更新来源用的脚本见上面的表。其他：

| 脚本（`data/tools/`） | 用途 |
|---|---|
| `build_runtime_dictionary.py` | 把 SQLite 词典转成运行时文件 |
| `repair_pinyin_dictionary.py` | 修正拼音音节 |
| `filter_dictionary_symbols.py` | 从临时词典里去掉纯符号 |
| `generate_pinyin_spellings.py` | 按规则生成拼写表 |
| `generate_pinyin_syllable_ids.py`、`convert_rime_dictionary.py` | 给词典加音节；把 Rime 词典转成 SQLite |
| `build_aux_data.py` | 生成内置辅码方案（部件、五笔、笔画），正常的 CMake 构建会运行它 |
| `build_hant_wubi.py`、`build_builtin_tables.py` | 繁体五笔和内置码表，打包时运行 |
| `check_hant_dictionary.py`、`check_jyutping_dictionary.py` | 检查生成的词库 |
| `generate_symbols.py`、`generate_emoji_classification.py`、`generate_symbol_ranges.py` | 符号和 emoji 数据 |
| `generate_correction_chars.py` | 从 Unicode 17.0 数据生成改错用的字符类别 `engine/src/correction_chars.inc` |
| `letter_units.py` | 字母词的规则，和 `engine/include/cxxime/letter_units.h` 一致 |

`data/tools/dict_builder/` 是这些脚本共用的模块，写各种文件格式和五笔排序。

单独转换，用来调试：

```sh
python3 data/tools/build_runtime_dictionary.py --input data/pinyin.dict.db.zip --output /tmp/pinyin
```

五笔要先去掉符号，再生成前缀索引：

```sh
W=$(mktemp -d)
unzip -q data/wubi86.dict.db.zip -d "$W"
unzip -q data/pinyin.dict.db.zip -d "$W"
python3 data/tools/filter_dictionary_symbols.py \
    --wubi-input "$W/wubi86.dict.db" --pinyin-input "$W/pinyin.dict.db" \
    --wubi-output "$W/wubi.filtered.db" --pinyin-output "$W/pinyin.filtered.db"
python3 data/tools/build_runtime_dictionary.py --input "$W/wubi.filtered.db" --output "$W/wubi86" \
    --dict-only --wubi-prefix-index \
    --wubi-ranking-source data/pinyin.dict.db.zip \
    --wubi-ranking-baseline data/tools/dict_builder/wubi_ranking_baseline.json \
    --wubi-ranking-overrides data/wubi_ranking_overrides.json
```

五笔的排序规则和检查见[五笔候选质量排序](../docs/wubi-candidate-ranking.md)。

## 系统词典不收符号

- 纯符号不进系统词典：emoji，以及全部由 Unicode 标点或符号组成的文本。文字、数字、混合的词（U盘、SD卡）和带标点的人名保留。
- 判断依据固定的 Unicode 17.0 数据（`dict_builder/emoji_classification.json`），不受 Python 或字体版本影响。遇到不认识的图形组合，
  生成会失败，要先人工看过。
- 过滤在生成所有索引之前做，只改临时副本。
- 用户自己的数据在加载、导入和修改时按同一规则过滤，但只由 emoji 组成的词可以保留。运行时用的是由同一份数据生成的
  `shared/src/symbol_ranges.inc`。

被过滤的符号不会自动进入符号清单，要不要收由人决定。

## 符号清单

`symbol_catalog.json` 决定 `/` 符号输入的分类、内容和顺序。每组用一种写法：

```json
{"name": "带圈数字1-20", "range": ["2460", "2473"]}
{"name": "温度与角度", "codepoints": ["2103", "2109", "00B0"]}
{"name": "笑脸与情感", "emoji_group": "Smileys & Emotion"}
```

- `range` 是连续的闭区间；中间有空缺就拆成几组。
- `codepoints` 按写的顺序排，一项可以是用空格分隔的几个码点。
- `emoji_group` 按 `emoji-test.txt` 的分组展开，不收肤色变体、Emoji 15.0 以后新增的和旗帜。清单和 Windows 版共用，后两条是因为 Windows 的字体画不出。

同一类里不能重复。现有 11 类：

| 编码 | 分类 | 个数 |
|---|---|---|
| `bq` | 表情符号 | 1601 |
| `ts` | 常用符号 | 28 |
| `bd` | 补充标点 | 14 |
| `sz` | 数字序号 | 74 |
| `jt` | 箭头 | 13 |
| `sx` | 数学符号 | 49 |
| `dw` | 单位 | 5 |
| `hb` | 货币 | 6 |
| `xl` | 希腊字母 | 48 |
| `py` | 拼音字母 | 26 |
| `pp` | 偏旁 | 41 |

清单里还有两项，供“表情和符号候选”（`engine.emoji_candidates`）跟在词后面显示：

- `"emoji_words": "bq"`：从 CLDR 48 的中文注释生成“词 → 最多 3 个 emoji”。名字正好是这个词的在前，其次是名字含这个词的，再次是关键词含这个词的；
  单个汉字的条件更严。
- `symbol_words`：手写的“词 → 符号”（上 → ↑，度 → °，以及 CLDR 没有收的 爱心、心形 → ❤️），显示时排在 emoji 前面。

改完清单后重新生成并一起提交；打包时会重新生成并比对，不一致就失败：

```sh
python3 data/tools/generate_symbols.py --catalog data/symbol_catalog.json --output data/symbols.json
```

emoji 分类数据怎样重新生成，见 [`unicode/README.md`](unicode/README.md)。
