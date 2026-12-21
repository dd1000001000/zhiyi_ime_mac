<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# mac/package：构建、安装、升级、卸载、打包

这一层只管把 `ZhiyiDev.app`（开发版；发布版名称见 `product.env`）装到机器上和从机器上拿走。
输入法本身的设计见 `mac/ime/README.md`。

**这里的脚本分两类：**

| 脚本 | 会不会改动系统 |
|---|---|
| `build_app.sh`、`make_pkg.sh` | 不会。只在构建目录、临时目录里生成 `.app` / `.pkg`，不安装、不注册 |
| `dev_install.sh`、`uninstall.sh`、包里的 `postinstall` | 会。写 `/Library/Input Methods`、注册输入法、结束进程、清隐私授权。要 `sudo`，由人在本机运行 |

测试和 CI **只用 `--dry-run` 或 `DESTDIR=<临时目录>` 运行**第二类脚本，见“在不动系统的情况下测试这些脚本”。

## 文件

| 文件 | 作用 |
|---|---|
| `product.env` | 身份的唯一来源：Bundle ID、产品名、显示名、应用支持目录、包标识。`CHANNEL=dev` 或 `release` |
| `product_env.sh` | 读取 `product.env`（`get KEY`、`export`），所有脚本都经过它 |
| `Info.plist.template`、`build_app.sh` | 生成并签名 `.app`，包括嵌在里面的设置程序（见“构建”“设置程序”）；`--nest-settings <app>` 只做设置程序那一步 |
| `translation_files.py`、`translation/` | `build_app.sh` 做离线翻译那一步用：按 `glossary.json` 检查语言包、从 llama.cpp 源码抄出第三方许可证；`translation/` 是翻译模型和语言包的声明文件（见“离线翻译”） |
| `license_files.sh` | 每个 app 都必须带的许可证清单、写入和核对（`build_app.sh`、`make_pkg.sh` 都读它，清单只写在这里，见“许可证”） |
| `dsyms.sh` | 调试符号：列出 app 里的原生二进制、按 UUID 核对 dSYM（两个脚本共用，见“调试符号”） |
| `dictionary_inputs.sh` | 词典准备（`scripts/prepare_dictionary_bundle.py`）读的全部文件和由它们算出的戳；`build_app.sh` 在戳不变时沿用构建目录里已生成的词典，清单只写在这里。繁体数据的形码表来源（`ZHIYI_TABLE_SOURCES`）也在戳里 |
| `data_checks.sh` | 共用校验器不做的数据目录检查：包内 `default.json` 不得有 `languages`/`methods`/`shape_tables`；整个 app 里不得有 rime-cantonese 的地名文件（ODbL）或提到它的文本；繁体数据缺哪些来源 |
| `package_common.sh` | 三个安装类脚本共用：读身份、检查名字、`--dry-run` / `DESTDIR`、登记缓存检查、结束进程 |
| `signing.sh` | 签名时的 hardened runtime 和 entitlement，及其核对（`build_app.sh`、`make_pkg.sh` 用），见“hardened runtime” |
| `app_processes.sh` | 按 **app 的路径**找出并结束它的进程（输入法、设置程序、`llama-server`、`zhiyi-asr-worker`），见“结束已安装 app 的进程”；`make_pkg.sh` 把它的全文放进 `preinstall`/`postinstall` |
| `voice/voice-models-NOTICE.txt` | 带语音输入时放进 app 的 `licenses/`：下载的语音模型是什么、什么许可（见“语音输入”） |
| `dev_install.sh` | 开发安装 / 升级（`sudo`） |
| `uninstall.sh` | 卸载（`sudo`），`--purge` 才删用户数据 |
| `refresh_input_sources.c` | 卸载时用的小工具源码：应用删掉之后，没有应用的 `--register` 可用，靠它刷新系统缓存。卸载时临时编译，不安装 |
| `make_pkg.sh` | 用已构建的 `.app` 做安装包 |
| `check_scripts.sh` | 在临时目录里用假 `.app` 检查上面三个脚本（`--dry-run` 和 `DESTDIR`），不动系统；改了脚本就跑一遍 |
| `pkg/preinstall`、`pkg/postinstall` | 安装包的 preinstall（记下是不是首次安装、把旧 app 的文件挪到一边）和 postinstall（结束旧进程、处理用户目录里的第二份拷贝、注册、首次安装打开启用指南）模板 |
| `tests/settings_menu/` | 菜单里“设置…”一项和启动器（`mac/ime/App/Menu.swift`）的测试：`run.sh` 用 App 的全部源文件（除 `main.swift`）加测试入口编译，`build_app.sh` 构建完自动运行 |
| `tests/mapped_probe.c` | `check_scripts.sh` 用的探针：映射一个文件、等待、再读一遍，用来证明被映射的词典换文件时不会 SIGBUS（读到 SIGBUS 时捕获并以 43 退出，不崩溃） |
| `tests/run_in_fresh_tmp_test.sh` | 检查 `mac/core/tests/laya_model/run_in_fresh_tmp.sh`（退出状态、残留检查、带空格的名字、收到 SIGTERM/SIGHUP 时清理）；`check_scripts.sh` 会运行它 |
| `pkg/component.plist.in`、`pkg/distribution.xml.in`、`pkg/resources/` | 安装包的组件描述、分发描述（含许可页）、结束页（中英文） |

## 身份与切换

名字只写在 `product.env`，其他地方（Info.plist、脚本、安装包、数据目录）都从它读。
开发版：`ZhiyiDev`、`io.github.dd1000001000.inputmethod.zhiyidev`、“知意(开发)”，用户数据在
`~/Library/Application Support/ZhiyiDev/`。它**不会**读写正式版的 `ZhiyiIME` 目录。

公开发布用 **release** 身份：`ZhiyiIME`、`io.github.dd1000001000.inputmethod.zhiyi`、“知意”。`product.env` 的
`CHANNEL` 行保持 `dev`；发布版按名字要：`mac/release/build_release.sh --channel release`（发布工作流这样做，见
[docs/macos/release.md](../../docs/macos/release.md)），单个脚本用环境变量 `ZHIYI_CHANNEL=release`。
脚本会检查要装的 `.app` 的 Bundle ID 和当前频道一致，对不上就拒绝（防止把开发版装成正式版，或反过来）。

脚本对 `product.env` 里的值做了检查：产品名、Bundle ID、应用支持目录只允许字母数字 `.` `_` `-`，
安装目录只允许普通绝对路径，显示名里不能有引号、反斜杠、`$`、反引号。这是因为这些值会拼进 `rm -rf` 的路径和 shell 脚本。

发布和更新用的值（现在只有 release 频道设了；可以写 `COMMON.` 或 `<频道>.`）：

- `SOURCE_URL`：这个版本对应的源代码发布在哪里（GPL-3.0）。只接受由字母、数字和 `._~%+/-` 组成的 `https://` 地址。安装器结束页写出它；
  没有它时那一句不出现，并且 **release 频道的 `make_pkg.sh` 拒绝出包**。
- `UPDATE_BASE_URL`：设置程序查更新的发布目录，`https://<主机>/…/`，以 `/` 结尾。规则只写在一处，`product_env.sh check`，
  `build_app.sh` 和 `mac/settings/build_settings.sh` 都问它。设置程序自己（`Core/PackTrust.swift` 的 `releases(at:publicKey:)`）
  拒绝的值只会让更新悄悄关掉，所以这里按允许清单收，比它严：主机名只有字母、数字、`.`、`-` 且没有 `xn--` 段，
  端口可有可无，路径只有字母、数字、`._~+-` 和 `%XX`。没有它时设置程序不查更新。
- `UPDATE_PUBLIC_KEY`：验证 `latest-mac.json` 的公钥（ECDSA P-256 的 X‖Y，base64），只给 macOS 更新用，由
  `mac/release/make_update_key.sh` 生成。不是曲线上的点、或就是语言包和模型用的那把时构建失败。空着时应用没有应用内更新，
  也不发任何请求；不会退回去用别的密钥。
- `SIGNING_CERT_SHA256`：发布证书的 SHA-256，可不填；只有发布工作流读它（`mac/release/ci_keychain.sh`）。

## 构建

```bash
mac/package/build_app.sh
```

产出已签名的 `<PRODUCT_NAME>.app`（默认临时签名；用 `SIGN_IDENTITY=<钥匙串里的证书名>` 换成固定证书。
临时签名每次打包身份都会变，升级后麦克风授权会丢；固定自签名证书的身份不变）。
`.app` 的默认位置是 `build-mac/package/stage/<PRODUCT_NAME>.app`（已被 git 忽略），可用环境变量
`ZHIYI_APP_DIR=<文件夹>` 改；安装和打包脚本也读同一个变量，或者用 `--app <路径>` 直接指定。

