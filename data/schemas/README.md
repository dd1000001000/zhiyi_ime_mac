# 全拼的拼写规则

`pinyin.full-pinyin.schema.json` 规定全拼下哪些字母能打出哪个音节：简拼、几种别的写法和模糊音。
`data/tools/generate_pinyin_spellings.py` 按它展开音节表，生成 `pinyin.spellings.bin`；打包时由
`scripts/prepare_dictionary_bundle.py` 自动运行。JSON 不能写注释，每条规则的意思写在这里。

不在这里的：

- 双拼：在方案包 `data/schemes/shuangpin/<id>/scheme.json` 里，由 `zhiyi-scheme` 编译，格式见
  [方案包](../../docs/schemes.md)。十组模糊音、ü 的打法和单字母音节由编译器处理
  （`engine/include/cxxime/shuangpin_compiler.h`），不写在方案里。
- 粤拼：`data/jyutping.schema.json`，格式和这里相同，模糊音组换成七对懒音。
- 字母词的字母（U盘 的 U）：不经过这些规则，由生成脚本单独加。

## 文件结构

```json
{
  "scheme_id": "full_pinyin",
  "speller": {
    "type": "full_pinyin",
    "algebra": ["规则", "..."],
    "fuzzy_groups": [
      { "name": "z_zh", "bit": 1, "part": "initial", "rules": ["规则", "..."] }
    ]
  }
}
```

字段必须和上面完全一致，多一个少一个都会报错。

- `algebra`：按顺序执行的规则。
- `fuzzy_groups`：每组一对模糊音，在 `algebra` 之后执行。`name` 就是设置文件里 `engine.fuzzy_groups` 用的名字；
  `bit` 是写进拼写表的标记，每组一位，互不相同，引擎靠它单独开关每一对；`part` 是这组改动的部分。

规则写法是 `类型/正则/替换/`，和 librime 的拼写运算兼容。

| 类型 | 作用 | 结果的类型 | 可信度（自然对数） |
|---|---|---|---|
| `abbrev` | 保留原拼写，另加简拼 | 简拼 | -0.693（即 ln 0.5） |
| `derive` | 保留原拼写，另加一种写法 | 正常 | 0 |
| `fuzz` | 保留原拼写，另加模糊音写法 | 模糊音 | -0.693 |
| `xform` | 换成新写法，不保留原拼写 | 正常 | 0 |
| `erase` | 删掉匹配的拼写 | | |
| `xlit` | 逐个字符替换 | 正常 | 0 |

现在的文件只用了前三种。`fuzzy_groups` 里只能写 `fuzz`。

## 现有规则

### `algebra`

| 规则 | 效果 |
|---|---|
| `abbrev/^([a-z]).+$/$1/` | 首字母简拼：`d` 可以是 `di`、`da`…… |
| `abbrev/^([zcs]h).+$/$1/` | 两个字母的声母简拼：`zh` 可以是 `zhang` |
| `derive/^([nl])ve$/$1ue/` | `nve`、`lve` 也可打 `nue`、`lue` |
| `derive/^([jqxy])u/$1v/` | `ju`、`qu`、`xu`、`yu` 开头的也可打 `jv`、`qv`、`xv`、`yv` |
| `derive/un$/uen/` | `lun` 也可打 `luen` |
| `derive/ui$/uei/` | `hui` 也可打 `huei` |
| `derive/iu$/iou/` | `liu` 也可打 `liou` |
| `derive/([aeiou])ng$/$1gn/` | `ng` 打反成 `gn`：`fang` 也可打 `fagn` |

### `fuzzy_groups`

每组都是双向的。

| `name` | `bit` | `part` | 互通 |
|---|---|---|---|
| `z_zh` | 1 | `initial` | z、zh |
| `c_ch` | 2 | `initial` | c、ch |
| `s_sh` | 4 | `initial` | s、sh |
| `n_l` | 8 | `initial` | n、l |
| `an_ang` | 16 | `final` | an、ang |
| `en_eng` | 32 | `final` | en、eng |
| `in_ing` | 64 | `final` | in、ing |
| `l_r` | 128 | `initial` | l、r |
| `f_h` | 256 | `initial` | f、h |
| `wang_huang` | 512 | `syllable` | 整个音节 wang、huang |

一个音节的同一部分最多变一次：n=l 和 l=r 都打开时，n 和 r 仍不互通。声母和韵母可以同时变（`zan` 可以是 zhang）。
整音节的一组不和别的组叠加。

## 修改规则

每条规则都作用于前面已经得到的全部拼写，所以顺序会影响结果。改完要重新生成词典；拼写变了，排序和学习也可能受影响。
模糊音组的名字和位值还写在引擎和双拼编译器里，要一起改。
