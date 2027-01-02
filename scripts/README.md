# 构建与数据脚本

`scripts/` 里是下载模型、生成和校验运行时词典的脚本，以及几个 macOS 开发工具。词典的源数据和
`data/tools/` 里的转换工具见 [`data/README.md`](../data/README.md)。打包在 `mac/package/`，发布和 CI 在
`mac/release/`，测试在 `mac/core/tests/`。

## 脚本

| 脚本 | 用途 |
|------|------|
| `fetch_model.py` | 下载内置模型 zhen-feather-1225 到 `models/laya/`（来自 Hugging Face），下载简体、繁体、粤语三份词语 n-gram（`zh.ngram`、`zh-Hant-free.ngram`、`zh-yue.ngram`）到 `models/ngram/`（来自 [zhiyi_models](https://github.com/dd1000001000/zhiyi_models) 的 Release）。都按脚本里固定的 SHA-256 核对。`--pack` 只供维护者打发布用的 zip |
| `prepare_dictionary_bundle.py` | 由 `data/` 生成一整套运行时词典和 `dictionary_manifest.json`。`--with-hant` 再加繁体数据，`--table-sources` 指定繁体码表的来源文件夹，`--workers` 设并行数 |
| `dictionary_bundle_layout.py` | 运行时文件和清单角色的对照表，生成、校验和打包共用 |
| `build_pinyin_topn.py` | 生成拼音（或粤拼，`--scheme jyutping`）Top-N 索引的中间文件，再由 `topn_builder` 转成运行时格式 |
| `verify_dictionary_bundle.py`、`package_checks/reverse_index.py` | 校验运行时词典、索引、反查索引和清单，以及内置的双拼方案包和辅助码方案包。`--require-hant` 要求繁体数据齐全。`mac/package/build_app.sh` 每次构建都会对 app 里的数据目录运行它 |
| `source_date.py` | 给可重复构建用的固定时间：`SOURCE_DATE_EPOCH`，没有时取当前提交的时间 |
| `gen_syllable_frequency.py` | 从拼音词典生成 `engine/src/syllable_frequency.h`（每个音节的占比）。只在拼音词典更新后运行 |
| `mac_corpus_diff.py` | 比较 `mac/core/tests/corpus/run_corpus.sh` 的两次输出，见[语料说明](../mac/core/tests/corpus/README.md) |
| `mac_sanitize.sh` | 用 AddressSanitizer / UBSan 和 ThreadSanitizer 构建并运行测试，见 [`platform/README.md`](../platform/README.md) |
| `llama_server_pos/` | 给 llama.cpp 打补丁并编译离线翻译和高级模型用的 `llama-server`，见[它的说明](llama_server_pos/README.md) |

`package_checks/no_maps.py` 是和 Windows 版共用的文件，在本仓库里不能单独运行；同样的检查（包里没有 ODbL 的地名词表）在
`mac/package/data_checks.sh`。

## 生成词典

```text
symbol_catalog.json + 源词典
  -> 重新生成 symbols.json，和仓库里的比对
  -> 在临时库里补词、修音节，去掉系统符号
  -> dict.bin、音节索引、拼写表、五笔前缀索引
  -> 双拼拼写表（zhiyi-scheme 从方案包编译）
  -> Top-N 中间文件 -> topn_builder -> pinyin.topn.bin
  -> 反查索引
  -> 繁体数据（--with-hant）
  -> dictionary_manifest.json
```

`topn_builder` 和 `zhiyi-scheme` 由正常的 CMake 构建生成（构建步骤见 [`platform/README.md`](../platform/README.md)）。
打包脚本会自动做下面这些；单独运行时：

```sh
OUT="$PWD/build-mac/data"
python3 scripts/prepare_dictionary_bundle.py \
    --data-dir data --output-dir "$OUT" \
    --topn-builder build-mac/release/tools/topn_index/topn_builder \
    --scheme-tool build-mac/release/tools/zhiyi_scheme/zhiyi-scheme
```

要带繁体数据，先下载码表来源（约 5 MB，按固定的 SHA-256 核对），再加两个参数：

```sh
mac/release/fetch_inputs.sh --only hant build-mac/release/cache
python3 scripts/prepare_dictionary_bundle.py ... \
    --with-hant --table-sources build-mac/release/cache/tables
```

`verify_dictionary_bundle.py --data-dir <目录>` 检查的是 app 里完整的数据目录，除了上面生成的文件，还要求有打包时复制进去的配置和方案包。