Swift 编译器的模块缓存（`-module-cache-path`）和 `TMPDIR` 都指到构建目录旁边（`<build>.modules`、`<build>.tmp`），
所以不会写 `/var/folders` 下的每用户缓存，也不会在 `TMPDIR` 里留下 `TemporaryDirectory.*`。

签名前先 `xattr -cr` 整个 `.app`（从 Finder 碰过的源文件 `cp` 过来会带上 `com.apple.FinderInfo`，`codesign` 拒绝这种“detritus”），
然后由内到外签：ONNX Runtime 的 dylib（有模型或语音时）→ `llama-server`（有翻译时）→ `zhiyi-asr-worker`（有语音时）→ `zhiyi-plugin-guard` → `zhiyi-skin` → `zhiyi-scheme` → `zhiyi-table` → 嵌套的设置程序 → 外层；每一次 `codesign` 都用 `SIGN_IDENTITY`（默认临时签名），都带 hardened runtime（见“hardened runtime”一节）。

### 许可证

`Contents/Resources/licenses/` 里**每个** app 都有（清单在 `license_files.sh`）：

- 仓库根的 `LICENSE`、`NOTICE`、`THIRD_PARTY_NOTICES.txt`；
- `data/licenses/` 的全部文件；
- 从 `third_party/` 编进去、上面三份里没有带全文的：`darts-clone-LICENSE.txt`、`sqlite-PUBLIC-DOMAIN.txt`、`nlohmann-json-LICENSE.txt`
  （`third_party/nlohmann/LICENSE` 的 MIT 全文，加上 `json.hpp` 里所有 `SPDX-FileCopyrightText` 版权行）；miniz 的就是 `data/licenses/miniz-MIT.txt`。

只在嵌入某部分时才有的（ONNX Runtime、llama.cpp、模型和语言包的声明）由嵌入它的那一步放入和检查（见下面各节）。

缺一个就失败，两个脚本都查：完整构建在跑 CMake **之前**检查来源（文件都在且非空、`miniz-MIT.txt` 和 `third_party/miniz/LICENSE` 相同、
`cmake/ZhiyiMacos.cmake` 用到的 `third_party/` 目录恰好是清单里的那几个、`NOTICE` 和 `THIRD_PARTY_NOTICES.txt` 点名的每个 `licenses/*.txt` 都有来源），
构建之后逐字节核对 app；`make_pkg.sh` 再核对一次，并要求包里有的嵌入部分带着自己的许可证。嵌入部分的声明它也和来源逐字节比较：
翻译、语言包、语音模型的声明来自本目录，总是比较；ONNX Runtime 和 llama.cpp 的在给了 `LAYA_ORT_DIR`、`ZHIYI_LLAMA_DIR` 时比较
（`build_release.sh` 给了），没给时只要求非空并在输出里说明没有比较。CMake 里新用一个 `third_party/` 目录时构建会停下，
直到把它的许可证写进清单。

### 调试符号

完整构建把每个原生二进制的 dSYM 放在 app **外面**：`<app 所在文件夹>/dSYMs/<文件名>.dSYM`；`make_pkg.sh` 按 UUID 核对后复制到包旁边的
`<PRODUCT_NAME>-v<版本>.dSYMs/`。

- 本项目编的（输入法、设置程序、`zhiyi-asr-worker`）：C/C++ 带 `-g`、Swift 带 `-gline-tables-only` 编译，dSYM 有函数名和行号（Swift 部分没有变量和类型信息。
  Swift 用 `-g` 时 `swiftc` 会多跑一个 emit-module 步骤，在 `-warnings-as-errors` 下它对 `SelfTestWindow.swift` 报错而使构建失败）；之后对 app 里的可执行文件做 `strip -S`
  （去掉指向目标文件的 debug map，UUID 不变），所以**随包的二进制里没有构建路径**。
- 拿来的二进制（`llama-server`、ONNX Runtime）没有调试信息，用 `dsymutil` 从它们生成只有符号表的 dSYM，二进制本身不改。
- ONNX Runtime 的发布版 dylib 里本来就有 Microsoft 构建机器的路径字符串（`/Users/cloudtest/…`）；这里不改别人的二进制。
- **dSYM 里有构建这台机器的源码路径**（没有加路径映射）。它们不随包分发；要公开 dSYM 之前先想好这一点。
- 构建末尾检查：每个原生二进制都有 UUID 相同的 dSYM；本项目那几个确实有 Swift/C++ 的行号。`make_pkg.sh`：app 旁边有 `dSYMs/` 就必须逐个对得上；
  没有时 dev 频道只警告、不带符号，release 频道拒绝出包。`--nest-settings`/`--embed-*` 在已有 `dSYMs/` 时更新自己换掉的那几个。

### 繁体中文数据（每个包都有）

完整构建用 `prepare_dictionary_bundle.py --with-hant --table-sources <来源>` 生成繁体数据，和简体词典放在同一个数据目录：
`pinyin-hant.*`（拼写表与简体逐字节相同，否则准备失败）、`wubi86-hant.*`、`tables/{cangjie5,cangjie3,quick3,array30}.*`、`zhuyin-tones.bin`、
`jyutping.*`、`yue_colloquial.txt`、`pinyin-hant.regions.tsv`；另外照原样复制 `data/opencc/` 的六个表和 `zhuyin_layouts.json`（每个包都复制）。
四个形码表的来源（8 个文件，按 Windows `scripts/deps.lock.json` 的 SHA-256 固定在 `mac/release/inputs.pins`）由
`mac/release/fetch_inputs.sh --only hant` 下载到 `build-mac/release/cache/tables/<仓库>/`，也就是 `ZHIYI_TABLE_SOURCES` 的默认值。

- release 频道或 `ZHIYI_REQUIRE_HANT=1`（`build_release.sh` 这样给）时缺任何来源都在 CMake 之前停下并列出缺的文件；
  dev 构建缺来源时说明后不带繁体数据继续。
- 生成了繁体数据就用 `verify_dictionary_bundle.py --require-hant` 检查全部文件及其相互绑定。
- 包内 `default.json` 不得有 `languages`、`methods`、`shape_tables`；整个 app 不得有 rime-cantonese 的 `jyut6ping3.maps*`（ODbL）或提到它的文本。
- 大小：繁体数据约 170 MB（未压缩；pkg 里压缩后约 70 MB），准备词典从约 1 分钟变成约 2 分钟。
- 繁体是知意里的一种语言（勾上后轻按 Shift 或用菜单切换），**没有**单独的输入源：Info.plist 只声明输入模式 `<BUNDLE_ID>.Hans`
  （zh-Hans，`smSimpChinese`，默认开；Caps Lock 切换 ABC 靠它），知意只列在“简体中文”下。`build_app.sh` 和 `check_scripts.sh`
  检查只有这一个模式、没有 `.Hant`。

### Laya 模型（可选）

模型和 ONNX Runtime 都不在仓库里，只经环境变量给出（路径不写进任何受版本管理的文件）：

```bash
LAYA_ORT_DIR=<ONNX Runtime for macOS 的根目录> \
ZHIYI_LAYA_MODEL_DIR=<有 laya.feather.onnx、tokenizer.json、unified_vocab.json、next_rows.json 的目录> \
ZHIYI_NGRAM_PATH=<zh.ngram，可选> \
ZHIYI_NGRAM_HANT_PATH=<繁体的 zh-Hant-free.ngram，可选> \
    mac/package/build_app.sh
mac/package/build_app.sh --embed-laya <app>   # 只做这一步（不编译）：按环境变量放入或移除模型，重签、验证
```

- 有这两个变量时：CMake 用 `-DZHIYI_LAYA=ON -DLAYA_ORT_DIR=…`；输入法可执行文件链接时加 `-rpath @executable_path/../Frameworks`；
  dylib 放到 `Contents/Frameworks/libonnxruntime.dylib`（必须是这个名字：引擎 `dlopen("@rpath/libonnxruntime.dylib")`，不链接它；通用二进制会被瘦身成 arm64），
  模型四个文件放到 `Contents/Resources/laya/`，n-gram 放到 `Contents/Resources/ngram/zh.ngram`，ONNX Runtime 的 `LICENSE` 和 `ThirdPartyNotices.txt`
  放进 `licenses/`（`onnxruntime-LICENSE.txt`、`onnxruntime-ThirdPartyNotices.txt`），包内 `default.json` 写 `laya.rank`、`laya.compose`、`laya.next_words` 都为 `true`（#95 的三个开关；不再写旧的 `laya.enable`）、
  `laya.model_dir = "laya"`、`laya.ngram = "ngram/zh.ngram"`（没给 n-gram 时是 `""`）。给了 `ZHIYI_NGRAM_HANT_PATH` 时繁体 n-gram 放到
  `Contents/Resources/ngram/zh-Hant.ngram`，`laya.ngram_hant = "ngram/zh-Hant.ngram"`（没给时 `""`）；引擎只在有模型、且勾选或正在用繁体时载入它。dylib 用自己的签名标识符 `<BUNDLE_ID>.onnxruntime`。
