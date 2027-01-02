# 和 Windows 版的差异记录

给维护者看的：每次同步 Windows 的改动前先看这里，免得把有意不做的东西又搬过来。
用户会感觉到的按键和界面差别，写在 [macOS 版说明](README.md#与-windows-版的差别)里，这里不重复。

## 有意不同步的功能

| 从哪版起 | 功能 | Windows | macOS | 原因 | 同步时注意 |
|---|---|---|---|---|---|
| 1.9.6 | 繁体输入包（[#139](https://github.com/dd1000001000/zhiyi_ime/issues/139)） | 安装包不带繁体数据，要用时另外下载 | 不拆，安装包带全部繁体数据 | 少维护一套下载、升级和卸载；从旧版升级的人不会丢繁体数据 | 共用代码 `hant_pack.*` 照合；`shared/src/dictionary_manifest.cc` 里找繁体包的那段只在 Windows 编译，macOS 上一律当作数据已经装好。安装包里也不放 `data/hant-pack.lock.json` |

## 共用代码里有意不同的地方

平台部分（`_WIN32` 两侧各一份的）不算。

| 从哪版起 | 位置 | macOS 的做法 | 原因 | 什么时候去掉 |
|---|---|---|---|---|
| 1.9.6 | `engine/src/engine_lattice.cc` 的 `put_before_followers` | 双拼直接辅助码的候选排在首选的表情前面：`vfj` 是 震惊、镇、针，再到表情 | 文档写的是第 2、3 位；Windows 1.9.6 把表情排在了前面，按 2 会打出表情 | Windows 修好以后，换成它的写法 |
| 1.9.6 | `engine/src/engine_lattice.cc` 的 `translate_lattice`（`behind_first` 前后） | 双拼直接辅助码的候选插到首选后面时，同一个字词只留一处：`cymh`（开了“辅助码优先”）只有一个 村民 | Windows 1.9.6 会列两次，白占一个候选位 | Windows 修好以后，换成它的写法 |
| 1.9.6 | `engine/src/engine.cc` 的 `apply_runtime_state(runtime, true)` | 重新载入词典时，保留正在打的注音、英文和原样字母 | 载入词典不该丢掉正在打的内容 | Windows 也保留以后 |
| 1.9.6 | 候选词的老路，涉及的文件见[下面](#候选词的老路) | 删掉了 `engine.candidate_order` 和只有 `classic` 才用到的代码、设置：全拼、双拼、注音的整句式和粤拼总是用统一搜索。旧设置文件里的 `classic` 和删掉的键不读，也不报错 | 新搜索已经是默认，用户决定 macOS 不留用不到的旧代码。Windows 两条路都留着，用开关选 | Windows 也删掉以后，去掉这一行和下面那一节 |

### 候选词的老路

同步 Windows 时，下面的文件不能整个照搬：Windows 对老路的改动不用拿，其余的改动照常合并。

- macOS 没有的文件（Windows 改了也不用拿）：`engine/src/`：`pinyin_aux.cc`、`pinyin_typo.cc`、`shuangpin_bridge.cc`、`shuangpin_source.cc`。
- 删过一部分的文件：`data/`：`default.json`；`engine/`：`CMakeLists.txt`；`engine/include/cxxime/`：`aux_code.h`、`config.h`、`direct_aux.h`、`engine.h`、`laya_rerank.h`、`letter_units.h`、`pinyin_composer.h`、`pinyin_typo.h`、`reading_penalty.h`、`translation_result.h`、`translator.h`、`typo_suppressions.h`；`engine/src/`：`candidate_placement.cc`、`candidate_placement.h`、`composition_aux.cc`、`composition_aux.h`、`config.cc`、`direct_aux.cc`、`engine.cc`、`engine_choice.cc`、`engine_lattice.cc`、`engine_lattice_models.cc`、`english_sentence_lane.cc`、`english_sentence_lane.h`、`later_pages.cc`、`later_pages.h`、`lattice_source.cc`、`lattice_source.h`、`laya_rerank.cc`、`laya_rerank_stub.cc`、`method_traits.cc`、`method_traits.h`、`pinyin_composer.cc`、`pinyin_partial_candidates.cc`、`pinyin_partial_candidates.h`、`pinyin_path_filter.cc`、`pinyin_path_filter.h`、`pinyin_translator.cc`、`pinyin_translator_internal.h`、`reading_match.h`、`slot_aux.cc`、`slot_aux.h`；`engine/src/laya/`：`decoder_composer.cpp`、`decoder_composer.h`、`reranker.cpp`、`reranker.h`；`shared/include/cxxime/`：`candidate.h`。
- 只在 macOS 加了几行的文件（整个照搬会丢掉）：`platform/cli/zhiyi_cli.cc` 的 `align()`（换输入方式时换成那种方式的 runtime）；`server/src/session_manager.cc` 的 `record_search_result`（和 `search_candidates` 一样按全拼读）。
- 跟着改过的文档：`docs/`：`aux-code.md`、`aux-code.en.md`、`candidate-ordering.md`、`dictionary.md`、`settings-guide.md`、`short-input-fast-path.md`、`user-dictionary.md`、`zhuyin.md`。Windows 的写法里讲 `classic` 和老路的部分不要搬回来。
- 删掉的设置：`engine.candidate_order`、`engine.typo_composer_weight`、`engine.unfinished_sentence_gap`、`laya.unfinished_penalty`、`zhuyin.pick_char_limit`、`advanced.aux_direct_budget_ms`、`advanced.aux_direct_max_keys`、`advanced.aux_sentence_max_keys`、`advanced.aux_sentence_two_max_keys`。
- 还在用、没有删的老翻译器代码：五笔和其他码表、码表里的临时拼音、注音的逐字式、混输里的注音、没有粤语 n-gram 文件时的粤拼，以及设置接口里的“候选顺序”查询。

## 怎么记

- 决定某个功能不做、少做或晚做时，在上表加一行，写清版本和原因。
- 差异没有了就删掉那一行：macOS 补上了，或 Windows 也改成了一样的做法（例如 Windows 也删了同一段旧代码）。
- 每次同步 Windows 时，把表里的每一行都对着新版核对一遍，看还成不成立。
- 共用代码（`engine/`、`server/`、`shared/`、`ipc/`、`settings/`）有意和 Windows 不同的地方，也记在这里。
