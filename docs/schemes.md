# 输入方案包（macOS）

本页是 macOS 版的说明，方案包的格式和 Windows 版相同，同一个 zip 两边都能用。

知意输入法的双拼方案和辅助码方案用同一种格式写：一个文件夹（或打成 zip），里面一个 `scheme.json` 清单，辅助码方案另有一个 `chars.tsv` 码表。内置的六种双拼（微软、小鹤、自然码、搜狗、智能ABC、首道）也是这样写的（应用内 `Contents/Resources/data/schemes/shuangpin/<id>/scheme.json`），可以照着改。

## 包的样子

```
my_shuangpin/              ← 文件夹名 = id
  scheme.json              ← 清单 + 双拼键位（双拼只有这一个文件）
  LICENSE.txt              ← 可选

my_aux/
  scheme.json              ← 清单 + 辅码参数
  chars.tsv                ← 字 → 码
  LICENSE.txt              ← 可选
```

- **id**：小写字母、数字开头，之后可以有小写字母、数字、`.`、`_`、`-`，最长 64 个字符，不能以 `.` 结尾。清单里的 `id` 要和文件夹名相同。
- 导入的方案和内置方案分开：配置里内置方案写 id 本身（`xiaohe_shuangpin`），导入的写 `custom:<id>`。导入的方案可以和内置的同名，不会盖住内置的。
- 其他文件一律忽略。

## 先自己试一下

设置程序导入方案时（“常规”页方案下拉框下面的“导入…”）会检查方案包，逐条列出错误和警告。应用里还带有命令行工具 `zhiyi-scheme`：

```sh
scheme="/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-scheme"
"$scheme" validate ~/Desktop/my_shuangpin
```

| 命令 | 作用 |
| --- | --- |
| `validate <方案文件夹> [--syllables <文件>]` | 检查 `scheme.json`（辅助码方案连 `chars.tsv` 一起）；没有错误时退出码是 0 |
| `compile <方案文件夹> --syllables <文件> --output <文件>` | 把双拼方案编译成输入法在内存里用的拼写表（`.spellings.bin`） |

`--syllables` 是音节表：一个 `.spellings.bin`（全拼拼写表），或每行一个音节的文本文件。`validate` 不写时用应用里的
`data/pinyin.spellings.bin`。

双拼方案会按输入法实际用的音节编译一遍，所以撞码、码太长这些问题在这里就能看到。设置程序导入和管理方案用的 `list`、`import`、`export`、`remove`、`check`、`view` 也在这个工具里，输出是 JSON。

## 放到哪里

最简单的是在设置程序的“常规”页点双拼方案或辅助码方案下面的“导入…”，选方案的 zip：检查通过后方案装进去并选用。同 id 的导入方案已经有了时会先问：替换它（旧的移到废纸篓），或者两个都留着（新的换一个 id 和名字），或者不导入。“管理…”里可以导出、删除、检查和查看方案。

也可以手动放：导入的双拼方案放在 `~/Library/Application Support/ZhiyiIME/schemes/shuangpin/<id>/`，辅助码方案放在 `schemes/aux_code/<id>/`（移动过数据文件夹时在你选的位置下），然后在设置的下拉框里选它。

- 方案读不出来（文件坏了、被删了、有错误）时，双拼改用小鹤双拼，辅助码暂时不起作用，配置不动；下一次打字时候选窗第一个候选后面会提示一次“方案读取失败”。设置页的下拉框里这个方案显示成“找不到：…”，不去动它的话保存的值不变。修好文件后再改一次任何设置，就会重新读。
- 改了 `scheme.json` 也一样：下一次设置变化时重新读。

## 清单的公共字段

| 字段 | 必填 | 说明 |
|---|---|---|
| `schema_version` | 是 | 现在是 `1`。比输入法认识的大时不读（“这个方案需要新版知意”） |
| `kind` | 是 | `shuangpin` 或 `aux_code` |
| `id` | 是 | 见上 |
| `name` / `name_en` | `name` 必填 | 中文名 1～40 字、英文名 1～80 字；没写 `name_en` 用 `name` |
| `short_name` / `short_name_en` | 否 | Windows 版的托盘菜单用（macOS 版不显示），1～8 / 1～16 字 |
| `version`、`author` | 否 | 只显示 |
| `license` | 否 | SPDX 表达式或文字，最长 80 字 |
| `source_url` | 否 | 只能是 `https://` |
| `description` / `description_en` | 否 | 最长 400 字 |
| `shuangpin` | kind 为 shuangpin 时必填 | 见下 |
| `aux_code` | kind 为 aux_code 时必填 | 见下 |

- 名字里的控制字符和不可见字符（含双向文字控制符）会被去掉。
- 不认识的字段给警告并忽略。`scheme.json` 最大 256 KB。
- 导入的方案检查得宽：能用的部分照用，问题写成警告；内置方案检查得严。

## 双拼 `shuangpin`

