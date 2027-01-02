# 构建与发布安装包（macOS）

[返回 macOS 版说明](README.md)

安装包由仓库里的脚本构建，本机和 GitHub Actions 运行同一个脚本。这一页写怎么核对下载到的文件、怎么自己构建同样内容的包、
维护者怎么发布，以及哪些部分做不到逐字节复现。只想从源码构建的，先看[从源码构建](build.md)。

公开发布的是 `mac/package/product.env` 里的 **release** 身份（知意，`ZhiyiIME`，
`io.github.dd1000001000.inputmethod.zhiyi`）。应用用项目自己的**固定自签名证书**签名，不是 Apple 的 Developer ID；
`.pkg` 不签名，也不公证。应用内更新用一把**只给 macOS 更新用的密钥**验证。

- [核对下载到的文件](#核对下载到的文件)
- [自己构建同样内容的包](#自己构建同样内容的包)
- [发布一个版本](#发布一个版本)（维护者）
- [一次性准备](#一次性准备)（维护者，已经做过；换密钥或另建发布渠道时再看）
- [哪些部分不能逐字节复现](#哪些部分不能逐字节复现)
- [CI 测什么、不测什么](#ci-测什么不测什么)

## 相关文件

| 文件 | 作用 |
|---|---|
| `mac/release/inputs.pins` | ONNX Runtime、llama.cpp 源码、语言包和清单、繁體码表来源的地址、大小、SHA-256 |
| `scripts/fetch_model.py` | 推荐模型和三个词 n-gram 的地址与 SHA-256 |
| `mac/release/fetch_inputs.sh` | 下载并核对上面这些文件，对不上就失败 |
| `mac/release/build_release.sh` | 从源码到 `.pkg`、`SHA256SUMS` 和调试符号的整个过程 |
| `mac/release/check_signature.sh` | 核对应用里的代码都是指定证书签的（只读） |
| `mac/release/make_update_manifest.py` | 生成、签名和核对更新清单 `latest-mac.json` |
| `mac/release/ci_tests.sh` | CI 运行的构建和测试 |
| `mac/release/test_release.sh` | 发布脚本和工作流自身的检查，不联网、不构建 |
| `mac/release/make_signing_cert.sh`、`make_update_key.sh` | 生成签名证书、更新密钥，发布者各运行一次 |
| `mac/release/ci_keychain.sh`、`ci_sign_manifest.sh` | 只在 GitHub 运行器上用：导入证书、签名清单。**不要在自己的机器上运行** |
| `.github/workflows/macos-ci.yml` | 推送和拉取请求时构建、测试 |
| `.github/workflows/macos-release.yml` | 构建并签名安装包、生成 attestation、建草稿 Release；草稿发布并批准后，签名并上传更新清单 |

打包本身（应用的组成、签名、安装脚本）见 [mac/package/README.md](../../mac/package/README.md)。

## 核对下载到的文件

从 ModelScope 的 `installers/mac/` 下载的安装包用同样的办法核对，`SHA256SUMS` 取自对应版本的 GitHub Release。

**校验和**，在下载目录里运行；只下载了一部分文件时加 `--ignore-missing`：

```sh
shasum -a 256 -c SHA256SUMS
```

**构建来源**（build provenance attestation，需要较新的 [GitHub CLI](https://cli.github.com/)）：

```sh
gh attestation verify <文件> --repo dd1000001000/zhiyi_ime_mac \
  --signer-workflow dd1000001000/zhiyi_ime_mac/.github/workflows/macos-release.yml \
  --source-ref refs/tags/mac-v<版本>
```

Release 里的安装包、`build-info.txt`、`SHA256SUMS` 都有 attestation。后两个参数不要省：手动预演构建出来的文件也有这个
仓库的 attestation，不指定标签就分不出来。

**应用的签名证书**。证书的 SHA-256 在 `product.env` 的 `release.SIGNING_CERT_SHA256` 和 `build-info.txt` 里；
`<新目录>` 必须还不存在：

```sh
pkgutil --expand-full ZhiyiIME-v<版本>.pkg <新目录>
mac/release/check_signature.sh <新目录>/component.pkg/Payload/ZhiyiIME.app <证书 SHA-256>
```

它们各能说明什么：

- `SHA256SUMS` 和安装包放在同一个地方，只能发现下载损坏。
- attestation 说明文件是由这个仓库的这个工作流、在那个提交上构建出来的。它**不**说明源码或依赖没有问题。
- 两者都不等于 Apple 的签名或公证：macOS 仍然会拦住这个安装包，放行步骤见 [macOS 版说明](README.md#安装)。

## 安装包里的东西从哪里来

| 内容 | 来源 | 固定方式 |
|---|---|---|
| 程序 | 本仓库的源码 | Git 提交 |
| 简体和繁體词典、注音字调、粵拼词库、`data/opencc/` 转换表 | 仓库 `data/`，构建时生成运行时文件 | Git 提交 |
| 倉頡五代、倉頡三代、速成、行列 30 | rime-cangjie、ibus-table-chinese、rime-array 固定提交里的 8 个源文件，构建时编译 | `inputs.pins` |
| ONNX Runtime 1.24.4 | nuget.org 的 `Microsoft.ML.OnnxRuntime` | `inputs.pins` |
| `llama-server` | llama.cpp 标签 `b11480` 的源码加 `scripts/llama_server_pos` 的补丁，构建时现编 | `inputs.pins` |
| 中英、英中语言包和 `glossary.json` | github.com/dd1000001000/zhiyi_ime 的 Release `glossary` | `inputs.pins` |
| 推荐模型（4 个文件） | Hugging Face `zhiyi-ime/zhiyi-zhen-feather-E25M` 的固定提交 | `scripts/fetch_model.py` |
| 词 n-gram `zh.ngram`、`zh-Hant.ngram`、`zh-yue.ngram` | github.com/dd1000001000/zhiyi_models 的 Release `ngram-zh-1017`、`ngram-ml-1024`、`ngram-yue-1229` | `scripts/fetch_model.py` |

翻译模型和语音模型**不在安装包里**，由用户在设置程序里下载。构建只取成品模型文件，不需要模型的训练或转换脚本。
各项许可见[许可证清单](licenses.md)。

## 自己构建同样内容的包

需要 Apple 芯片的 Mac、Xcode（发布用 27.2）、CMake、Python 3（工作流用 3.13），约 3 GB 磁盘空间，下载约 300 MB：

```sh
git clone https://github.com/dd1000001000/zhiyi_ime_mac.git
cd zhiyi_ime_mac
git checkout mac-v<版本>
mac/release/build_release.sh --channel release
```

不加 `--channel` 构建的是开发版。自己构建的包是临时签名的，标识和正式发布的相同，装上以后要重新给麦克风权限。

结果在 `build-mac/release/`：

| 文件 | 内容 |
|---|---|
| `dist/<产品名>-v<版本>.pkg` | 安装包 |
| `dist/build-info.txt` | 提交、系统和工具版本、签名、更新地址、各输入文件的 SHA-256 |
| `dist/SHA256SUMS` | 以上两个文件的 SHA-256 |
| `symbols-dist/<产品名>-v<版本>-dSYMs.tar.gz`（和 `.sha256`） | 调试符号，不随 Release 发布 |

**不要直接公开自己机器上构建的调试符号**：里面有本机的源码路径，通常含用户名。

选项和行为：

- `--work <目录>` 换输出位置；`--cache <目录>` 复用下载，每次仍然核对。
- 会改变包内容的环境变量都会被清掉，保留的只有 `ZHIYI_JOBS`、`ZHIYI_BUILD_NUMBER`、`PYTHON`、`DEVELOPER_DIR`、
  `SIGN_IDENTITY` 和 `ZHIYI_EXPECTED_CERT_SHA256`。
- 缓存目录里只改动它自己建的（有标记文件 `.zhiyi-fetch-inputs`）或空的子目录，否则停下并说明。
- `models/` 里原有而核对不上的同名文件，在下载失败时改名为 `<文件名>.unverified`，构建不会读它。

步骤：下载并核对 → 在禁网沙盒里编译 `llama-server` → `build_app.sh` 构建应用（自带签名、内容检查、菜单测试和
`--selftest`）→ 无界面按键检查、模型冒烟和翻译检查 → `make_pkg.sh` 打包，并核对包里的应用与检查过的一致 → 调试符号和
校验和。翻译检查用测试里的替身服务，**不运行真实翻译模型**。脚本不安装任何东西。

### 用自己的证书签名

开发时想让麦克风授权在重新构建后保留，可以用钥匙串里的某张代码签名证书：

```sh
SIGN_IDENTITY="<证书名>" mac/release/build_release.sh [--channel release]
```

再设 `ZHIYI_EXPECTED_CERT_SHA256` 时，脚本还会核对包里的代码都是这张证书签的。

## 发布一个版本

1. 改 `VERSION`（格式 `x.y.z`），写好 `docs/release-notes/<版本>.zh-CN.md` 和 `.en-US.md`，提交并推送到默认分支，等 macOS CI 通过。
   设置程序“更新”页显示的说明取自这两个文件。
2. 在要发布的提交上打标签并推送：

   ```sh
   git tag mac-v<版本>
   git push origin mac-v<版本>
   ```

   标签和 `VERSION` 对不上、或没有签名证书的 secret，工作流都会失败。`mac-v` 前缀用来和 Windows 版的 `v*` 标签区分。
3. 在 Actions 页面批准 `release` 环境。完成后有一个**草稿** Release，里面是安装包、`build-info.txt`、`SHA256SUMS`。
   运行随后停在 “Sign the update manifest”，等 `update-signing` 的批准，**先不要批准**。批准请求 30 天后过期。
4. 发布草稿之前：
   - 下载三个文件，按[核对下载到的文件](#核对下载到的文件)核对；
   - 在一台 Mac 上从上一版升级安装，打字，试语音和翻译，确认麦克风权限还在。CI 做不了这些；
   - 换了依赖、模型或数据的版本时，核对随包的许可和署名，更新[许可证清单](licenses.md)；
   - 把发布说明的正文贴到草稿说明的前面：工作流写的草稿只有核对下载的内容；
   - 要长期保留调试符号，就下载这次运行的产物 `zhiyi-macos-symbols`，30 天后过期。它没有 attestation。
5. 在 GitHub 上手动点 **Publish release**。
6. 回到那次运行，批准 `update-signing` 环境。工作流签名并上传更新清单（见下一节）。
7. 在装着上一版的 Mac 上打开设置 → 更新 → 检查更新，应看到新版本。
8. 把安装包[上传到 ModelScope](#上传到-modelscope)。

**预发布版**：标签加后缀，例如 `mac-v1.2.3-beta.1`。草稿标为 prerelease，不签更新清单，应用不会提示它；应用内版本号和
安装包文件名仍只有数字部分。

**重新打同一个标签**：只在 Release 还是草稿、清单还没签出时这样做，否则改用新版本号。先在旧运行上 **Reject** 还在等待的
`update-signing` 批准（或取消旧运行），再删草稿和标签重新推送；不然新运行会一直排队。

### 更新清单

应用内更新的地址是 `https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/`，标签为 `T` 的 Release 的文件在
它的 `T/` 下面：

| 应用请求的路径 | 放在哪个 Release |
|---|---|
| `mac/latest-mac.json`、`mac/latest-mac.json.sig` | 固定标签 `mac` 的 Release，每次替换文件 |
| `mac-v<版本>/ZhiyiIME-v<版本>.pkg` | 版本 Release |

批准 `update-signing` 后，工作流依次：

- 用这次构建的 `.pkg` 和两份发布说明生成清单并签名；
- 用包内应用的公钥核对签名，对不上就失败，什么都不上传；
- 确认版本 Release 已经公开发布，里面的安装包和这次构建的逐字节相同；
- 把两个文件传到 `mac` Release，再下载回来比对。那里已经是更新的版本时拒绝替换。

草稿还没发布就批准了，作业会失败；发布后点 “Re-run failed jobs” 并重新批准即可，上传中途失败时也一样。替换文件的几秒钟里，
正在检查更新的应用可能说清单无效，再查一次即可。

### 手动签名（工作流用不了，或撤回一个版本时）

撤回就是把上一版的清单重新签名上传。工作流拒绝用旧版本替换新版本，所以只能手动做。应用只提示比自己新的版本，已经升级的
不会降级。撤回前先在那个版本的运行上 **Reject** 还在等待的 `update-signing` 批准，以后也不要重跑它的作业，否则它会把撤回的
版本重新公布。

`<密钥目录>` 是你自己机器上、仓库之外的目录。

1. 下载**发布出去的那一个** `.pkg`（本机重新构建的字节不同，不能用）：

   ```sh
   gh release download mac-v<版本> --repo dd1000001000/zhiyi_ime_mac --pattern '*.pkg' --dir <工作目录>
   ```

2. 生成并签名清单，按提示输入更新私钥的密码。发布说明是 UTF-8 纯文本，可以省略：

   ```sh
   /usr/bin/python3 -I mac/release/make_update_manifest.py \
     --pkg <工作目录>/ZhiyiIME-v<版本>.pkg \
     --key <密钥目录>/zhiyi-mac-update.key.pem \
     --out <工作目录>/manifest \
     --notes-zh docs/release-notes/<版本>.zh-CN.md --notes-en docs/release-notes/<版本>.en-US.md
   ```

   私钥和 `product.env` 里的公钥不是一对时脚本拒绝签名。清单改动任何一个字节都要重新生成。不要给预发布版生成清单。

3. 上传。`mac` Release 不存在时改用 `gh release create mac <两个文件> … --latest=false`：

   ```sh
   gh release upload mac <工作目录>/manifest/latest-mac.json <工作目录>/manifest/latest-mac.json.sig \
     --repo dd1000001000/zhiyi_ime_mac --clobber
   ```

### 上传到 ModelScope

安装包同时放在魔搭社区的[知意输入法离线包](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files)的
`installers/mac/` 下。由发布者在 GitHub Release **发布之后**手动做，工作流和脚本都不做这一步：

1. 用从 Release 下载的那一个 `.pkg`，不要用本机重新构建的。
2. 用 `modelscope` 客户端自己的方式登录。访问令牌只交给客户端，不写进仓库、脚本或 GitHub secret。
3. 上传（按 `modelscope` 1.40 的写法，其他版本以 `modelscope upload --help` 为准）：

   ```sh
   modelscope upload dd1000001000/zhiyi_packages ZhiyiIME-v<版本>.pkg installers/mac/ZhiyiIME-v<版本>.pkg
   ```

4. 再从 ModelScope 下载回来，`shasum -a 256` 的结果应和 Release 的 `SHA256SUMS` 相同。

应用内更新只从 GitHub Release 下载。语言包、翻译模型、语音模型和说话人模型和 Windows 版共用同一批文件，发布 Mac 版时不用上传。

### 高级模型的清单

高级模型有两份 Mac 版自己的清单，和 Windows 的 `advanced.json`、`advanced-1.7b.json` 放在 Windows 仓库的同一个 Release（标签 `advanced`），每份各自升版本：

| 清单 | 模型 | 镜像里文件的位置 | 离线包 |
|---|---|---|---|
| `advanced-mac.json` | 0.5B | `releases/advanced-mac/v<version>/` | `zhiyi-offline-advanced-mac-v<version>.zip` |
| `advanced-mac-1.7b.json` | 1.7B | `releases/advanced-mac-1.7b/v<version>/` | `zhiyi-offline-advanced-mac-1.7b-v<version>.zip` |

格式同 Windows 的清单，但没有 `runtime`（`llama-server` 在应用里），`min_app` 是第一个能用它的 Mac 版。只有模型变了才要重做：

1. `version` 加一。文件内容变了就要换文件名：同一个 Release 里的旧文件不能覆盖，另一边的清单可能还在用。
2. 用签名语言包和模型的那把私钥（不是上面的 Mac 更新私钥）签出 `<清单>.sig`，Windows 仓库的 `scripts/update_signing.py sign <清单>` 就是做这个的。
3. 上传清单、`.sig` 和新文件。ModelScope 镜像里，清单和 `.sig` 放 `releases/advanced/`，清单列出的文件放上表的位置。
4. 离线包是清单、`.sig` 和清单列出的全部文件，不带目录。
5. 发布使用新清单的 Mac 版之前，用设置里的“检查更新”和下载各试一次。

`min_app` 提高后，更早的 Mac 版就不能再下载这个模型（已经装好的不受影响），所以新清单和需要它的 Mac 版一起发布。

## 一次性准备

已经装好的应用只信任现在这把更新公钥，签名证书也关系到用户的麦克风权限。**没有必要不要重做这一节。**

- 丢了更新私钥：已经装好的应用再也收不到更新提示，所有用户都要手动下载一次新版。
- 换了签名证书：所有用户升级后都要重新给麦克风权限。

两把密钥和它们的密码都要另存一份离线备份。

### 1. 生成证书和密钥

脚本只用系统自带的 `openssl`，不碰钥匙串，不联网；拒绝写进仓库，也不覆盖已有文件。密码在提示符下输入，至少 12 个字符。

```sh
mac/release/make_signing_cert.sh <密钥目录>    # RSA 自签名证书，只能签代码，有效期 20 年
mac/release/make_update_key.sh <密钥目录>      # ECDSA P-256 密钥对，和语言包、模型用的不是同一把
```

| 文件 | |
|---|---|
| `zhiyi-mac-signing.p12`、`zhiyi-mac-signing.p12.base64` | 证书和私钥，**保密** |
| `zhiyi-mac-signing.cer` | 证书，公开 |
| `zhiyi-mac-update.key.pem` | 加密的更新私钥，**保密** |
| `zhiyi-mac-update.pub` | 更新公钥，公开 |

把脚本打印的两个值填进 `mac/package/product.env`，提交并推送：

```
release.UPDATE_PUBLIC_KEY=<make_update_key.sh 打印的值>
release.SIGNING_CERT_SHA256=<make_signing_cert.sh 打印的值>
```

`UPDATE_PUBLIC_KEY` 空着时，打出来的应用没有应用内更新，装了它的用户以后只能手动升级。`SIGNING_CERT_SHA256` 可以不填；
填了以后，secret 里放错证书时工作流会停下。

放进 GitHub 之前，先在本机确认私钥和密码对得上。拿任意一个名为 `ZhiyiIME-v<x.y.z>.pkg` 的文件签名再核对，试完删掉结果：

```sh
/usr/bin/python3 -I mac/release/make_update_manifest.py --pkg <工作目录>/ZhiyiIME-v<x.y.z>.pkg \
  --key <密钥目录>/zhiyi-mac-update.key.pem --out <工作目录>/manifest
/usr/bin/python3 -I mac/release/make_update_manifest.py --verify <工作目录>/manifest \
  --public-key "$(ZHIYI_CHANNEL=release mac/package/product_env.sh get UPDATE_PUBLIC_KEY)"
```

### 2. 仓库设置

- 仓库要公开（私有仓库只有 GitHub Enterprise Cloud 能生成 attestation），并启用 Actions。
- Settings → Environments 建两个环境。**要在第一次运行工作流之前建好**：不存在时 GitHub 会自动建一个没有任何保护的同名环境。

  | 环境 | Required reviewers | Deployment branches and tags（选 Selected） |
  |---|---|---|
  | `release` | 你自己 | 默认分支，标签 `mac-v*` |
  | `update-signing` | 你自己 | **只有**标签 `mac-v*`，不加任何分支 |

  只有你一个人时不要勾 Prevent self-review，否则没人能批准。
- 建一条 tag ruleset，限制谁能创建和移动 `mac-v*` 标签。
- **不要开启 immutable releases**：`mac` Release 每次发布都要替换文件。

### 3. 放入 secret

放在环境里，不要放成仓库级 secret。用 [GitHub CLI](https://cli.github.com/)，密码那两条会提示输入：

```sh
gh secret set MACOS_SIGNING_P12_BASE64 --env release --repo dd1000001000/zhiyi_ime_mac \
  < <密钥目录>/zhiyi-mac-signing.p12.base64
gh secret set MACOS_SIGNING_P12_PASSWORD --env release --repo dd1000001000/zhiyi_ime_mac
rm <密钥目录>/zhiyi-mac-signing.p12.base64

gh secret set MACOS_UPDATE_KEY_PEM --env update-signing --repo dd1000001000/zhiyi_ime_mac \
  < <密钥目录>/zhiyi-mac-update.key.pem
gh secret set MACOS_UPDATE_KEY_PASSPHRASE --env update-signing --repo dd1000001000/zhiyi_ime_mac
```

`MACOS_UPDATE_KEY_PEM` 是私钥文件的原文，不要再做 base64。

### 4. 预演

在 Actions 页面选 “macOS release” → Run workflow，分支选**默认分支**，然后批准 `release` 环境。它构建、签名、生成
attestation、上传产物，不建 Release，也不签更新清单。

- 产物里的 `build-info.txt` 应写着 `signing: certificate SHA-256 …`。没放 secret 时预演照样能跑，但只做临时签名，并给出警告。
- 公开仓库的运行产物，登录 GitHub 的人都能下载。
- 清单签名怎么试：推送版本标签，草稿建好后**先不发布**就批准 `update-signing`。签名那一步成功，说明 secret、密码和应用内的公钥
  对得上；下一步因为 Release 还没发布而**故意失败**，什么都不上传。之后照常发布并重跑，或者删掉草稿和标签。
- 只检查脚本逻辑、不用真密钥：`mac/release/test_release.sh`。

### 工作流里的密钥和权限

- 每个作业只有自己需要的权限，从不为拉取请求执行，用到的 Actions 都固定到完整的提交号。
- `release` 环境只给 `build` 作业，两个 secret 只交给准备证书那一步。证书导入运行器上的临时钥匙串，构建一结束（失败也一样）就删除。
- `update-signing` 环境只给 `sign-manifest` 作业，只在本仓库的 `mac-v<x.y.z>` 标签推送时执行。私钥写进单独的临时目录，
  脚本结束就删除。上传清单的作业没有任何 secret。
- 证书、私钥和密码不打印、不作为命令行参数，也不进任何产物。
- 建草稿的作业拒绝临时签名的包。

仍要注意：

- 标签推送运行的是**那个提交里的**工作流和脚本。能推送 `mac-v*` 标签、又得到你批准的改动，就能用到更新私钥。
- 构建时运行的所有代码（包括下载后编译的 llama.cpp）在钥匙串存在期间都能请求用这张证书签名。

所以批准之前要看清这次运行的标签和提交。

## 哪些部分不能逐字节复现

同一提交在两台机器、或两次构建，得到的安装包**校验和不同**。能对上的是输入文件和构建步骤。原因：

- `.pkg` 和符号包里有打包时间和文件时间；`build-info.txt` 里有构建机器的系统版本。
- `CFBundleVersion` 是提交总数，浅克隆或没有 Git 历史的源码包得到另一个数。
- 编译结果取决于 Xcode、SDK、CMake、Python 和系统版本。工作流只固定了 Xcode 27.2 和 Python 3.13，运行器镜像会更新；
  Swift 和链接器的输出也不保证两次相同。
- 别人没有项目的证书私钥。

外部变化会让构建**停下**，不会悄悄换内容：GitHub 自动生成的源码包字节变了；Release `glossary` 里的语言包更新了（它是原地替换的）；
任何下载地址失效。

### 更新固定的版本

改 `inputs.pins`，模型和 n-gram 改 `scripts/fetch_model.py`。自己下载新文件，确认来源，记下 `shasum -a 256` 和字节数。

- 语言包：确认清单是本项目发布并签名的那一份，同时改 `fetch_inputs.sh` 里的文件名。
- llama.cpp：还要改补丁和 `build_release.sh` 里的目录名，并重新检查第三方许可（`mac/package/translation_files.py`）。

## CI 测什么、不测什么

`mac/release/ci_tests.sh all` 在本机可以原样运行，也可以只给其中几项。CI 把五项分到五台运行器上同时跑：

| 部分 | 内容 |
|---|---|
| `core` | 带推荐模型、翻译和语音编译的 C++ 库和 ctest、语音按键检查、桥接头文件检查 |
| `swift` | 输入法适配层、场景、候选窗口、快照、设置程序的测试 |
| `app` | 开发版应用（不带可选部分和繁體数据）、按键检查、打包 |
| `release-app` | 发布版应用（不带可选部分，带繁體数据）、按键检查、打包，并核对名称、标识、更新地址和公钥 |
| `scripts` | 打包、发布、按键检查、`zhiyi-try`、`zhiyi-livekeys` 和 `llama-server` 构建脚本自身的检查 |

依次跑完约 1 小时 50 分钟；分开跑约 55 分钟（在 GitHub 的运行器上测得），由 `scripts` 决定。CI 不使用任何 secret，应用是临时签名的。

不包括：

- 需要真实模型、不公开的测试数据或录音的测试：跳过并说明；
- 设置程序的窗口自检和弹窗测试；
- sanitizer 构建；
- 真实安装，以及任何要人操作的事情。

候选窗口快照只在系统版本和记录过的哈希一致时比对像素哈希，否则只做像素断言。

本机跑的注意事项：输出在 `build-mac/ci`（用 `ZHIYI_CI_WORK` 改），需要联网下载 ONNX Runtime 和繁體码表来源。终端的语言环境要是 UTF-8
（`LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8`）。
