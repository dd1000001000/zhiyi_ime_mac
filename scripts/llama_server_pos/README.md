# llama-server 补丁

离线翻译和高级模型（0.5B、1.7B）都由 llama.cpp 的 `llama-server` 运行，用的是同一个程序。这里的补丁基于 llama.cpp **b11480**，
给它加了这些：

1. 翻译的同时给出候选的词性，输入法显示在译文前（如 `adv./adj. fast`，见[学习模式](../../docs/learning-mode.md)）；
2. 一页候选共用的提示开头只算一次；
3. 给候选打分（`/score`），和高级模型写字时要用的几个参数；
4. 换 LoRA 时不重新分配计算缓冲；
5. 读 Qwen3 模型的 `output.bias`（1.7B 要用）；
6. 随启动它的输入法一起退出（只在 macOS）。

模型文件里有什么，决定用词性还是打分，没有命令行开关。不用这些功能时，除了[打分](#打分高级模型)里说明的两处概率，行为和
官方版本相同。补丁按 llama.cpp 的 MIT 许可发布。模型的训练和转换代码、数据不公开。

## 编译

需要 Apple 芯片的 Mac、Xcode 和 CMake，以及一份干净的 b11480 源码。发布构建（`mac/release/build_release.sh`）会自动做这两步，
源码包的地址和 SHA-256 在 `mac/release/inputs.pins`。

```sh
python3 -I scripts/llama_server_pos/apply_patch.py <llama.cpp 文件夹>
scripts/llama_server_pos/build_macos.sh <llama.cpp 文件夹> [<输出文件>]
```

- `apply_patch.py` 把 `server-pos.h/.cpp`、`server-score.h/.cpp`、`server-parent.h` 复制进 `tools/server`，修改那里的
  `CMakeLists.txt`、`main.cpp`、`server.cpp`、`server-context.h/.cpp`、`server-task.h/.cpp`、`server-schema.cpp`，
  和 `src/llama-context.cpp`、`src/models/qwen3.cpp`。
  每个修改位置必须正好找到一处，否则报错，所以一份源码只能打一次。
- `build_macos.sh` 得到单个 arm64 的 `llama-server`，最低 macOS 14.0，Metal 着色器在程序里，只依赖系统的库和框架，
  没有 curl、OpenSSL 和网页界面。编译在禁止联网的沙盒里进行。脚本最后去掉调试符号、做临时（ad-hoc）签名，
  并检查架构、最低系统版本、依赖库、rpath，以及程序里有没有留下编译目录。
  可用的环境变量：`CMAKE`、`BUILD_DIR`（默认 `<llama.cpp 文件夹>/build-zhiyi-macos`）、`JOBS`、`DEVELOPER_DIR`。
- `macos_prefix_map.cmake` 由 `build_macos.sh` 引入，把本机路径替换掉，不写进程序。路径可以有空格，但不要有
  `=`、`"`、`;`，也不要同时有 `'` 和 `#`。
- `test_build_macos.sh` 用几行代码代替 llama.cpp，检查带空格和特殊字符的路径能不能编译，补丁不全的源码会不会被拒绝。几秒钟，不需要源码。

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
输入法用处理器翻译时，每一页都这样请求：答完后只有第一个槽位留着这段开头，其余的会清空，下一页逐条问反而要全部重算。
用 Metal 时不这样请求。

## 打分（高级模型）

0.5B 只会写词表里的 65,536 个 token，其中前 49,152 个是所有 LoRA 都训练过的，其余只有改错的 LoRA 能用。1.7B 也是 65,536 个，
所有 LoRA 都能用。这份列表存在模型 GGUF 的元数据里（`zhiyi.output_tokens`、`zhiyi.shared_token_count`）。没有列表的模型不能打分。代码在 `server-score.h`、
`server-score.cpp` 和 `server-context.cpp` 的 `score_page`。

**`POST /score`**：一段提示，若干候选，返回每个候选的 ln P（候选 + 结束符 | 提示），只在共用的那些 token 里归一。

```json
{"prompt": "<|file_sep|>简体拼音<|fim_suffix|>...<|fim_middle|>", "candidates": ["公园", "公元"], "id_slot": 0,
 "lora": [{"id": 0, "scale": 1.0}]}
```

返回 `{"scores": [-0.0012, -10.13], "n_read": 12, "ms": 9.8}`。`n_read` 是缓存里没有、这次读的提示 token 数。

- 提示和候选也可以给 token 数组。提示里的特殊标记照常识别，候选里的当普通文字。候选里不在列表中的 token 按字节拆成列表里
  最长的几个。
- 空的、太长的（超过 127 个 token）或写不出来的候选得 `null`，不影响别的候选。一个请求最多 256 个候选。
- 请求有错返回 400，模型没有列表返回 501。
- `"end": false` 不算结束符，返回接下来写出这几个字的概率，后面跟什么都行。默认 `true`，输入法只用默认的。
- 候选排成前缀树，和提示没读过的部分一起算，相同的开头只算一次。每个候选借用一个备用序列（32 个），和提示共用缓存，所以
  有列表时总是用统一的 KV 缓存。一次解码最多 32 个候选、128 个要读结果的位置，多了分几次，提示只读一次。
- 打分在别的槽位两次解码之间做完，不占槽位。要的槽位正忙就排队。提示留在槽位的缓存里，接着打字只读新的部分。

**`/completion` 的新参数**：

- `"shared_tokens": true`：不写只有改错的 LoRA 训练过的那 16,384 个 token。1.7B 没有这样的 token，带不带都一样。
- `"guess": false`：服务端开着往前猜（`--spec-type`）时，这个请求不猜。猜中的 token 没有概率，要看概率的请求得关掉它。
  没有 `--spec-type` 时没有区别，`/score` 从来不猜。

**概率**：下面两条对所有模型都有效，只影响带 `n_probs` 的请求。

- 一个字由几个 token 拼成时，只在最后一个 token 报告一次，概率是这几个里最低的（原来是最后一个的）。
- `n_probs: 1` 时直接算这一个 token 的概率，不再给整个词表排序，数值不变。

## 换 LoRA

高级模型的每个功能用一个 LoRA，轮流来。原来每换一次都要重建计算缓冲。现在新旧各有一个 LoRA，而且张量的名字、形状、类型都
相同时，只丢掉旧的计算图（`src/llama-context.cpp`）。其他情况和原来一样，比如从没有 LoRA 换到有、形状不同、几个 LoRA 一起用。

## Qwen3 的 `output.bias`

1.7B 的底座是 Qwen3，用 `output.bias` 挡住列表以外的 86,400 个 token，和 0.5B 的一样。官方 b11480 只给 Qwen2 读这个张量，补丁让
Qwen3 也读（`src/models/qwen3.cpp`）。没有这个张量的模型不受影响；没有这处补丁的 `llama-server` 加载不了 1.7B（报张量数不对）。

## 随输入法退出

输入法启动 `llama-server` 时，把自己的进程号放在环境变量 `ZHIYI_PARENT_PID` 里。补丁在 `main()` 的最开始（加载模型之前）用
kqueue 盯住这个进程（`server-parent.h`）：

- 它一退出，服务端立即退出，包括被强行结束，也包括正在加载或计算的时候；
- 启动时它已经不在，直接退出，状态 0；
- 变量的值不是进程号，或者无法监视它，报错退出，状态 1；
- 变量不存在或为空，不监视。

这部分只在 `__APPLE__` 下编译。
