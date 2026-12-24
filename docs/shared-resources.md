# 共享资源和会话

面向维护者：词典、配置和标点表怎样在各个会话之间共用，配置和词典怎样在运行中更换，状态怎样在各个程序之间保持一致。

macOS 版没有单独的后台服务，一切都在输入法进程里。C++ 代码与 Windows 版共用，在 `server/src/session_manager.{h,cc}`；由 `mac/bridge/ZYBCore.mm` 启动和停止。
线程和加锁的规矩写在 `session_manager.h` 里 `SessionManager` 前面的注释，**改动前先读那一段**。

## 共享的东西

会话（一个输入框对应一个 `SessionEntry`）自己不读文件，只引用共享的、不可变的对象：

| 对象 | 内容 |
|---|---|
| `EngineRuntimeState`（`engine/include/cxxime/engine_runtime.h`） | 一份配置，加上它用的拼音词典、五笔词典、拼写表、双拼拼写表和符号表。创建后不变，要改就换一个新的 |
| `SharedResourceSnapshot` | 会话拿到的一组指针：`runtime`、中文标点表、英文标点表 |
| `SharedResources` | 当前的 runtime、三种语言的标点表、词典清单，以及下面按需打开的东西。成员由 `mutex` 保护，只在取指针和换指针时短暂持有 |

简体拼音和五笔 86 的词典启动时就打开，必须有；其余在第一次用到时打开，打不开就跳过那种输入方式：

- `hant_pinyin_dict()`：繁体拼音词典（全拼、双拼、注音和繁体码表的临时拼音共用），勾选了繁体中文且安装包里有数据时才开。字形按输入方式定。
- `jyutping_pinyin_dict()`：粤拼的词典和拼写表。
- `table_for(语言, 输入方式)`：其他码表，包括导入的（先编译成缓存）。码表的来源变了会重新打开。

辅助码表不在这里面，由 `AuxCodeService` 在它自己的线程上读：`aux_schemes_in_use()` 列出的每个方案一张，用 `AuxCodeTable::shared(方案)` 取，没有方法再用的就放掉。

`snapshot_for(语言, 输入方式)` 给出某种输入方式的 runtime：同样的词典，配置换成这种方式自己的设置（`method_config`）。结果缓存在 `method_runtimes`，
当前 runtime 一换就清空。

## 预热

打开词典要读盘，不能让按键等。`SessionManager::initialize` 启动一个预热线程，`warm_up_resources()` 打开下一次对齐会用到的东西：
能切换到的语言、当前语言勾选的输入方式。换配置和重载词典时，在锁会话之前也先做这一步。`resource_loads_on_this_thread()` 供测试检查主线程没有打开过文件。

## 所有程序共用的状态

`GlobalVisibleState` 由 `state_mutex_` 保护：

- 当前语言（简体、英文、繁体）和英文要切回的中文；
- 简体、繁体各自的输入方式，英文是否打单词；
- 全角 / 半角，中文 / 英文标点，Caps Lock。

语言、标点和全角 / 半角存在数据目录的 `input_state.json`，变了以后由保存线程每秒检查一次并写入，退出时再写一次。输入方式存在设置里（`engine.input_style`、`languages.zh_hant.input_style`）。
设置程序开着时，切换后立即写并通知它（`set_input_switch_handler`）。

`align_session_to_global()` 让会话跟上共用状态：换上对应输入方式的 runtime，再同步中英文和 Caps Lock。每次按键、选词、查询状态，以及换配置和重载词典之后都会调用。

macOS 上提交状态时只写回真正改过的字段（`GlobalVisibleState::seen`），因为主线程和写设置的线程可能同时提交。

## 换配置

1. 设置程序通过控制套接字发来改动（`mac/bridge/ZYBControl.mm`），输入法自己的改动用 `enqueue_patch`；都由 `ConfigWriteCoordinator`（`server/src/config_write_coordinator.cc`）在它的线程上依次处理。
2. `ConfigStore::read_hand_edits` 先读一遍 `default.json`：手改过、又能读成设置的，就在它上面改；读不成的记一条问题日志，仍用内存里的。没有监视文件，所以手改的内容到这时才生效。
3. `prepare_config` 先建好新的 runtime（需要时读新的双拼方案），失败就取消，内存和磁盘都不变。
4. 写入用户的 `default.json`。
5. `apply_config` 换上新 runtime，通知模型、插件和统计，预热，然后逐个锁住会话对齐，每个会话只锁一小会儿。

设置程序打开时发一个空的改动，让第 2 步读一遍文件（`ConfigModel.takeHandEdits`）。

正在打的内容保留：字母、光标、已选的词和页码都带到新的 runtime 上。

切换键自己写进设置的输入方式，回来时不会再当成设置程序的改动（`style_patches_`、`hant_patches_`）。

## 重载词典

`DictionaryMonitor`（`shared/include/cxxime/dictionary_monitor.h`）每秒看一次词典清单，变了以后等 500 毫秒没有新变化才重载，失败每秒重试，最多 5 次。

`reload_dictionaries()` 在监视线程上建好新词典再替换，期间不锁任何会话，打字不受影响；这期间学到的选词记录存在新旧词典共用的地方，不会丢。
旧词典要等所有会话都离开后，才在监视线程上释放。Windows 版重载时锁住全部会话，两边的代码在 `#ifdef` 里分开。

词典文件是只读映射的，只能用新文件替换（写临时文件再改名），不能就地改写或截短，否则读到时进程会以 SIGBUS 退出。

用户词库、选词记录、候选顺序和隐藏词的增删改、导入和备份也持有 `reload_mutex_`，和重载互斥。它可能被持有几秒，**主线程上不能调用这些函数**。

## 退出

`Core::exit_sequence()` 按顺序停：控制通道、插件、语音、模型的后台计算、日志维护、词典监视、快捷短语、辅助码，再保存英文学习记录、选词记录、`input_state.json` 和主页统计，最后停写设置的线程。
移动数据文件夹之前也走这一遍。`SessionManager` 的析构函数只停线程，不保存。

## 测试

| 测试 | 内容 |
|---|---|
| `mac/core/tests/session_test.cc` | 会话、状态同步、换配置 |
| `mac/core/tests/worker_test.cc` | 后台计算候选和联想的线程 |
| `mac/core/tests/dictionary_monitor_test.cc`、`dictionary_manifest_race_test.cc`、`dict_replace_test.cc` | 词典监视和替换 |
| `mac/core/tests/continuation_test.cc` | 后台算好的候选怎样回到页面 |
| `mac/bridge/tests/zhiyi_bridge_test.mm`、`zhiyi_bridge_control_test.mm`、`zhiyi_bridge_data_move_test.mm` | 启动、退出、设置程序的改动、移动数据文件夹 |

构建方法见 [platform/README.md](../platform/README.md)，各项测试见 [mac/core/tests/README.md](../mac/core/tests/README.md) 和 [mac/bridge/README.md](../mac/bridge/README.md)。
