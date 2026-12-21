# 从源码构建（macOS）

[返回 macOS 版说明](README.md)

脚本的全部选项和检查项见 [mac/package/README.md](../../mac/package/README.md)。本页列出打出一个安装包需要的命令和要自己下载的东西。
命令都在仓库根目录运行。只想要一个带全部功能的安装包时，`mac/release/build_release.sh` 一条命令完成下载、核对、
构建和打包（见[构建与发布安装包](release.md)）。

## 环境

- Apple 芯片的 Mac。产物只有 arm64，部署目标 macOS 14.0。
- Xcode 或它的命令行工具（要支持 Swift 6 语言模式）。构建 `llama-server` 需要 Xcode。
- CMake 3.15 或更新、Python 3。

词典随仓库提供，构建时自动生成运行时文件，不用另外下载。

## 最小构建

不带推荐模型、离线翻译和语音输入，不需要下载任何东西：

```sh
mac/package/build_app.sh     # 产物：build-mac/package/stage/ZhiyiDev.app
mac/package/make_pkg.sh      # 产物：build-mac/package/pkg/ZhiyiDev-v<版本>.pkg
```

`build_app.sh` 同时编译设置程序并放进应用里，最后检查签名、运行菜单测试和自检。常用环境变量：
`ZHIYI_BUILD_DIR`（CMake 构建目录）、`ZHIYI_APP_DIR`（应用输出位置）、`ZHIYI_VERSION`、`ZHIYI_JOBS`、
`SIGN_IDENTITY`（钥匙串里的签名证书；默认临时签名）、`REBUILD_DATA=1`（重新生成词典）。

## 渠道：开发版和发布版

`mac/package/product.env` 里有两个身份：`dev`（默认，知意(开发)，`ZhiyiDev`）和 `release`（公开发布的知意，
`ZhiyiIME`）。要构建发布身份：

```sh
mac/release/build_release.sh --channel release       # 一条命令打出带全部功能的安装包
ZHIYI_CHANNEL=release mac/package/build_app.sh       # 分步构建时，两个脚本都要带上
ZHIYI_CHANNEL=release mac/package/make_pkg.sh
```

`build_release.sh` 只认 `--channel`（不给时按 `product.env` 的 `CHANNEL` 行，即 `dev`），环境变量 `ZHIYI_CHANNEL` 对它
不起作用。release 身份的 `make_pkg.sh` 要求 `product.env` 设了 `SOURCE_URL`，并且应用旁边有调试符号。

