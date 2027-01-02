# U 模式和 V 模式

打 `v` 开头，输入中文数字、日期、时间和算式的结果；打 `u` 开头，按笔画或部件输入不会读的字。和微软拼音的用法一样。

## 怎么进入

- **全拼和简拼**：直接打 `u` 或 `v`。`lv`、`nv` 里的 v 仍是 ü。
- **双拼、倉頡、速成、行列和导入的码表**：按 `Shift + U`、`Shift + V`。只想打大写的 `U` 或 `V` 时，接着按空格或回车。继续打纯字母时，如果没有拆字、笔画或计算结果，原文排第一，后面可以选英文补全，如 `Vi` 可以选 `Video`。有专用结果时保留原来的首选，回车可以原样打出 `USB`、`Video` 等，保留大小写。
- **内置的简体和繁体五笔 86**：`Shift + U`、`Shift + V` 和 `Shift + H` 一样打英文，小写 `u`、`v` 继续打五笔。要用这两个模式，先按[临时拼音引导键](shape-tables.md#临时拼音)（默认反引号 `` ` ``），再打小写 `u` 或 `v`。例如按反引号后打 `umumu` 查“林”，打 `v1+2` 计算。引导键不上屏。关掉临时拼音后，这个入口也没有了。
- 粤拼和注音里没有。

只打 `u` 或 `v` 时，候选里写着这个模式能做什么。按退格（Delete）删掉开头的字母就退出，按 Esc 取消，按回车（Return）上屏打的字母。

两个模式默认都开，可以在设置的“高级”页关掉。

## V 模式

数字和 `. + - * / ^ % ! ( ) , :` 在这里都是输入，所以候选用 **a、b、c…** 选，空格选第一个。

用 `Shift + V` 进入时，继续打纯字母可以按数字选英文候选，如打到 `Vul` 后按 `2` 选第二项。`Vu` 或 `Vgb` 后面仍能接十六进制编码，数字会继续输入，如 `Vu6d3e` 后按空格打出“派”。按回车总是原样上屏。

| 输入 | 候选 |
|---|---|
| `v123` | 一百二十三、壹佰贰拾叁、一二三、壹贰叁、一百二十三元、壹佰贰拾叁元整、CXXIII |
| `v123.45` | 一百二十三元四角五分、壹佰贰拾叁元肆角伍分、一百二十三点四五、壹佰贰拾叁点肆伍、一二三点四五、壹贰叁点肆伍 |
| `v2026.10.31`，也可以用 `-`、`/` | 2026年10月31日、二〇二六年十月三十一日、贰零贰陆年壹拾月叁拾壹日、农历二〇二六年九月廿二、星期六 |
| `v10.31` | 10月31日、十月三十一日、壹拾月叁拾壹日，后面是数字和金额的写法 |
| `v12:34` | 十二时三十四分、12时34分、十二分三十四秒、12分34秒。`v8:05:09` 带秒 |
| `v1+2*3` | 7、1+2*3=7 |
| `vu6d3e` | 派（Unicode 码位） |
| `vgbc5c9` | 派（GB 18030 编码） |

- 数字最多读 16 位，更长的只出逐位的写法。金额最多到分，三位以上的小数不出金额。罗马数字只到 3999。
- 大写金额的整数以“整”结尾，和支票、发票的写法一致。整数加 `.0`（`v12345.0`）先出金额。
- **算式**：`+ - * / ^`、括号、`!`（阶乘）、`%`（百分之）；函数 `sqrt cbrt abs sin cos tan cot asin acos atan ln log lg exp floor ceil round`；多个参数的 `sum avg max min var stdev pow log(底, x)`；常数 `pi`、`e`。三角函数按角度算，`sin(30)` 是 0.5。`var` 和 `stdev` 是样本方差和样本标准差。算不出的（如除以 0）不出结果。
- 打函数名、常数、`vu…` 和 `vgb…` 时字母也是输入，候选用空格选。
- 繁体中文下结果转成繁体，如“壹佰貳拾叄”“一萬”。

## U 模式

候选用数字键选，后面写着读音，最多三个。

- **笔画**：`h` 横、`s` 竖、`p` 撇、`n` 捺或点、`z` 折，按笔顺打前几笔就行。`uspnp` 出“少”。笔画正好打全的字在前。
- **部件**：按顺序打各部件的读音。`umumu` 出“林”“相”，`umumumu` 出“森”，`ushuishuishui` 出“淼”。
- **混着打**：部件也可以打前几笔，如 `uqips`（气 + 撇竖）出“氘”“氚”。部件之间可以用 `'` 隔开。
- **符号**：`uu` 打开符号菜单，和 `/` 菜单一样；后面加缩写直接到某一类，见下表。

偏旁按名称读：氵 shui、扌 shou、亻 ren、艹 cao、讠 yan、钅 jin、忄 xin、纟 si、阝 fu 或 er、刂 dao、礻 shi、衤 yi、犭 quan、辶 chuo、宀 mian、冖 mi、疒 bing、攵 wen、灬 huo。

| 打 | 符号 | 打 | 符号 |
| --- | --- | --- | --- |
| `uubq` | 表情符号 | `uudw` | 单位 |
| `uuts` | 常用符号、几何图形 | `uuhb` | 货币 |
| `uubd` | 补充标点 | `uuzm` | 希腊字母 |
| `uuxh` | 数字序号 | `uupy` | 拼音字母 |
| `uujt` | 箭头 | `uupp` | 偏旁 |
| `uusx` | 数学符号 | | |

在“常规”页关掉“斜杠键打开符号输入”后，全拼用 `uu` 打开符号菜单；双拼和其他码表是 `Shift + U` 再按 `u`，五笔先按临时拼音引导键再打 `uu`。

## 和其他功能一起用

- 选了 U、V 模式的结果不记入学习。
- 以 u、v 开头的英文单词照常出现在候选里，如 `very`、`user`、`update`。
- 字母词排在最前面：`upan` 出“U盘”，`vzhan` 出“V站”。

## 数据来源

U 模式的字表 `data/uv_chars.tsv` 由 `data/tools/build_uv_data.py` 生成：

- 笔画来自 [rime-stroke](https://github.com/rime/rime-stroke)（LGPL-3.0），约 11 万字；
- 部件拆分来自[汉语拆字字典](https://github.com/kfcd/chaizi)（CC BY 3.0），约 1.4 万字；
- 读音来自 [pinyin-data](https://github.com/mozillazg/pinyin-data)（MIT），偏旁名称由脚本补上；
- 字频来自拼音词库。

许可证见 `THIRD_PARTY_NOTICES.txt` 和 `data/licenses/`。

## 实现

| 位置 | 内容 |
| --- | --- |
| `engine/include/cxxime/uv_mode.h`、`engine/src/v_mode.cc`、`engine/src/u_mode.cc` | V 模式的转换，U 模式的字表和查询 |
| `platform/include/zhiyi/calendar.h` | 农历，用 macOS 自带的 CoreFoundation 日历 |
| `engine/src/uv_mode_processor.cc` | 按键，输入状态是 `CompositionScheme::kUvMode` |
| `engine/src/engine.cc` 的 `uv_mode_trigger`、`translate_uv_mode` | 进入模式、出候选 |
| `mac/settings/Sources/App/AdvancedPage.swift` | 设置的“高级”页 |

开关在配置文件里是 `advanced.u_mode` 和 `advanced.v_mode`。
