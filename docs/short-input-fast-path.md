# 短输入快速路径

常见的输入先查预先排好的索引，不必每次切分、扫描词典：

- **拼音**（码表里的临时拼音、注音的逐字式、混输里的注音，和没有粤语 n-gram 文件时的粤拼）：查用户词索引和 Top-N 索引（`pinyin.topn.bin`、`pinyin-hant.topn.bin`、`jyutping.topn.bin`）。
- **五笔**：查预先排好序的前缀索引（`wubi86.dict.idx`）。

快速路径只改变取候选的方式，不改变[候选排序](candidate-ordering.md)。平常的全拼、双拼、注音的整句式和粤拼用
[统一搜索](candidate-ordering.md#15-统一搜索全拼双拼注音和粤拼)，不走这里；组句时按一小段字母查 Top-N 索引的做法照旧。

## 拼音

```text
PinyinTranslator::translate_page()
  ├─ 查询页缓存命中 ────────────────→ 返回
  ├─ 快速路径：用户词索引 + Top-N 索引 + 用户导入的词表
  │    索引完整且候选够这一页 ──────→ 返回
  └─ 切分 + 词典查询，和快速路径的候选合并
```

走快速路径的条件：输入全是小写字母，长度不限；简拼开着（只有粤拼能关）。
引擎需要真实切分时也不走，例如上文模型参与组句时。

索引里某个键的候选不够一页时，即使标着“完整”也不直接用：`zhongwe` 这样的键可能只存了一个长词，而切分后还能查到 中文、中卫。

合并的规则：

1. 候选按文本去重，分数高的留下；
2. 用户词的分数在 1.2 亿以上，高于所有系统词（见[用户词库](user-dictionary.md)）；
3. 用户导入的词表用和 Top-N 索引相同的公式算分；
4. 然后照常应用候选偏好和手动固定的顺序。

### 索引的键

`scripts/build_pinyin_topn.py` 给每个词生成这些键，以 输入法（`shu:ru:fa`）为例：

| 类型 | 规则 | 例子 |
|---|---|---|
| 全拼 | 全部音节连起来 | `shurufa` |
| 首字母 | 每个音节的首字母 | `srf` |
| 混合 | 双字母声母、首音节或前两个音节打全、长词首字母等，每词最多 8 个，最长 16 个字母 | `shrf`、`shurf` |
| 前缀 | 以上各键的前 1–6 个字母 | `s`、`sh`、`shu` |

每个键最多存 64 个候选。权重不超过 100 的多字词不进索引（`--min-word-frequency 100`）：它们在短输入时总排在最后，
打全拼时词典查询照样能找到。

### 排序规则

先按匹配方式分组，组内按词频和拼写可信度排，和 Rime 给词条排序的办法相同。索引生成时（`key_quality` / `key_score`）和
运行时（`rank_fallback_candidate`）用同一个公式：

| 组 | 基数 | 条件 | 例子 |
|---|---|---|---|
| 完整 | 60,000,000 | 每个音节都打到了，打全或只打声母 | `qianm` → 前面、千米 |
| 补全 | 45,000,000 | 最后一个音节没打完；或这串字母能切成完整音节，却当作声母用 | `buzhida` → 不知道；`zhou` → 最后（z+hou） |
| 组句 | 45,000,000 起 | 运行时组出来的整句，不在索引里，见[组句](candidate-ordering.md#组句) | `nikanx` → 你看下 |
| 更长的词 | 30,000,000 | 词比输入长。运行时最好的 3 个留在原位，其余排到常用候选之后、生僻单字之前 | `xianzhan` → 先占领 |
| 生僻单字 | 0 | 权重不超过 100 的单字，按对数分的百分之一计 | `de` → 㝵 |

```text
分数 = 基数 + clamp(500000 × (ln(权重 + 1) + 可信度 + 10), 0, 14999999)
可信度 = 每个只打声母的音节 ln 0.5，每个没打完的音节 ln 0.05
```

词尾的 儿 打成 `r`（`huar` → 花儿）不扣分。同分时依次按权重高、文字短、字典序排；同一个词有几个读音时取分数最高的。

### 文件格式

`*.topn.bin` 是 CXTOPN v4（`engine/src/short_code_cache_format.h`），小端，紧密排列：

```text
ShortCacheHeader          64 字节：magic "CXTOPN\x04\0"、版本、各区的数量和偏移、词典的词条数和指纹
Darts 单元[]              uint32，darts-clone 双数组 Trie，键就存在里面
ShortPostingList[]        4 字节：低 31 位是第一个候选的位置，最高位表示“完整”
ShortCandidatePosting[]   8 字节：词典里的词条编号 + 分数
```

- 候选的文字、音节、权重都从 `*.dict.bin` 读，所以索引和词典必须是同一次生成的：词条数或指纹（FNV-1a）对不上就拒绝加载。
- 每个键的候选个数由下一个键的位置推出。文件头的字段只能往后加，不能改顺序。
- 文件用内存映射打开（`ShortCodeCache`）。输入法按清单加载时，缺文件或对不上都算失败；单独打开词典的工具里则退回普通查询。

### 生成

```text
pinyin.dict.db -> build_pinyin_topn.py -> 中间文件（CXTOPN v2）
               -> topn_builder --input 中间文件 --dictionary pinyin.dict.bin --output pinyin.topn.bin
```

`scripts/prepare_dictionary_bundle.py` 会自动做这两步。中间文件里有一个候选在词典中找不到，生成就失败。

## 五笔

`wubi86.dict.idx`（CXWIDX v1）存了 1–4 码的全部前缀，每个前缀的候选在生成时已排好：编码完全相同的在前，再按码长、词频排，
按文本去重。规则和检查见[五笔候选质量排序](wubi-candidate-ranking.md)。运行时二分找到前缀，直接读出候选，不算分也不扫描全表。
这个文件必须有，缺了五笔词典就打不开。

`WubiTranslator` 为当前编码保留一份候选快照，应用过候选偏好和手动固定的顺序；翻页直接用它，不够时加倍扩大。编码、用户词、偏好、
手动顺序或隐藏的系统词一变，就重新建。

## 查询页缓存

`PinyinTranslator` 缓存最近 64 页结果（LRU），键是输入、页码、偏移和页大小，不限输入长度。用户词、候选偏好、手动顺序、
隐藏的系统词或模糊音记录改变后，旧结果不再命中。超时的结果和上文模型参与组句的结果不缓存。

## 查询记录里的样子

命中 Top-N 索引或查询页缓存时，`QueryTrace` 的 `cache_hit` 为真，系统词典的扫描数为 0，也没有切分数。各字段见
[查询预算与候选收集](query-control.md)。

## 代码位置

| 文件 | 内容 |
|---|---|
| `engine/src/pinyin_translator.cc` | `is_indexable_key`、`lookup_indexed_fast`、`translate_page`、查询页缓存 |
| `engine/src/short_code_cache.cc`、`short_code_cache_format.h` | Top-N 索引的加载、校验和查找 |
| `engine/src/user_lexicon_query.cc` | 用户词索引的查询和算分 |
| `engine/src/wubi_prefix_index.cc`、`wubi_translator.cc` | 五笔前缀索引和快照 |
| `tools/topn_index/` | `topn_builder`；测试是 `topn_index_test` |
| `scripts/build_pinyin_topn.py` | 键和分数的生成 |
| `data/tools/dict_builder/wubi_prefix_index.py` | 五笔前缀索引的生成 |