**应用内更新**要 `product.env` 的 release 身份同时有 `UPDATE_BASE_URL` 和 `UPDATE_PUBLIC_KEY`。公钥由发布者用
`mac/release/make_update_key.sh` 生成（见[构建与发布](release.md#一一次性准备按顺序做)）；`release.UPDATE_PUBLIC_KEY`
空着时，构建出的应用没有应用内更新，也不发任何更新请求。开发版两项都没有。

## 要自己下载的东西

这些都不提交进仓库。下面的路径变量都要给**绝对路径**。

| 用途 | 内容 | 来源和校验 |
|---|---|---|
| 推荐模型、语音输入 | ONNX Runtime 1.24.4：NuGet 包 `Microsoft.ML.OnnxRuntime`（`microsoft.ml.onnxruntime.1.24.4.nupkg`，125,194,303 字节） | nuget.org；SHA-256 `4b978d5065b85e7004b6c6f60ca494bd978fbe6836cbf0a0b52d82b61ab99638` |
| 推荐模型 | `laya.feather.onnx`、`tokenizer.json`、`unified_vocab.json`、`next_rows.json`，可选 `zh.ngram` 和繁體的 `zh-Hant-free.ngram` | `python3 scripts/fetch_model.py` 下载到 `models/laya/` 和 `models/ngram/`，脚本校验 SHA-256 |
| 繁體中文数据 | 四个内置码表（倉頡五代、倉頡三代、速成、行列 30）的来源，共 8 个文件，来自 rime-cangjie、ibus-table-chinese、rime-array | `mac/release/fetch_inputs.sh --only hant` 下载到 `build-mac/release/cache/tables/<仓库>/`（`ZHIYI_TABLE_SOURCES` 的默认值），按 `mac/release/inputs.pins` 的 SHA-256 核对 |
| 离线翻译 | llama.cpp 标签 `b11480` 的源码（源码包 37,927,749 字节） | github.com/ggml-org/llama.cpp；SHA-256 `2a4eb433391d314e3413f09ea212473d9e42214ff290444811332808b4dd8fd6` |
| 离线翻译 | `glossary.json` 和中英、英中两个语言包（`zh-en.v<N>.gloss`、`en-zh.v<N>.gloss`） | github.com/dd1000001000/zhiyi_ime 的 Release `glossary`。构建按清单核对大小和 SHA-256，**不验证清单的签名** |

- ONNX Runtime 包按 zip 解开到一个新的空目录。要用到 `runtimes/osx-arm64/`、`build/native/include/`、`LICENSE`
  和 `ThirdPartyNotices.txt`。官方 Release 压缩包的布局（`lib/`、`include/`）也可以。
- **不要**用 Windows 的 ONNX Runtime（带 DirectML 的那个包）：macOS 版只用上表的 NuGet 包或官方 Release 压缩包。
- 翻译模型和语音模型构建时不需要，由用户在设置程序里下载。

## 带上各项功能

推荐模型：

```sh
LAYA_ORT_DIR=<ONNX Runtime 目录> \
ZHIYI_LAYA_MODEL_DIR=<仓库>/models/laya \
ZHIYI_NGRAM_PATH=<仓库>/models/ngram/zh.ngram \
mac/package/build_app.sh
```

`ZHIYI_NGRAM_PATH` 可以不给；繁體的 n-gram 另用 `ZHIYI_NGRAM_HANT_PATH=<仓库>/models/ngram/zh-Hant-free.ngram`
（也可以不给，不给时繁體不用 n-gram）。语音输入加 `ZHIYI_VOICE=1`（需要 `LAYA_ORT_DIR`，不需要推荐模型）。

离线翻译先编出打过补丁的 `llama-server`（`apply_patch.py` 会改动你给的源码目录，用一份新解开的源码）：

```sh
python3 scripts/llama_server_pos/apply_patch.py <llama.cpp-b11480 目录>
scripts/llama_server_pos/build_macos.sh <llama.cpp-b11480 目录> <输出的 llama-server>
```

然后构建应用时同时给下面四个变量（要么全给，要么全不给）：

```sh
ZHIYI_LLAMA_SERVER=<打过补丁的 llama-server> \
ZHIYI_LLAMA_DIR=<llama.cpp-b11480 目录> \
ZHIYI_GLOSSARY_DIR=<放两个语言包的目录> \
ZHIYI_GLOSSARY_MANIFEST=<glossary.json> \
mac/package/build_app.sh
```

三项功能的变量可以写在同一条命令里。

繁體中文数据（繁體拼音、注音、粵拼和繁體码表）：完整构建在 `ZHIYI_TABLE_SOURCES`（默认 `build-mac/release/cache/tables`）
找到四个码表的来源时一起生成，准备词典从约 1 分钟变成约 2 分钟，应用大约多 170 MB（安装包里压缩后约 70 MB）。开发版缺来源时
说明后不带繁體数据继续，设置里就不列繁體、注音和粵拼；`ZHIYI_REQUIRE_HANT=1` 或 release 渠道缺来源时在开始编译前停下并列出缺的文件。
细节见 [mac/package/README.md](../../mac/package/README.md#繁体中文数据每个包都有)。

## 打包和安装

```sh
mac/package/make_pkg.sh [--app <应用>] [--version <版本>] [--out-dir <目录>] [--resign]
```

`make_pkg.sh` 拒绝缺许可文件的应用；设置程序里的更新地址和 `product.env` 的 `UPDATE_BASE_URL` 不一致时也拒绝。
打包时给出构建时用的 `LAYA_ORT_DIR`、`ZHIYI_LLAMA_DIR`，它还会把应用里 ONNX Runtime 和 llama.cpp 的声明与来源比较。

开发时也可以不打包直接装到本机（改动系统目录，需要管理员权限）：

```sh
sudo mac/package/dev_install.sh --dry-run     # 先看会做什么
sudo mac/package/dev_install.sh [--build] [--app <应用>]
```

`sudo` 默认不带环境变量，配合 `--build` 使用的变量要写在 `sudo` 后面。装好后按
[添加输入法](README.md#添加输入法)操作。

打包脚本自身的检查（用假的应用和临时目录，不改系统）：`mac/package/check_scripts.sh`。
只构建设置程序：`mac/settings/build_settings.sh`。

## 签名

默认临时签名，带 hardened runtime，没有 Developer ID 签名和公证，`.pkg` 不签名。临时签名每次构建身份都会变，
升级后麦克风授权会丢失；用 `SIGN_IDENTITY` 指定一张固定的证书可以避免。

## 分发前

分发构建出的安装包要同时满足各项许可证的要求。打包脚本把许可文件放进应用，安装器显示 GPL-3.0；对应源码的地址
要在 `mac/package/product.env` 里用 `SOURCE_URL` 写明（正式版渠道没有它不出包）。包里带什么、各自的许可和分发者要做的事见
[许可证清单](licenses.md)。