- 没有这两个变量时（默认）：`ZHIYI_LAYA=OFF`，没有 rpath、没有 `Frameworks`、没有模型文件，三个开关都是 `false`（`default.mac.json` 本来就这么写）。
  例外是带语音输入的包（见“语音输入”）：只给 `LAYA_ORT_DIR`、不给模型时 `ZHIYI_LAYA=ON`、有 rpath 和 ONNX Runtime 及其许可证，但没有模型文件，三个开关仍是 `false`。
  对带语音的包做 `--embed-laya`：不给 `LAYA_ORT_DIR` 时保留包里的运行库（只放入或移除模型），给了就换掉它。
  三个开关按“有模型才 true”检查（`verify_laya`，两个方向都查）。
- 构建之前就检查输入，出错时给出明确的原因，什么都不编译：只给了其中一个变量（带语音时只给 `LAYA_ORT_DIR` 是允许的）、n-gram 单独给、相对路径、缺模型文件或文件为空、
  dylib 不是 Mach-O / 没有 arm64（报出它的架构）/ 没有 `OrtGetApiBase` / 要求的 macOS 比 `MIN_MACOS` 新、缺许可证文件。
- 构建之后 `verify_laya` 检查：`otool -l` 里有 `LC_RPATH @executable_path/../Frameworks` 且没有别的 rpath（`/usr/lib/swift` 除外）；`otool -L` 里没有任何东西链接
  `libonnxruntime`；可执行文件里有 `@rpath/libonnxruntime.dylib` 这个字符串（真的带 `ZHIYI_LAYA` 编译了）；`Frameworks` 里只有这个 dylib、arm64、导出 `OrtGetApiBase`、
  签名可验证且标识符对；每个模型文件、n-gram、许可证与源文件逐字节相同；打印每个文件的大小。最后 `codesign --verify --deep --strict` 外层。
- 体积（ONNX Runtime 1.24.4 osx-arm64 和现在的模型，大致数）：整个 `.app` 约 310 MB，其中词典数据 150 MB、n-gram 75 MB、模型 40 MB、dylib 34 MB。
- 带模型的包退出前会先等模型的后台载入结束（`mac/ime/App/ProcessExit.swift`，最多 8 秒，超时用 `_exit` 结束），`--selftest` 不需要 `SKIP_SELFTEST=1`。退出时序见 `mac/core/tests/laya_model/README.md`。

### 离线翻译（可选）

`llama-server`、llama.cpp 源码和语言包都不在仓库里，只经环境变量给出（四个要么全给，要么全不给）：

```bash
# 1. 先做出打过补丁的 llama-server（b11480；解包到一个新的空目录）
python3 scripts/llama_server_pos/apply_patch.py <llama.cpp-b11480 目录>
scripts/llama_server_pos/build_macos.sh <llama.cpp-b11480 目录> <输出的 llama-server>
# 2. 带翻译构建
ZHIYI_LLAMA_SERVER=<llama-server> \
ZHIYI_LLAMA_DIR=<llama.cpp-b11480 目录> \
ZHIYI_GLOSSARY_DIR=<放着发布的语言包 <id>.v<N>.gloss 的目录> \
ZHIYI_GLOSSARY_MANIFEST=<发布的 glossary.json> \
    mac/package/build_app.sh
mac/package/build_app.sh --embed-translation <app>   # 只做这一步（不编译）：按环境变量放入或移除，重签、验证
```

对一个引擎带翻译编译的 app 做 `--embed-translation` 而不给四个变量，会在**改动任何东西之前**失败（移除之后验证必然不过）；移除只用于引擎不带翻译的 app。

- `sudo mac/package/dev_install.sh --build` 会把这些变量（以及 Laya 的变量和 `ZHIYI_VOICE`）传给构建，但它们要在 `sudo` 之后给出
  （`sudo ZHIYI_VOICE=1 LAYA_ORT_DIR=… mac/package/dev_install.sh --build`），`sudo` 默认丢掉调用者的环境。也可以先自己运行 `build_app.sh`，再 `sudo mac/package/dev_install.sh`。
- 有这四个变量时：CMake 用 `-DZHIYI_TRANSLATION=ON`（没有时明确传 `OFF`，同一个构建目录来回切换不会留下旧值）。
  - `llama-server` → `Contents/Helpers/llama-server`，权限 755，签名标识符 `<BUNDLE_ID>.llama-server`（引擎在这个路径找它）。
  - 语言包 `zh-en`、`en-zh` → `Contents/Resources/data/glossary/<id>.gloss`。输入法**不**从包里读它们：设置程序打开窗口时（“学习”页也会）把内置包复制到
    `<用户数据>/glossary/`（要先问到输入法的数据目录），输入法读用户数据里的那一份。装好后没打开过设置，就还没有语言包。
  - 许可证 → `Contents/Resources/licenses/`：`llama.cpp-LICENSE.txt`（MIT，含 ggml）、`llama-server-ThirdPartyNotices.txt`（编进二进制的第三方代码，
    构建时从 `ZHIYI_LLAMA_DIR` 抄出，包括 `vendor/hash/rotate-bits` 和 `json.hpp` 里内嵌代码的版权行。以下情况拒绝：`vendor/`、`vendor/hash/`、
    `licenses/` 里出现清单外的东西；源码目录（`common/`、`ggml/`、`include/`、`licenses/`、`src/`、`tools/`、`vendor/`，不含不构建的网页界面 `tools/ui/`）
    任意深度出现没有抄录的许可证文件。换 llama.cpp 版本时要看它新带了什么）、`zhiyi-mt-NOTICE.txt`、
    `glossary-NOTICE.txt`；两个声明引用的 `Apache-2.0.txt`、`rime-ice-GPL-3.0.txt` 本来就随词典放在那里。
  - **翻译模型不随包**（由设置程序下载或导入到用户数据里）；包里出现任何 `*.gguf` 构建就失败。
- 没有这四个变量时（默认）：没有 `llama-server`、没有语言包、没有这四个许可证文件，引擎不带翻译（只剩几个空实现的 `MachineTranslator` 符号）。
- 构建之前就检查输入：只给了一部分、相对路径、`llama-server` 不是单一 arm64 的可执行文件、要求的 macOS 比 `MIN_MACOS` 新、链接了系统以外的库、
  有 rpath、里面有构建目录之类的路径、缺补丁带来的三个字符串（`ZHIYI_PARENT_PID`、`zhiyi.pos_head.layers`、`shared_prefix`）；语言包缺失，或大小、
  SHA-256、文件头和清单不符；llama.cpp 缺某个许可证文本。`glossary.json` 的**签名这里不验**（只按清单核对文件），给它之前自己确认来源。
- 构建之后 `verify_translation` 两个方向都查：有翻译时，可执行文件里有 `/Contents/Helpers/llama-server`（引擎确实带翻译编译了）、嵌入的服务器和给出的
  是同一个程序（在副本上去掉两边签名，再把 `__LINKEDIT` 段的内存大小按文件实际内容归一后逐字节相同：证书签名比临时签名大，去掉后这个字段仍然不同）、语言包和许可证与来源一致、`machine_translation.cc` 和设置程序的 `PackStore.swift` 找的路径与这里一致；
  没有翻译时，这些东西一样也不能有。
- 每一种会重新签名的方式都先签 `llama-server`、再签外层：完整构建、`--embed-translation`、`--nest-settings`、`--embed-laya`（后三个都会再检查它：权限、
  签名、标识符、架构、依赖、补丁），以及 `make_pkg.sh --resign`；`make_pkg.sh` 不加 `--resign` 时也要求它是 755 且标识符正确。

### 语音输入（可选）

```bash
ZHIYI_VOICE=1 LAYA_ORT_DIR=<ONNX Runtime for macOS 的根目录> mac/package/build_app.sh
# 可以同时给 Laya 模型和翻译的变量
```

- `ZHIYI_VOICE=1`（默认 `0`；别的值拒绝）需要 `LAYA_ORT_DIR`（识别进程用同一个 ONNX Runtime），`ZHIYI_LAYA_MODEL_DIR` 可有可无。
  CMake 用 `-DZHIYI_LAYA=ON -DZHIYI_VOICE=ON`（不带语音时明确传 `-DZHIYI_VOICE=OFF`），多编一个目标 `zhiyi-asr-worker`。
