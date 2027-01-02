# 从源码构建（macOS）

[返回 macOS 版说明](README.md)

本页写怎样从源码打出安装包，以及要自己下载哪些文件。打包脚本的全部规则和检查见
[mac/package/README.md](../../mac/package/README.md)，正式发布的步骤见[构建与发布安装包](release.md)。
命令都在仓库根目录运行。

## 环境

- Apple 芯片的 Mac。产物只有 arm64，最低支持 macOS 14.0。
- Xcode 或它的命令行工具，要支持 Swift 6 语言模式（发布用 Xcode 27.2）。编译 `llama-server` 要完整的 Xcode。
- CMake 3.15 或更新，Python 3。

简体词典随仓库提供，构建时自动生成运行时文件，不用下载。

## 三种构建

**全功能安装包**（推荐模型、离线翻译、语音输入、繁體中文数据）。一条命令完成下载、核对、构建和打包，
约需 3 GB 磁盘空间：

```sh
mac/release/build_release.sh                     # 开发版
mac/release/build_release.sh --channel release   # 发布版的名称和标识
```

工作文件夹默认是 `build-mac/release/`。它必须不存在、是空的、只有下载缓存，或者是这个脚本以前用过的；照 [platform/README.md](../../platform/README.md)
在那里做过 CMake 构建时，先删掉它，或用 `--work build-mac/<别的名字>`。结果在工作文件夹的 `dist/`，各文件的说明见[构建与发布安装包](release.md#自己构建同样内容的包)。

**最小构建**。不用下载任何东西，没有上面这四样：

```sh
mac/package/build_app.sh     # 产物：build-mac/package/stage/ZhiyiDev.app
mac/package/make_pkg.sh      # 产物：build-mac/package/pkg/ZhiyiDev-v<版本>.pkg
```

`build_app.sh` 会一起编译设置程序，最后检查签名，运行菜单测试和自检。

**只构建设置程序**：`mac/settings/build_settings.sh`（见 [mac/settings/README.md](../../mac/settings/README.md)）。

常用环境变量：

| 变量 | 作用 |
|---|---|
| `ZHIYI_CHANNEL` | `dev`（默认）或 `release`，见下一节 |
| `ZHIYI_APP_DIR`、`ZHIYI_BUILD_DIR` | 应用的输出位置、CMake 构建目录 |
| `ZHIYI_VERSION` | 应用的版本号，默认取 `VERSION` 文件 |
| `ZHIYI_JOBS` | 并行编译数，默认用满全部核心 |
| `SIGN_IDENTITY` | 钥匙串里的签名证书名，默认临时签名 |
| `REBUILD_DATA=1` | 重新生成词典，不用缓存 |

## 开发版和发布版

`mac/package/product.env` 里有两套名称和标识：`dev`（默认，“知意(开发)”，`ZhiyiDev`）和 `release`（公开发布的
“知意”，`ZhiyiIME`）。两者的应用、用户数据和标识都不同，可以同时装。

分步构建发布版时，两个脚本都要带上环境变量：

```sh
ZHIYI_CHANNEL=release mac/package/build_app.sh
ZHIYI_CHANNEL=release mac/package/make_pkg.sh
```

- `build_release.sh` 只认 `--channel`，不看 `ZHIYI_CHANNEL`。
- 发布版必须带 `llama-server`（高级模型和离线翻译都用它），要给[分步构建](#分步构建时带上各项功能)里的四个变量，否则构建停下。
  只想测试时加 `ZHIYI_TEST_BUILD=1`：这样的应用用不了高级模型，`Info.plist` 里标着 `ZhiyiTestBuild`，安装包名以 `-test.pkg` 结尾。
- 发布版必须带繁體中文数据和调试符号，`product.env` 里必须有 `SOURCE_URL`；缺一样就不出包。
- **应用内更新**要 `product.env` 里同时有 `UPDATE_BASE_URL` 和 `UPDATE_PUBLIC_KEY`。只有发布版设了这两项；开发版没有
  应用内更新，也不发更新请求。自己分发修改版时，要换成自己的更新地址和密钥，或者把两项都留空。

## 要自己下载的东西

用 `build_release.sh` 时不用看这一节。只想下载、不构建：

```sh
mac/release/fetch_inputs.sh          # 全部；--only onnxruntime|llama|glossary|hant|model 只取一部分
```

文件放在 `build-mac/release/cache/`，模型放在 `models/`，都按固定的 SHA-256 核对。它们不提交进仓库。

| 用途 | 内容 | 来源 |
|---|---|---|
| 推荐模型、语音输入 | ONNX Runtime 1.24.4，NuGet 包 `Microsoft.ML.OnnxRuntime` | nuget.org |
| 推荐模型 | `laya.feather.onnx`、`tokenizer.json`、`unified_vocab.json`、`next_rows.json`，以及词 n-gram `zh.ngram`（简体）、`zh-Hant-free.ngram`（繁體）、`zh-yue.ngram`（粤语） | Hugging Face 和 github.com/dd1000001000/zhiyi_models；也可以单独运行 `python3 scripts/fetch_model.py` |
| 繁體中文数据 | 倉頡五代、倉頡三代、速成、行列 30 四个码表的来源，共 8 个文件 | rime-cangjie、ibus-table-chinese、rime-array |
| 离线翻译、高级模型 | llama.cpp 标签 `b11480` 的源码 | github.com/ggml-org/llama.cpp |
| 离线翻译 | `glossary.json` 和中英、英中两个语言包 | github.com/dd1000001000/zhiyi_ime 的 Release `glossary` |

地址、大小和 SHA-256 写在 `mac/release/inputs.pins`；模型和 n-gram 的写在 `scripts/fetch_model.py`。

- 不要用 Windows 版的 ONNX Runtime（带 DirectML 的那个包）。用官方 Release 压缩包（里面是 `lib/`、`include/`）也可以。
- 自己准备语言包时注意：构建只按 `glossary.json` 核对大小和 SHA-256，**不验证清单的签名**，来源要自己确认。
- 翻译模型和语音模型构建时用不到，由用户在设置程序里下载。

## 分步构建时带上各项功能

下面的变量都要给**绝对路径**，可以写在同一条命令里。`<缓存>` 是 `<仓库>/build-mac/release/cache`。

推荐模型：

```sh
LAYA_ORT_DIR=<缓存>/onnxruntime \
ZHIYI_LAYA_MODEL_DIR=<仓库>/models/laya \
ZHIYI_NGRAM_PATH=<仓库>/models/ngram/zh.ngram \
ZHIYI_NGRAM_HANT_PATH=<仓库>/models/ngram/zh-Hant-free.ngram \
ZHIYI_NGRAM_YUE_PATH=<仓库>/models/ngram/zh-yue.ngram \
mac/package/build_app.sh
```

开发版的三个 n-gram 变量都可以不给，不给时那种语言不用 n-gram；没有粤语的那一份时，粤拼用原来的候选顺序，也不纠正打错的键。发布版缺粤语的那一份就不出包。

语音输入：加 `ZHIYI_VOICE=1`。它需要 `LAYA_ORT_DIR`，不需要推荐模型。

离线翻译和高级模型：先编译打过补丁的 `llama-server`。`apply_patch.py` 会改动源码目录，要用一份新解开的源码
（`<缓存>/downloads/llama.cpp-b11480.tar.gz`）：

```sh
python3 scripts/llama_server_pos/apply_patch.py <llama.cpp-b11480 目录>
scripts/llama_server_pos/build_macos.sh <llama.cpp-b11480 目录> <输出的 llama-server>
```

再带上四个变量构建应用，要么全给，要么全不给：

```sh
ZHIYI_LLAMA_SERVER=<输出的 llama-server> \
ZHIYI_LLAMA_DIR=<llama.cpp-b11480 目录> \
ZHIYI_GLOSSARY_DIR=<缓存>/glossary \
ZHIYI_GLOSSARY_MANIFEST=<缓存>/glossary/glossary.json \
mac/package/build_app.sh
```

繁體中文数据（繁體拼音、注音、粵拼和繁體码表）：运行过 `fetch_inputs.sh --only hant` 就会自动带上。来源放在别处时用
`ZHIYI_TABLE_SOURCES` 指定。开发版缺来源时不带繁體数据继续构建，设置里也就没有繁體、注音和粵拼；想让它停下就给
`ZHIYI_REQUIRE_HANT=1`。细节见 [mac/package/README.md](../../mac/package/README.md#繁体中文数据每个包都有)。

## 打包和安装

```sh
mac/package/make_pkg.sh [--app <应用>] [--version <版本>] [--out-dir <目录>] [--resign]
```

构建时用了 `LAYA_ORT_DIR`、`ZHIYI_LLAMA_DIR` 的，打包时也带上：脚本会拿应用里 ONNX Runtime 和 llama.cpp 的许可文件与来源比较。

开发时可以不打包，直接装到本机。这会改动系统目录，需要管理员密码：

```sh
sudo mac/package/dev_install.sh --dry-run     # 先看会做什么
sudo mac/package/dev_install.sh [--app <应用>]
```

装好后按[添加输入法](README.md#添加输入法)操作。

## 测试

```sh
mac/release/ci_tests.sh all        # 和 CI 相同；也可以只跑 core、swift、app、release-app、scripts 中的几项
mac/package/check_scripts.sh       # 只检查打包和安装脚本，用假的应用和临时目录，不改系统
```

各部分测什么见[构建与发布安装包](release.md#ci-测什么不测什么)。

## 签名

默认是临时签名，带 hardened runtime；没有 Developer ID 签名和公证，`.pkg` 也不签名。临时签名每次构建的身份都不同，
升级后麦克风授权会丢失。用 `SIGN_IDENTITY` 指定一张固定的证书可以避免。

## 分发前

分发自己构建的安装包，要同时满足各项许可证的要求。脚本把许可文件放进应用，安装器显示 GPL-3.0；对应源码的地址写在
`mac/package/product.env` 的 `SOURCE_URL`，分发修改版时要改成你自己的源码地址。包里有什么、各是什么许可、
分发者要做什么，见[许可证清单](licenses.md)。