| 字段 | 必填 | 说明 |
|---|---|---|
| `alphabet` | 是 | 用到的键：a–z，可以再加 `;`，不重复 |
| `initials` | 写了 `finals` 时 zh、ch、sh 必写 | 声母 → 一个键。单字母声母没写的就是它自己（`b` → `b`） |
| `finals` | 否（不写时 `syllables` 要覆盖全部音节） | 韵母 → 一个键，或几个键的数组（`"ue": ["t", "v"]`）。`a e i o u v` 没写的是它自己；`van`、`vn`、`ve` 没写的用 `uan`、`un`、`ue` 的键 |
| `zero_initial` | 否 | 零声母音节的规则，见下 |
| `zero_initials` | 否 | 零声母音节 → 码或码的数组，逐条写；比 `zero_initial` 优先 |
| `final_aliases_by_initial` | 否 | 某个声母后韵母换个写法再编码。不写时 j、q、x、y 后的 `u`、`uan`、`ue`、`un` 也能用 ü 的写法（`v`、`van`、`ve`、`vn`）；写 `{}` 表示不要 |
| `syllables` | 否 | 例外音节 → 码或数组，整个替换算出来的码 |
| `expected_collisions` | 否 | 码 → 音节数组，声明有意让几个音节共用一个码 |
| `example` | 否 | `{"text": "你好", "keys": "nihc"}`，检查时会核对能不能打出来 |

`zero_initial` 的写法：

| `mode` | 规则 | 例子 |
|---|---|---|
| `explicit` | 不生成，全靠 `zero_initials`（默认） | — |
| `double_first` | 单字母韵母双击；两个字母的韵母：本身，加上首字母 + 韵母的键；三个字母：首字母 + 韵母的键 | 小鹤、自然码 |
| `first_plus_final` | 首字母 + 韵母的键 | 拼音加加 |
| `fixed_key` | 固定键（`"key": "o"`）+ 韵母的键 | 智能ABC |

- 可以组合：`{"mode": "fixed_key", "key": "o", "also": "first_plus_final"}` 两套码都生成。
- `"keep_literal": true`：两个字母的零声母音节另外保留本身作码（ai → ai）。
- er：`finals` 里有 `er` 时，码 = 首键 + `finals.er`；没有时 `double_first`、`first_plus_final` 下是 `er`，`fixed_key` 下要在 `zero_initials` 里写。

编码规则：在 `syllables` 里的用它的码；零声母音节按上面的规则；其余取最长的声母，余下是韵母，码 = 声母键 + 韵母键。每个码 1～2 个键，都在 `alphabet` 里，不能以 `;` 开头。模糊音按输入法固定的规则自动生成，不用写。

例子（小鹤双拼，节选）：

```json
{
  "schema_version": 1,
  "kind": "shuangpin",
  "id": "my_xiaohe",
  "name": "我的小鹤",
  "short_name": "我的小鹤",
  "shuangpin": {
    "alphabet": "abcdefghijklmnopqrstuvwxyz",
    "initials": {"zh": "v", "ch": "i", "sh": "u"},
    "finals": {"ai": "d", "an": "j", "ang": "h", "ao": "c", "ei": "w", "en": "f", "eng": "g",
               "ia": "x", "ian": "m", "iang": "l", "iao": "n", "ie": "p", "in": "b", "ing": "k",
               "iong": "s", "iu": "q", "ong": "s", "ou": "z", "ua": "x", "uai": "k", "uan": "r",
               "uang": "l", "ue": "t", "ui": "v", "un": "y", "uo": "o"},
    "zero_initial": {"mode": "double_first"},
    "example": {"text": "你好", "keys": "nihc"}
  }
}
```

## 辅助码 `aux_code`

| 字段 | 必填 | 说明 |
|---|---|---|
| `alphabet` | 是 | 码用到的字母（a–z 的一部分），如笔画 `hspnz` |
| `max_code_len` | 是 | 1～24；码比它长时截短 |
| `data` | 是 | 只能是 `chars.tsv` |
| `root_initial_keys` | 否 | 字根按哪种声母键，如 `{"zh": "v", "ch": "i", "sh": "u"}` |
| `match` | 否 | 只有 `prefix`：打出的字母是码的开头就算命中 |
| `suggested_match` | 否 | `last` 或 `any`，只在设置里提示 |
| `example` | 否 | 示例文字，如 `"张 = gc（弓 + 长）"` |
| `hint_column` | 否 | `chars.tsv` 第三列是拆分提示 |

`chars.tsv`（UTF-8，`#` 开头是注释）：

```
# 字<TAB>码1,码2[<TAB>提示]
张	gz,gc	弓长
长	zp,cp
```

- 第一列是一个汉字；兼容汉字会折成统一汉字并给警告。
- 同一个字写几行会合并，先出现的码在前；每个字最多 16 个码。

内置的三种辅码（部件首字母、五笔 86、笔画）也是这种包（许可 GPL-3.0，数据来自雾凇拼音等，见 [辅助码](aux-code.md) 的数据来源），随应用提供，放在应用内的 `Contents/Resources/data/auxcode/`，文件名是平的：`components.scheme.json`、`components.chars.tsv`、`components.LICENSE.txt`（五笔、笔画同样）。导入的辅码方案（`custom:<id>`）输入法直接读它文件夹里的 `chars.tsv`。

自己补的码照旧写在辅码文件夹里：内置方案写 `aux_user.<id>.tsv`（如 `aux_user.components.tsv`），导入的方案写 `aux_user.custom_<id>.tsv`。

## 相关

- [辅助码](aux-code.md)
- [设置说明](settings-guide.md)
