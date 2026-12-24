# 查询预算与候选收集

一次按键的候选查询可能要枚举很多种切分、扫描很多词条。这份文档说明引擎怎样限制它的工作量，以及限制生效后会怎样。
候选怎样得到和排序见[候选排序](candidate-ordering.md)。

三种限制放在同一个 `QueryBudget`（`shared/include/cxxime/query_budget.h`）里，由引擎传到翻译器，再传到词典：

1. **截止时间**：到时间就停，返回已有的结果；
2. **扫描条数**：一次查询最多看多少个索引项；
3. **收集容量**：边扫描边只留最好的 K 个，不做全量排序。

## 截止时间

`QueryDeadline` 由 `from_now(毫秒)` 创建，每次按键一个，不重复使用。引擎的默认值是 500 毫秒，只用来防止卡死，正常输入远到不了。
`Engine::set_query_deadline_ms()` 可以改，0 表示不限时；`zhiyi-cli` 用 0，这样输出不受机器快慢影响。

检查的位置：

| 位置 | 到时间后 |
|---|---|
| 引擎处理完按键、开始查询之前（`engine.cc`） | 不查询 |
| 切分的枚举，开始时和之后每 32 步（`syllabifier.cc`） | 返回已有的切分 |
| 每条切分过滤之前、查词之前（`pinyin_translator.cc`） | 跳过剩下的切分 |
| 词典扫描之前、精确匹配和前缀匹配中每 64 条（`dict.cc`） | 停止扫描 |
| 用户词扫描（`user_lexicon_query.cc`）、组句查词（`dict_span_query.cc`） | 停止扫描 |

到时间时 `deadline_exceeded` 和 `truncated` 同时置为真，这一页也不写进查询页缓存。

## 扫描条数和收集容量

`make_budget(输入长度, 页大小)` 按输入长度分档。字母越少，能对上的词越多，而用户只看第一页，所以限制更严：

| 输入长度 | 精确匹配 | 前缀匹配 | 每次收集 |
|---|---|---|---|
| 1 | 128 | 512 | 32 |
| 2 | 256 | 1024 | 48 |
| 3–4 | 512 | 2048 | 64 |
| 5 以上 | 1024 | 4096 | 96 |

用户词最多扫描 256 条，短输入快速路径里是 64 条。`topk`（合并后的上限）等于页大小。
`scale_query_budget(budget, effort)` 把各项翻倍 `effort` 次，往后翻页需要更多候选时用。

切分另有上限：`Syllabifier` 从最好的开始逐条给出，最多 256 条；`PinyinTranslator` 用前 128 条。

## 收集与去重

`Dict::lookup_by_ids()` 先扫描音节完全相同的词，再扫描更长的词，最后查用户导入的词表。候选按文本去重后交给
`TopKCollector`（`engine/include/cxxime/topk_collector.h`），容量是 `min(limit, max_results_before_merge)`：满了以后，
新的只有比最差的好才换进去。不超过 128 个时逐个比较，更多时用哈希。

`QueryScratch`（`engine/include/cxxime/query_scratch.h`）存放每次查询都要用的临时数组，反复使用以减少内存分配。

## 截断的含义

`truncated = true` 表示返回的不是全部候选，不是出错。原因分别记在：

| 标志 | 原因 |
|---|---|
| `scan_budget_truncated` | 达到扫描条数 |
| `topk_truncated` | 收集器满了，后面还有候选 |
| `page_truncated` | 候选比一页多 |
| `deadline_exceeded` | 到了截止时间 |

没有切分能对上词、结果为空时，不算截断。

## 查询日志

`QueryTrace`（`shared/include/cxxime/query_trace.h`）记录一次查询的切分数、扫描数、上面的标志和各阶段用时。
日志默认关闭（`diagnostics.trace_mode` 为 `"off"`）。打开后写到数据目录的 `logs/server-trace.jsonl`，记下的每次查询是一行 JSON。
**其中有打的字母**（`input`），发给别人前请先看一遍。

调用方没有说明“问过输入框、不是私密的”（`typed_may_be_logged`），或会话是私密的，就写 `QueryTrace::without_typed()`：多一个 `"private":true`，
`input` 为空，各项计数为 0，只留编号、每页个数、用时和是否超时、取消。以后加字段时，能推出打了什么的都不要放进去。

`trace_mode` 是 `"error"` 时，只记超时和取消的查询；`"verbose"` 全记；`"normal"`（“隐私”页的开关写这个值）除了超时和取消的，还记：

- 用时达到 `diagnostics.slow_query_us`（默认 30000 微秒），或没命中缓存且达到 `cache_miss_slow_us`（默认 10000 微秒）；
- 按 `truncated_sample_rate`（默认 100，即每 100 次记 1 次）抽取的被截断的查询，按 `normal_sample_rate`
  （默认 0，不记）抽取的其他查询。

每个日志文件最大 8 MB（`log_max_size`），满了就改名，另外保留 4 个旧文件（`log_max_files`）。
