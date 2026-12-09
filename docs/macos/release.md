# 构建与发布安装包（macOS）

[返回 macOS 版说明](README.md)

安装包由仓库里的脚本构建：本机和 GitHub Actions 运行的是同一个脚本。这一页说明怎么发布、别人怎么构建同样内容的包、
怎么核对下载到的文件，以及哪些部分做不到逐字节复现。

公开发布的是 `mac/package/product.env` 里的 **release** 身份（知意，`ZhiyiIME`，
`io.github.dd1000001000.inputmethod.zhiyi`）；本机开发默认是 `dev` 身份。源码仓库是公开的
<https://github.com/dd1000001000/zhiyi_ime_mac>。应用用项目自己的**固定自签名证书**签名（不是 Apple 的
Developer ID，`.pkg` 不签名、不公证），应用内更新用一把**只给 macOS 更新用的密钥**验证。

两个 GitHub Actions 工作流**还没有在 GitHub 上运行过**。下文中关于 Actions、Release 和 attestation 的行为，
是按脚本和 GitHub 的说明写的。

## 相关文件

| 文件 | 作用 |
|---|---|
| `mac/release/inputs.pins` | ONNX Runtime、llama.cpp 源码、内置语言包和清单的地址、大小、SHA-256 |
| `scripts/fetch_model.py` | 推荐模型和词 n-gram 的地址与 SHA-256 |
| `mac/release/fetch_inputs.sh` | 下载并核对上面这些文件；对不上就失败，构建读的位置不留下没核对通过的内容 |
| `mac/release/build_release.sh` | 从源码到 `.pkg`、`SHA256SUMS` 和调试符号的整个过程 |
| `mac/release/make_signing_cert.sh` | 发布者手动运行一次：生成签名证书文件 |
| `mac/release/make_update_key.sh` | 发布者手动运行一次：生成更新清单的密钥对 |
| `mac/release/make_update_manifest.py` | 发布者每次手动运行：生成并签名 `latest-mac.json` |
| `mac/release/ci_keychain.sh` | 只在 GitHub 运行器上用：把 secret 里的证书放进临时钥匙串，用完删除（**不要在自己的机器上运行**） |
| `mac/release/check_signature.sh` | 核对应用里的代码都是指定证书签的（只读） |
| `mac/release/ci_tests.sh` | CI 运行的构建和测试 |
| `mac/release/test_release.sh` | 发布脚本和工作流自身的检查（不联网、不构建） |
| `.github/workflows/macos-ci.yml` | 推送和拉取请求时构建、测试 |
| `.github/workflows/macos-release.yml` | 构建并签名安装包、生成 build provenance attestation、建草稿 Release |

打包本身（应用的组成、签名、安装脚本）在 [mac/package/README.md](../../mac/package/README.md)。

## 安装包里的东西从哪里来

| 内容 | 来源 | 固定方式 |
|---|---|---|
| 程序 | 本仓库的源码 | Git 提交 |
| 词典 | 仓库 `data/` 里的压缩数据库，构建时由 `scripts/prepare_dictionary_bundle.py` 生成运行时文件 | Git 提交 |
| ONNX Runtime 1.24.4（`libonnxruntime.dylib`） | nuget.org 的 `Microsoft.ML.OnnxRuntime` | `inputs.pins` |
| `llama-server` | llama.cpp 标签 `b11480` 的源码加 `scripts/llama_server_pos` 的补丁，构建时现编 | 源码包在 `inputs.pins` |
| 中英、英中语言包和 `glossary.json` | github.com/dd1000001000/zhiyi_ime 的 Release `glossary` | `inputs.pins` |
| 推荐模型（4 个文件） | Hugging Face `zhiyi-ime/zhiyi-zhen-feather-E28M` 的固定提交 | `scripts/fetch_model.py` |
| 词 n-gram `zh.ngram` | github.com/dd1000001000/zhiyi_models 的 Release `ngram-zh-1017` | `scripts/fetch_model.py` |

