# llama-server 补丁

离线翻译由 llama.cpp 的 `llama-server` 运行。这里的补丁基于 llama.cpp **b11480**，给它加了三样东西：

1. 翻译的同时给出候选的词性，输入法显示在译文前（如 `adv./adj. fast`，见[学习模式](../../docs/learning-mode.md)）；
2. 一页候选共用的提示开头只算一次；
3. 随启动它的输入法一起退出（只在 macOS）。

不用这些功能时，行为和官方版本相同。补丁按 llama.cpp 的 MIT 许可发布。翻译模型和词性头的训练代码、数据不公开。

## 编译

需要 Apple 芯片的 Mac、Xcode 和 CMake，以及一份干净的 b11480 源码。发布构建（`mac/release/build_release.sh`）会自动做这两步，
源码包的地址和 SHA-256 在 `mac/release/inputs.pins`。

```sh
python3 -I scripts/llama_server_pos/apply_patch.py <llama.cpp 文件夹>
scripts/llama_server_pos/build_macos.sh <llama.cpp 文件夹> [<输出文件>]
```

- `apply_patch.py` 把 `server-pos.h`、`server-pos.cpp`、`server-parent.h` 复制进 `tools/server`，并修改那里的六个文件：
  `CMakeLists.txt`、`main.cpp`、`server-context.cpp`、`server-task.h`、`server-task.cpp`、`server-schema.cpp`。
  每个修改位置必须正好找到一处，否则报错，所以一份源码只能打一次。
- `build_macos.sh` 得到单个 arm64 的 `llama-server`，最低 macOS 14.0，Metal 着色器在程序里，只依赖系统的库和框架，
  没有 curl、OpenSSL 和网页界面。编译在禁止联网的沙盒里进行。脚本最后去掉调试符号、做临时（ad-hoc）签名，
  并检查架构、最低系统版本、依赖库、rpath，以及程序里有没有留下编译目录。
  可用的环境变量：`CMAKE`、`BUILD_DIR`（默认 `<llama.cpp 文件夹>/build-zhiyi-macos`）、`JOBS`、`DEVELOPER_DIR`。
- `macos_prefix_map.cmake` 由 `build_macos.sh` 引入，把本机路径替换掉，不写进程序。路径可以有空格，但不要有
  `=`、`"`、`;`，也不要同时有 `'` 和 `#`。
- `test_build_macos.sh` 用几行代码代替 llama.cpp，检查带空格和特殊字符的路径能不能编译。几秒钟，不需要源码。

`--list-devices` 里 Metal 的名字是 `MTL0`。只用处理器时，传 `--device none -ngl 0`。

## 词性

- 词性头存在模型 GGUF 的元数据里（`zhiyi.pos_head.*`）。没有它的模型照常翻译，只是没有词性；官方 llama.cpp
  会忽略它。
- `/completion` 请求带 `"pos": true` 时，结果多出三项：最可能的词性 `pos`、它的概率 `pos_prob`，以及 `pos_top`
  （概率至少 1% 的，最多 5 个，如 `[{"tag": "ADV", "prob": 0.58}]`）。
- 标签是 Universal Dependencies 的 17 个词性，加 `CLF`（量词）、`ONOM`（拟声词）和 `NONE`（短语或句子）。
- 词性头要读模型中间几层在提示最后一个 token 上的结果，由 eval callback 取出（`server-pos.cpp`）。为了让行号对得上，
  有词性头时服务端用统一的 KV 缓存，并让 `n_ubatch = n_batch`。

## 共用开头

`/completion` 一次传多个提示（`"prompt": [...]`）并带 `"shared_prefix": true` 时，它们共同的开头只算一次，再复制给其余各条。
输入法只在用处理器翻译、上文刚变的那一页这样请求；上文没变时，各个槽位里本来就存着这段开头。

## 随输入法退出

输入法启动 `llama-server` 时，把自己的进程号放在环境变量 `ZHIYI_PARENT_PID` 里。补丁在 `main()` 的最开始（加载模型之前）用
kqueue 盯住这个进程（`server-parent.h`）：

- 它一退出，服务端立即退出，包括被强行结束，也包括正在加载或翻译的时候；
- 启动时它已经不在，直接退出，状态 0；
- 变量的值不是进程号，或者无法监视它，报错退出，状态 1；
- 变量不存在或为空，不监视。

这部分只在 `__APPLE__` 下编译。