- 输入法的 Swift 部分多编语音条（`mac/voice/overlay`），链接 `AVFoundation`、`AVFAudio`；rpath 同 Laya：`@executable_path/../Frameworks`。
- 放进 app 的东西：
  - `Contents/Helpers/zhiyi-asr-worker`（权限 755，签名标识符 `<BUNDLE_ID>.asr-worker`；输入法从这个位置启动它）；
  - `Contents/Frameworks/libonnxruntime.dylib`，`licenses/onnxruntime-LICENSE.txt`、`onnxruntime-ThirdPartyNotices.txt`；
  - `NSMicrophoneUsageDescription`：`Info.plist`，以及英文和简体中文的 `InfoPlist.strings`（只在带语音的包里）；
  - `licenses/voice-models-NOTICE.txt`。
- **模型不随包**：设置程序的“模型”页下载或导入到用户数据的 `local/voice`、`local/voice-qwen3-asr`。许可证随下载内容走，
  包里另放一份声明（SenseVoice-Small：FunASR Model License 1.1；Qwen3-ASR-0.6B：Apache 2.0 和做过的改动；Silero VAD v4：MIT 全文。
  Qwen3 的下载包里没有 Silero 的许可文本，所以声明里附了全文）。
- 构建之后 `verify_voice` 两个方向都查。带语音：麦克风文字与预期逐字相同、识别进程是 755 的普通文件、签名和标识符对、arm64 / 最低系统 / 只链接系统库、
  rpath 恰好一个、运行库在且签名可验证、`zhiyi-asr-worker --selftest`（空环境、临时 `HOME`；只打开 ONNX Runtime，不碰麦克风）、
  输入法链接 `AVFAudio` 并带 rpath、声明文件一致。不带语音：没有麦克风文字、没有识别进程、输入法不链接 `AVFAudio`/`AVFoundation`、可执行文件里没有语音代码的符号、没有声明文件。
- 已有的 app 是否带语音从 app 本身读出（有识别进程或麦克风文字），不看 `ZHIYI_VOICE`；`--nest-settings`、`--embed-laya`、`--embed-translation`、
  `make_pkg.sh`（加不加 `--resign`）都会处理它。
- 构建和这些检查从不打开麦克风、不请求权限。
- 体积（大致数）：不带任何可选部分的 `.app` 约 165 MB，带语音多约 36 MB，带翻译多约 18 MB；三样都带约 340 MB，安装包约 160 MB。

## 设置程序（嵌在输入法里）

`build_app.sh` 把 `mac/settings` 编译成 `ZhiyiSettings.app`，放进输入法包里：

```
<PRODUCT_NAME>.app/Contents/Helpers/ZhiyiSettings.app
```

- **为什么是 `Contents/Helpers`**：这是苹果“在包里放内容”的约定位置之一，专门给辅助程序（helper apps and tools）用；
  `codesign` 把它当嵌套代码封进外层签名（外层 `CodeResources` 里记的是它的 cdhash），LaunchServices 按 URL 打开嵌套的 `.app` 没有问题。
  `Contents/Library/LoginItems` 是登录项用的，`Contents/Applications` 不是文档里的位置，都不用。`mac/settings/README.md` 也写的这个位置。
- **身份**：Bundle ID 是输入法的加 `.settings`（开发版 `io.github.dd1000001000.inputmethod.zhiyidev.settings`），可执行文件
  `ZhiyiSettings`，`CFBundleName` 是 `<PRODUCT_NAME>Settings`，本地化的 `CFBundleName`（菜单栏里的名字）和显示名都是“<中文显示名>设置” / “<英文显示名> Settings”（`InfoPlist.strings`），
  版本号同外层，图标同外层。Info.plist 用 `mac/settings/Info.plist.template`（和 `build_settings.sh` 同样的占位符；模板里出现这里不认识的占位符就拒绝，
  而且是在动 app 之前拒绝：`Contents/Helpers` 里什么都不放）。
- **`ZhiyiControlChannel`**：写进设置程序的 Info.plist，值是 `product.env` 的 `CHANNEL`（`dev` 或 `release`；`ZHIYI_CHANNEL` 覆盖时跟着变）。
  设置程序靠它决定连哪个通道的控制通道（`mac/control`）。`CHANNEL` 不是这两个值之一时构建失败。
- **`ZhiyiUpdateBaseURL`、`ZhiyiUpdatePublicKey`**：值是 `product.env` 的 `UPDATE_BASE_URL`、`UPDATE_PUBLIC_KEY`，没设时是空字符串。
  这里自己写设置程序的 Info.plist（`build_settings.sh --build-only` 只编可执行文件），所以每一种重写它的方式（完整构建、`--nest-settings`）
  都写这两个键；不合规则的值在动 app 之前拒绝。构建后检查键在、值相同，并且设置程序的源码确实读这两个名字。`--embed-*` 不重写这个 plist。
- **不是输入法**：设置程序的 Info.plist 里没有 `InputMethod*`、`tsInputMethod*`、`ComponentInputModeDict`、`TIS*`、`LSBackgroundOnly`，
  Bundle ID 也不等于输入法的；构建时检查，有就失败。
- **签名（由内到外）**：先 `xattr -cr`，再 `codesign --force --sign <身份> --identifier <…>.settings` 签设置程序，再签外层（`SIGN_IDENTITY` 两者都用；默认临时签名）。
  每次都先删掉旧的嵌套 app 再重新组装（`rm -rf`），旧版本留下的文件不会被一起封进签名。
  之后 `codesign --verify --deep --strict` 外层、`--strict` 单独验设置程序、比对两者的签名标识符。
- **其余检查**（和输入法本身的可执行文件一样）：arm64、最低系统 `MIN_MACOS`、只链接系统库、可执行文件里没有本机路径
  （仓库、构建目录、暂存目录、`HOME`、`/Users/`、`/private/tmp`、`/var/folders`）；`Menu.swift` 里找的路径和后缀与这里一致。
- **编译**：用 `mac/settings/build_settings.sh --build-only <exe> --target … --sdk … --module-cache …`（只编译发布用的可执行文件，
  `Sources/Core/*.swift` + `Sources/App/*.swift`，Swift 6，`-O`，警告即错误，`-parse-as-library`，SwiftUI + AppKit；命令行只写在 `build_settings.sh` 一处）。
  加上 `-gline-tables-only`（调试符号，见上）。结果缓存在 `<build>.settings/`，缓存戳包括：`build_settings.sh --print-command` 打印的整条命令（所有参数、目标、SDK 路径、源文件列表、输出）、
  编译器版本、SDK 的版本号和 build 号、每个源文件的内容。没变就不重编（输出 `up to date`），其中任何一项变了就重编（检查脚本对源文件、参数、SDK 各验证了一次）。
- **菜单**：输入法菜单里的“设置…”打开它，见 `mac/ime/README.md` 的 Menu 一节。
- **安装包**：`make_pkg.sh` 不用改就带上它（组件描述只列外层，`PackageInfo` 的 `<relocate/>` 为空，嵌套的设置程序不会被“重定位”到别处同 ID 的拷贝；
  `--resign` 会先签嵌套的 `.app`，标识符仍是 `.settings`）。检查脚本验证了这两点。

```bash
mac/package/build_app.sh                        # 完整构建，包括设置程序、菜单测试和 --selftest
mac/package/build_app.sh --nest-settings <app>  # 只把设置程序放进已有的 app（Bundle ID 必须是 product.env 的），重签、验证
```

`--nest-settings` 不跑 CMake、不生成词典、不跑 selftest；`check_scripts.sh` 用它在假 app 上检查。

构建完 `build_app.sh` 还会跑 `tests/settings_menu/run.sh`（`SKIP_MENU_TESTS=1` 跳过）：用 App 的源文件编出测试程序，
用假的 NSWorkspace（不启动任何东西）测“设置…”这一项和启动器；真正调用系统的适配层 `SystemSettingsWorkspace` 也测：它的三个系统调用
（`NSWorkspace.openApplication`、`NSRunningApplication` 的查找和 `unhide`/`activate`、`yieldActivation`）是构造参数，测试传入记录用的闭包，
检查打开的 URL 是包内的嵌套程序、传给 NSWorkspace 的配置（激活、不开第二个实例、不进最近使用、不弹 LaunchServices 对话框）、错误在主线程变成文字记日志、
运行中的实例被 `unhide` 并 `activate`。输入法实际用的 `SettingsLauncher.shared` 是 `SettingsLauncher.forBundle(.main)`，测试检查它用的是进程自己的包和系统适配层，
并且 `forBundle(刚构建好的包)` 能找到嵌套的设置程序。再用刚构建好的包：启动器能找到嵌套的设置程序，
并且用真实引擎的菜单列表（从包里的数据启动，用户目录在临时目录里）加上这一项之后，和引擎自己带“设置”项的列表逐行相同。

