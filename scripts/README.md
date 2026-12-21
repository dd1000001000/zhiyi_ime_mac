# 构建与数据脚本

`scripts/` 保存构建依赖下载与词典 bundle 生成脚本。词典源数据及 `data/tools/` 内部转换工具见
[`data/README.md`](../data/README.md)。打包、发布与测试工具不在公开仓库中。

## 脚本

| 脚本 | 职责 |
|------|------|
| `fetch_model.py` | 从 Hugging Face 下载 Laya 模型（zhen-feather-1212）到 `models/laya/`，从 [zhiyi_models](https://github.com/dd1000001000/zhiyi_models) 的 Release 下载词语 n-gram（`zh.ngram`，以及繁体的 `zh-Hant-free.ngram`，ngram-ml-1024）到 `models/ngram/`，都按固定的 SHA-256 核对 |
| `dictionary_bundle_layout.py` | 运行时词典文件与 manifest 角色的共享清单 |
| `prepare_dictionary_bundle.py` | 并行准备拼音、五笔运行时词典并生成 manifest；`--with-hant` 再加繁體数据（`mac/package/build_app.sh` 打包时加） |
| `build_pinyin_topn.py` | 生成供 `topn_builder` 使用的拼音 Top-N 中间索引 |
| `verify_dictionary_bundle.py`、`package_checks/` | 校验运行时词典、索引、反向索引、manifest，以及内置的双拼方案包和辅助码方案包；`--require-hant` 要求繁體数据齐全（正式打包）；`mac/package/build_app.sh` 每次构建 app 时对包里的数据目录运行它 |

## 生成词典

词典 bundle 的生成顺序：

```text
独立符号清单 + 源词典
  -> prepare_dictionary_bundle.py
  -> 独立生成 symbols.json，并过滤临时词典中的系统符号
  -> 拼音 Top-N 构建中间文件
  -> topn_builder 绑定 pinyin.dict.bin 并生成共享候选索引
  -> 为拼音和五笔 dict.bin 生成反向索引
  -> dictionary_manifest.json
  -> verify_dictionary_bundle.py
```

`topn_builder` 由正常构建生成（`tools/topn_index`）。单独运行词典准备脚本：

```sh
python3 scripts/prepare_dictionary_bundle.py \
    --data-dir data --output-dir dist/data \
    --topn-builder build/tools/topn_index/topn_builder \
    --scheme-tool build/tools/zhiyi_scheme/zhiyi-scheme
```
