# mac/core/tests

Tests of the macOS core: `SessionManager` and the control handlers of `server/src`, run in one process as the input
method runs them, without Cocoa. How to configure, build and run them, also with sanitizers, is in
[platform/README.md](../../../platform/README.md), "Runtime data" and "Sanitizer builds of the same tests".

```sh
ctest --test-dir <build> -R '^mac_core_' --output-on-failure
```

Everything a test writes goes under `$TMPDIR`; nothing touches `~/Library`. Tests with threads have a watchdog
(`watchdog.h`): a deadlock ends the process with exit code 2 and a message.

## What is here

Test names are `mac_core_<name>` unless given in full. "Data" means the test needs the dictionaries of the fixture
`mac_core_data`, which ctest makes first.

| Test | What it holds | Data |
|---|---|---|
| `session_test`, `decode_test`, `shortcut_defaults_test`, `wubi_private_use_test` | typing through the dispatch code, the decoding of its answers, the Mac's default shortcuts, hidden private-use glyphs | partly |
| `aux_code_service_test` | which aux-code schemes the settings use, a table for each, one let go alone, the sleep while none is used | no |
| `typing_codes_test` | aux codes inside a sentence, one character corrected, Tab lock, settings changed while a code or locked text is open | yes |
| `engine_features_test` | aux-code tables made into packs, custom phrase positions, shuangpin's direct aux codes, the first page's sentences | partly |
| `fixes_193_test` | Zhuyin tones, the temporary pinyin of Traditional tables, `default.json` changed by hand, the red heart | yes |
| `translators_test` | a settings file with `classic` and other settings no longer read, jyutping without its n-gram, the word search under shuangpin | yes |
| `word_editing_test` | one word of a sentence changed, zhuyin by word, what every ending, switch and change of method commits, Traditional's own shuangpin scheme | yes |
| `select_keys_test` | the keys of the second and third candidate: tapped Shift or Ctrl, `;` and `'`, on every kind of page | yes |
| `app_memory_test` | the language and method kept per application, what is never kept (private boxes, applications not known), the file | yes |
| `word_followers_test` | word lists with alternatives: typed, not learned, not logged; the index, files left or damaged, limits, backups; `list_tools` | yes |
| `context_steps_test` | the text before the caret as the models get it: where it is cut, how much of it | no |
| `imports_test` | Rime dictionaries with `import_tables`, word lists in several encodings, a table with 40 code keys | yes |
| `text_encoding_test` | the files a user brings, in every encoding, damaged, cut or random | no |
| `lexicon_control_test` | what the settings program asks about the dictionary, word lists and My words, and every refusal | yes |
| `user_backup_service_test` | backups: export, inspect, import, damaged archives, size limits, settings of this computer kept apart | yes |
| `mcp_service_test`, `mcp_program_test` | settings an AI app sees and changes; the program `zhiyi-mcp` | no |
| `problem_log_test` | `logs/problems.log` holds no part of a refused settings change | no |
| `dictionary_monitor_test`, `dict_replace_test`, `dictionary_manifest_race_test` | a dictionary replaced while it is in use | partly |
| `worker_test`, `continuation_test` | the background workers, and typing with a made-up model | partly |
| `laya_switches_test` | what each model switch alone needs, and where the model's pick goes | no |
| `link_check`, `fake_laya_link_check`, `no_laya_trace` | every symbol resolves; the made-up model replaces the stub; no product file holds the debug output that prints typed text | no |
| `mac_plugin_...` (`plugins/`) | the plugin host in a signed app bundle. The one with the SDK's examples needs `-DZHIYI_PLUGIN_SDK_DIR=<the SDK>` | partly |
| `mac_skin_test`, `mac_scheme_manage_test` | skins; input schemes | no |

Sub-folders with a README of their own:

* [laya](laya/README.md): the parts of the context model that need no model;
* [laya_model](laya_model/README.md): the real model;
* [translation](translation/README.md): the offline translator;
* [uni_model](uni_model/README.md): 高级模型 and the `llama-server` process;
* [uni_functions](uni_functions/README.md): the functions of 高级模型 with a made-up model;
* [corpus](corpus/README.md): the same keys typed into two builds.

## Things to know before changing a test

* **The made-up model** (`fake_laya_rerank.cc`) defines the members of `LayaRerank` that `laya_rerank_stub.cc` also
  defines. A program that lists it never pulls the stub out of the engine library. Its controls are in
  `fake_laya_rerank.h`.
* **Damaged backups** are made by a zip writer inside `user_backup_service_test.cc`, one flaw at a time, from a real
  export. Each must be refused and leave the data as it was.
* **UBSan** needs `ubsan.supp`: the bundled miniz does pointer arithmetic that overflows on very short archives. No byte
  is read.

  ```sh
  UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1:suppressions=mac/core/tests/ubsan.supp \
    ctest --test-dir <build> -R mac_core_user_backup_service
  ```

* **`fixes_193_test`** types with a small made-up Traditional table. To type the built-in ones too, set
  `ZHIYI_TEST_HANT_TABLES_DIR` to `Contents/Resources/data` of an app built with the Traditional data.
* `continuation_test` takes a few minutes under ThreadSanitizer.
* Some warnings come from the engine's headers. They are switched off for these tests (`ZHIYI_W2_WARNINGS`), not fixed.

## Behaviour that may surprise

A test pins each of these where it is a behaviour:

* `NextWordsWorker` serves the lowest session id first, not the oldest request.
* An import of settings with values of the wrong type (`"page_size": "many"`) succeeds and keeps them in the user's
  `default.json`; the loader ignores them.
* The counts an import answers mean different things for different parts: settings count as taken every time, a word
  list that is already there counts as skipped, custom phrases already there count nowhere. Importing the same backup
  twice therefore does not answer "everything skipped".
* The backup reader accepts a manifest version of 1.5 as 1, a backup of nothing, and bytes after the end of the archive.
* `UserBackupService` can answer `EISDIR` and `ENOTDIR`, which `control_error_codes.h` does not list; the settings window
  shows such a number as it is.

## Not covered

A really full disk and a read-only file system (a file size limit stands for the first), an allocation that fails, and the
limit of 64 word lists a language when a backup's lists are merged.