`Menu.swift` 里的顺序是 yield → 运行中的实例 `activate` → LaunchServices（`activates = true`）：macOS 14 起的协作式激活要求持有
激活的一方先 yield，对方之后再请求激活才会被接受。测试用假的 NSWorkspace 记录并固定这个顺序。`check_scripts.sh` 第 7 节另外对
`build_app.sh` 的脚本副本做改坏测试（签名顺序、Info.plist 的键、缓存戳等），证明这些检查能失败。

### 这些检查证明不了的

- 菜单测试里的 NSWorkspace 是假的。装到系统上以后设置程序能打开、启用指南和在设置里下载模型可用，是在真机上试过的；从输入法菜单的
  “设置…”打开时窗口能否总被带到前面、同 Bundle ID 的另一份拷贝正在运行时 LaunchServices 怎么选，没有专门验证过。
- “不会被注册成输入法”只检查了 Info.plist 里没有那些键。
- “只写暂存目录和构建目录”：检查的是整个检查目录（其中有 `HOME`、`TMPDIR`、`ZHIYI_HOME`），文件、链接和目录都算（目录按修改时间，
  建了又删的也算）；但检查目录本身、暂存目录的上级和 `nb/` 这三个目录自己的修改时间不算（日志和标记文件写在那里）。检查目录之外
  （例如 `xcrun`、`codesign` 自己在 `/var/folders` 下的缓存）没有监视。
- `SystemSettingsWorkspace` 的默认参数（真正调用 `NSWorkspace.shared.openApplication`、`NSRunningApplication.runningApplications`、
  `NSApp.yieldActivation` 的三个闭包）在测试里不执行：执行就会真的去找、去启动程序。它们只是原样转发，改坏了（例如不把配置传下去）测试发现不了。
- 升级和卸载时结束进程的做法见下面“结束已安装 app 的进程”。
- 没有做 Developer ID 签名和公证（见“hardened runtime”一节）。
- macOS 14 到 26 上没有运行过。

## 结束已安装 app 的进程

替换或删除 app 时，不能留下旧 app 的进程：输入法、设置程序、`llama-server`、`zhiyi-asr-worker`。做法在 `app_processes.sh`
（`dev_install.sh`、`uninstall.sh` 经 `package_common.sh` 的 `stop_app_processes`，`preinstall`/`postinstall` 里是它的全文）。**只按 app 的路径，从不按名字**，
所以别处的同名程序（构建目录、另一个通道、别的软件自带的 `llama-server`）不受影响。一个进程属于某个 app，满足任一条：

1. 启动它用的路径在 `<app>/Contents/` 里面（`ps -ww -o comm=`，即 argv[0]；`Contents/MacOS/../Helpers/…` 这种写法会先化简）。app 改名、被换掉、被删掉之后仍然认得出；
2. 它的程序是现在 app 里 `Contents/MacOS`、`Contents/Helpers` 下的某个可执行文件（`lsof`，再读回该 pid 的第一个 text 映射确认；只打开或只映射着文件的进程不算）。

只发 SIGTERM（输入法收到后落盘退出），最多等 10 秒，等待期间新出现的也发；从不发 SIGKILL。10 秒后还在就警告并继续。

时机：`dev_install.sh` 在替换之前结束嵌套的设置程序，root 注册之后结束整个 app 的进程；`uninstall.sh` 在删除之前和之后各一次；
安装包的 `postinstall` 在新文件就位、root 注册之后（`preinstall` 只在没法把旧文件挪到一边时才提前结束，见“安装包”）。

找不到的情形：app 已经被换掉或删掉、而进程当初是用相对路径或经别的目录名启动的（本产品没有哪一部分这样启动）；
非 root 运行时看不到别的用户的进程（`lsof`）；`ps` 的 argv[0] 是进程自己可以改的。

## 开发安装和升级

```bash
mac/package/build_app.sh                   # 先以自己的身份构建
sudo mac/package/dev_install.sh --dry-run  # 看它会做什么（不改动任何东西）
sudo mac/package/dev_install.sh            # 安装；已装过就是升级
```

`--build` 可以把第一步包进去（用你的身份而不是 root 构建）：`sudo mac/package/dev_install.sh --build`。
`--app <路径>` 指定别处的 `.app`。**不要用 root 直接登录运行**：脚本拒绝没有 `SUDO_USER` 的 root。

顺序（顺序是有意的）：

1. 检查：`.app` 的 Bundle ID、可执行文件名、连接名、`TISInputSourceID` 和 `product.env` 一致；`codesign --verify --deep --strict` 通过。
2. 先结束已安装应用里嵌套的设置程序，然后**先替换**已安装的应用（旧的输入法进程还在运行）：先复制到 `/private/var/tmp` 下的临时目录，再用改名放进 `/Library/Input Methods`（旧的先挪到临时目录，改名失败就放回去）；属主 `root:wheel`，去掉 `go-w`。
3. 以 **root** 身份运行 `<应用> --register`（环境清空，`HOME=/var/root`，不会在用户目录里写出 root 的文件），然后读系统缓存
   `/System/Library/Caches/com.apple.IntlDataCache.le.kbdx`，数里面有几行提到应用。**成败只看这个数，不看返回值**（返回值永远是 0）。
4. **这时才**结束旧进程：已安装 app 的全部进程（SIGTERM，让输入法落盘退出，最多等 10 秒；不会用 `-9`；见“结束已安装 app 的进程”）。
5. 以运行 `sudo` 的用户身份再注册一次（`launchctl asuser <uid> sudo -u <用户> <应用> --register`），再数一次缓存。

不会“启用”输入法：第一次要自己去 系统设置 → 键盘 → 文字输入 → 编辑… → “+” → 简体中文 → 添加。
升级不用重新添加。安装包最后要求注销（`distribution.xml.in` 的 `onConclusion="RequireLogout"`，和鼠须管、Mozc 一样）：菜单栏的输入法菜单和“中/英”键切换 ABC 都要重新登录才认新的输入法。升级时已经聚焦的输入框不会自动连到新进程，开一个新窗口即可。

重复运行没有副作用（再替换、再注册）。退出码：0 完成；1 拒绝或检查没过（什么都没改）；2 安装中途出错；
3 装好了但系统缓存里没有这个应用（见下面“不在 “+” 里怎么办”）。

## 卸载

先在系统设置的文字输入列表里用 “−” 删掉它（脚本不改动你启用的输入源列表），然后：

```bash
sudo mac/package/uninstall.sh --dry-run
sudo mac/package/uninstall.sh              # 保留用户数据
sudo mac/package/uninstall.sh --purge      # 同时删用户数据，会要求输入 purge 确认；没有终端时要加 --yes
sudo mac/package/uninstall.sh --purge --purge-shared   # dev 通道：连引擎共享的偏好设置域一起删（见下）
```

顺序：① 先 `tccutil reset All <Bundle ID>`（**在删应用之前**，要用到 Bundle ID）；② 结束已安装 app 的全部进程；
③ 只删 `/Library/Input Methods/<产品名>.app`（删完再查一次，结束期间新起来的），以及安装包没装完时可能留在旁边的
`/Library/.zhiyi-<产品名>.old.XXXXXX`（只删本产品名的、真正的文件夹、属主是运行者的；链接和文件只警告）；④ 以 root、再以用户身份刷新输入源缓存（应用已经不在了，所以用
`refresh_input_sources.c` 临时编译出的小工具，需要 Xcode 命令行工具；没有就跳过并提示注销再登录），然后数缓存，应当是 0；
⑤ `pkgutil --forget` 安装收据；⑥ 仅 `--purge`：删 `~/Library/Application Support/<应用支持目录>`、`Caches/<…>`、`Logs/<…>`；
设置程序自己的 `Application Support/<Bundle ID>.settings`、`Caches/<Bundle ID>.settings`（含下载的更新包）和偏好设置域 `<Bundle ID>.settings`；
引擎写早期日志的 `Logs/ZhiyiIME`（两个频道的构建都可能写在这里，所以 dev 的 `--purge` 也删它，确认横幅会说明）；以及
偏好设置域（Bundle ID 的；引擎共享的 `com.zhiyi.inputmethod.shared` 只在 release 通道的 `--purge` 里删，dev 通道要加 `--purge-shared`，
见下面“验证不了的”一节）。**只删本产品名下的东西**：开发版不会碰正式版的数据目录和缓存（`ZhiyiIME`），反之亦然，唯一的例外是上面的 `Logs/ZhiyiIME`（只是日志）；
共享域是 dev 和 release 共用的一个域，所以 dev 默认不删它。每个删除路径仍要逐字匹配守卫里列出的那几个。

