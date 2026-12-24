# Unicode 数据

这里保存 Unicode 官方文件的原样副本，用来离线生成符号和 emoji 的分类数据。它们不会装进 app，
输入法运行时也不读取；构建词典时用的是由它们生成的 `data/tools/dict_builder/emoji_classification.json`。

## 官方下载地址

| 本地文件 | 官方下载地址 | 用途 |
|---|---|---|
| `17.0/emoji-test.txt` | [emoji-test.txt](https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt) | 完整 emoji 序列及分组；`/bq` 表情分类也按它展开 |
| `17.0/emoji-data.txt` | [emoji-data.txt](https://www.unicode.org/Public/17.0.0/ucd/emoji/emoji-data.txt) | 每个码点的 emoji 属性 |
| `17.0/UnicodeData.txt` | [UnicodeData.txt](https://www.unicode.org/Public/17.0.0/ucd/UnicodeData.txt) | Unicode 通用类别，从中取标点（P）和符号（S） |
| `cldr48/annotations.zh.json` | [annotations.json](https://raw.githubusercontent.com/unicode-org/cldr-json/48.0.0/cldr-json/cldr-annotations-full/annotations/zh/annotations.json) | emoji 的中文名字和关键词，生成 `symbols.json` 的 `emoji_words` |

文件必须保持官方的原始字节，不要修改内容或换行符。`.gitattributes` 已关闭这些文件的换行转换。
前三个文件的 SHA-256 固定在 `generate_emoji_classification.py` 里，第四个固定在 `generate_symbols.py` 里。

## 重新生成

在仓库根目录运行，不需要联网：

```sh
python3 data/tools/generate_emoji_classification.py
python3 data/tools/generate_symbol_ranges.py \
    --source data/tools/dict_builder/emoji_classification.json \
    --output shared/src/symbol_ranges.inc
python3 data/tools/generate_symbols.py \
    --catalog data/symbol_catalog.json --output data/symbols.json
```

没有升级 Unicode 版本时，重新生成的文件应该和仓库里的完全一样，用 `git diff` 可以确认。

少了文件或 SHA-256 不符时，脚本在写输出之前就报错。这时从上表的地址重新下载到原来的位置，不要改脚本里的
SHA-256 来绕过检查。要升级 Unicode 版本，先审核新的官方文件，再更新脚本里的地址和 SHA-256。
