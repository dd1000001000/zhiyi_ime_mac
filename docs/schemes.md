# 输入方案包

双拼方案和辅助码方案可以自己写，也可以导入别人写好的。一个方案是一个文件夹，打成 zip 就是方案包，Windows 版和 macOS 版通用。

内置的六种双拼（微软、小鹤、自然码、搜狗、智能ABC、首道）也是这种格式，在应用里的 `Contents/Resources/data/schemes/shuangpin/<id>/scheme.json`，可以照着改。

## 导入和管理

**导入**：设置的“语言与输入”页 → 点“双拼”或“全拼” → 点双拼方案或“形码方案”旁边的“导入…”，选 zip。检查通过后装好，并在这个面板里选上。包自己写着是哪一类，从另一类旁边导入也会装对：双拼包选进双拼方案，辅助码包选进“形码方案”。这个输入方式的辅助码关着时只装好、不选上，提示会说明。辅助码也能直接选码表文件，见[导入码表](aux-code.md#导入码表)。

已经有同 id 的导入方案时，会问替换它（旧的移到废纸篓），还是两个都留着。

**管理**：点旁边的“管理…”，列出所有双拼方案和辅助码方案，可以“查看键位”或“查看码表”、“导出…”、“重新检查”、“打开文件夹”和“删除”。内置方案能导出，不能删除。删除的方案移到废纸篓；还在用它的输入方式一起换回默认方案（小鹤双拼或部件首字母）。

**手动放**：把方案文件夹放进数据文件夹的 `schemes/shuangpin/<id>/` 或 `schemes/aux_code/<id>/`，默认在 `~/Library/Application Support/ZhiyiIME/` 下，再到设置里选它。改了文件以后，在“管理方案”里点“重新检查”。

**方案读不出来时**（文件坏了或被删了），双拼暂时改用小鹤双拼，辅助码暂时不起作用，候选窗提示一次。设置里显示“找不到：…”，保存的选择不变。

## 包里有什么

```
my_shuangpin/              ← 文件夹名就是 id
  scheme.json              ← 清单和双拼键位
  LICENSE.txt              ← 可选

my_aux/
  scheme.json              ← 清单和辅助码参数
  chars.tsv                ← 字 → 码
  LICENSE.txt              ← 可选
```

- **id** 以小写字母或数字开头，后面可以有小写字母、数字、`.`、`_`、`-`，最长 64 个字符，不能以 `.` 结尾。清单里的 `id` 要和文件夹名相同。
- 配置文件里，内置方案写 id 本身（`xiaohe_shuangpin`），导入的写 `custom:<id>`。导入的方案可以和内置的同名，互不影响。
- 其他文件不装入。

## 用命令行检查

应用里带有命令行工具 `zhiyi-scheme`：

```sh
scheme="/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/zhiyi-scheme"
"$scheme" validate ~/Desktop/my_shuangpin
```

它列出错误和警告；没有错误时退出码是 0。双拼方案会按输入法实际用的音节编译一遍，所以撞码、码太长、缺音节都能查出来。

| 命令 | 作用 |
| --- | --- |
| `validate <方案文件夹> [--syllables <文件>]` | 检查方案 |
| `compile <方案文件夹> --syllables <文件> --output <文件>` | 把双拼方案编译成拼写表（`.spellings.bin`） |
| `list`、`import`、`export`、`remove`、`check`、`view` | 设置程序用的管理命令，输出 JSON；不带参数运行可以看用法 |

`--syllables` 是一个 `.spellings.bin`，或每行一个音节的文本文件；`validate` 不写时用应用自带的音节表。

## 清单的公共字段

| 字段 | 必填 | 说明 |
|---|---|---|
| `schema_version` | 是 | 现在是 `1`。比输入法认识的大时不读 |
| `kind` | 是 | `shuangpin` 或 `aux_code` |
| `id` | 是 | 见上 |
| `name` / `name_en` | `name` 必填 | 中文名 1～40 字，英文名 1～80 字；没写 `name_en` 时用 `name` |
| `short_name` / `short_name_en` | 否 | 1～8 / 1～16 字，只有 Windows 版显示 |
| `version`、`author` | 否 | 只显示 |
| `license` | 否 | SPDX 表达式或文字，最长 80 字 |
| `source_url` | 否 | 只能是 `https://` |
| `description` / `description_en` | 否 | 最长 400 字 |
| `shuangpin` | `kind` 为 `shuangpin` 时必填 | 见下 |
| `aux_code` | `kind` 为 `aux_code` 时必填 | 见下 |

- 名字里的控制字符和不可见字符会被去掉。不认识的字段忽略，并给警告。`scheme.json` 最大 256 KB。
- 双拼方案缺码的音节不超过 5% 时也能导入：零声母音节按规则补上码，其余的打不出来，警告里会列出。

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
| `expected_collisions` | 否 | 码 → 音节数组，声明有意让几个音节共用一个码，如内置双拼的 `"lt": ["lue", "lve"]`。`lo`（咯）只在全拼里打，双拼不收，不用写 |
| `example` | 否 | `{"text": "你好", "keys": "nihc"}`，检查时只核对每两个键是不是方案里有的码，不对就警告 |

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

例子（小鹤双拼）：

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
| `alphabet` | 是 | 码用到的字母（a–z 的一部分），如笔画的 `hspnz` |
| `max_code_len` | 是 | 1～24；更长的码会截短 |
| `data` | 是 | 只能是 `chars.tsv` |
| `root_initial_keys` | 否 | 部件按哪种声母键，如 `{"zh": "v", "ch": "i", "sh": "u"}` |
| `match` | 否 | 只有 `prefix`：打出的字母是码的开头就算符合 |
| `suggested_match` | 否 | 建议的“看哪个字”：`last` 或 `any`，不会替你改设置 |
| `example` | 否 | 示例文字，如 `"张 = gc（弓 + 长）"` |
| `hint_column` | 否 | `true` 表示 `chars.tsv` 第三列是拆分提示 |

`chars.tsv` 是 UTF-8 文本，`#` 开头是注释：

```
# 字<Tab>码1,码2[<Tab>提示]
张	gz,gc	弓长
长	zp,cp
```

- 第一列是一个汉字。兼容汉字换成统一汉字，并给警告。
- 同一个字写几行会合并，先出现的码在前；每个字最多 16 个码。

内置的三种辅助码（部件首字母、五笔 86、笔画）内容和这种包一样，许可是 GPL-3.0，数据来源见[辅助码](aux-code.md#数据来源)。它们在应用的 `Contents/Resources/data/auxcode/` 里，三种放在同一个文件夹，用文件名区分：`components.scheme.json`、`components.chars.tsv`、`components.LICENSE.txt`。

只想给一个方案补几个码，不用改方案，见[我的码表](aux-code.md#我的码表)。