下载的翻译模型和语音模型在数据目录里（`translator`、`local/voice`、`local/voice-qwen3-asr`），随它一起删。如果用户在设置里把数据挪到了别的文件夹
（记录在 Bundle ID 偏好设置域的 `UserDataFolder.<应用支持目录>`），`--purge` 在那里**只删这三个子目录**，其余（设置、学到的词）保留并说明位置；
确认横幅会先列出要删的路径。记录的路径不是绝对的普通路径、目录名不是 `<应用支持目录>`、经过符号链接、或现在不在（盘没接）时一概不动并说明原因。
真实系统上读这个记录（以用户身份 `defaults export`，需要 sudo）没有执行过；对真实系统的 `--dry-run` 不读它。

## 安装包

```bash
mac/package/build_app.sh
mac/package/make_pkg.sh [--version 1.2.3] [--out-dir <文件夹>] [--resign] [--installer-identity <名字>]
```

产出 `<PRODUCT_NAME>-v<版本>.pkg`（默认放 `build-mac/package/pkg/`，版本默认取 `.app` 的 `CFBundleShortVersionString`）。
流程：

- `pkgbuild`：载荷是 `.app` 的一份拷贝，装到 `product.env` 的 `INSTALL_DIR`（`/Library/Input Methods`），
  组件描述里 `BundleOverwriteAction=upgrade`、`BundleIsRelocatable=false`（不会被装到别处同 ID 的拷贝上；`PackageInfo` 的 `<relocate/>` 为空，检查过）、
  `BundleIsVersionChecked=false`（不管版本新旧都覆盖）。
- `preinstall`（root，文件写入之前；永远退出 0）：
  - 上一次安装停在两次改名之间时，装着的 app 只剩挪到一边的那一份：**先把它改名回原位**（有几份取最新的）。
  - 记下装之前有没有这个 app（安装器临时文件夹里的一个小文件），给 `postinstall` 决定要不要打开启用指南；删掉上一次没装完留下的旧文件夹
    （没能改名回去、里面还是唯一一份 app 的文件夹不删）。
  - 升级时**把旧 app 的文件挪到一边，不结束进程**：在安装目录的上级建 `.zhiyi-<产品名>.old.XXXXXX`，先复制一份（APFS 上是 clone），
    再把装着的 app 改名进去、把复制品改名到原位。旧进程继续用它原来那些文件，安装器怎么写复制品都碰不到它们。
  - 挪不成（没空间、没权限、app 是符号链接）才退回旧做法：写文件之前结束旧进程。见下面“被映射的词典”。
- `postinstall`（root，文件已就位之后；永远退出 0，注册或下面任何一步失败都不让安装失败，结果在 `/var/log/install.log` 里，行首是 `zhiyi postinstall:`；
  目标卷不是 `/` 时什么都不做）：
  1. 以 root 注册，数缓存；
  2. **这时才**结束旧进程（按安装路径，以及按挪到一边的那份的路径），删掉挪到一边的文件夹；没有人登录时也做到这里为止；
  3. 以下碰用户东西的命令都以登录（控制台）用户身份运行（`launchctl asuser` + `sudo -u`）：
     - 用户自己的 `~/Library/Input Methods` 里有**同 Bundle ID 的第二份拷贝**（系统可能运行它而不是装好的那份）：**不删除**，挪到
       `~/Library/Application Support/<应用支持目录>/replaced-copies/<原名>.<时间>.disabled`（不再是一个应用），结束它的进程；
       它是符号链接时（开发者自己挂的）只在日志里点名，不动；挪不动时警告。别的输入法不碰。这个文件夹本身是符号链接时照样查看；
       它指向安装目录时里面的就是装好的应用，什么都不做。
     - 再注册一次（**不启用**）；
     - 只有**首次安装**（装之前没有这个 app，用户目录里也没有同 ID 的拷贝）才 `open` 嵌套的设置程序并带 `--guide`。打不开只记一行日志。
- `productbuild`：分发描述限制 macOS ≥ `MIN_MACOS`、arm64、只装到本机系统域；**许可页是仓库的 `LICENSE`（GPL）**；结束页（中英文）写明
  “到 + 里添加；找不到就完全退出系统设置，还不行就注销再登录”、首次安装后会打开启用指南、可能需要注销再登录、第二份拷贝挪到了哪里、
  系统设置里会显示的“开发者可以访问你输入的内容”，以及 `SOURCE_URL`（设了的话）。
- 载荷里的 `.app` 会再验证一次签名。`--resign` 才重新签（内到外，`SIGN_IDENTITY`，默认临时签名；先签 ONNX Runtime、`llama-server`、`zhiyi-asr-worker`，
  各用自己的标识符 `<Bundle ID>.onnxruntime` / `.llama-server` / `.asr-worker`，再签嵌套的设置程序和外层）；这三个文件在时，加不加 `--resign` 都检查权限、
  签名和标识符。不加 `--resign` 就原样打包 `build_app.sh` 已签好的。`--installer-identity` 给 `.pkg` 本身签名；项目发布的 `.pkg` 不签名，这个选项没有试过。
- 加不加 `--resign` 都**拒绝**：只有麦克风文字或只有识别进程；带识别进程却没有 ONNX Runtime、或 `Info.plist` / 英文 / 简体中文任一处的麦克风文字缺失或为空；
  没有语音部分而可执行文件链接了 `AVFAudio`/`AVFoundation`；设置程序的 `ZhiyiUpdateBaseURL` / `ZhiyiUpdatePublicKey` 和现在的 `UPDATE_BASE_URL` / `UPDATE_PUBLIC_KEY` 不一致；
  缺任何一个应带的许可证，或嵌入部分的声明和来源不一样（见“许可证”）；dSYM 对不上（见“调试符号”）；release 频道缺 `SOURCE_URL` 或缺 dSYM。

用户拿到包以后（浏览器下载的包每次都会被拦一次，升级也一样）：双击 → 被拦 → 系统设置 → 隐私与安全性 → “仍要打开”
（不要点“移到废纸篓”）→ 输管理员密码 → 装完到 “+” 里添加。

## 不在 “+” 里怎么办

背景（在 macOS 27 上观察到）：`+` 列表读的是系统级缓存，只有 root 能改写它。**只以登录用户身份注册，调用返回 0，新进程也查得到，但 “+” 里没有它。**
所以安装要先以 root 注册一次，再以用户注册一次，并且**看缓存而不是看返回值**。

按顺序试：

1. 看脚本末尾打印的缓存行数。是 0 说明 root 注册没有写进去：确认是用 `sudo` 运行的，再运行一遍（可重复）。
   也可以手动数：`grep -a -c "<产品名>.app" /System/Library/Caches/com.apple.IntlDataCache.le.kbdx`（装好后应当 ≥ 1）。
2. 缓存里有，但 “+” 里没有：**完全退出**系统设置（⌘Q）再打开。
3. 还是没有：注销再登录（兜底做法）。
4. 在 “+” 里要先选左侧的 “简体中文”，再找名字（开发版显示 “知意(开发)”）。
5. 旧版本留下过同 Bundle ID 的另一份拷贝（比如构建目录里的 `.app` 被系统索引到）会让系统选错副本：用脚本安装，
   不要把构建出来的 `.app` 直接双击或拖进 `/Library/Input Methods`；脚本和 `make_pkg.sh` 都在临时目录里做完就删。
6. 安装后输入法进程没有起来（打字没反应）：新窗口里再试；用 `pgrep -x <产品名>` 看进程在不在；
   `log show --last 5m --predicate 'process == "<产品名>"'`（输入法的日志里没有输入的内容）。

## 在不动系统的情况下测试这些脚本

```bash
SCRATCH=$(mktemp -d)                              # 随便一个临时目录
export HOME=$SCRATCH/home TMPDIR=$SCRATCH/tmp ZHIYI_HOME=$SCRATCH/zhome
mkdir -p "$HOME" "$TMPDIR"
mac/package/dev_install.sh --dry-run --app <某个 .app>
DESTDIR=$SCRATCH/root mac/package/dev_install.sh --app <某个 .app>      # 先 mkdir $SCRATCH/root
DESTDIR=$SCRATCH/root mac/package/uninstall.sh --purge --yes
```

- `--dry-run`：打印每一步要执行的命令，什么都不改（只读检查，包括 `codesign --verify`，照常做）。
- `DESTDIR=<目录>`：安装目录、临时目录、用户的 home 都放进这个目录（`<DESTDIR>/Library/Input Methods`、`<DESTDIR>/private/var/tmp`、
  `<DESTDIR>/Users/<用户>`）；文件操作真做，**所有作用于运行中系统的命令**（结束进程、`--register`、`launchctl`、`tccutil`、`pkgutil`、`chown`）
  只打印不执行。`DESTDIR` 必须是已存在的绝对路径，不能是 `/` 或 `/Library`、`/System` 之类的系统目录。
