# mac/bridge: the Objective-C++ facade of the engine

`ZhiyiBridge.h` is the contract the Swift input method (mac/ime) imports; the build model, the
threads and the bridge's place in the app are described in `mac/ime/README.md`. This file covers
what that one does not: voice input, offline translation, the **control server inside the input
method process**, moving the user data folder, and their tests.

| File | What |
|---|---|
| `ZhiyiBridge.h` | the public contract (`ZYBServiceConfiguration.controlChannel` is the control server's switch) |
| `ZYBInternal.h` | `zyb::Core` and the conversions; private (never imported by Swift) |
| `ZYBCore.mm` | `zyb::Core`: start and exit sequence in the order of `ServerApp` |
| `ZYBControl.mm` | the control server's glue (this file's subject) |
| `ZYBDataMove.h`, `ZYBDataMove.mm` | moving the user data folder: the pointer, the checks, the copy, the status, `kDataFolderRequest` (below) |
| `ZYBPlugins.mm` | model plugins: what `server/src/plugin_admin.h` needs of this process, `ZYBPluginQuestion`, `kPluginRequest` (below) |
| `tests/zhiyi_bridge_plugin_test.mm` | model plugins through the whole process (below) |
| `ZYBService.mm`, `ZYBSession.mm`, `ZYBValues.mm` | the Objective-C classes |
| `CMakeLists.txt` | `zhiyi-bridge` and the merged archive `zhiyi-bridge-bundle` |
| `tests/zhiyi_bridge_test.mm` | the service and sessions (typing, settings, menu, reload ...) |
| `tests/zhiyi_bridge_control_test.mm` | the control server over real sockets (below) |
| `tests/zhiyi_bridge_data_move_test.mm` | moving the user data folder over the real engine and socket (below) |
| `tests/run_leaks.sh` | runs request and mutation tests of the control test under `leaks(1)` (ctest `zhiyi_bridge_control_leaks`) |
| `tests/bundle_link_check.m` | the merged archive links alone, as the Swift link does |
| `tests/zhiyi_bridge_translation_test.mm` | offline translations through the service, with a fake llama-server (below; `ZHIYI_TRANSLATION` builds only) |
| `check_header.sh` | `ZhiyiBridge.h` compiles from C and Swift 6 |

## What 1.8.0 adds for the client

* Capabilities `ZYBClientCapabilityAuxCode` (the preedit may carry an aux-code suffix,
  `ZYBPreedit.auxSuffix`, and `ZYBKeyResult.auxError`) and `ZYBClientCapabilityLongContext`
  (context up to `cxxime::kMaxContextChars`, 1024 UTF-16 units).
* `contextWanted` / `contextReadUnits`: whether anything uses the text before the caret and how much
  of it, by the running settings; NO / 0 without a running engine.
* `voicePluginChosen`: the settings choose a voice plugin and this process can run plugins
  (`zhiyi/plugin.h`); NO otherwise.
* `setPrivateInput`: YES reports a private box (an empty text flagged read and private), NO another
  box that is not private.
* Aux-code packs and shuangpin scheme packs are found by path: `schemes/shuangpin` and `auxcode`
  under the data folder, the user's own under the user data folder (`build_app.sh` ships the
  built-in ones). `AuxCodeService` starts after the phrase service and stops after it.

## What 1.8.2 and 1.8.3 add for the client