翻译模型和语音模型**不在安装包里**，构建时也不下载，由用户在设置程序里下载。构建只取成品模型文件，
不需要模型的训练或转换脚本。各项许可见[许可证清单](licenses.md)。

## 自己构建同样内容的包

需要 Apple 芯片的 Mac、Xcode（发布用 27.2）、CMake、Python 3（工作流用 3.13），约 3 GB 磁盘空间。
下载量约 300 MB，完整构建通常要十几分钟或更久（随机器而定）。在要构建的提交或标签上运行：

```sh
git clone https://github.com/dd1000001000/zhiyi_ime_mac.git
cd zhiyi_ime_mac
git checkout mac-v<版本>
mac/release/build_release.sh --channel release
```

不加 `--channel` 时构建的是 `product.env` 的 `CHANNEL` 行（`dev`，开发版）。环境变量不能改渠道。
自己构建的包是临时签名的（没有项目的证书）：身份和正式发布的相同，装上去以后麦克风授权要重新给。

结果在 `build-mac/release/dist/`：

| 文件 | 内容 |
|---|---|
| `<产品名>-v<版本>.pkg` | 安装包 |
| `build-info.txt` | 提交、系统和工具版本、各输入文件的 SHA-256 |
| `SHA256SUMS` | 以上两个文件的 SHA-256 |

`dist/` 里是随 Release 发布的文件。调试符号另放在 `build-mac/release/symbols-dist/`，不随 Release 发布：

| 文件 | 内容 |
|---|---|
| `<产品名>-v<版本>-dSYMs.tar.gz` | 包内各程序的调试符号（dSYM）和 UUID 列表（见下） |
| `<产品名>-v<版本>-dSYMs.tar.gz.sha256` | 它的 SHA-256 |

`--work <目录>` 换输出位置，`--cache <目录>` 复用下载（每次仍然核对）。缓存目录里脚本只用 `downloads/`、`onnxruntime/`、
`glossary/` 三个子目录：只有它自己建的（里面有标记文件 `.zhiyi-fetch-inputs`）或空的才会改动或删除，否则停下并说明。
模型文件放在仓库的 `models/`，先下载到旁边的临时目录，核对通过才移进去；失败时那里原有而对不上的同名文件改名为
`<文件名>.unverified`。
产品名、源码地址和更新地址取自 `mac/package/product.env`。会改变包内容的环境变量会被脚本清掉。
`build-info.txt` 里的 `signing:` 一行写明是临时签名还是哪张证书（SHA-256），`updates:` 一行写明这个包是否查更新。

脚本依次：下载并核对；编译 `llama-server`（这一步在禁网沙盒里）；用 `mac/package/build_app.sh` 构建带推荐模型、
离线翻译和语音输入的应用（它自带签名、内容检查、菜单测试和 `--selftest`）；运行无界面按键检查、模型冒烟和翻译检查
（翻译检查用测试里的替身服务，**不运行真实翻译模型**；这两项被跳过时发布失败）；用 `make_pkg.sh` 打包并核对
展开后的应用与检查过的应用一致（`make_pkg.sh` 另外核对许可证和调试符号）；保存调试符号、生成校验和。脚本不安装任何东西。

**调试符号**：由打包脚本生成（见 mac/package/README.md 的“调试符号”）：本项目编译的程序有函数名和行号，
`llama-server` 和 ONNX Runtime 只有符号表。**dSYM 里有构建那台机器的源码路径**：工作流构建的是 GitHub 运行器上的
路径；自己机器上构建的会带本机的目录名（通常含用户名），不要直接公开。

## 发布一个版本

下面的命令都在仓库根目录运行。`<密钥目录>` 是你自己机器上、**仓库之外**的一个目录。脚本拒绝写进仓库，也不覆盖
已有文件；密码在提示符下输入，不出现在命令行里。这些脚本只用系统自带的 `openssl`，不碰钥匙串，不联网。