- `mac/package/check_scripts.sh` 把这些检查写成了脚本（八百多项：步骤顺序、安装/升级/重复运行、各种拒绝情形、`--purge` 的范围、
  包内容、`product.env` 里的危险值；第 7 节是 `build_app.sh --nest-settings`：在一个假 app 上真的编译、放入、签名设置程序，
  检查位置、Info.plist 的键、Bundle ID 和签名标识符、`codesign --verify --deep --strict`、改动嵌套程序会让外层验证失败、没有输入法的键、
  检查目录里除了暂存目录和构建目录之外没有新写入（文件、链接、目录）、release 通道、各种拒绝（包括模板里不认识的占位符）、
  设置程序的编译缓存（不变不重编、源文件/参数/SDK 改了就重编）、旧的嵌套 app 被删掉、扩展属性被清掉、`SIGN_IDENTITY` 用在每一次签名上、
  `make_pkg.sh --resign` 之后的包，以及脚本副本的改坏测试；第 8 节是 `build_app.sh --embed-laya`：用小 C 程序当可执行文件（带或不带
  `@rpath/libonnxruntime.dylib`、rpath、链接 dylib）、用导出 `OrtGetApiBase` 的假 dylib 当 ONNX Runtime（arm64、x86_64、通用、没有符号、要求 macOS 26、文本文件）、
  几字节的假模型文件，检查布局、三个 laya 开关两个方向、rpath、只 dlopen、签名和顺序、大小打印、各种拒绝（完整构建在跑 CMake 之前就拒绝），每个防御都有变异；
  第 8b 节是 `build_app.sh --embed-translation`：用小 C 程序当 `llama-server`（带或不带补丁的字符串、x86_64、通用、要求 macOS 26、链接系统外的库、
  带 rpath、带构建路径、dylib、文本文件）、假的 llama.cpp 许可证目录、用测试词表现做的语言包和清单，检查布局、许可证、两个方向、各种拒绝、
  签名顺序、`--nest-settings`/`--embed-laya`/`make_pkg.sh` 里对 `llama-server` 的处理和变异；
  第 8c 节是语音输入：假的带语音 app（链接 `AVFAudio` 的可执行文件、回答 `--selftest` 的假识别进程、假运行库、麦克风文字）上的 `--embed-laya`、`--nest-settings`、
  `make_pkg.sh`（含 `--resign` 的各种拒绝和 dSYM 核对）、各种拒绝和变异；第 9 节是结束进程，见下）。
  另有：许可证（缺任何一个都拒绝、完整构建在 CMake 之前就拒绝）、许可页和结束页、`SOURCE_URL`、`UPDATE_BASE_URL`、`UPDATE_PUBLIC_KEY`（含 `build_settings.sh` 用同一规则）、设置程序的 dSYM、
  `preinstall` 挪开旧文件后旧进程活着而新文件已写好、`postinstall` 才结束它、启用指南和第二份拷贝（测试文件夹里的 `as-user` 替身接下所有
  本该以用户身份运行的命令：只执行测试文件夹内的文件命令，注册和 `open` 只记录）、`--purge` 的新路径和守卫。
- 第 9 节在临时目录里用替身进程充当输入法、设置程序、`llama-server`、识别进程，另有别处的同名诱饵、`<app>.old`、只打开和只映射着文件的进程。
  9a 只做查找、不发信号（含放宽和收窄查找的变异）；9b 才真正结束，每次之前先跑即将运行的那段代码的“日志副本”（kill 换成写 pid），它给出替身以外的 pid、
  还留着别的 kill、或跑不完，就不运行（“守卫”）；9c 证明守卫拒绝放宽的查找和换了写法的 kill；9d 真跑渲染后的 `preinstall`/`postinstall`。
  守卫之下还有一道**栅栏**：检查脚本启动的每个 bash 里 `kill`、`pkill`、`killall` 是 shell 函数（`BASH_ENV`），只放行给本次检查自己启动的替身的 SIGTERM；
  任何脚本运行之前还有一次文字检查：提到 kill 的行必须是注释、纯提示文字或栅栏认识的写法，否则整个检查直接停下。栅栏挡不住的写法（`command kill`、
  `xargs kill`、别的解释器）只能靠这次文字检查。
- 防护：`DESTDIR` 还不能落在 `/opt`、`/Volumes`、`/private/var/db`、`/private/etc`、`/Users/<名字>` 之下，也不能等于或包含本机任何账户的真实 home
  （用 `dscl` 查）。`DESTDIR` 下用户的 home 由 `ZHIYI_INSTALL_USER_HOME` 指定；没有 `DESTDIR` 时这个变量和泛用的 `USER_HOME` 都被忽略。
- `ZHIYI_CHANNEL=dev|release` 可以在环境里覆盖 `product.env` 的 `CHANNEL`（构建、打包、卸载发布版时用，检查脚本也用；`build_release.sh` 只认 `--channel`；`ZHIYI_CODESIGN` 钩子只在 `DESTDIR` 下生效）。
- `dev_install.sh` 替换失败或验证失败时把旧的 `.app` 放回原处；收到 INT/HUP/TERM 也一样。
- `SIGN_IDENTITY=<证书名>` 作为环境变量传入，脚本打印命令时显示为 `SIGN_IDENTITY=hidden`；但同一用户的 `ps eww` 仍能看到进程的环境，
  所以不要在共用的机器上把它写进命令行。
- **被映射的词典**：运行中的输入法把词典映射进内存（MAP_SHARED、只读）。被映射的文件在**原地**被缩短或截断（`open(O_TRUNC)`、`cp` 覆盖、原地写的安装器）
  会让进程在下一次查词时 SIGBUS；换成新 inode（rename、unlink 再创建、`ditto`）则没事。
  - 安装包的做法：`preinstall` 把旧 app 的文件挪到一边（上面“安装包”），旧进程映射的文件在安装期间没有人写，`postinstall` 在新文件就位后才结束它。
    `installd` 怎么覆盖已装的包没有文档，这里不依赖它。两次改名之后原位始终是一个完整的旧 app，中途停下（磁盘满、断电、取消）留下的是旧版本加一个隐藏文件夹，
    下次安装删掉它。两次改名之间的一瞬间那个路径上没有 app。
  - 挪不成时的退路是“写文件之前结束进程”：SIGTERM，最多等 10 秒，不发 SIGKILL（会丢学习数据）。10 秒后进程还在（忽略 SIGTERM，或落盘卡住）时继续并
    **明说后果**：安装器随后在原地写它映射着的文件，那个进程会在下次查词时 SIGBUS（一份崩溃报告，最后一分钟的学习丢失，别的不受影响）；建议用户自己结束它
    （活动监视器）或注销再登录。
  - 留下的缝隙：升级期间旧进程退出、系统又按那个路径启动了一个，它映射的是安装器正在写的文件；`postinstall` 会结束它，后果最多是丢一个进程，不是缺一个应用。
    没有在真实的 `installer` 上观察过。
  - `dev_install.sh` 从不打开已安装 app 里的文件去写：`ditto` 到暂存目录 → `mv` 旧 app 走 → `mv` 新 app 进来 → 删旧树；它要求安装目录和暂存目录在同一卷上，
    否则 `mv` 会变成复制，直接拒绝（退出 2，什么都没装）。判断用 `package_common.sh` 里的 `volume_id`（`stat -L -f %d`，跟随符号链接）和 `same_volume_id`。
  - 检查（`check_scripts.sh`，小 C 探针 `tests/mapped_probe.c`）：探针映射 `data/dict.bin`（64 KB），之后用一个**原地覆盖**的模拟安装器（`cp` 到旧文件上）换成 4 KB 的文件。
    有几个场景故意让探针读到 SIGBUS：探针捕获这个信号、以状态 43 退出，而不是真的崩溃（真输入法会崩；探针若崩溃，macOS 会写崩溃报告并弹“意外退出”对话框）。
    `dev_install.sh` 的场景探针读到旧内容；安装包的场景里，`preinstall` 之后探针还活着，模拟安装器原地写新文件，`postinstall` 结束它时它读到的仍是旧内容
    （状态 42，不是 43），去掉挪开那一步的副本让它 SIGBUS；退路的场景（把上级目录设成只读）里探针在写入之前收到 SIGTERM 退出（状态 42）。
    另有一个“慢落盘”的探针：收到 SIGTERM 后 2 秒才收尾（收尾时再读一遍映射），`preinstall` 必须等它走完（耗时不少于 2 秒、状态 42）；还有一个 10 秒限制被缩成 0.5 秒的副本，
    用来看“进程不退”时的输出（含 SIGBUS 的说明和建议），并证明这个警告是真的（安装器写完后探针确实读到 SIGBUS，状态 43）。
    每个场景都有一个去掉防御的副本（空的 `preinstall`、去掉结束进程的那一步、去掉等待、把交换改成原地 `cp -R`、去掉同卷检查、
    `same_volume_id` 恒为真），必须让场景失败（探针读到 SIGBUS、进程没被结束，或检查通过了不该通过的东西）——所以这些检查不会在没有防御时也通过。
    同卷检查不挂载磁盘映像：`same_volume_id`/`volume_id` 用设备号和真实路径（检查目录对 `/dev`，devfs 是独立的卷）直接测；`dev_install.sh` 整体则在一个
    安装目录是指向 `/dev` 的符号链接的 `DESTDIR` 上真跑，必须以状态 2 拒绝，去掉检查的副本则不再因卷而拒绝（它随后在 `/dev` 里建不出文件而失败，什么都没写出去）。
  - 测试钩子：`postinstall` 认 `ZHIYI_PKG_TEST_ROOT=<文件夹>`，它从不查控制台用户、从不调用 `launchctl`/`sudo`；文件夹里没有 `as-user` 替身时在**为用户注册之前**停下（root 注册——此时是检查脚本放在测试文件夹里的桩——和结束旧进程照常执行，
    检查脚本用真的探针进程验证它们被结束了）；只有当不是 root、路径是绝对且不含 `..`、安装目录在该文件夹内、
    且 `<文件夹>/.zhiyi-pkg-test-root` 是当前用户拥有的普通文件时才生效，否则忽略并说明（检查脚本逐项测，并有去掉标记文件检查的副本必须失败）。`preinstall` 没有任何钩子。