* **The expanded candidate panel (issue #69).** `ZYBClientCapabilityExpandedPanel`: the shell
  declares it only once its candidate window draws the panel. Every `ZYBKeyResult` carries the
  session's `expandedPanel` (nil when the panel is off for the session: not declared, not
  horizontal, `style.expand_on_down` off, or `expandedPanelSupported:` NO with the key); the
  window draws it next to the page of the same `candidateRevision`. Down opens it as a key does
  on Windows; the window's button and wheel send
  `expandedPanelAction:candidateWindowVisible:visibleCandidateCount:expandedPanelSupported:`
  (open, close, one step on, one step back), a click on a cell
  `selectGlobalCandidateAtIndex:revision:` (`firstIndex` + the cell's position). A view that is
  not sound (cells and places that differ in number, more than 50 cells, a cell without valid
  text) is dropped, as the text service drops it on Windows.
* **The text around the caret (issue #63, engine.auto_space).** The new `processKey...` selector
  takes a `ZYBCaretText`: `ZYBCaretTextRead` when both neighbours were read where the shell can
  move the caret back (punctuation.auto_pair may then type a pair and answer `caretShift` -1, or
  step over a closer with `caretShift` 1 and no commit text), `ZYBCaretTextBeforeOnly` when only
  the character before the caret is known (a space before a word after an English letter). A
  `caretShift` other than 1 or a move back into the commit text is answered as 0. Read only when
  `autoPairWanted` / `caretBeforeWanted` say so (the running settings, parsed in C++; NO without a
  running engine). The old selector is the new one with nothing read and no panel.
* **A typo read as other letters (issue #64).** `ZYBPreedit.correctedStart` / `correctedEnd` (UTF-16,
  equal: none) while the highlighted candidate corrects them; a range outside the active text or
  not on a character is dropped.
* **Light and dark (Windows WM_SETTINGCHANGE).** With `theme_follow_system`, `skin_light` and
  `skin_dark` and no skin of its own, the core loads the skin of the system's mode
  (`AppleInterfaceStyle`). It watches `AppleInterfaceThemeChangedNotification` itself (the
  observer is removed first in the exit sequence); `systemAppearanceDidChange` does the same for a
  shell that notices first. The settings are read again only when the mode changed for a skin.
  The runtime JSON always has `layout.expanded_cell_min_width` (the skin's, else the user's).
* Initials (`ZYBPinyinStyleInitials`, its menu item) were removed by Windows 1.8.3 (#79): the style
  reads as full pinyin. `shuangpinScheme` 5 is Shoudao.

**Threads.** `processKey...`, `expandedPanelAction...` and `selectGlobalCandidateAtIndex:...` are
called as the other session calls (one session from one thread at a time); `autoPairWanted`,
`caretBeforeWanted` and `systemAppearanceDidChange` from any thread.

## What 1.9.0 adds for the client

* **Languages (issues #62, #76).** `ZYBImeStatus.traditional`, `zhuyin`, `jyutping`, `table`
  (the table number while a table is in use). `-setLanguage:` (`ZYBLanguage`: Simplified, English,
  Traditional, Next; SET_LANGUAGE) answers a `ZYBKeyResult`: an open composition is committed as
  typed. A language that is not ticked changes nothing. `-tickLanguage:write:` (the input sources "知意" for
  Simplified and "知意（繁體）" for Traditional; `ZYBLanguageTick`): with YES and the language not
  ticked (Traditional: its data installed), the settings patch that ticks it (`languages.cycle`)
  is queued (`Queued`; `-setLanguage:` works once it is applied); `NoData` without Traditional's
  data (nothing written); `Failed` for English / Next; NO only reports. `-setTraditionalMethod:` (Zhuyin, 粵拼, else
  pinyin) and `-setTraditionalTable:` (`ZYBMenuCommandTableNumber`; a number of `ZYBTableCount` or
  more fails) are SET_INPUT_STYLE bits 3-5 (`dispatch_set_input_style`, as server_app.cc reads them).
  Menu commands 18-25: Traditional, English letters, Zhuyin, 粵拼, Cangjie 5, Cangjie 3, Quick 3,
  Array 30. The menu holds the ticked languages and methods only.
* **Composition only (PR #88).** `ZYBClientCapabilityCompositionOnly`; `ZYBKeyResult.compositionOnly`
  when the answer has nothing to offer but the text typed.
* **The settings program is told of a switch.** While a control subscriber is connected (the
  settings window is open), a language or method switch saves `input_state.json` after the settings
  writes queued before it, then posts the distributed notification `<bundle id>` +
  `ZYBInputStateChangedSuffix` (no object, no payload; none for a process without a bundle id).
* **Voice (issue #78).** The text `takeVoiceStatus` hands over is counted for the Profile page
  (`SessionManager::count_voice_commit`), with who recognized it and the built-in model's time.

## Voice input (ZYBVoice.mm, voice/)

`zhiyi-bridge` itself knows only the interfaces of `zyb_voice.h` and links nothing of
`mac/voice`; without `ZHIYI_VOICE` the voice classes of `ZhiyiBridge.h` do nothing and
`ZYBSystemVoiceDevices()` is nil. With it:

| Library | What |
|---|---|
| `zhiyi-bridge-voice` | `voice/voice_feature.cc`: `VoiceHooksMac` behind `zyb::VoiceFeature`, over any environment and microphone; the voice key reader |
| `zhiyi-bridge-voice-system` | `voice/system_devices.mm`: `ZYBSystemVoiceDevices`, the only reference to the real microphone, permission and voice bar window |

A service started without `voiceDevices` has no voice input and its sessions get neither voice
capability. Voice is started after the session manager, told every applied settings change before
`Core::config` shows it, stopped right after the control server (exit and data folder move), and
made anew when the engine starts again.

Tests: `zhiyi_bridge_voice_test` (a made-up microphone, recognizer, permission and voice bar:
settings, keys, results, exit order, data folder move), `zhiyi_bridge_voice_symbols_check` and
`..._bundle_symbols_check` (`tests/no_devices_check.cmake`: test programs hold no code that could
reach a device).

## Offline translation

`MachineTranslator::instance()` (`server/src/machine_translator.h`) is asked by `SessionManager`
for the candidates the language pack has no translation for; the model server and its thread are
described in `mac/core/tests/translation/README.md`. The bridge does two things (`ZYBCore.mm`):

* **Start**: `set_callback`. It runs on the translator's thread and only queues to the main queue:
  every session with `candidatesDidChange` is told (`notify_sessions`, as after a dictionary
  reload) and its shell fetches the page again. `refresh_candidates` adds the translations without
  touching the composition, so the page, the highlight and `candidateRevision` stay. It must never
  wait for the main thread: the exit sequence joins the translator's thread from there.
* **Exit sequence**, step `translator`, second after `control`: clear the callback, then
  `unload()`. A data folder move stops the core first, so no model server runs while the model is
  copied or the old folder is deleted; the next page that needs translating starts one from the
  new folder. `unload()` and not `stop()`: the process goes on with a new core. It also forgets
  every translation, so that none from the old folder's model is shown with the new core.

A process that is killed runs no exit sequence: the llama-server ends by itself, because it
watches the process named by `ZHIYI_PARENT_PID` (the patched runtime, `scripts/llama_server_pos`).

`zhiyi_bridge_translation_test` (in a made-up application whose `Contents/Helpers/llama-server` is
the fake of `mac/core/tests/translation`): a late translation fills the page without moving it; the
callback does not need the main thread; `-stop` and a data folder move leave no model server, and
no translation from before a move is shown after it.
Without `ZHIYI_TRANSLATION` the calls are the no-ops of `machine_translator_stub.cc`.

## Model plugins (kPluginRequest, ZYBPlugins.mm)

On Windows the settings program imports, confirms and deletes plugins on the files itself. On macOS
the input method does it, asked over the control socket (`kPluginRequest` 16 / `kPluginResult` 17,
JSON both ways), because a confirmation lets **the input method** give typed text and the microphone
to a program. Replies are `{"ok":true,...}` or `{"ok":false,"error":CODE,"detail":TEXT}`.

| `op` | Fields | Answer |
|---|---|---|
| `status` | | `available`, `reason` (why this process runs no plugins), `plugins` (the host's status by id) |
| `list` | `offset` | `plugins` (id, valid, name, version, description, declares, recorded, voice_recorded; of a voice plugin also voice_stream, voice_max_seconds; of a translation plugin also translate_sources, translate_targets), `next`, `more` |
| `reload` | | the plugins are read and started again |
| `inspect` | `id` | a job: command, env, program, signature, files, bytes, digest, `consent` `granted`/`needed`, `voice_ack` |
| `confirm` | `id` | a job: **the input method asks on screen**; `asked`, `voice_ack_needed` |
| `confirm_voice` | `id` | a job: the second question, for voice input |
| `import` | `file` (a name in `<user data>/plugins/.incoming/`, put there by the settings program) | a job: `id`, `version`; state `exists` with `installed_version`, `keep_both_id` when there is one already. `__pycache__`, `.DS_Store` and `._*` are not installed: the confirmation does not cover them |
| `import_commit` | `job`, `mode` `replace`/`keep_both` | the same job runs on |
| `import_cancel` | `job` | |
| `delete` | `id` | a job: out of the settings, stopped, folder and `local/plugin-data/<id>` to the Trash, consent forgotten. A program that has not ended in time leaves everything as it was (`trash_failed`; a replacing import: `replace_failed`) |
| `job` | `job` | `state` `running`/`waiting` (a question is on screen)/`exists`/`done`/`failed`, `result`, `error`, `done_bytes`, `total_bytes` |

One job at a time (`busy`). No request answers a question: the shell sets
`ZYBService.pluginQuestionHandler` (`mac/ime/App/PluginConfirmation.swift`), where not allowing is
the default; without a handler, or after ten minutes, the answer is no. What was shown is checked
again after a yes (`changed`). Processes started below the plugin guard are turned away from the
socket. **Limit:** another program running as the same user can still write the consent file in the
user data folder, or ask over the socket (and the person then sees the question).

## User skins

The skin format and its checks are the Windows ones (`data/skins/spec`, `skin_package.h`); the
macOS parts are the file work (`shared/src/skin_files_mac.cc`, `skin_manage.cc`), the pictures
(`skin_decode_mac.cc`, ImageIO) and `zhiyi-skin`. A skin zip and its pictures are untrusted input.

**In the input method.** `Config::skin` is applied by the server's `SkinLoader` (last good version
while the files are broken; `skin_status.json` in `<user data>/local/`). Every picture is decoded
when a skin loads (`ZYBSkin.mm`). While a skin is applied the runtime JSON has `skin_applied`
(and `skin_glass`), the skin's colours in `resolved_color_schemes`, its geometry in `layout`, its
font in `style`, and `skin_look` (`shared/include/cxxime/skin_look.h`: pictures, shadow, colours
with alpha) for the current candidate layout. The candidate window puts
`+[ZYBService beginSkinImageUse:]` / `endSkinImageUse:` around its own first decoding and drawing
of those pictures; dying in between turns that version's pictures off at the next start. Drawing
`skin_look` is the candidate window's part and is not done by the bridge.

**For the settings program: `Contents/Helpers/zhiyi-skin`.** No new control request: the settings
program runs the tool (it is `ZhiyiSettings.app/../zhiyi-skin`) and sends settings patches over the
control socket as it already does. Run from there the tool finds the input method's data, user data
folder (also after a data folder move) and control channel from the `Info.plist` around it.

With `--json` the answer is one JSON value on standard output; exit status 0 is success, 2 an
error. Standard output empty: the error is a line on standard error. Messages are
`{"zh": ..., "en": ...}`.

| command | answer |
| --- | --- |
| `list --json` | an array: the looks `@light`, `@dark`, then the skins: `id`, `name`, `name_en`, `origin` (`look`, `user`, `built-in`), `ok`, `base`, `warnings`, `in_use`, `author`, `version`, `description`, `folder`, `renamable`, `deletable`, `look` (five `#RRGGBB` for a swatch), `patch` (what choosing it writes) or `problem`; looks also `following_system` |
| `import <zip\|folder> [--id <id>] [--replace\|--rename] --json` | `ok`, `id`, `folder`, `replaced`, `id_taken` with `suggested_id` (ask: replace or rename), `ignored_files`, `errors`, `warnings` (`pointer`, `zh`, `en`), `error` |
| `remove <id> --json` | `ok`, `error`; `in_use: true` when the skin is chosen (nothing is removed). The folder goes to the Trash |
| `rename <id> <name> --json` | `ok`, `error` |
| `validate <folder\|id> --json` | `ok`, `folder`, `id`, `errors`, `warnings` |
| `where` | the user's skins folder (plain text) |

Choosing is a settings patch, not a command: send the entry's `patch`
(`{"skin":"","theme":"moon_light"|"moon_dark","theme_follow_system":false}` for a built-in look,
`{"skin":id,"theme":base}` for a skin). Follow the system:
`{"theme_follow_system":true,"skin":""}`. After replacing the skin in use send the patch `{}`
(the loader reads it again). Before removing the skin in use send `{"skin":""}`, then `remove`.
(`apply` and `reset` do the same from a terminal; `new` copies a template. There is no `preview`
on macOS yet.) What the person picks in a file panel is read by a child process of the settings
program; whether macOS then asks again for that folder has not been tried on an installed app.

Tests: `mac_skin_test` (management with hostile archives, pictures, crash guard, loader, look,
tool) and `zhiyi_bridge_skin_test` (tool, control socket, engine, runtime JSON). Neither puts
anything into the real Trash.

## Input schemes

Shuangpin and aux-code packs have the Windows format and checks (`scheme_package.h`,
`shuangpin_compiler.h`, `safe_zip`), and the same management code (`settings/scheme_manager.cc`,
`scheme_choices.cc`). A scheme zip is untrusted input.

**In the input method.** `engine.shuangpin_scheme` and `advanced.aux_code_scheme` name a built-in
scheme or `custom:<id>`; the engine loads the pack from `<data folder>/schemes/` itself.

**For the settings program: `Contents/Helpers/zhiyi-scheme`.** No new control request, as for
`zhiyi-skin`: run from inside the app the tool finds the data and the user data folder from the
`Info.plist` around it. Every command below answers one JSON object on standard output; exit status
0 is done, 1 refused, 2 usage. A message is a key of the strings files with its `args`.

| command | answer |
| --- | --- |
| `list` | `ok`, `shuangpin` and `aux`: `ref` (the setting's value), `id`, `builtin`, `label_key`, `name`, `name_en`, `version`, `author`, `license`, `format`, `folder`, `state` (`ok`, `warnings`, `failed`, `changed`, `not_checked`, `no_data`), `warnings`, `error`, `can_delete`, `can_export`, `selectable` |
| `import <zip\|table> [--replace\|--rename] [--column <n>]` | `ok`, `kind` (`shuangpin`, `aux`), `id`, `ref`, `id_taken` with `free_id` (ask: replace or keep both), `replaced`, `renamed`, `issues` (`error`, `key`, `args`, `where`), `ignored_files`, `error_key`, `error_args`. A file that is not a zip (by its first bytes and its name) is a plain aux-code table (Windows 1.9.1, #91), converted with the settings' `tables.import_max_bad_ratio`: then also `converted`, `format`, `encoding`, `chars`, `skipped`, `skipped_examples`; a CSV of several schemes answers `needs_column` and `columns` (nothing done; ask which, then import again with `--column <index>`, 0 = the first) |
| `export <kind> <ref> <zip>` | `ok`, `error_key`, `error_args` |
| `remove <kind> <ref>` | `ok`, `fallback`. The folder goes to the Trash |
| `check <kind> <ref>` | `ok`, `issues` |
| `view <kind> <ref>` | a shuangpin scheme: `ok`, `error`, `keys` (`key`, `initials`, `finals`), `zero_initials`, `exceptions`, `single_key_codes`, `erhua_key`; an aux table: `ok`, `error`, `lines_read`, `skipped`, `characters`, `common_total`, `common_covered`, `max_code_len`, `samples` |

Choosing is the settings patch. After replacing the pack in use send the patch `{}`. Before removing
the pack in use save the default (`xiaohe_shuangpin`, `components`), then `remove`: the tool does
not look at the settings. `validate` and `compile` (the Windows command line, and the build of the
dictionaries) are unchanged.

Tests: `mac_scheme_manage_test` (the commands over hostile and good packs; nothing goes into the
real Trash).

## The control server (ZYBControl.mm)

The settings program talks to the running engine over the Unix domain socket of `mac/control`
(`cxxime::ControlServer`, `ipc/src/control_server_posix.cc`), as the Windows settings program talks
to `zhiyi-server` over its pipe. The wiring is `ServerApp`'s (`server/src/server_app.cc`):

* **Mutations** (`kPatchUserConfig`, `kReplaceUserConfig`) go to `ConfigWriteCoordinator::submit`
  of the core: the same writer thread that takes the style keys' and the menu's patches
  (`enqueueConfigPatch`), so a change from the settings program is prepared, written, applied to the
  `SessionManager` and reported by `configDidChange` exactly as those are. The answer carries the
  writer's errno (`EILSEQ` not JSON / not an object, `EACCES` the file cannot be written, ...).
* **Requests**: `kLexiconRequest` -> `handle_lexicon_control_request`, `kUserBackupRequest` ->
  `UserBackupService`, `kWordListRequest` -> `WordListService`, over the core's `SessionManager`
  (and writer, for the backup import); `kDataFolderRequest` and `kPluginRequest` (below). Other kinds are not answered (the server closes the
  connection).
* **Snapshots**: every configuration the writer applied is published (`publish_snapshot` with
  `to_runtime_json()`) from the writer's apply handler, whoever queued it: a patch from the menu
  reaches the settings program's subscribers as well.

**When it runs.** `ZYBServiceConfiguration.controlChannel` (`"dev"` / `"release"`, `CHANNEL` of
`mac/package/product.env`) and `runsBackgroundWorkers` YES. Empty channel (the default) or no
background workers: no server, no socket. The socket is
`confstr(_CS_DARWIN_USER_TEMP_DIR)/zhiyi-<channel>.sock` (`cxxime::control_socket_path`); the tests
inject another folder (`controlSocketDirectoryForTesting`, private: `ZYBInternal.h`). The choice is
`zyb::control_socket_path_for(channel, folder)`, the only place `Core::start` takes the path from
(a pure function, so the default can be tested without binding the user's folder).

**Start.** After the settings writer, before the config patch handler (ServerApp's order), with the
current runtime JSON as the first snapshot. A server that cannot start is logged (os_log, category
`bridge`, with the errno) and the engine runs without it: the start of the service does **not** fail.
The reasons: another process of the same channel owns the socket (`EADDRINUSE`: an input method
process that has not ended yet), the folder is not the user's or not private (`EACCES`), something
that is not a socket is at the path (`EEXIST`), a channel that is not a name (`EINVAL`).
`Core::control_running()`, `control_start_error()` and `control_socket_path()` say what happened.

**Stop.** First step of the exit sequence (`-stop`), before anything the handlers use is taken
down: `ControlServer::stop` wakes every client thread and waits for the handlers that run (a
mutation waits for the writer, which is stopped last, so a mutation accepted before the stop is
written and applied, not cancelled). Then the socket file is removed (only if it is still this
server's).

**Threads.** The handlers run on the server's client threads, never on the main thread; they take
the `SessionManager`'s and the writer's own locks. `publish_snapshot` never waits for a subscriber.

## Tests

```sh
cmake --build <build> --target zhiyi_bridge_control_test zhiyi_bridge_bundle_link_check
ctest --test-dir <build> -R 'zhiyi_bridge'                  # needs the mac_core_data fixture
<build>/mac/bridge/tests/zhiyi_bridge_control_test --list   # the names; run one by naming it
ZHIYI_TEST_DATA_DIR=<build>/mac-core-test-data <build>/mac/bridge/tests/zhiyi_bridge_control_test --bench 5
```

The test sets `HOME` and `ZHIYI_HOME` to a new folder under `TMPDIR`, makes its sockets in a new
folder of mode 0700 under `TMPDIR` (or `/private/tmp` when `TMPDIR` is too long for `sun_path`), and
never binds the user's temporary folder. Every wait that must end is bounded (`HANG`, exit 3).

| Test | What it shows |
|---|---|
| `subscribe_gets_the_initial_snapshot` | a `ControlClient` gets revision 1 = `runtimeConfigJSON`; socket 0600; typing while subscribed; the socket file is gone after `-stop` |
| `merge_patch_is_applied` | a patch through the socket: result (revision 2), `default.json` on disk (merged, the overlay kept), the subscriber's snapshot, `configDidChange`, `runtimeConfigJSON`, the page size of a new composition (the `SessionManager`); `ControlClient::patch_user_config`; a patch through `enqueueConfigPatch` reaches the subscriber; `replace_user_config` (the file becomes the text sent: a key it lacks is gone) |
| `bad_patch_is_refused` | not JSON, not an object (patch and replace): `EILSEQ`; a read-only user folder: `EACCES` (the writer's errno, not a constant); nothing changes: file, revision, `runtimeConfigJSON`, no `configDidChange`, no snapshot to a subscriber, page size; a good patch afterwards works |
| `requests` | lexicon add + query through the socket (the word is then typed in a session), word lists `kList` and `kQueryWords`, backup export (an archive on disk) and inspect of it |
| `stop_with_a_mutation_in_flight` | a patch held in its handler (test hook) 400 ms after `-stop` began: stop waits for it and returns right after (asserted: 350 ms <= stop < 1400 ms); the patch succeeds and is on disk; then no socket. The server is stopped **first**: candidates picked just before the stop are saved by the exit sequence (`learning_pinyin.tsv`), and that file is not written while the handler is held, only after (the save worker's own save of them is due 1.5 s after the last pick; when the machine was so slow that the hold ended later than 1.3 s after the picks, this part is printed as "not judged" instead of checked) |
| `stop_with_a_request_in_flight` | the same for a lexicon request held 200 ms, with a subscriber, a client that sent half a header and an idle connection: all are closed, the request is answered (asserted: 150 ms <= stop < 1000 ms) |
| `stop_under_load_and_descriptors` | 3 cycles of start / 4 threads of requests and patches / stop: stop returns (only "it ends" is checked, within 60 s: it waits for the patches in flight, which wait for an fsync; much longer under ThreadSanitizer; promptness is the two tests above), no descriptor left after a cycle (counted again for up to 3 s when the count differs; a descriptor left behind is printed with its kind, path, Unix socket names and inode) |
| `second_core_does_not_take_over` | a second process (a child of the test) on the same channel: starts, types, has no control server (`EADDRINUSE`, and `control_socket_path()` is the path it tried); the first's socket (same inode) and subscriber are untouched and served |
| `control_failures_do_not_stop_typing` | folder 0755 (`EACCES`), bad channel (`EINVAL`), a file at the path (`EEXIST`), no channel (no server): the engine starts, types and applies patches, and `control_socket_path()` is the path it tried (empty for a bad or no channel); no background workers: no server; stop and start again: the socket is made again |
| `socket_path_choice` | `control_socket_path_for`: no folder -> the user's temporary folder (`confstr`, read by the test on its own) + `zhiyi-<channel>.sock`; a folder -> that folder; a channel that is not a name -> empty. Nothing is bound |
| `apply_failure_publishes_nothing` | a patch whose apply fails (test hook `failApplyForTesting`) is written to `default.json`, but there is no `configDidChange`, no snapshot to a subscriber, no new revision, and a new composition pages by the old size; a later patch is applied and published |
| `laya_log_only_without_the_model` | "the context model is not built" is logged only by a build without the model, and only when `laya.rank`, `laya.compose` or `laya.next_words` needs the built-in model (an old `laya.enable` reads as the first two) |
| `zhiyi_bridge_control_leaks` | (ctest, Release builds only) the patch, request and stop tests under `leaks --atExit`: no leaked block |
| `zhiyi_bridge_bundle_link_check` | the merged archive alone links (a library missing from its list is a build failure) |

`zhiyi_bridge_control_test --bench N` prints the typing latency with and without a stream of patches
through the socket; it is a measurement, not a test (no verdict is asserted).

**ThreadSanitizer suppression.** The test binary carries one (`__tsan_default_suppressions`):
`race_top:` nlohmann's `lexer::scan_number`, that is a report where `scan_number` itself made one
of the two accesses (its top frame), not any report with it somewhere in a stack. The report it
covers: a "race" between the `errno` read of `recv_some` in a test client thread and the
`errno = 0` of `scan_number` (top frame) in a server thread that had already ended. On macOS
`errno` is in the thread's pthread structure, whose memory is reused for a new thread without TSan
resetting its shadow; both accesses are to `errno` (4 bytes) and the threads never overlap: not a
race. `scan_number`'s own accesses are `errno` and its lexer, which is local to one parse, so the
suppression can hide only a race on those. Another `errno` report of the same kind elsewhere would
make a TSan run fail.

**Sanitizer descriptors.** A sanitizer opens three pipes to its symbolizer (`atos`) the first time
it symbolizes a stack, also for a report it then suppresses (the suppression is matched against the
symbolized frames), and keeps them: they would look like descriptors leaked by a cycle of
`stop_under_load_and_descriptors`. The test therefore symbolizes one frame at its start under a
sanitizer (`__sanitizer_symbolize_pc`), so the pipes exist before anything is counted, and it names
any descriptor left behind instead of only counting. (Where `atos` does not answer, run the test
under the sanitizers with `symbolize=0`.)

**Order of the exit sequence and the saves.** The exit sequence names its steps (`exit_step`);
`exitStepHookForTesting` (private, `ZYBInternal.h`) records them, and
`stop_with_a_mutation_in_flight` checks the whole order, `control` first, and that only `control`
had begun while the handler was held. The same test also types an English word before the stop and
checks that neither `learning_pinyin.tsv` nor `learning_english.json` is written while the handler is
held; each file is judged only while its own timed save cannot have come due (1.3 s after the first
pick, 2.7 s after the word), otherwise "not judged" is printed.

### Limits

* **A second process never takes the channel over later.** When the first input method process ends
  while the second still runs, the second has no control server for the rest of its life (the
  start is tried once). Not a problem for the normal case (macOS runs one process of an input
  method; an old one is killed before the new one starts, and its stale socket is cleaned up by the
  lock of `mac/control`), but a retry is not implemented.
* The **default socket folder** (`confstr`) is not bound by any test (it is the user's real one; a
  running input method could answer). The path choice is tested (`socket_path_choice`), and that
  `Core::start` takes its path from `control_socket_path_for` only is proven for an injected folder
  (every socket test), not for the default one.
* **Leaks**: `zhiyi_bridge_control_leaks` runs some of the tests under `leaks --atExit` (Release
  builds; not in sanitizer builds). It finds blocks nothing points to at the end; a block still
  referenced (a cache that grows) is not a leak to it.
* A real failure of `apply_config` is not caused by any test (there is no way from outside the
  session code); the test hook stands in for it.
* The handlers themselves (lexicon, word lists, backup, the writer) are the session code's and are
  tested in `mac/core/tests`; here only that each request reaches its handler over the socket, with
  one or two operations each. A backup **import** through the socket is not run.
* A handler cannot be interrupted: a request that hangs (a backup of a huge folder) delays `-stop`
  (`mac/control/README.md`).
* A mutation that arrives through the socket while `-startWithConfiguration:` has not returned yet
  is applied and published, but its `configDidChange` is dropped (the service does not know the new
  core yet; the same holds for any patch in that window). `runtimeConfigJSON` read after the start is
  right. Not tested.

## Moving the user data folder (ZYBDataMove.mm)

The counterpart of the Windows settings program's "Data location" card
(`settings/editor_data_folder.cc`, `settings/data_move.cc`). On macOS the settings program cannot
stop the engine of another process, so **the input method moves its own data**, asked over the
control socket with a new request pair (`kDataFolderRequest` 14 / `kDataFolderResult` 15 of
`ipc/include/cxxime/control_protocol.h`, macOS only: the Windows server does not handle them and
nothing on Windows sends them).

**The pointer.** The data of a channel is `<home>/Library/Application Support/<name>/`, or after a
move `<chosen>/<name>/`. The choice is the preference `UserDataFolder.<name>` in the domain of the
input method's bundle identifier (`platform::read_preference`; under `ZHIYI_HOME` a file in the
tests), so the dev and release channels never share data or pointer.
`+[ZYBService defaultUserDataDirectoryNamed:]` reads it (`datamove::resolve`): a pointed folder
that is missing, not a folder or not writable is logged and the default is used (typing never
depends on the pointer). The service can move data only when it was started on a folder that
`resolve` gave for its channel (`remember` / `name_for`); a folder of a self-test cannot be moved
(`not_movable`).

**The request** (JSON, `ZYBDataMove.h` documents every field and error):

* `query`: the folder in use, the default, `is_default`, `movable`, the pointer and whether it is
  unusable now, the size, and `last_move` (id, state, mode, from, to, error, bytes, files left).
* `check` (`target` or `default`): whether `<target>/<name>/` can take the data. Refused, in this
  order: `not_movable`, `busy`, `bad_request`, `not_a_folder`, `inside_current`,
  `contains_current`, `inside_app` (the bundle, or `<x>.app` of the read-only data),
  `inside_other_data` (a folder above the target holds Zhiyi data: the other channel's data,
  wherever it was moved; or `~/Library/Application Support/` other than the channel's own
  `<name>/` there: the other channel's default, other apps' folders), `system_folder`
  (`/` and `/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/private/etc`, `/private/var`,
  `/cores`, `/dev`, `/Applications`), `caches_folder`, `protected_folder` (Desktop, Documents,
  Downloads, iCloud Drive, CloudStorage, Containers, Group Containers, Trash: TCC prompts or
  another owner), `temporary_folder` (`/private/tmp`), `network_volume`, `removable_volume`,
  `target_not_folder`, `target_not_empty`, `not_writable` (a probe file, removed again),
  `no_space` (size + 64 MB). A check writes nothing that stays.
* `move` (`target` or `default`, `mode` copy / use_existing / replace): the same checks plus
  `needs_mode` (Zhiyi data is there and the mode is copy) and `no_existing_data`. The folder in
  use chosen again only writes the pointer (`switched_only`, nothing stops). Otherwise the status
  becomes "scheduled" and the answer (`accepted`, `move_id`) is **written before** anything stops:
  `on_data_move` only queues the move on the main queue, and the stop of the core waits for the
  client thread that writes the answer.

**The move** (`ZYBService.mm`, main thread unless said): stop the core (its whole exit sequence:
every save is written) -> copy on the service's serial move queue (each file `O_EXCL`, written,
`fsync`ed, compared by size; links copied as links; replace first renames the data that is there to
`.<name>.zhiyi-replaced`) -> write the pointer -> start a core on the new folder with the service's
own start (`restartCoreAt:`, same parameters; it then queues `configDidChange` with the new
folder's settings, so the shell applies them as after any settings change) -> on the queue: delete
the replaced data and the old folder (files that cannot be deleted are counted: `left`) -> "done".
A failure **before the switch** (copy, pointer, new core does not start) removes what the copy
made and puts replaced data back **on the move queue** (never the main thread, and once only:
`undo_once`), restores the old pointer and starts the core on the old folder; the status says
"failed" with `copy_failed` / `cancelled` / `switch_failed` / `start_failed`. `-stop` during a move
cancels the copy (checked before each file and each 1 MB block), waits for the queue, undoes a copy
that was not switched (once), and starts nothing ("failed"/"stopped"); after the switch (the old
folder is being deleted) it undoes nothing: the new folder is the data. The settings program sees
the socket go away and come back with a new epoch (a subscribed `ControlClient` reconnects).

**A copy that did not finish** (the process ended in the middle) is not Zhiyi data: the copy
writes `.zhiyi-incomplete` into the target before the first file and removes it after the last
(`has_zhiyi_data` is false while it is there), so a later check refuses that folder
(`target_not_empty`) instead of offering "use the data there" for half of it.

**The experience log** (`cxxime::ExperienceLog`, one object of the process) kept the logs folder
of its first run, so after a move it wrote into the deleted old folder. `Core::start` now calls
`ExperienceLog::begin_new_run()` (a new method of the shared engine, additive; Windows never
calls it: its server is a new process after a move): the next `configure` starts a new run in
`<user folder>/logs/`, as a new process would.

**Swift side** (mac/settings): `Sources/Core/DataFolder.swift` (the typed client over
`SocketBackend`, the error-to-text mapping, `DataFolderFlow`: pick, check, confirm, the mode
question, wait through the restart, the result; a move under way when the card opens is followed
to its end; an answer about another move, newer or older, which only a new process of the input
method gives, ends the wait without a verdict; Default is offered whenever a folder was chosen, also
one that is not there now, as on Windows), `Sources/App/DataFolderCard.swift` (the card:
`NSOpenPanel`, alerts, progress), `Tests/DataFolderTests.swift` (tests against the Swift fake
server, `FakeControlServer`, and a scripted transport for the waiting rules).

### The end of the process, a lost engine

**The context model at exit.** `+[ZYBService finishModelLoadsForExitWithTimeout:]` waits for the
model loads that run on the engine's own threads and starts no new one
(`cxxime::finish_model_loads_for_exit`, `laya_rerank.h`; YES at once in a build without the
model). A process calls it after `-stop` and before it ends through `exit`; NO means a load is
still running, and the process then ends with `_exit`. `-stop` itself does not wait: a service can
be started again, and the wait is for the end of the process. The app's side is in
`mac/ime/App/README.md` ("How the process ends"), the tests in `mac/core/tests/laya_model`.

### Data move tests (`zhiyi_bridge_data_move_test`)

Everything under a new folder of `TMPDIR` (`HOME` and `ZHIYI_HOME` point there; the pointer is a
file under it), sockets in a new 0700 folder; the folder is removed at the end. `/private/tmp` and
the volume kind come from a test hook (`TestHooks`: `allow_private_tmp`, `volume_kind`,
`free_bytes`, `fail_after_files`, `fail_pointer_write`, `step`).

| Test | What it shows |
|---|---|
| `pointer_per_channel_and_fallback` | the key names the channel; two channels keep their own pointers; a pointed folder that is missing, a file, or not writable falls back to the default (and a service started on that types); choosing the default again then only drops the pointer (`switched_only`, the same core keeps running) |
| `query_and_not_movable` | every query field; `bad_request` (unknown operation, move without mode, check without target, a relative path); a service started on a folder that is not its channel's: `not_movable` |
| `every_refusal` | each error code above, for check and for move (the service keeps running); the free-space margin; nothing left behind by a check (the probe, a folder it made) |
| `move_copy_and_back` | copy: the steps in order (stopped, copied, started, deleted), the copied tree equal to the old one (nested folders, a link, a file larger than the copy buffer, modes), the pointer, a core on the new folder, the old folder gone; a subscribed client reconnects and sees a new epoch; an old session is invalid; typing works and saves to the new folder; then back to the default (pointer removed) |
| `move_use_existing` | the data that is there is used as it is; the old data deleted |
| `move_replace` | the current data replaces what was there; the replaced data is gone |
| `failures_restore` | a copy failing in the middle (copy and replace), a pointer that cannot be written, a new folder that does not start: the old data in use and unchanged, the target as before (replaced data put back), the pointer as before, typing works, status "failed" with its error. A new folder that does not start writes its own `logs/problems.log` there (checked, kept: it says why) |
| `leftovers_counted` | old files that cannot be deleted are counted in `last_move.left` |
| `stop_during_copy` | `-stop` while the first file is copied: the copy ends before the next file, nothing stays, no pointer, status "failed"/"stopped", nothing restarted |
| `stop_after_copy` | `-stop` after the copy finished, before the switch: the copy is undone, the same |
| `answer_comes_before_the_stop` | the move's answer reaches the client although the core that writes it stops right after |
| `stop_while_deleting` | `-stop` while the old folder is deleted (after the switch): the new data stays complete, the pointer names it, `+defaultUserDataDirectoryNamed:` gives it, status "done", nothing restarted |
| `stop_while_undoing` | `-stop` while a failed replace is undone: one undo only (a second would delete the data put back), the data that was there is back exactly, nothing restarted |
| `partial_copy_is_not_data` | a copy stopped in the middle (two of five Zhiyi files there) is not Zhiyi data: check refuses it in every mode; a finished copy has no marker and is data |
| `engine_lost_after_failed_restart` | the new folder does not start and the old one cannot be started again either (its `default.json` broken at the "stopped" step): `engineLost`, not running, another service of the process can start, and this one starts again once the file is repaired, which clears `engineLost` |
| `stale_config_not_delivered` | settings whose delivery is queued for the main thread are dropped when their core has stopped, or another core has replaced it, by then |
| `experience_log_follows` | experience program on: after a move the new folder's `logs/experience.jsonl` gets a new "start" record and the health record of the stop; nothing is written to the deleted folder; a second service on another folder in the same process logs into its own folder |

`move_use_existing` also checks that `configDidChange` is called once, on the main thread, with the
new folder's settings; `failures_restore` that every undo ran once and off the main thread;
`stop_during_copy` / `stop_after_copy` that `-stop` returns only after the move queue is done;
`every_refusal` covers `inside_other_data` and that Application Support itself is not refused (the
channel's own default, also when the data is elsewhere).

### Limits (data move)

* The **real volume classification** (`removable_volume`, `network_volume` from the system's
  volume properties) is replaced by a test hook in every test that needs it; one check per run
  uses the system's answer for a local folder only.
* The **bundle identifier domain** of the pointer in the real app (the tests have no bundle
  identifier and use `platform::kPreferencesDomain`); the dev / release separation is proven by the
  key, not by two real bundles.
* **A process that ends in the middle of a move** is not run: the marker is proven with a copy
  stopped from a test hook, not with a killed process. A partial folder left that way is refused
  (`target_not_empty`); it is not cleaned up by itself (the user deletes it in Finder).
* `begin_new_run` also starts a new run when a core is started again on the **old** folder after a
  failed move (a second "start" record there). The query trace writer (`shared/src/query_trace_log.cc`,
  diagnostics only, off by default) is not checked for the same problem.
* **Progress during the copy** does not come from the input method: its control server is down
  while the data is copied, so `copied_bytes` is only seen at the end. The settings program counts
  what has arrived instead (`DataFolderMeasure` in `mac/settings/Sources/Core/DataFolder.swift`):
  every 200 ms, while `.zhiyi-incomplete` is in the folder the data goes to, the sizes of the regular
  files there (links not followed, `.DS_Store` left out), shown as `general.data_progress` against
  the size the check or `last_move.total_bytes` gave. With nothing counted yet, and for
  `use_existing`, the card says "Moving the data…". Tested with a scripted transport and made-up
  folders (`mac/settings/Tests/OpeningTests.swift`), not against a copy the input method makes.
* A **failed restart on the old folder** after a failure leaves no engine: the service then says
  `engineLost` (and gives up its place as the process's one running service), and the shell's
  `ServiceHost` treats that as a failed start and tries again at the next session, with its notice.
  Tested with a settings file broken during the move; the shell's side with
  `-loseEngineForTesting` in the app's `--selftest`. The notice window itself is not tested.
* The guard of the queued `configDidChange` and of the candidate refresh compares the core's
  address: a new core allocated where a stopped one was would pass it. Not tested.
* A new folder that does not start gets a `logs/problems.log` of its own (the failed start writes
  it before the switch back); it is left there, saying why.
* The "model built" side of the laya log test needs a `ZHIYI_LAYA=ON` build.
* The publish-on-failed-apply check uses the hook; a real `apply_config` failure is not caused.
* No test drives the Swift card (`DataFolderCard.swift`), it is only type-checked; its logic is
  `DataFolderFlow`, which is tested. The settings program shows it on its
  General page (`GeneralPage.swift`).
