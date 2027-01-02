# 词典系统设计

这份文档说明运行时词典的文件格式、生成和加载。源数据的来源见 [`data/README.md`](../data/README.md)，
候选怎样排序见[候选排序](candidate-ordering.md)。

## 1. 从输入到候选

```text
"nihao"
  → 拼写索引 spellings.bin   哪些字母能打出哪个音节（简拼、模糊音也在里面）
  → 切分 Syllabifier         ni | hao，以及别的读法
  → 音节索引 dict.idx        [id(ni), id(hao)] → 词条编号
  → 词典 dict.bin            你好、你号……，连同用户词、偏好、导入的词表
```

- **拼写索引**由拼写规则预先展开（[规则](../data/schemas/README.md)）：每个能打的字母串对应若干音节，记着类型、模糊音组和可信度。
- **切分**从每个位置查拼写索引建成音节图，再从最好的读法开始逐条列出。
- **音节索引**按音节编号的序列排好，二分查找，同时能找到完全相同的词和更长的词。

平常的全拼、双拼、注音和粤拼用[统一搜索](candidate-ordering.md#15-统一搜索全拼双拼注音和粤拼)，在内存里给词典建自己的索引；上面的路用于码表里的临时拼音、注音的逐字式、混输里的注音，和没有粤语 n-gram 文件时的粤拼。
短输入另有 Top-N 索引，见[短输入快速路径](short-input-fast-path.md)。五笔和其他码表按编码前缀查，不切分。

`Engine` 里，`PinyinTranslator` 用 `Syllabifier` 和 `Dict` 查拼音，`WubiTranslator` 查五笔和码表。
`Dict` 同时管系统词典和用户数据。

## 2. 例子

**`dd`**：两个 d 都是简拼，每个可以是 da、di、de……。切分按可信度和音节的常用程度列出读法，`di di` 在词典里查到 弟弟，
查不到词的读法丢掉。

**`ca`，打开 c=ch**：拼写索引里 `ca` 既是音节 ca，也是 cha 的模糊写法（带 `c_ch` 标记）。查到 擦，也查到 差，后者要扣分。
没有打开这一对时，带标记的写法被忽略。

## 3. 文件格式

所有数字是小端，结构紧密排列。加载和校验（`scripts/verify_dictionary_bundle.py`）只接受下面这些版本：

| 文件 | magic | 内容 |
|---|---|---|
| `*.spellings.bin` v3 | `CXSPL\x03\0\0` | 拼写索引，压缩前缀树 |
| `*.dict.bin` v2 | `CXDIC\x02\0\0` | 词条 |
| `pinyin*.dict.idx`、`jyutping.dict.idx` v3 | `CXIDX\0\0\0` + 版本号 | 音节索引 |
| `wubi86*.dict.idx` v1 | `CXWIDX\x01\0` | 五笔前缀索引 |
| `tables/<id>.dict.idx` v2、v3 | 同上，版本 2 或 3 | 码表前缀索引 |
| `*.topn.bin` v4 | `CXTOPN\x04\0` | Top-N 索引，格式见[短输入快速路径](short-input-fast-path.md#文件格式) |

### 3.1 拼写索引 `spellings.bin`

```text
文件头    28 字节：magic[8]，uint32 版本、节点数、字符串区大小、节点区偏移（28）、字符串区偏移
节点      uint32 key_offset, key_len；uint8 拼写数, 子节点数；uint16 填充
          后接 SpellingEntry[拼写数]、ChildEntry[子节点数]
字符串区  key 和音节的文字
```

`SpellingEntry`，15 字节：

| 偏移 | 类型 | 字段 | 说明 |
|---|---|---|---|
| 0 | uint32 | `syllable_offset` | 音节在字符串区的位置 |
| 4 | uint32 | `syllable_len` | 长度 |
| 8 | uint8 | `type` | 0 正常，1 模糊音，2 简拼 |
| 9 | uint16 | `fuzzy_groups` | 用到的模糊音组，每组一位；0 表示不需要 |
| 11 | float | `credibility` | 可信度（自然对数） |

`ChildEntry`，8 字节：`uint8` 首字符、3 字节填充、`uint32` 子节点编号。

全拼用 `pinyin.spellings.bin`。双拼的拼写表由方案包（[格式](schemes.md)）在内存里编译，导入的方案也一样；app 里另有六份内置方案的
`pinyin.<方案>-shuangpin.spellings.bin`，找不到方案包时用。全拼和各种双拼共用同一份词典。

### 3.2 词典 `dict.bin`

```text
文件头    28 字节：magic[8]，uint32 版本、词条数、字符串区大小、词条区偏移（28）、字符串区偏移
词条      每条 20 字节，按音节键的字节序排好
字符串区  音节键和词的文字
```

词条（`CandidateStoreEntry`，`engine/include/cxxime/candidate_store.h`）：

| 偏移 | 类型 | 字段 |
|---|---|---|
| 0 | uint32 | `syllable_ids_offset`：音节键，如 `ni:hao`；五笔和码表是编码 |
| 4 | uint32 | `text_offset`：词 |
| 8 | uint32 | `syllable_ids_len` |
| 12 | uint32 | `text_len` |
| 16 | int32 | `frequency`：权重 |

Top-N 索引只存词条编号，文字都从这里读。

拼音的 `dict.idx` 有音节表和按音节编号序列排好的 `(音节编号…, 词条编号)`，由 `data/tools/dict_builder/pinyin_syllable_index.py` 生成。

### 3.3 五笔前缀索引

`wubi86.dict.idx` 为每个 1–4 码的前缀存一份排好序的词条编号，运行时二分找到前缀就能直接用。五笔词典必须有它。

```text
文件头  48 字节：magic[8]，uint32 版本、头大小、文件大小、词条数、前缀数、编号数、
                 前缀区偏移、编号区偏移、最长码长（4）、保留（0）
前缀    每条 12 字节：packed_code、编号的起点、个数；按 packed_code 升序
编号    uint32[]，dict.bin 的词条编号
```

`packed_code` 每个字母占 5 位（a=1 … z=26）。每个前缀里：编码完全相同的在前，再按码长、权重（高的在前）、编码、文字长度、字典序，
同一个词只留一条。另有少量经过检查的提前，见[五笔候选质量排序](wubi-candidate-ranking.md)。

#### 码表索引 v2（形码，#76）

其他码表（内置的 倉頡五代、倉頡三代、速成、行列 30，以及导入的）用同一格式的第 2 版：

- 最长码长 1–6。v1 的保留字段改为码元表的偏移（48）；码元表 32 字节，最多 31 个可打印 ASCII，按码表自己的顺序，其余补 0，
  所以前缀区从 80 开始。
- `packed_code` 里每个码元占 5 位，值是它在码元表里的序号加 1，先打的在高位。
- 每个前缀里，码短的在前，同码长按权重，再按源文件的先后；同码同字只留一条。

**第 3 版**用于码元超过 31 个的导入码表（如大易）：每个码元 6 位，最多 63 个码元，最长 5 码，码元表 64 字节，前缀区从 112 开始。

同名的 `.json` 记着码元、码长、键名（倉頡 a→日）、文件里的选项、造词规则（`encoder`）、条数和来源文件的 SHA-256。
内置码表的三个文件是 `tables/<id>.dict.bin`、`.dict.idx`、`.json`。

内置码表由 `data/tools/build_builtin_tables.py` 生成；导入的码表在用户的 Mac 上由 C++ 编译（`table_source.h` 读，`table_compiler.h` 写），
对同样的词条，两边写出的 v2 文件逐字节相同。编译时先写临时文件再换名，`.json` 最后写，所以有 `.json` 就说明另外两个是完整的。

能导入的文件：

- Rime `*.dict.yaml`（连同 `import_tables` 和同名的 `.schema.yaml`，也可以直接选 `.schema.yaml`）、`*.cin`、纯文本
  “编码 Tab 字词 [Tab 权重]”（字词在前也能认）。
- 编码自动识别：UTF-8、UTF-16、GBK、Big5。
- 坏行跳过并计数；Rime 词典里只有字词、留给造词规则编码的行不算坏行。
- 这些情况整份不收：坏行超过 5%（`tables.import_max_bad_ratio`）、条数超过 100 万（`tables.import_max_entries`）、
  没有可用的词条、其实是拼音词库、编码只差大小写、码元超过 63 个，或超过 31 个又有 6 码的编码。

操作见[形码码表](shape-tables.md)。

#### 码表造词（#76）

- 每张码表的自造词存在用户数据文件夹：五笔 86 是 `words_wubi.tsv`（繁体 `words_wubi_hant.tsv`），其他是 `tables/<id>.words.tsv`。
  每行“编码 Tab 词”，`#` 开头是注释。
- 可以在设置里添加，也可以打出来：用同一张码表连着打 2–4 个单字（`tables.auto_word_min_chars` / `auto_word_max_chars`），
  接着打了别的，就记成一个词。中途按了 Delete 或 Control、Option 快捷键、换了输入框、在密码框或不记录的场合、关了自学习时，不记。
- 编码按规则算：五笔 86 用 86 规则，其他码表用 `.json` 里的 `encoder`；没有规则的码表要在设置里手填编码。字的编码取最长的那个，
  有构词码（`encoder.stems`）时用构词码。
- 自造词排在同类的码表词之后。设置里的修改，下次打字就生效。

代码在 `table_word_code.h`、`table_words.h`。

## 4. 大小

2026 年 12 月随 1.9.3 生成的文件，MB 按 1,000,000 字节算：

| | 简体拼音 | 繁体拼音 | 粤拼 | 五笔 86 | 五笔 86 繁体 |
|---|---|---|---|---|---|
| `dict.bin` | 63.9 | 18.8 | 22.3 | 2.6 | 13.7 |
| `dict.idx` | 38.5 | 11.7 | 13.2 | 2.4 | 9.4 |
| `topn.bin` | 40.9 | 46.9 | 8.5 | | |

拼写索引都在 60 KB 以内。文件是映射的，用不到的不占内存。

## 5. 生成

源词典是 SQLite 文件，压缩后放在仓库里（`data/pinyin.dict.db.zip`、`data/wubi86.dict.db.zip`）：

```sql
CREATE TABLE dict (text TEXT, code TEXT, frequency INTEGER, syllable_ids TEXT);        -- 你好, ni hao, …, ni:hao
CREATE TABLE spellings (input TEXT, syllable TEXT, type INTEGER, credibility REAL);
```

`scripts/prepare_dictionary_bundle.py` 在临时副本上依次：

1. 去掉纯符号和 emoji（`filter_dictionary_symbols.py`）。它们由独立的 `symbols.json` 提供，混合的词（U盘）保留；
2. 修正拼音音节（见 5.1），只留单字和权重不低于 100 的词，加入补充词和字母词；
3. 生成拼写表、`dict.bin` 和 `dict.idx`（`build_runtime_dictionary.py`），五笔另生成前缀索引；
4. 生成 Top-N 索引（`build_pinyin_topn.py`，再由 `topn_builder` 转换）；
5. 从方案包编译双拼拼写表（`zhiyi-scheme`）；
6. 生成反查索引 `*.reverse.idx`（macOS 版现在只校验它，没有功能用到）；
7. 有 `--with-hant` 时生成繁体数据；
8. 写 `dictionary_manifest.json`，记下每个文件的角色、大小和 SHA-256。

命令见 [`scripts/README.md`](../scripts/README.md)。单独转换一份词典：

```sh
python3 data/tools/build_runtime_dictionary.py -i data/pinyin.dict.db.zip -o /tmp/pinyin
```

### 5.1 拼音音节修正

源词典有两个问题，由 `data/tools/repair_pinyin_dictionary.py` 在临时副本上修正，源文件不改：

- 一些词的音节边界是错的（西安 记成 `xian`）。按每个字自己的读音重新切分；切不开的少数词条删掉。
- 一批长尾词没有注音。只留三、四个字的，先用词典里已有的词注音（银行卡 → 银行 `yin:hang`），其余的字取常用的读音，
  最多 4 种组合，权重记为 100。

## 6. 用户数据

用户词库、候选偏好、手动候选顺序、隐藏的系统词和导入的词表都是用户数据文件夹里的文本文件，读进内存后建索引，和系统词典一起查。
见[用户词库与候选偏好](user-dictionary.md)。

### 6.1 繁體拼音词典（#62）

繁体用单独的词典 `pinyin-hant.dict.bin`、`.dict.idx`、`.topn.bin`，格式和简体相同，词按 OpenCC 标准字形存（裏、着）。

- **加载**：勾选了繁体（`languages.cycle` 里有 `zh_hant`）而且文件齐全时，第一次用到才打开。
- **用户文件**：各自一套（`*_pinyin_hant.tsv`）；模糊音和纠错的记录和简体共用。
- **字形**（`languages.zh_hant.variant`）：通用是标准字形；台灣、香港把词典给出的词换成当地字形（裏→裡），并用
  `pinyin-hant.regions.tsv` 里当地更高的权重。自动时，注音用台灣，粤拼用香港，拼音按首次设置时 Mac 的地区决定（`auto_variant`）。
- **生僻字**：按 Big5 的 5401 个常用字及其台港字形判断，不用简体的通用规范字表。
- **没有繁体数据的内容**：用简体写的快捷短语、日期时间、V 模式的中文数字按词转成繁体（`data/opencc/`）；
  emoji 跟随和候选翻译先把词转成简体再查。打简体时不用转换表。

### 6.2 注音字调表和粵拼词典（#62 Z2、J1）

- **注音字调表** `zhuyin-tones.bin`：注音用繁体拼音词典，打了声调时按这张表只留该声调的字，表里没有的字不过滤。
  格式：`"ZYTONES\0"`，uint32 版本（1）、音节数、音节区字节数、条目数；NUL 结尾、排好序的音节；
  条目 `{uint32 码位, uint16 音节编号, uint8 声调, uint8 0}`，声调的第 t-1 位表示第 t 声，第 5 声是轻声。
- **粵拼词典** `jyutping.dict.bin`、`.dict.idx`、`.topn.bin`、`.spellings.bin`：格式和拼音相同，音节是不带调的粤拼（`nei:hou`）。
  拼写表来自 `data/jyutping.schema.json`：简拼（声母 ng、gw、kw 是两个字母）和七对懒音，每对占一个模糊音位，依次是
  `n_l`、`ng_zero`、`gw_g`、`kw_k`、`ng_n`、`k_t`、`ng_m`。
- **粤语口语表** `yue_colloquial.txt`：每行一个字或词，`#` 开头是注释。打开“粤语口语优先”时，同音的这些字词加分
  （`jyutping.colloquial_boost`，默认 0.8）。
- **打法**：和全拼一样，可以打整个音节或只打声母。懒音按 `jyutping.lazy_penalty`（默认 1.5）扣分，不随选字学习。普通话的规则都不用：
  没有日期、英文单词、字母词、儿化、U / V 模式和纠错。
- **上文推荐**：内置模型能读粤拼，但只让音节打全的候选排第一。模型插件只认普通话拼音，在粤拼下不用。
- **用户文件**是 `*_jyutping.tsv`。

用法见[注音](zhuyin.md)和[粤拼](jyutping.md)。

## 7. 二进制加载

词典、索引和拼写表都由 `MappedFile`（`engine/include/cxxime/mapped_file.h`）只读映射，不复制到内存里。映射的页面在内存紧张时可以丢掉再从文件读回；
打开时会提前读入，避免打字时才读盘。

输入法按 `dictionary_manifest.json` 加载，必需的文件缺了、大小或 SHA-256 不对就失败；繁体的文件是可选的。`DictionaryMonitor`
（`shared/include/cxxime/dictionary_monitor.h`）监视清单，清单变了就重新加载，失败时继续用旧的。

**替换这些文件时，必须写新文件再改名，不能在原处改写或截断**：在 macOS 上，读一个被截短的映射文件会让进程崩溃（SIGBUS）。
改名以后，旧的映射继续有效，直到重新加载。更新一整套词典时，先放好其他文件，最后再替换清单。写同名文件的测试先调用
`MappedFile::rename_away(path)`。

## 8. 测试

ctest 里和词典有关的测试（怎么运行见 [`platform/README.md`](../platform/README.md)）：

| 测试 | 内容 |
|---|---|
| `topn_index_test` | Top-N 索引的写入和读取 |
| `mac_core_dictionary_monitor_test`、`mac_core_dict_replace_test`、`mac_core_dictionary_manifest_race_test` | 清单监视、替换正在使用的词典 |
| `mac_core_imports_test` | 导入 Rime 词库和码表，第 3 版索引 |
| `mac_core_lexicon_control_test`、`mac_core_text_encoding_test` | 用户词、词表和各种文件编码 |

打包时，`scripts/verify_dictionary_bundle.py` 检查每个文件的格式、版本和内容。
