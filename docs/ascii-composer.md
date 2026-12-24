# 组合输入：中英混打、符号和修饰键

本文是开发文档，说明中文模式下字母、数字和符号混着打时引擎怎么处理，轻按修饰键怎么切换，`/` 符号菜单怎么工作。改这些行为时要同时改本文。

## 1. 原则

中文模式下可以直接打 `C++`、`a+b`、`name@example`，不用先切到英文。

1. 正在打的内容（preedit）始终由知意管，不会留下一半，再把同一个按键交给程序。
2. 处于哪种状态是明确记录的（`CompositionScheme`），不靠猜字符串内容。
3. 主键盘的数字和符号可以选词、翻页；小键盘的总是字面输入。
4. preedit 只含 ASCII，最长 64 字节（`shared/include/cxxime/input_limits.h` 的 `kMaxInputCodeLength`），到上限后不再追加。

## 2. 组合状态

`engine/include/cxxime/candidate_selection.h` 的 `CompositionScheme`：

| 状态 | 含义 | 候选 |
|------|------|------|
| `kPinyin`、`kWubi` | 正在打拼音或码表编码。下文合称“编码状态” | 查词典 |
| `kInlineAscii` | 内联英文：按原样处理的字母、数字和符号 | 没有 |
| `kSymbol` | 以 `/` 开头的符号菜单 | 查符号表 |
| `kUvMode` | U 模式和 V 模式，见 [U/V 模式](uv-mode.md) | 见该文 |
| `kTablePinyin` | 码表的临时拼音，见[形码码表](shape-tables.md#临时拼音) | 查拼音词典 |

上屏、取消和清空都会清掉这个状态。

## 3. 内联英文

### 3.1 怎么进入

- 没在打字时按 Shift + 字母，保留大小写开始打英文。只有输入中的文字，不弹候选窗。这个输入方式的“Shift+字母”设成“直接打出大写字母”时，字母直接上屏，不进入这个状态（`shift_letter`）。
- 编码状态下，按一个打出英文、并设成“接在编码后”的键，如 `+`、`@`、`*`。哪些键是这样，由标点表的 `join_code` 决定，见[自定义标点](punctuation.md)。
- 编码没有候选时，打数字或符号。
- 编码或符号状态下，打小键盘的数字和 `+` `-` `*` `/` `.`，全角时也一样。
- 符号状态下，打了符号表接不下去的字符。
- 轻按设成 `inline_ascii` 的修饰键。

从编码或符号状态进入时，会记住原来的状态、编码和光标位置。不会先上屏一部分，候选暂时隐藏。

### 3.2 编辑和恢复

`←`、`→`、Home、End 移动光标，Backspace、Delete 删除，字符插在光标处。

删掉后加的字符、内容又变回编码时，自动恢复成原来的状态并重新查候选。例如 `ni*/` 删两下变回 `ni`，拼音候选重新出现；再删成 `n` 也会重新查。

- 从编码状态来的：恢复成原编码，或剩下的是非空的小写 a–z。
- 从符号状态来的：必须和原来的符号编码完全一样。
- 只移动光标不会恢复。

### 3.3 上屏和取消

| 按键或事件 | 结果 |
|------------|------|
| Return | 原样上屏，不改变中英文模式 |
| Space | 原样上屏，再打一个空格：`Hello` 加空格 → `Hello ` |
| Esc | 取消 |
| 系统要求提交 | 原样上屏，保留大小写 |

用 `inline_ascii` 修饰键临时切到英文的，上屏、取消或失去焦点后回到中文。其他方式进入时，不影响中英文模式。

## 4. 有候选时的数字和符号

半角的编码状态下，按这个顺序处理：

1. 主键盘 `1`–`9` 选这一页的第 1–9 个，`0` 选第 10 个。这一页没有那么多候选时，先上屏高亮的候选，再打出这个数字。
2. 翻页键翻页（`shortcuts.page_up`、`page_down`，默认 `-`、`=`；可选 `-` `,` `[` 和 `=` `.` `]`）。英文单词联想里这些键照常打出；V 模式里 `-` 是减号。
3. 小键盘的数字和运算符：进入内联英文。
4. 打出英文、且设成“接在编码后”的键：进入内联英文。
5. 没有候选时，其他数字和符号：进入内联英文。
6. 其余情况：上屏高亮的候选，再打出标点。例如 `nihao` 加 Shift + 6 → “你好……”。

没在打字时：

- 小键盘的数字和运算符直接打出 ASCII，不转成中文标点或全角，也不打开符号菜单。
- 全角模式下，主键盘的符号打出标点表的全角一栏；英文标点下打出全角字符。
- 数字后面紧跟的主键盘 `.` 是小数点，交给程序（`3.14`）。中间按过方向键或 Backspace 就不算。只有句点这样，数字后面的 `,` 仍是“，”。

全角的编码状态下，主键盘的符号先上屏候选，再打出全角字符；只有把全角的值改成英文、并设成“接在编码后”的键才接在编码后。

## 5. `/` 和 `\`

中文标点、半角时：

| 当前状态 | `/` | `\` |
|----------|-----|-----|
| 没在打字 | 打开符号菜单；马上再按一次打出 `/` | 打出 `、` |
| 编码有候选 | 上屏候选，再打出 `/` | 上屏候选，再打出 `、` |
| 编码没有候选 | 进入内联英文 | 进入内联英文 |
| 内联英文 | 插入 `/` | 插入 `\` |
| 符号编码接不下去 | 进入内联英文 | 进入内联英文 |

`/` 只在中文模式、中文标点、半角、并打开“斜杠键打开符号输入”（`engine.slash_symbols`）时打开符号菜单。否则：

- 全角时打出 `／`。
- 英文标点或关掉这个开关时，交给程序。已经在打字时，仍先上屏候选，再打出 `/`。
- 关掉开关后，符号菜单用 U 模式的 `uu` 打开。

## 6. 符号菜单

按 `/` 列出分类，用数字、空格或鼠标进入。也可以直接打缩写，如 `/bd`（标点）、`/sx`（数学）、`/sz`（序号）、`/bq`（表情）。Backspace 改编码，Esc 取消，Return 原样上屏编码。

- 分类名只用来进入，不会上屏。
- 五笔的满码上屏、顶屏规则在这里不起作用。
- 后面加了接不下去的字符会进入内联英文，删掉后回到符号候选。

系统词典里没有纯符号和表情，它们都从这里来（见[词典系统设计](dictionary.md)）。例外是词后面跟着的表情和符号（`engine.emoji_candidates`，默认开）：打 `xiao`，“笑”后面有 😄；打 `shang`，“上”后面有 ↑。每页最多占一半。对照表是 `data/symbols.json` 的 `symbol_words` 和 `emoji_words`，见 [data/README.md](../data/README.md)。

## 7. 码表满码以后

满码后再打一个字母（以五笔的第五码为例）：

- 有候选，且“满码后顶屏”开着：先上屏第一个候选，这个字母开始下一个字。
- 没有候选，且“空码时”是“提示”：前面的编码清掉，这个字母开始下一个字。

这只在编码状态下发生，内联英文和符号菜单里的字母不会触发。四码没有候选时打了数字，会进入内联英文；删掉数字回到四码后，再打字母仍按上面处理。其他选项见[形码码表](shape-tables.md#每张码表的设置)。

## 8. 修饰键配置

单独轻按 Shift、Control、Option 或 Caps Lock 做什么，由配置文件的 `ascii_composer.switch_key` 决定。macOS 版的默认值：

```json
{
    "ascii_composer": {
        "switch_key": {
            "Shift_L": "code",
            "Shift_R": "code",
            "Control_L": "noop",
            "Control_R": "noop",
            "Caps_Lock": "code"
        }
    }
}
```

`data/default.json` 里 `Caps_Lock` 是 `clear`，macOS 版由 `mac/package/default.mac.json` 改成 `code`。Option 键写作 `Alt_L`、`Alt_R`。

| 值 | 行为 |
|--------|------|
| `code` | 已打的字母原样上屏，再切换语言 |
| `clear` | 清空已打的字母，再切换语言 |
| `candidate` | 上屏高亮的候选，再切换语言 |
| `inline_ascii` | 正在打字时，已打的内容转成临时的内联英文；没在打字时切换语言 |
| `set_ascii_mode` | 只切到英文；正在打字时，内容先转成内联英文 |
| `unset_ascii_mode` | 只切回中文 |
| `toggle_style`、`toggle_punct`、`toggle_shape`、`toggle_voice` | 切换输入方式、中英文标点、全角半角，开始或结束语音输入 |
| `noop` | 不处理 |

设置的“按键”页能选切换语言的键，以及“切换语言时已打的字母”怎么办（前三种）。

- **什么算轻按**：单独按下再松开，中间没按别的键，没有移动选区，按住不超过 0.5 秒。时长和选区由 `mac/ime/Adapter/InputAdapter.swift` 判断（`tapTimeLimit`），引擎里没有时长限制。
- **切换语言**：在勾选的语言（`languages.cycle`）里换到下一种。引擎只翻转中英文并记一次切换（`AsciiComposer::take_language_step()`），由服务层决定换到哪种语言。只勾一种语言时，这些键不起作用，已打的字母不变。
- **Caps Lock** 打开时进入大写英文，关掉时回到原来的模式，不算切换语言。它只支持 `code`、`candidate`、`clear`、`append` 和 `noop`，其他值当作 `clear`；`append` 在打字中途不改变正在打的内容。macOS 设成用 Caps Lock 切换到 ABC 时，轻按会由系统切换输入源。

## 9. 其他快捷键

- 全角 / 半角：`shortcuts.shape_toggle`，默认 `Shift + Space`。中英文标点：`shortcuts.punct_toggle`，默认 `Control + .`。都能在“按键”页改或清空，不能重复。
- 带 Command 的快捷键总是交给程序；正在打字时，先上屏高亮的候选。
- 其他 Control、Option 组合键不会改动正在打的内容。`Option + ←`、`Option + →` 在拼音里一次跳一个字，见[辅助码](aux-code.md#打完再改一个字)。
- 英文模式下没在打字时，Return 交给程序。
- 英文模式下的 `(` `[` `{` `"` `'`，打开“成对符号自动补全”并能读到光标前后的文字时，由知意打出一对，见[自定义标点](punctuation.md#成对符号自动补全)。

## 10. 代码和测试

| 位置 | 内容 |
|------|------|
| `engine/src/ascii_composer.cc` | 修饰键、临时和持久的英文状态、内联英文的编辑 |
| `engine/src/context.cc` | 组合状态、光标、长度上限 |
| `engine/src/engine.cc` | 各种按键的先后顺序 |
| `engine/src/symbol_processor.cc`、`symbol_table.cc` | `/` 菜单 |
| `engine/src/punctuation.cc`、`data/punctuation.json` | 标点表 |
| `mac/ime/Adapter/KeyMap.swift`、`ModifierTracker.swift`、`InputAdapter.swift` | macOS 按键转成引擎的按键，判断轻按 |

测试：

| 位置 | 内容 |
|------|------|
| `mac/core/tests/session_test.cc`、`engine_features_test.cc`、`typing_codes_test.cc`、`shortcut_defaults_test.cc` | 引擎和会话 |
| `mac/ime/Tests/KeyMapTests.swift`、`KeyDownTests.swift`、`ModifierTests.swift` | 按键转换、轻按 |
| `mac/ime/Tests/headless/key_checklist*.txt` | 用打好的应用跑按键清单 |

要快速看一串按键的结果，用 `mac/tools/zhiyi-try`，例如 `mac/tools/zhiyi-try --app <应用> 'ni*/{bs}{bs}'`。