### 一、一次性准备（按顺序做）

1. **生成签名证书**（RSA，只能用于代码签名，有效期 20 年；密码至少 12 个字符）：

   ```sh
   mac/release/make_signing_cert.sh <密钥目录>
   ```

   得到 `zhiyi-mac-signing.p12`（私钥，保密）、`zhiyi-mac-signing.p12.base64`（同一内容的文本，保密）和
   `zhiyi-mac-signing.cer`（公开），并打印证书的 SHA-256。把 `.p12` 和密码**另存一份离线备份**：以后换证书，
   所有用户升级后都要重新给麦克风权限。

2. **生成更新密钥**（ECDSA P-256，和语言包、模型用的密钥不是同一把）：

   ```sh
   mac/release/make_update_key.sh <密钥目录>
   ```

   得到 `zhiyi-mac-update.key.pem`（加密的私钥）和 `zhiyi-mac-update.pub`。私钥只留在你自己的机器和离线备份里，
   **不进仓库，也不进 GitHub**。丢了它，已经装好的应用就再也收不到更新提示。

3. 把两条脚本打印出的值填进 `mac/package/product.env`（替换原有的空行），提交并推送到默认分支：

   ```
   release.UPDATE_PUBLIC_KEY=<make_update_key.sh 打印的值>
   release.SIGNING_CERT_SHA256=<make_signing_cert.sh 打印的值>
   ```

   - `UPDATE_PUBLIC_KEY` 空着：打出来的应用**没有应用内更新**，也不发任何更新请求。装了这种版本的用户以后只能
     手动下载安装新版，所以第一次发布前就填好。
   - `SIGNING_CERT_SHA256` 可以不填；填了以后，secret 里放错证书时工作流会停下。

4. **仓库设置**（网页上做）：
   - 仓库公开（私有仓库只有 GitHub Enterprise Cloud 能生成 attestation）；Settings → Actions 启用 Actions。
   - Settings → Environments → New environment，名字就叫 `release`。**要在第一次运行工作流之前建好**：
     不存在时 GitHub 会自动建一个没有任何保护的同名环境。
     - Required reviewers：加上你自己（只有你一个人时不要勾 Prevent self-review，否则没人能批准）。
     - Deployment branches and tags：选 Selected branches and tags，只加两条：分支 `<默认分支名>`、
       标签 `mac-v*`。
   - 建议另建一条 tag ruleset，限制谁能创建和移动 `mac-v*` 标签。
   - 手动运行要求工作流文件在默认分支上。
   - **不要开启 immutable releases**：下面的 `mac` Release 每次发布都要替换文件。

