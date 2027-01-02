<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/package：构建、安装、升级、卸载、打包

这个目录把源码做成 `.app` 和 `.pkg`，并负责把应用装到机器上、从机器上拿走。只想打一个包，看
[docs/macos/build.md](../../docs/macos/build.md)；输入法本身的设计见 [mac/ime/README.md](../ime/README.md)。

| 脚本 | 会不会改动系统 |
|---|---|
| `build_app.sh`、`make_pkg.sh`、`check_scripts.sh` | 不会。只写构建目录和临时目录，不安装、不注册 |
| `dev_install.sh`、`uninstall.sh`、安装包里的 `preinstall` / `postinstall` | 会。写 `/Library/Input Methods`、注册输入法、结束进程；卸载还清隐私授权。要 `sudo`，由人运行 |

测试和 CI **只用 `--dry-run` 或 `DESTDIR=<临时目录>` 运行**第二类脚本，见[测试这些脚本](#在不动系统的情况下测试这些脚本)。

目录：[文件](#文件) · [身份与渠道](#身份与渠道) · [构建](#构建) · [应用里有什么](#应用里有什么) · [各可选部分](#laya-模型可选) ·
[设置程序](#设置程序嵌在输入法里) · [签名](#hardened-runtime) · [安装包](#安装包) · [开发安装](#开发安装和升级) · [卸载](#卸载) ·
[不在 “+” 里](#不在--里怎么办) · [没有验证过的](#没有验证过的)

## 文件

| 文件 | 作用 |
|---|---|
| `product.env`、`product_env.sh` | 名称和标识的唯一来源，和读取它的脚本（`get KEY`、`export`、`check`、`channel`） |
| `build_app.sh` | 构建、组装并签名 `.app` |
| `make_pkg.sh`、`pkg/` | 用构建好的 `.app` 做安装包；安装脚本、分发描述、安装器各页的模板 |
| `dev_install.sh`、`uninstall.sh` | 开发安装 / 升级，卸载 |
| `package_common.sh` | 安装类脚本共用：读身份、`--dry-run` / `DESTDIR`、检查登记缓存 |
| `app_processes.sh` | 按应用的路径找出并结束它的进程；`make_pkg.sh` 把它的全文放进安装脚本 |
| `signing.sh` | 签名时的 hardened runtime 和 entitlement，及其核对 |
| `license_files.sh` | 每个应用都要带的许可证清单、写入和核对 |
| `dsyms.sh` | 列出应用里的原生程序，按 UUID 核对调试符号 |
| `dictionary_inputs.sh` | 词典准备读的全部文件和由它们算出的戳；戳不变就沿用已生成的词典 |
| `data_checks.sh` | 数据目录的额外检查：`default.json` 的内容、不得随包的地名文件、繁体数据缺什么 |
| `mcp_checks.sh` | “让 AI 调设置”要用的数据文件都在，应用里没有测试用的程序 |
| `translation_files.py`、`translation/`、`voice/`、`ngram/` | 检查语言包、抄录 llama.cpp 的第三方许可证；翻译、语音模型和繁体 n-gram 的声明文件 |
| `default.mac.json` | 叠加在 `data/default.json` 上的 Mac 默认值 |
| `skins/` | 皮肤模板里给 AI 助手看的 `AGENTS.md` 的 Mac 版 |
| `refresh_input_sources.c` | 卸载时临时编译的小工具，刷新输入源缓存 |
| `check_scripts.sh`、`tests/` | 上面这些脚本的检查，和“设置…”菜单项的测试 |

加新东西时，清单只写在一处：许可证在 `license_files.sh`，词典的输入在 `dictionary_inputs.sh`，AI 要用的数据在 `mcp_checks.sh`。

## 身份与渠道

名字只写在 `product.env`，Info.plist、脚本、安装包、数据目录都从它读。

| | `dev`（默认） | `release` |
|---|---|---|
| 应用 | `ZhiyiDev.app`，“知意(开发)” | `ZhiyiIME.app`，“知意” |
| Bundle ID | `io.github.dd1000001000.inputmethod.zhiyidev` | `io.github.dd1000001000.inputmethod.zhiyi` |
| 用户数据 | `~/Library/Application Support/ZhiyiDev/` | `~/Library/Application Support/ZhiyiIME/` |

- `product.env` 的 `CHANNEL` 行保持 `dev`。要发布版就按名字要：单个脚本用 `ZHIYI_CHANNEL=release`，
  `mac/release/build_release.sh` 用 `--channel release`。
- 安装和打包脚本检查 `.app` 的 Bundle ID 和当前渠道一致，不一致就拒绝。
- 产品名、Bundle ID 和目录名只允许字母、数字和 `.` `_` `-`：它们会拼进 `rm -rf` 的路径。
- 两个渠道共用偏好设置域 `com.zhiyi.inputmethod.shared`。

只有 release 设了的值：

| 值 | 作用 |
|---|---|
| `SOURCE_URL` | 对应源代码的地址（GPL-3.0），写在安装器结束页。release 缺它就不出包 |
| `UPDATE_BASE_URL` | 查更新的发布目录，以 `/` 结尾的 `https://` 地址。规则只写在 `product_env.sh check` |
| `UPDATE_PUBLIC_KEY` | 验证 `latest-mac.json` 的公钥。空着时应用没有应用内更新，也不会退回去用别的密钥 |
| `SIGNING_CERT_SHA256` | 发布证书的 SHA-256，可不填；只有发布工作流读它 |

## 构建

```bash
mac/package/build_app.sh                          # 完整构建
mac/package/build_app.sh --nest-settings <app>    # 只把设置程序放进已有的应用
mac/package/build_app.sh --embed-laya <app>       # 只放入或移除推荐模型
mac/package/build_app.sh --embed-translation <app> # 只放入或移除离线翻译
```

应用默认放在 `build-mac/package/stage/<PRODUCT_NAME>.app`，用 `ZHIYI_APP_DIR=<文件夹>` 改；安装和打包脚本也读这个变量，或用
`--app <路径>`。全部环境变量写在脚本开头。

后三种方式不编译输入法、不生成词典、不跑自检，只重新签名并检查。应用必须是当前渠道的，可执行文件必须本来就是按那一部分编译的。
例如对一个带翻译编译的应用运行 `--embed-translation` 而不给变量，会在改动之前失败。

完整构建依次：检查所有输入（缺什么都在编译前停下）→ CMake 编译 C++ 和各命令行工具 → 准备词典 → `swiftc` 编译输入法 →
组装 → 编译并放入设置程序 → 从内到外签名 → 逐项核对 → 菜单测试和 `--selftest`。

- 签名前先 `xattr -cr`：从 Finder 碰过的文件带有扩展属性，`codesign` 会拒绝。
- Swift 的模块缓存和 `TMPDIR` 都放在构建目录旁边，不写 `/var/folders`。
- 每个可选部分都**两个方向**检查：带了，就要齐全、和来源一致；没带，应用里就不能有它的任何东西。
- 应用里的可执行文件不得含有本机路径。

### 应用里有什么

| 位置（`Contents/` 下） | 内容 | 签名标识符 |
|---|---|---|
| `MacOS/<PRODUCT_NAME>` | 输入法 | `<BUNDLE_ID>` |
| `Helpers/ZhiyiSettings.app` | 设置程序 | `<BUNDLE_ID>.settings` |
| `Helpers/zhiyi-mcp` | AI 软件启动它来调设置（[docs/settings-mcp.md](../../docs/settings-mcp.md)） | `<BUNDLE_ID>.mcp` |
| `Helpers/zhiyi-skin` | 列出和管理皮肤 | `<BUNDLE_ID>.skin-tool` |
| `Helpers/zhiyi-scheme` | 导入、检查、导出、删除双拼和辅助码方案；准备词典时也用它 | `<BUNDLE_ID>.scheme-tool` |
| `Helpers/zhiyi-table` | 预览、导入、导出、删除码表 | `<BUNDLE_ID>.table-tool` |
| `Helpers/zhiyi-plugin-guard` | 模型插件的守护进程 | `<BUNDLE_ID>.plugin-guard` |
| `Helpers/llama-server` | 离线翻译和高级模型（没有它的是测试版） | `<BUNDLE_ID>.llama-server` |
| `Helpers/zhiyi-asr-worker` | 语音识别进程（可选） | `<BUNDLE_ID>.asr-worker` |
| `Frameworks/libonnxruntime.dylib` | 推荐模型或语音输入带上时才有 | `<BUNDLE_ID>.onnxruntime` |
| `Resources/data/` | 词典、默认设置、界面文字、皮肤模板等 | |
| `Resources/laya/`、`Resources/ngram/` | 推荐模型、词 n-gram（可选） | |
| `Resources/licenses/` | 许可证和声明 | |

`Helpers` 里的程序权限都是 755。除 `llama-server` 和 `zhiyi-asr-worker` 外，完整构建一定要有它们。

`zhiyi-mcp` 构建后会放进一个临时的假应用里问一次 `initialize`、`tools/list` 和 `tools/call`，应当回答知意没有在运行；用假应用是为了
不连到正在使用的知意。它要的数据（`settings_catalog.json`、`default.json`、`themes.json`、`punctuation.json`、三种语言的
`ui.<语言>.json` 和 `ui.mac.<语言>.json`）必须和源码一致。测试用的 `zhiyi-mcp-for-tests`，或带 `--socket` 选项的 `zhiyi-mcp`，
出现在应用里就失败：那个选项能让启动它的人决定它和谁通信。

大小（2026 年 12 月 1.9.2 的发布版，和不带可选部分的 1.9.3）：

| | 应用 | 安装包 |
|---|---|---|
| 最小构建（开发版，没有繁体数据） | 约 185 MB | 约 70 MB |
| 加繁体数据 | 约 345 MB | 约 135 MB |
| 全功能 | 约 585 MB | 约 260 MB |

### 许可证

`Resources/licenses/` 里每个应用都有：仓库根的 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.txt`，`data/licenses/` 的全部文件，以及从
`third_party/` 编进去的库的许可证。ONNX Runtime、llama.cpp、模型和语言包的声明由放入它们的那一步带上。

`build_app.sh` 和 `make_pkg.sh` 都核对，缺一个就失败。`make_pkg.sh` 还把声明和来源逐字节比较；ONNX Runtime 和 llama.cpp 的要给了
`LAYA_ORT_DIR`、`ZHIYI_LLAMA_DIR` 才能比较，没给时会说明没有比较。CMake 里新用一个 `third_party/` 目录时，构建会停下，直到它的
许可证写进清单。

### 调试符号

完整构建把每个原生程序的 dSYM 放在应用**外面**的 `<应用所在文件夹>/dSYMs/`；`make_pkg.sh` 按 UUID 核对后，复制到安装包旁边的
`<PRODUCT_NAME>-v<版本>.dSYMs/`。

- 本项目编译的程序有函数名和行号；`llama-server` 和 ONNX Runtime 只有符号表。
- Swift 用 `-gline-tables-only` 而不是 `-g`：`-g` 会多跑一个步骤，它的警告在“警告即错误”下使构建失败。
- 应用里的程序都 `strip -S` 过，不含构建路径。**dSYM 里有构建机器的源码路径**，公开之前先想好。
- 应用旁边没有 `dSYMs/` 时，dev 只警告，release 拒绝出包。

### 繁体中文数据（每个包都有）

发布的每个包都带；开发构建要先下载四个码表的来源：

```bash
mac/release/fetch_inputs.sh --only hant    # 放到 build-mac/release/cache/tables，即 ZHIYI_TABLE_SOURCES 的默认值
```

- 数据包括繁体拼音、五笔 86（繁体）、倉頡五代、倉頡三代、速成、行列 30、注音字调和粵拼，和简体词典放在同一个目录。
- release 渠道或 `ZHIYI_REQUIRE_HANT=1` 时，缺任何来源都在编译前停下；dev 缺来源时说明后不带繁体数据继续。
- 准备词典大约多花一分钟。
- 包内 `default.json` 不得有 `languages`、`methods`、`shape_tables`：有它们会挡住旧设置的迁移。
- 应用里不得有 rime-cantonese 的地名文件 `jyut6ping3.maps*`（ODbL 许可）。
- 繁体是知意里的一种语言，**没有**单独的输入源。Info.plist 只声明 `<BUNDLE_ID>.Hans` 一个输入模式，知意只列在“简体中文”下。
  构建和检查脚本都要求只有这一个。

### Laya 模型（可选）

```bash
LAYA_ORT_DIR=<ONNX Runtime 的根目录> \
ZHIYI_LAYA_MODEL_DIR=<有 laya.feather.onnx、tokenizer.json、unified_vocab.json、next_rows.json 的目录> \
ZHIYI_NGRAM_PATH=<zh.ngram，可选> \
ZHIYI_NGRAM_HANT_PATH=<zh-Hant-free.ngram，可选> \
ZHIYI_NGRAM_YUE_PATH=<zh-yue.ngram，可选> \
    mac/package/build_app.sh
```

- 少了 `zh-Hant.ngram` 或 `zh-yue.ngram`，输入法不报错，只是候选变差。所以带模型的正式版应用缺了哪一个，`make_pkg.sh` 都不出包；
  开发版照常出包，会警告。

- 带模型时，包内 `default.json` 的 `laya.rank`、`laya.compose`、`laya.next_words` 都是 `true`；不带时都是 `false`。
- 引擎用 `dlopen("@rpath/libonnxruntime.dylib")` 打开 ONNX Runtime，不链接它，所以文件名不能改。唯一的 rpath 是
  `@executable_path/../Frameworks`。通用的 dylib 会被瘦身成 arm64。
- 对带语音的应用运行 `--embed-laya`：不给 `LAYA_ORT_DIR` 时保留包里的 ONNX Runtime，给了就换掉。
- 应用退出前最多等模型载入 8 秒，见 [mac/ime/App/README.md](../ime/App/README.md) 和
  [mac/core/tests/laya_model/README.md](../core/tests/laya_model/README.md)。

### 离线翻译和 `llama-server`

`llama-server` 的做法见 [docs/macos/build.md](../../docs/macos/build.md#分步构建时带上各项功能)。四个变量要么全给，要么全不给：
`ZHIYI_LLAMA_SERVER`、`ZHIYI_LLAMA_DIR`、`ZHIYI_GLOSSARY_DIR`、`ZHIYI_GLOSSARY_MANIFEST`。

- 高级模型的代码每个应用都有，也靠 `llama-server` 运行。没给这四个变量的应用是测试版：`Info.plist` 里有
  `ZhiyiTestBuild`，构建和打包时都会说明。发布版（`release`）默认不许缺，要测试得加 `ZHIYI_TEST_BUILD=1`，
  安装包名是 `<PRODUCT_NAME>-v<版本>-test.pkg`。`make_pkg.sh` 不收既没有 `llama-server` 又没有这个标记的应用。
- 语言包放在 `Resources/data/glossary/<id>.gloss`，但输入法**不**从这里读：设置程序打开时把它们复制到
  `<用户数据>/glossary/`，输入法读那一份。装好后没打开过设置，就还没有语言包。
- **翻译模型不随包**。应用里出现任何 `*.gguf`，构建就失败。
- `glossary.json` 的**签名这里不验**，只按它核对文件，给它之前自己确认来源。
- `llama-server` 必须是单一 arm64、带本项目的补丁、只链接系统库、不含构建路径。
- 换 llama.cpp 版本时要看它新带了哪些第三方代码：`translation_files.py` 遇到清单外的目录或许可证文件会停下，但源文件里只写了
  “改编自某处”而没有附许可证的，它查不到。已知的这类代码见 [docs/macos/licenses.md](../../docs/macos/licenses.md)。

### 语音输入（可选）

```bash
ZHIYI_VOICE=1 LAYA_ORT_DIR=<ONNX Runtime 的根目录> mac/package/build_app.sh
```

- 识别进程和推荐模型用同一个 ONNX Runtime，推荐模型可有可无。
- 带语音的应用才有麦克风用途说明（`NSMicrophoneUsageDescription`，英文、简体、繁体），才链接 `AVFoundation` 和 `AVFAudio`。
- **语音模型不随包**，由设置程序下载；包里有一份许可声明 `voice-models-NOTICE.txt`。
- 已有的应用带不带语音，从应用本身看，不看 `ZHIYI_VOICE`。
- 构建和检查从不打开麦克风，也不请求权限。

## 设置程序（嵌在输入法里）

设置程序由 `mac/settings/build_settings.sh --build-only` 编译，放在 `Contents/Helpers/ZhiyiSettings.app`。结果有缓存，源文件、参数、
编译器或 SDK 变了才重编。

- 放在 `Contents/Helpers`，因为这是苹果约定放辅助程序的位置，`codesign` 会把它当嵌套代码封进外层签名。
- Info.plist 里有三个构建时写入的键：`ZhiyiControlChannel`（`dev` 或 `release`，决定和哪个输入法通信）、`ZhiyiUpdateBaseURL`、
  `ZhiyiUpdatePublicKey`。
- 它的 Info.plist 里不能有任何输入法的键，Bundle ID 也不能等于输入法的，否则系统可能把它注册成输入法。
- 输入法菜单里的“设置…”打开它，见 [mac/ime/README.md](../ime/README.md) 的 Menu 一节。`tests/settings_menu/run.sh` 用假的 NSWorkspace
  测这一项，`build_app.sh` 构建完自动运行，`SKIP_MENU_TESTS=1` 跳过。

## hardened runtime

所有程序、库和 `.app` 都带 hardened runtime 签名：模型插件只在带它的输入法里运行。每个程序只给它需要的 entitlement：

| 程序 | entitlement | 什么时候 |
| --- | --- | --- |
| 输入法 | `com.apple.security.device.audio-input` | 带语音输入 |
| 输入法、`zhiyi-asr-worker` | `com.apple.security.cs.disable-library-validation` | 应用里有 ONNX Runtime，而且签名没有 Team ID（临时签名、自签名证书） |
| 其他 | 无 | |

- 没有 Team ID 时不关掉库校验，就打不开 ONNX Runtime（报 “have different Team IDs”）。代价是：能改写应用包的人换掉 ONNX Runtime 后，
  换上的库会被加载。换成带 Team ID 的签名，库校验自动保持开启。
- 没有 `allow-dyld-environment-variables`、`allow-jit`、`get-task-allow`：`DYLD_*` 环境变量不起作用，调试器也不能附加。按键检查的
  `@clock` 要用 `DYLD_INSERT_LIBRARIES`，所以在临时目录里复制一份应用、去掉 hardened runtime 后运行。
- 签名从内到外，都用 `SIGN_IDENTITY`（默认临时签名）。缺 hardened runtime，或 entitlement 与上表不同，构建和打包都失败。
- 没有做 Developer ID 签名和公证，`.pkg` 不签名。临时签名每次构建身份都变，升级后麦克风授权会丢；固定证书不会。

## 结束已安装 app 的进程

替换或删除应用时，不能留下旧应用的进程：输入法、设置程序、`llama-server`、`zhiyi-asr-worker`、`zhiyi-mcp`。
**只按应用的路径找，从不按名字**，所以构建目录、另一个渠道或别的软件里的同名程序不受影响。

- 只发 SIGTERM，最多等 10 秒，等待期间新出现的也发；从不发 SIGKILL，否则输入法来不及保存学到的词。10 秒后还在就警告并继续。
- `zhiyi-mcp` 是 AI 软件启动的，也照样结束。更新后要在 AI 软件里重新连接。

**被映射的词典**：运行中的输入法把词典映射进内存。文件在**原地**被截断或改写，进程下一次查词就会收到 SIGBUS 而崩溃；换成新文件
（改名、删了再建）则没事。所以 `dev_install.sh` 用改名替换应用，安装包的 `preinstall` 先把旧应用的文件挪到一边，都等新文件就位后才结束旧进程。

## 安装包

```bash
mac/package/make_pkg.sh [--app <应用>] [--version 1.2.3] [--out-dir <文件夹>] [--resign] [--installer-identity <名字>]
```

产出 `<PRODUCT_NAME>-v<版本>.pkg`，默认放 `build-mac/package/pkg/`，版本默认取应用的版本号。`--resign` 用 `SIGN_IDENTITY` 重新签名；
不加就原样打包。`--installer-identity` 给 `.pkg` 本身签名，没有试过。

**拒绝打包**：许可证缺失或和来源不同；签名、entitlement 不对；语音部分不齐；设置程序的更新地址或公钥和 `product.env` 不一致；
`zhiyi-mcp` 的数据不对；有测试用的程序；dSYM 对不上。release 还要求有 `SOURCE_URL`、dSYM 和全部繁体数据。

安装时依次：

1. 安装器先显示隐私和模型插件说明，再显示 GPL 许可页。只能装到本机系统盘，要 arm64 和 macOS 14 以上。
2. `preinstall`（root）：
   - 记下是不是首次安装；
   - 升级时在 `/Library/.zhiyi-<产品名>.old.XXXXXX` 里存旧应用的文件，原位留一份复制品给安装器改写，**不结束进程**；
   - 上次安装停在一半时，先把旧应用改名回原位；
   - 挪不成（没空间、没权限、应用是符号链接）时，才提前结束进程。
3. 安装器写入新文件。不管版本新旧都覆盖，不会装到别处同 ID 的拷贝上。
4. `postinstall`：
   - 以 root 注册，看系统缓存；
   - 结束旧进程，删掉挪开的旧文件；
   - 以登录用户的身份再注册一次，**不启用**；
   - 用户自己的 `~/Library/Input Methods` 里有同 Bundle ID 的第二份拷贝时，挪到
     `~/Library/Application Support/<应用支持目录>/replaced-copies/`，不删除；
   - 首次安装时打开设置程序的启用指南。
5. 结束页写怎样在 “+” 里添加、找不到怎么办，并要求**注销**（`onConclusion="RequireLogout"`）：菜单栏的输入法菜单和“中/英”键切换
   ABC 要重新登录才认新的输入法。

两个安装脚本永远退出 0，注册失败不会让安装失败。结果在 `/var/log/install.log`，行首是 `zhiyi postinstall:`。

`.pkg` 没有签名和公证，浏览器下载的包每次都会被拦，升级也一样。用户的放行步骤见 [docs/macos/README.md](../../docs/macos/README.md#安装)。

## 开发安装和升级

```bash
mac/package/build_app.sh                   # 先以自己的身份构建
sudo mac/package/dev_install.sh --dry-run  # 看它会做什么
sudo mac/package/dev_install.sh            # 安装；已装过就是升级
```

`--app <路径>` 指定别处的应用。`--build` 先以你的身份构建再安装。构建用的变量要写在 `sudo` 后面
（`sudo ZHIYI_VOICE=1 LAYA_ORT_DIR=… mac/package/dev_install.sh --build`），写在前面的会被 `sudo` 丢掉。

顺序是有意的：检查应用 → 结束设置程序 → 替换应用（失败就放回旧的）→ 以 root 注册，看系统缓存 → **这时才**结束旧进程 →
以你的身份再注册一次。安装目录和临时目录必须在同一个卷上，否则拒绝。

不会启用输入法：第一次要自己到系统设置 → 键盘 → 文字输入 → 编辑… → “+” → 简体中文里添加，升级不用。升级时已经聚焦的输入框不会连到
新进程，新开一个窗口即可。

退出码：0 完成；1 拒绝，什么都没改；2 安装中途出错；3 装好了，但系统缓存里没有这个应用。

不要用 root 直接登录运行（脚本拒绝没有 `SUDO_USER` 的 root），也不要把构建出来的 `.app` 双击或拖进 `/Library/Input Methods`。

## 卸载

先在系统设置的输入法列表里用 “−” 删掉它，然后：

```bash
sudo mac/package/uninstall.sh --dry-run
sudo mac/package/uninstall.sh                          # 保留用户数据
sudo mac/package/uninstall.sh --purge                  # 同时删用户数据，要输入 purge 确认；没有终端时加 --yes
sudo mac/package/uninstall.sh --purge --purge-shared   # 开发版：连两个渠道共用的偏好设置域一起删
```

卸载发布版要写 `sudo ZHIYI_CHANNEL=release mac/package/uninstall.sh`。

顺序：清隐私授权（要在删应用之前，它靠 Bundle ID）→ 结束进程 → 删应用和没装完留下的旧文件夹 → 刷新输入源缓存 → 删安装记录 →
有 `--purge` 才删用户数据。刷新缓存要 Xcode 命令行工具，没有就注销再登录。

`--purge` 删这些，只限本渠道名下：

- 数据文件夹里知意自己的文件：设置、学到的词、皮肤、插件、下载的模型等。数据文件夹是
  `~/Library/Application Support/<应用支持目录>`；用户在设置里把数据挪到了别处时，那里的也删；
- 和 `<应用支持目录>` 同名的 `Caches`、`Logs` 文件夹；
- 设置程序的 `Application Support`、`Caches` 和偏好设置域（`<Bundle ID>.settings`）；
- Bundle ID 的偏好设置域。共用域 `com.zhiyi.inputmethod.shared` 只有卸载 release 时才删，因为删掉它会重置另一个渠道；
- `Logs/ZhiyiIME`：两个渠道启动早期的日志都可能在这里。

数据文件夹里别的文件是用户自己的，**不删**：确认之前和结束时都列出来，文件夹空了才删掉。

- 哪些是知意的，按 `shared/include/cxxime/data_files.h` 的名单认，`local/` 里面也按它认。脚本从同一份源码里读这个文件，读不到就不开始。
- 名单上的文件夹（`skins`、`plugins`、`tables` 等）整个删除，用户放在里面的文件也一起删。
- 不跟随符号链接。数据文件夹或 `local` 本身是链接时不动，只列出来。
- 安装时从 `~/Library/Input Methods` 挪来的第二份拷贝（`replaced-copies/`）不在名单上，会留下并列出来。
- 挪到别处的数据以用户的身份删，不用 root。记录的路径不正常或盘没接时，那里一概不动。

## 不在 “+” 里怎么办

“+” 列表读的是系统缓存 `/System/Library/Caches/com.apple.IntlDataCache.le.kbdx`，**只有 root 能改写它**。只以登录用户的身份注册，调用也返回 0，
但 “+” 里没有。所以安装要先以 root 注册，并且**看缓存，不看返回值**（在 macOS 27 上观察到）。

按顺序试：

1. 看脚本末尾打印的缓存行数，或手动数：`grep -a -c "<产品名>.app" /System/Library/Caches/com.apple.IntlDataCache.le.kbdx`，应当 ≥ 1。
   是 0 就确认用了 `sudo`，再运行一遍。
2. **完全退出**系统设置（⌘Q）再打开。在 “+” 里要先选左侧的“简体中文”。
3. 注销再登录。
4. 还不行，看有没有同 Bundle ID 的另一份拷贝，例如构建目录里被系统索引到的 `.app`。

装好了但打字没反应：在新窗口里再试；`pgrep -x <产品名>` 看进程在不在；`log show --last 5m --predicate 'process == "<产品名>"'` 看日志，
日志里没有输入的内容。

## 在不动系统的情况下测试这些脚本

改了这里的脚本就跑一遍 `mac/package/check_scripts.sh`。它用假的应用和临时目录，检查一千多项，很慢（CI 上约 55 分钟）。

手动试某个脚本：

```bash
SCRATCH=$(mktemp -d)
mkdir -p "$SCRATCH"/{home,tmp,zhome,root}
export HOME=$SCRATCH/home TMPDIR=$SCRATCH/tmp ZHIYI_HOME=$SCRATCH/zhome
mac/package/dev_install.sh --dry-run --app <某个 .app>
DESTDIR=$SCRATCH/root mac/package/dev_install.sh --app <某个 .app>
DESTDIR=$SCRATCH/root mac/package/uninstall.sh --purge --yes
```

- `--dry-run` 打印每一步，什么都不改；只读检查照常做。
- `DESTDIR=<目录>`：文件操作在这个目录里真做；结束进程、注册、`launchctl`、`tccutil`、`pkgutil`、`chown` 只打印。它必须是已存在的绝对路径，
  不能是系统目录，也不能碰到任何账户的真实个人文件夹。

`check_scripts.sh` 的几条规矩，加检查时照做：

- 每个防御都有一个去掉它的副本，副本必须让检查失败。这证明检查确实能发现问题。
- 真正结束进程的检查，每次运行前先跑一份只记录 pid 的副本；它给出替身以外的 pid 就不运行。`kill`、`pkill`、`killall` 在检查里是只放行替身的函数，
  运行前还逐行检查脚本里提到 kill 的地方。
- SIGBUS 的场景用 `tests/mapped_probe.c`：它捕获信号并以 43 退出，不会弹崩溃对话框。
- `postinstall` 的测试钩子 `ZHIYI_PKG_TEST_ROOT` 只在不是 root、且那个文件夹里有当前用户的标记文件时生效。

## 没有验证过的

安装包已在 Apple 芯片的 Mac 上试过首次安装、启用指南和不注销就添加输入法。没有试过或观察过的：

- 在真实系统上运行 `uninstall.sh`；macOS 14 到 26；
- 用发布的安装包覆盖升级；升级时系统的安装器怎么写文件，中途会不会重新启动输入法；
- `llama-server`、ONNX Runtime、语言包和模型在 `check_scripts.sh` 里都是假的，真实的只在完整构建和装好的应用里使用；
- 同 Bundle ID 的另一份拷贝正在运行时，从菜单打开设置，系统会选哪一份；
- 换掉应用里的 ONNX Runtime 后，系统是否仍按原身份给它麦克风授权。