- 这样不用 root、不碰 `/Library`、`~/Library`、钥匙串、TCC 和 launchd，就能验证文件布局、替换/回滚、幂等、`--purge` 只删本产品的目录、
  以及各步骤的先后顺序。

## hardened runtime

所有程序、库和 `.app` 都带 hardened runtime 签名（`codesign --options runtime`）：模型插件只在带它的输入法里运行
（`platform/include/zhiyi/plugin.h`）。做法在 `signing.sh`，`build_app.sh` 的 `sign_app` 和 `make_pkg.sh --resign` 都用它。每个程序只给它需要的 entitlement：

| 程序 | entitlement | 什么时候 |
| --- | --- | --- |
| 输入法 | `com.apple.security.device.audio-input` | 它录音（`Info.plist` 有 `NSMicrophoneUsageDescription`） |
| 输入法、`zhiyi-asr-worker` | `com.apple.security.cs.disable-library-validation` | 应用里有 ONNX Runtime（两者都 `dlopen` 它），而且签名没有 Team ID（临时签名、自签名证书） |
| 其他（`llama-server`、`zhiyi-plugin-guard`、设置程序、ONNX Runtime） | 无 | |

- 没有 Team ID 的签名与库校验不兼容：不关掉时，识别进程打开 ONNX Runtime 会失败（“mapping process and mapped file (non-platform) have different Team IDs”）。
  换成带 Team ID 的身份时库校验自动保持开启。
- 没有 `allow-dyld-environment-variables`、没有 `allow-jit`、没有 `get-task-allow`：系统忽略这些程序的 `DYLD_*` 环境变量，调试器也不能附加到它们上面。
- `build_app.sh`（每一种会签名的方式）和 `make_pkg.sh` 都用 `zy_check_signing` 核对包里每个 Mach-O、应用和嵌套的 `.app`：缺 hardened runtime，
  或 entitlement 与上表不同（多了少了都算），构建或打包失败。
- 模型插件的守护进程在 `Contents/Helpers/zhiyi-plugin-guard`（755，签名标识符 `<BUNDLE_ID>.plugin-guard`）。完整构建一定要有它；其他方式和 `make_pkg.sh`
  对可执行文件里写着 `../Helpers/zhiyi-plugin-guard`（带插件功能编出来的）的应用也一定要有它。
- 皮肤命令行工具在 `Contents/Helpers/zhiyi-skin`（755，签名标识符 `<BUNDLE_ID>.skin-tool`），设置程序用它列出和管理皮肤（`mac/bridge/README.md`
  “User skins”）。完整构建一定要有它，并在临时 HOME 里跑一次 `list --json`；皮肤格式和模板（`data/skins`）随数据目录进包；模板里给 AI 助手看的 `AGENTS.md` 换成 macOS 版（`mac/package/skins`）。
- 输入方案命令行工具在 `Contents/Helpers/zhiyi-scheme`（755，签名标识符 `<BUNDLE_ID>.scheme-tool`），设置程序用它导入、检查、导出和删除双拼与辅助码方案包
  （`mac/bridge/README.md` “Input schemes”）。完整构建一定要有它，并在临时 HOME 里跑一次 `list`；准备词库时也用它编译内置双拼表。
- 形码码表工具在 `Contents/Helpers/zhiyi-table`（755，签名标识符 `<BUNDLE_ID>.table-tool`，`tools/zhiyi_table`），设置程序用它预览、导入、导出和删除码表文件。完整构建一定要有它。
- `mac/ime/Tests/headless/check.sh` 的 `@clock` 用 `DYLD_INSERT_LIBRARIES`，hardened runtime 的程序忽略它：这些用例在临时目录里复制一份应用、
  去掉 hardened runtime 重新临时签名后运行，被检查的应用本身不改动。
- 还没有做：Developer ID 签名、`--timestamp`、公证和 staple、`.pkg` 签名。
- 只能在装好的系统上验证的：麦克风授权提示和授权后的录音、插件进程在系统设置里记在自己名下而不是输入法名下、插件确认窗口、
  由 launchd/IMK 启动的输入法能否正常运行插件。

## 这套脚本验证不了的

已经在一台 Apple 芯片的 Mac 上用 release 身份的安装包试过：首次安装、启用指南、不注销就添加输入法、打字和联想、菜单栏按钮、
在设置里下载翻译模型和 SenseVoice 模型、候选和整句翻译、用真实麦克风语音输入。升级、卸载和 macOS 14 到 26 没有试过。
下面是检查脚本本身覆盖不到的部分。

- 检查脚本里的 `llama-server`、llama.cpp、语言包、识别进程、ONNX Runtime 和模型都是假的；真实的只在完整构建和装好的系统上使用。
  无头检查不经过 LaunchServices，也没有真实文本框。
- `llama-server` 的声明清单（`translation_files.py`）查不到“源文件里只写了改编自某处、没有附许可证”的代码。b11480 里已知这类代码的
  许可原文放在 `data/licenses/`，见 [docs/macos/licenses.md](../../docs/macos/licenses.md)；换 llama.cpp 版本时要重新查。
- 系统命令（root 注册、`launchctl asuser`、结束进程、`tccutil reset`、`pkgutil --forget`、`chown`）在检查里只做 `--dry-run`、
  `DESTDIR` 下的打印或用替身。`uninstall.sh` 没有在真实系统上试过；`tccutil reset All <Bundle ID>` 对没有授权记录的 Bundle ID
  是否报错没有验证（脚本只警告，不中断）。
- `postinstall` 在检查里 root 注册是桩，结束进程作用在检查目录里的探针进程上，“以用户身份”的部分交给替身；`preinstall` 在检查里
  真的运行（同样作用在探针进程上）。
- 检查只用 `pkgutil --expand` 看安装包内容。升级时 `installd` 怎么写文件、它会不会因为 `preinstall` 把装着的 app 换成了复制品而换一种
  装法、安装中途系统会不会重新启动输入法，没有观察过。
- 安装器的许可页、结束页（`conclusion.html`）的显示和中英文选择没有专门核对。
- `refresh_input_sources.c` 在检查里只编译不运行。它调用的刷新在 macOS 27 上忽略参数且总返回 0，卸载后缓存是否清掉以卸载脚本最后
  数出的行数为准。
- 临时签名和固定证书对升级后麦克风授权的影响，没有用发布的安装包试过。
- 浏览器下载的安装包被拦和放行的步骤没有在一台干净的系统上验证过。
- 临时签名或自签名时输入法和识别进程关掉了库校验：能改写应用包（或它的副本）的人换掉 ONNX Runtime 后，换上的库会被加载（在临时签名的应用副本上试过：`codesign --verify` 不通过，但并不阻止运行）；系统是否仍按原身份给它授权（例如麦克风）没有验证过。带 Team ID 的签名才能防住。
  Developer ID 签名和公证没有做。模型和数据的来历与许可见 [docs/macos/licenses.md](../../docs/macos/licenses.md)。
- 把数据挪到别处的用户：`--purge` 在那里保留设置和学到的词，只删下载的模型数据。
