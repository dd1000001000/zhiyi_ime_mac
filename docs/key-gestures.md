# 快捷键的点按与长按

本文说明 macOS 版怎样判断一个快捷键是按下、点按还是长按。只有语音输入键有长按（按住说话），其他快捷键按下或轻按就起作用。

## 语音输入键

在设置的“语音输入”页设快捷键，旁边选“点按两次”（默认）或“长按”：

| | 组合键或 F 键，如 F9 | 单独的 Shift、Control、Option |
|---|---|---|
| 点按两次 | 按一下开始说话，再按一下结束 | 轻按开始说话，再轻按一下结束 |
| 长按 | 和左边一样，按一下开始，再按一下结束 | 按住开始说话，松开结束并识别；轻按不起作用 |

- **组合键不能长按**：组合键松开时，macOS 不通知输入法。要按住说话，请设成 Shift、Control 或 Option。Windows 版没有这个限制。
- **停顿会自动结束**：没有按住说话时，停顿 2 秒录音自动结束；还没开口时至少等 5 秒。按住说话时，只由松开结束。
- **按住说话时又按了别的键**（如 `Control + C`），它就成了组合键：放弃这次录音，组合键照常起作用。
- 换到别的输入框时，这次录音放弃。
- 多数 Mac 键盘的 F 键要加按 fn。系统自己占用的快捷键到不了输入法。

配置文件里的数值，设置里没有：

| 键名 | 作用 | 默认 |
|---|---|---|
| `voice.auto_stop_ms` | 停顿多久自动结束，500–10000 毫秒，0 是不自动结束 | 2000 |
| `shortcuts.hold_ms` | 按住多久算长按，100–2000 毫秒 | 400 |

`voice.key_mode` 是设置里的选择：`tap` 或 `hold`。

## 其他快捷键

| 键 | 什么时候起作用 |
|----|----------------|
| 切换语言、输入方式、标点、全角半角的组合键 | 按下时 |
| 单独轻按的 Shift、Control、Option | 松开时。按住超过 0.5 秒、中间按了别的键或移动了选区，都不算轻按 |
| 翻页键 | 有候选时按下，按住会连续翻页 |
| 学习模式的 `Control + 1`–`9`、`0` | 有候选译文时按下。系统设了用它们切换桌面时，按键到不了输入法 |

轻按能做什么，见[组合输入](ascii-composer.md#8-修饰键配置)。

## 实现

- `shared/include/cxxime/key_gesture.h` 的 `KeyGestureTracker` 是纯逻辑：输入按键的按下、松开和时间，输出按下、点按、长按开始、长按结束和取消。
- `mac/core/voice_key.{h,cc}` 用它读语音键，发给引擎 `kVoiceKeyPress`、`kVoiceKeyRelease`、`kVoiceKeyCancel`（`key_event.h`）。macOS 版只有语音键经过它，其他快捷键由输入适配层和引擎处理。
- `mac/ime/Adapter/VoiceInput.swift` 是 Swift 一侧的接口。能长按的修饰键按着时，`InputAdapter` 每 30 毫秒检查一次是否够长。
- `InputAdapter` 决定一次松开算不算轻按（`tapTimeLimit`），语音键也用这个判断。
- 测试：`mac/core/tests/voice_key_test.cc`、`mac/ime/Tests/VoiceTests.swift`、`ModifierTests.swift`。
