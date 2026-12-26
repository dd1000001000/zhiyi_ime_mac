# mac/core/tests/uni_functions

The functions of 高级模型 with a made-up model that each test answers for. The model itself and its process are tested in
[uni_model](../uni_model/README.md).

| Test `mac_core_...` | What it holds | Data |
|---|---|---|
| `text_correction_test` | how a text is cut for the model and which changes are shown; offsets count characters, also with emoji and rare Chinese characters | no |
| `correction_service_test` | 改错 from the shortcut to the edits: keys while it works and when it is ready, every message | no |
| `memory_rules_test` | which edits of the notes the model may make | no |
| `memory_store_test` | `notes.json`: kept, damaged, not readable, not writable, a number used twice, backups | yes |
| `uni_queue_test` | requests to a fake `llama-server`: order, cancelling, time limits, unloading, starting again | no |
| `uni_scorer_test` | 高级选词 and 高级联想: prompts, kept answers, both models averaged; whose pick the profile page counts | yes |
| `mixed_session_test` | 混输 through `SessionManager` and the dispatch code: commits that wait, private boxes, terminals, long lines, no file read on the typing thread; a table's added words | yes |
