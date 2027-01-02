# 离线包

语言包、翻译模型、语音模型和高级模型要在设置里下载，来源是 GitHub 和它在魔搭社区的镜像，先答复的先用，断线或太慢时换另一边。
两边都连不上，或者要装到不能上网的 Mac 上时，可以用离线包：在别处下载好一个文件，再在设置里导入。

## 下载

设置里每处“下载”旁边都有“离线包下载页”，打开的是魔搭社区上的[知意输入法离线包](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files)。

| 离线包 | 内容 | 在哪里导入 |
|---|---|---|
| `zhiyi-offline-glossary-<日期>.zip` | 全部语言包 | “学习”页 > “语言包” |
| `zhiyi-offline-translator-v<N>.zip` | 知意翻译模型 | “学习”页 > “内置翻译模型” |
| `zhiyi-offline-voice-sensevoice-v<N>.zip` | 语音模型 SenseVoice-Small | “语音输入”页 > “内置语音模型” |
| `zhiyi-offline-voice-qwen3-asr-v<N>.zip` | 语音模型 Qwen3-ASR-0.6B | “语音输入”页 > “内置语音模型” |
| `zhiyi-offline-voice-own-v<N>.zip` | 说话人模型 | “语音输入”页 > “只输入我自己说的话” |
| `zhiyi-offline-advanced-mac-v<N>.zip` | 高级模型 0.5B 和它的全部功能 | “实验室”页 > “高级模型” |
| `zhiyi-offline-advanced-mac-1.7b-v<N>.zip` | 高级模型 1.7B 和它的全部功能 | “实验室”页 > “高级模型” |

高级模型的离线包 macOS 版和 Windows 版不同，文件名里带 `mac` 的才能在 Mac 上导入。其他离线包两边通用；翻译模型的包里还有给 Windows 用的运行库，
macOS 版用应用自带的，不使用它。

## 导入

点“从文件导入…”，选下载好的 `.zip`，不用解压。

也可以从 GitHub 的发布页（或魔搭镜像的 `releases/` 下）把文件一个个下载到同一个文件夹，再选其中的清单：
`translator.json`、`voice.json`、`voice-qwen3-asr.json`、`voice-own.json`、`glossary.json`、`advanced-mac.json` 或 `advanced-mac-1.7b.json`。旁边要有同名的 `.sig` 和清单列出的文件。

导入时做的检查和在线下载相同：

1. 用应用内置的公钥核对清单的签名，只接受知意发布的包。
2. 清单要求的版本比当前的知意新时不导入，提示先更新输入法。
3. 逐个核对文件大小和 SHA-256，对不上就停下，提示重新下载。

和已安装的版本相同时不导入；比已安装的旧时会先问一声。语言包一次导入包里所有比本机新的，没装过的也装上。
高级模型的 0.5B 和 1.7B 各有各的包，装了哪个就选中哪个，另一个不受影响。一次装上包里的全部功能；已装同一版本时，只补上还没装的功能。

除了高级模型的大小，导入模型不会改动你的选择，也不会自动打开功能：还没选用它时去“模型”页选，再打开“学习”页的翻译开关或“语音输入”页的“开启语音输入”。
高级模型要在“实验室”页打开它的总开关和要用的功能。

## 包的格式（给开发者）

一个 zip：发布时签名的清单和它的 `.sig`，加上清单列出的全部文件，文件名不带目录。
清单和在线下载时读的完全相同，所以离线包不单独签名。读取代码在 `mac/settings/Sources/Core/PackArchive.swift`，支持不压缩和 deflate 压缩的条目，不支持加密和分卷。

清单里的 `min_app` 是要求的最低版本。有 `min_app_mac` 时，macOS 版用它代替 `min_app`；只给 Windows 用的包在这里写一个 macOS 版达不到的版本。