5. **放入两个 secret**（放在 environment `release` 里，不要放成仓库级 secret）。用
   [GitHub CLI](https://cli.github.com/)，第二条命令会提示你输入密码；也可以在网页上的环境设置里粘贴：

   ```sh
   gh secret set MACOS_SIGNING_P12_BASE64 --env release --repo dd1000001000/zhiyi_ime_mac \
     < <密钥目录>/zhiyi-mac-signing.p12.base64
   gh secret set MACOS_SIGNING_P12_PASSWORD --env release --repo dd1000001000/zhiyi_ime_mac
   rm <密钥目录>/zhiyi-mac-signing.p12.base64
   ```

### 二、预演

在 Actions 页面选 “macOS release” → Run workflow，分支选**默认分支**（选别的分支时构建作业不运行），然后在
运行页面批准 `release` 环境。它构建、签名、生成 attestation、上传产物，**不建 Release**。

- 看 “Prepare the signing certificate” 一步写的是 `signing with the release certificate`；下载产物，
  `build-info.txt` 里应是 `signing: certificate SHA-256 …`。
- 没放 secret 时预演照样能跑，但只做临时签名，运行页面有 “Not signed with the release certificate” 警告。
- 公开仓库的运行产物，登录 GitHub 的人都能下载；预演产物同样是用发布证书签的，也有这个仓库的 attestation，
  所以核对时要指定标签（见“核对下载到的文件”）。

**第一次预演要特别看**：运行器能否导入 `.p12`、`codesign` 能否用这张未被信任的自签名证书签名，以及整个带证书的
构建能否走完（`llama-server` 与编译结果的比对、各程序的签名和自检）。用真证书的完整构建还没有跑过，脚本检查里
只用替身模拟了证书签名的大小。

### 三、每次发布

1. 改 `VERSION`（第一次可以用现在的值），提交、推送到默认分支，等 macOS CI 通过（它也构建并检查 release 身份）。
2. 在要发布的提交上打标签并推送：

   ```sh
   git tag mac-v<版本>
   git push origin mac-v<版本>
   ```

   标签和 `VERSION` 对不上时工作流失败；没有两个 secret 时标签构建失败。预发布版可以加后缀，例如
   `mac-v1.2.3-beta.1`（草稿标为 prerelease；应用内版本号和安装包文件名仍只有数字部分）。
   `mac-v` 前缀用来和 Windows 版的 `v*` 标签区分。
3. 在 Actions 页面批准 `release` 环境。完成后会有一个**草稿** Release，里面是安装包、`build-info.txt`、
   `SHA256SUMS`。
4. 发布之前：
   - 下载三个文件，按“核对下载到的文件”核对校验和、attestation 和签名证书；
   - 在一台 Mac 上实际安装、添加输入法、打字、试语音和翻译（CI 做不了这些）。从上一个版本升级时，确认麦克风
     权限还在；
   - 这次换了依赖、模型或数据的版本时，核对随包的许可和署名仍然对得上，并更新[许可证清单](licenses.md)；
   - 需要长期保留调试符号就下载这次运行的产物 `zhiyi-macos-symbols`。它不在草稿里，30 天后过期；公开仓库的
     运行产物，登录 GitHub 的人可以下载（里面有 GitHub 运行器上的源码路径）。它没有 attestation，用旁边的
     `.sha256` 核对下载是否完整；
   - 补写发布说明。
5. 在 GitHub 上手动点 **Publish release**。工作流不会替你发布。

### 四、签名并发布更新清单（只在发布者自己的机器上做）

应用内更新的地址是 `https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/`。GitHub 上标签为 `T` 的
Release，它的文件在这个地址的 `T/` 下面：

| 应用请求的路径 | 放在哪个 Release |
|---|---|
| `mac/latest-mac.json`、`mac/latest-mac.json.sig` | 固定标签 `mac` 的 Release（一直是同一个，每次替换文件） |
| `mac-v<版本>/ZhiyiIME-v<版本>.pkg` | 版本 Release `mac-v<版本>` |

做完第三步（版本 Release **已经公开发布**）之后：

1. 下载**发布出去的那一个** `.pkg`（本机重新构建的包字节不同，不能用）：

   ```sh
   gh release download mac-v<版本> --repo dd1000001000/zhiyi_ime_mac --pattern '*.pkg' --dir <工作目录>
   ```

2. 写两份发布说明（UTF-8 纯文本，可省略），生成并签名清单（提示时输入更新私钥的密码）：

   ```sh
   /usr/bin/python3 -I mac/release/make_update_manifest.py \
     --pkg <工作目录>/ZhiyiIME-v<版本>.pkg \
     --key <密钥目录>/zhiyi-mac-update.key.pem \
     --out <工作目录>/manifest \
     --notes-zh <说明-中文.txt> --notes-en <说明-英文.txt>
   ```

   名称、地址和公钥取自 `product.env` 的 release 身份；私钥和那里的公钥不是一对时脚本拒绝签名。清单改动任何
   一个字节（包括换行）都要重新生成。**预发布版不要生成清单**。
3. 上传。第一次建立 `mac` Release：

   ```sh
   gh release create mac <工作目录>/manifest/latest-mac.json <工作目录>/manifest/latest-mac.json.sig \
     --repo dd1000001000/zhiyi_ime_mac --title "macOS update manifest" \
     --notes "The signed manifest that the macOS app's update check reads." --latest=false
   ```

   以后每次替换：

   ```sh
   gh release upload mac <工作目录>/manifest/latest-mac.json <工作目录>/manifest/latest-mac.json.sig \
     --repo dd1000001000/zhiyi_ime_mac --clobber
   ```

   替换两个文件之间的几秒钟里，正在检查更新的应用可能说清单无效，再查一次即可。
4. 在装着上一版的 Mac 上打开设置 → 更新 → 检查更新，应看到新版本；“立即更新”下载后打开系统的安装器。

要撤回一个版本：把上一版的清单重新签名上传（应用只提示比自己新的版本，已经升级的不会降级）。

### 五、把安装包上传到 ModelScope（手动）

安装包同时放在魔搭社区的 [知意输入法离线包](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files)
（仓库 `dd1000001000/zhiyi_packages`）的 `installers/mac/` 下。仓库里的工作流和脚本都不做这一步，由发布者在 GitHub
Release **发布之后**手动做：

1. 用第四步从 Release 下载的**那一个** `.pkg`（不要用本机重新构建的包）。
2. 用 `modelscope` 客户端自己的登录方式登录（访问令牌只交给客户端，不写进仓库、脚本或 GitHub secret）。
3. 上传（写法按 `modelscope` 1.40 的 `modelscope upload --help`，其他版本以帮助为准）：

   ```sh
   modelscope upload dd1000001000/zhiyi_packages ZhiyiIME-v<版本>.pkg installers/mac/ZhiyiIME-v<版本>.pkg
   ```

4. 从 ModelScope 页面把它下载回来，`shasum -a 256` 的结果应和 Release 的 `SHA256SUMS` 里那一行相同。

应用内更新只从 GitHub Release 下载，不从 ModelScope 下载。

### 工作流里的密钥和权限

- 三个作业权限分开：`build` 只读源码；`attest` 有 `id-token: write` 和 `attestations: write`；`draft-release`
  有 `contents: write`。从不为拉取请求执行，用到的 Actions 都固定到完整的提交号。
- 只有 `build` 作业使用 environment `release`，只在 `mac-v*` 标签推送和默认分支上的手动运行时执行；两个 secret
  只交给 “Prepare the signing certificate” 这一步。证书导入运行器上 `$RUNNER_TEMP` 里的临时钥匙串，构建一结束
  （失败也一样）就删除；证书和密码不打印，也不进任何产物。
- 签名后核对应用里每个程序的签名证书；`draft-release` 拒绝临时签名的包。
- 仍要注意：同一个作业里构建时运行的所有代码（包括下载后编译的 llama.cpp 和依赖）在钥匙串存在期间都能请求用
  这张证书签名。批准运行前看清要构建的提交。

## 核对下载到的文件

从 ModelScope 的 `installers/mac/` 下载的安装包用同样的办法核对，`SHA256SUMS` 取自对应版本的 GitHub Release。

校验和（在下载目录里；只下载了一部分文件时加 `--ignore-missing`）：

```sh
shasum -a 256 -c SHA256SUMS
```

build provenance（需要较新的 [GitHub CLI](https://cli.github.com/)）：

```sh
gh attestation verify <文件> --repo dd1000001000/zhiyi_ime_mac \
  --signer-workflow dd1000001000/zhiyi_ime_mac/.github/workflows/macos-release.yml \
  --source-ref refs/tags/mac-v<版本>
```

Release 里的三个文件（安装包、`build-info.txt`、`SHA256SUMS`）都有 attestation。不带 `--signer-workflow` 和
`--source-ref` 时，手动预演构建出来的文件同样能通过核对。

应用的签名证书（`<证书 SHA-256>` 在 `product.env` 的 `release.SIGNING_CERT_SHA256` 和 `build-info.txt` 里；
`<新目录>` 必须还不存在）：

```sh
pkgutil --expand-full ZhiyiIME-v<版本>.pkg <新目录>
mac/release/check_signature.sh <新目录>/component.pkg/Payload/ZhiyiIME.app <证书 SHA-256>
```

`SHA256SUMS` 和安装包放在同一个地方，只能发现下载损坏；attestation 说明这个文件是由该仓库的这个工作流在那个
提交上构建出来的。它**不**说明源码或依赖没有问题，也不等于 Apple 的签名或公证：macOS 仍然会拦住这个安装包，
放行步骤见 [macOS 版说明](README.md#安装)。

## 哪些部分不能逐字节复现

同一提交在两台机器、或两次构建，得到的文件**校验和不同**。能对上的是输入文件（固定了 SHA-256）和构建步骤。

- `.pkg` 和符号包里记录了打包时间和文件时间。
- 应用里的版本号 `CFBundleVersion` 是提交总数；浅克隆或没有 Git 历史的源码包得到另一个数。
- 编译结果取决于 Xcode、SDK、CMake、Python 和系统版本。GitHub 的运行器镜像每月更新，工作流只固定了
  Xcode 27.2 和 Python 3.13。Swift 和链接器的输出也不保证两次相同。
- 签名随二进制内容变化；别人没有项目的证书私钥。
- `build-info.txt` 记录了构建机器的系统版本。

会让构建**停下**（而不是悄悄换内容）的外部变化：

- GitHub 不保证按标签自动生成的源码包永远逐字节相同；
- Release `glossary` 是原地替换的，语言包一更新，旧的固定值就对不上；
- 任何下载地址失效。

### 更新固定的版本

改 `inputs.pins`（模型和 n-gram 改 `scripts/fetch_model.py`）：自己下载新文件，确认来源（语言包要确认清单是本项目
发布并签名的那一份），记下 `shasum -a 256` 和字节数。换语言包版本时同时改 `fetch_inputs.sh` 和 `inputs.pins`
里的文件名；换 llama.cpp 版本时还要改补丁、`build_release.sh` 里的目录名，并重新检查第三方许可
（`mac/package/translation_files.py`）。

## 在自己的机器上用证书签名

发布用工作流。要在自己的机器上用钥匙串里的某张代码签名证书构建（例如开发时让麦克风授权在重新构建后保留）：

```sh
SIGN_IDENTITY="<证书名>" mac/release/build_release.sh [--channel release]
```

这样构建的包不是工作流构建的那一个，没有 attestation。设置了 `ZHIYI_EXPECTED_CERT_SHA256` 时，脚本还核对包里
的代码是这张证书签的。Developer ID 签名和公证还需要开启 hardened runtime 等改动，见 mac/package/README.md 的
“hardened runtime” 一节，目前没有做。

## CI 测什么、不测什么

`mac/release/ci_tests.sh all` 在本机可以原样运行。它包括：带三项功能编译的 C++ 库和 ctest、语音按键检查、
Swift 的适配层 / 场景 / 候选窗口 / 快照 / 设置测试、不带可选部分的应用和它的按键检查（开发版和 release 身份各一次，
release 身份还核对应用和安装包里的标识、更新地址和公钥）、打包脚本和发布脚本的检查。CI 不使用任何 secret，
应用是临时签名的。

各部分合计要几十分钟（随机器而定），其中打包脚本的检查约占一半。**在 GitHub 运行器上还没有跑过**，
第一次运行可能暴露只在虚拟机上出现的问题（例如候选窗口快照的像素哈希、超时）。

不包括：需要真实模型的测试（跳过并说明）、需要私有测试数据或录音的测试（同样跳过）、设置程序的窗口自检和弹窗测试、不公开目录里的测试、sanitizer 构建、
真实安装和任何需要人操作的事情。候选窗口快照只在系统版本和记录过的哈希一致时比对像素哈希，否则只做像素断言。
