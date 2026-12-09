# llama-server 词性补丁

离线翻译模型从第 4 版 1026 起带一个**词性头**：读翻译模型第 6、8、10、12、14 层在候选最后一个 token 上的隐藏状态，
判断候选在上文里的词性（Universal Dependencies 的 17 个词性，加 CLF 量词、ONOM 拟声词、NONE 短语或句子）。
官方 llama-server 拿不到中间层，这里的补丁让它在翻译的同时算出词性，输入法显示在译文前（如 `adv./adj. fast`，
见 [docs/learning-mode.md](../../docs/learning-mode.md)）。

补丁基于 llama.cpp **b11480**，许可同 llama.cpp（MIT）。

## 做了什么

- 词性头作为元数据存在模型 GGUF 里（`zhiyi.pos_head.layers`、`tags`、`mean`、`std`、`fc1.weight`、`fc1.bias`、
  `fc2.weight`、`fc2.bias`），约 10 MB；不认识这些键的 llama.cpp 照常加载、照常翻译。
- 加载到词性头时，服务端用 eval callback 读 `l_out-5/7/9/11/13` 里各条序列最后一个提示词 token 的那一行
  （`server-pos.h`、`server-pos.cpp`）。为了让回调里的行号就是批次里的位置，改用统一 KV 缓存
  （`kv_unified`，按原顺序切分）并让 `n_ubatch = n_batch`。
- `/completion` 请求带 `"pos": true` 时，结果多出 `pos`、`pos_prob`（最可能的词性和概率）和 `pos_top`
  （概率至少 1% 的最多 5 个，`[{"tag": "ADV", "prob": 0.58}, ...]`）。不带时和原来一样。
- 代价：每次解码要从显卡读回五层，RTX 5070 Ti 上一页（10 条）多约 20 ms。
- **共享前缀**（知意输入法 1.6.5 起）：`/completion` 一次传多个提示（`"prompt": [...]`）并带 `"shared_prefix": true`
  时，这些提示共同的开头（一页候选共用的指令和上文）只算一次，再复制给其余各条，它们只算自己的部分；用的是 b11480
  给 `/decision` 分组的现成机制。输入法只在 CPU 上、上文刚变的那一页这样问（Ryzen 5 9600X 4 线程，一页 7 条：
  272 → 202 ms）；上文不变时服务端本来就把请求分给存着这段开头的槽位，显卡上多出的一轮反而更慢。不带这个参数时和原来一样。

- **随输入法退出**（只在 macOS）：Windows 上输入法用作业对象（job object）带走服务端，macOS 没有这样的机制。
  输入法启动 `llama-server` 时设环境变量 `ZHIYI_PARENT_PID=<自己的 pid>`，补丁在 `main()` 最开始（加载模型之前）用
  kqueue（`EVFILT_PROC`、`NOTE_EXIT`）盯住这个进程（`server-parent.h`）：它一退出（包括被 `SIGKILL`），服务端立即
  `_exit`，加载中、翻译中也一样；启动时它已经不在则直接退出（状态 0），值不是进程号或无法监视时报错退出（状态 1）。
  变量不存在或为空时和原来一样。`main.cpp` 里的改动都在 `#ifdef __APPLE__` 下，Windows 编译到的代码不变。

## 重现

需要 Xcode 和 CMake（Apple 芯片）；源码用官方标签 b11480（`git checkout` 或它的源码包）。

```sh
python3 -I <知意>/scripts/llama_server_pos/apply_patch.py <llama.cpp>
<知意>/scripts/llama_server_pos/build_macos.sh <llama.cpp> [<输出文件>]
```

- `apply_patch.py`：把 `server-pos.h/.cpp`、`server-parent.h` 复制进 `tools/server`，改 `CMakeLists.txt`、`main.cpp`、
  `server-context.cpp`、`server-task.h/.cpp`、`server-schema.cpp` 六处文件（每处锚点必须正好出现一次，在干净的 b11480 上
  运行一次）。
- `build_macos.sh`：得到单个 `llama-server`（arm64，最低 macOS 14.0，Metal 着色器库内嵌，llama.cpp 静态链接，只引用
  系统库和系统框架），去掉调试符号、做临时（ad-hoc）签名，并检查架构、最低系统版本、依赖库、rpath 和二进制里没有
  编译目录。不要 curl、OpenSSL、网页界面；会下载东西的选项全部关闭，且 CMake 和编译在禁网沙盒（`sandbox-exec`）里
  运行，任何下载都会让编译失败。同一套工具链下，不同目录两次编译的结果逐字节相同。
- `macos_prefix_map.cmake`：`build_macos.sh` 经 `CMAKE_PROJECT_INCLUDE` 引入，用 `-ffile-prefix-map` 把本机路径挡在二进制
  外面；选项由 CMake 自己转义，所以源码目录、`BUILD_DIR` 带空格等字符也能编译。目录名里不要有 `=`（编译器把它当分隔符，
  目录名的一部分会留在二进制里）；`"`、`;`，以及同时出现的 `'` 和 `#`，CMake 本身不支持。
- `test_build_macos.sh`：用几行代码代替 llama.cpp 跑一遍 `build_macos.sh`，检查带空格和特殊字符的目录能编译、
  二进制里记的是替换后的路径；几秒钟，不需要源码。
- Metal 设备名是 `MTL0`（`--list-devices`）；只用处理器时和 Windows 一样传 `--device none -ngl 0`。
- 在实测过的 Apple 芯片 Mac 上用显卡时，上文是新的那一页带 `shared_prefix` 的一次请求比逐条请求快，和上面独立显卡的
  情况相反；输入法仍然只在只用处理器时这样问。

翻译模型、词性头的训练和数据不在仓库里；模型和词性头见 GitHub 的 `translator` 发布。
