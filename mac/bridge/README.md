# mac/bridge: the Objective-C++ facade of the engine

`ZhiyiBridge.h` is what the Swift input method (`mac/ime`) imports. It documents every call, value and
thread rule; read it first. The build model, the threads and the bridge's place in the app are in
[mac/ime/README.md](../ime/README.md). This file covers what lies behind the header.

- [Files](#files)
- [What the shell must know](#what-the-shell-must-know)
- [Start and exit](#start-and-exit)
- [The control server](#the-control-server-zybcontrolmm)
- [Settings changed by an AI app](#settings-changed-by-an-ai-app-zybmcpmm)
- [Voice input](#voice-input-zybvoicemm-voice), [Offline translation](#offline-translation)
- [Model plugins](#model-plugins-kpluginrequest-zybpluginsmm)
- [User skins](#user-skins), [Input schemes](#input-schemes), [Shape-code tables](#shape-code-tables)
- [Moving the user data folder](#moving-the-user-data-folder-zybdatamovemm)
- [Tests](#tests), [Known limits](#known-limits)

## Files

| File | What |
|---|---|
| `ZhiyiBridge.h`, `module.modulemap` | the public contract |
| `ZYBInternal.h` | `zyb::Core` and the conversions; private, never imported by Swift |
| `ZYBCore.mm` | `zyb::Core`: the start and exit sequences |
| `ZYBService.mm`, `ZYBSession.mm`, `ZYBValues.mm` | the Objective-C classes |
| `ZYBControl.mm` | the control server the settings program and `zhiyi-mcp` talk to |
| `ZYBMcp.mm` | the settings an AI app may see and change |
| `ZYBDataMove.h`, `ZYBDataMove.mm` | moving the user data folder |
| `ZYBPlugins.mm`, `ZYBSkin.mm` | model plugins; the check of a skin's pictures |
| `ZYBVoice.mm`, `zyb_voice.h`, `voice/` | voice input |
| `CMakeLists.txt` | `zhiyi-bridge`, and `libzhiyi-bridge-bundle.a`: one archive with everything under it, for the plain `swiftc` link |
| `check_header.sh` | `ZhiyiBridge.h` compiles from Objective-C and Swift 6 |
| `tests/` | see [Tests](#tests) |

`*.mm` files are found by a glob, so a new one needs only a new `cmake` run. A new C++ library under
the bridge must be added to the archive list in `CMakeLists.txt`; `zhiyi_bridge_bundle_link_check`
fails until it is.

## What the shell must know

* **Capabilities.** A session gets only what the shell declared (`ZYBClientCapability...`). Declare the
  expanded panel only when the candidate window draws it, and composition-only only when the marked
  text shows the typing.
* **The text around the caret** is read only when `contextReadUnits` (not 0), `autoPairWanted` or
  `caretBeforeWanted` say so. They follow the running settings and are 0 or NO without a running engine.
* **A private box** is reported with `-setPrivateInput:` whatever is switched on. A key passes
  `typedMayBeLogged` YES only when the shell asked and the box is not private; otherwise the diagnostic
  log gets times only.
* **An answer the bridge cannot trust is dropped**, not passed on: a panel whose cells and places
  differ in number, a range outside the text, a caret move the rules do not allow.
* **Traditional Chinese** is a language inside the one input source: `-setLanguage:`,
  `-setTraditionalMethod:`, `-setTraditionalTable:`. An open composition is committed as typed. A
  language the user has not ticked changes nothing.
* **The state of each application** (`input_methods.memory_scope` "app"). Create a session with the bundle
  identifier of its application, or say it with `-setApplicationIdentifier:`. Only a digest is kept. Report a
  private box before any key, menu choice or switch in it: they are remembered for the application otherwise.
* **The key of 混输** (`shortcuts.mixed`) is read in `-processKeyCode:`. Pass `NSEvent.isARepeat` as
  `isRepeat`, or a held key goes to and fro.
* **Another method** (`-switchInputMode:`, `-setPinyinStyle:`, `-setTraditionalMethod:`,
  `-setTraditionalTable:`): with `ZYBClientCapabilityMethodCommit` what was being typed goes in, and
  `ZYBStatusResult.committed` is a whole answer to apply like a key's. A menu choice that takes two calls
  has it in one of them: look at both.
* **Tapped modifiers.** With `shortcuts.select_second_third` a tapped Shift or Control picks a candidate, and
  the answer to its key-up has the `commitText`. So every modifier goes to `-processKeyCode:` down and up, by
  its left or right key code. A shortcut the shell runs itself is told with `-noteShortcut`, or the modifier
  held with it counts as tapped.
* **Composition only** (`ZYBKeyResult.compositionOnly`): nothing to offer but the typed text. The
  shell then hides the candidate window. Having no candidates is not the same: the window stays and
  shows the typed line.
* **Light and dark.** With a skin that follows the system the core watches the system's appearance
  itself; `systemAppearanceDidChange` is for a shell that notices first.
* **A language or method switch** while the settings window is open saves `input_state.json` and posts
  the distributed notification `<bundle id>` + `ZYBInputStateChangedSuffix`, without a payload.

## Start and exit

The order is that of the Windows `ServerApp`. The control server is the last to need everything, so it
starts after the settings writer, the plugins and the MCP service, and stops first.

The exit sequence (`-stop`), by the names a test sees: `control`, `plugins`, `voice`, `correction`,
`memory`, `translator`, `uni`, `continuation`, `maintenance`, `monitor`, `phrases`, `aux_codes`, `english_learning`,
`experience_log`, `candidate_preferences`, `saver`, `input_state`, `profile_stats`, `patch_handler`,
`writer`. Three reasons behind it:

* Everything that could wait for a plugin's answer is freed before it is joined.
* What asks 高级模型 (改错, 记忆) stops before the queue of its requests (`uni`), and that before the
  sessions 混输 answers to.
* The writer stops last, so a change accepted before the stop is still written and applied.

**The context model at exit.** `-stop` does not wait for model loads, because a service can be started
again. A process that ends calls `+[ZYBService finishModelLoadsForExitWithTimeout:]` after `-stop`; NO
means a load still runs, and the process must end with `_exit`. See
[mac/ime/App/README.md](../ime/App/README.md), "How the process ends".

## The control server (ZYBControl.mm)

The settings program and `zhiyi-mcp` talk to the running engine over the Unix domain socket of
[mac/control](../control/README.md).

| Request | Goes to |
|---|---|
| `kPatchUserConfig`, `kReplaceUserConfig` | the settings writer (`ConfigWriteCoordinator`), the same one the menu and the style keys use. The answer carries its errno: `EILSEQ` not a JSON object, `EACCES` the file cannot be written |
| `kLexiconRequest`, `kWordListRequest`, `kUserBackupRequest` | the user dictionary, the word lists, backups |
| `kListToolsRequest` | reading a word list with alternatives in it, and the preview of a phrase template (`mac/core/list_tools.h`); macOS only |
| `kClearAppLanguages` | forgets the input states kept per application. No payload; the answer is a mutation result |
| `kMcpRequest` | `McpService` |
| `kMemoryRequest` | the notes of 记忆 (`ipc/include/cxxime/memory_control.h`) |
| `kDataFolderRequest`, `kPluginRequest`, `kUniRequest`, `kOwnVoiceRequest` | the data folder, the model plugins, the server of 高级模型 and the voice sample; macOS only, so numbered from 100 |

Every configuration the writer applied is published to all subscribers, whoever asked for it. After the
dictionaries were loaded again the same settings are published once more, as a new revision.

**`default.json` changed by hand.** The writer reads the file again before each write
(`ConfigStore::read_hand_edits`), so a save keeps what was changed there and puts it in force. The empty
patch `{}` does the same without changing the file. When both changed the same key, the save wins. A file
that is not valid settings (this is logged) or is over 64 KiB is not taken over, and the next save that
changes something replaces it.

**When it runs.** `ZYBServiceConfiguration.controlChannel` is `dev` or `release` and
`runsBackgroundWorkers` is YES. The socket is `zhiyi-<channel>.sock` in the user's temporary folder.

**A server that cannot start does not stop the engine.** It is logged (category `bridge`, with the
errno) and typing works; the settings program then cannot connect. The start is tried once: a second
input method process on the same channel has no control server for the rest of its life, also when the
first one ends.

**Threads.** Handlers run on the server's client threads, never on the main thread. `-stop` waits for
the handlers that run and cannot interrupt them.

## Settings changed by an AI app (ZYBMcp.mm)

`zhiyi-mcp` (`Contents/Helpers/zhiyi-mcp`, `tools/zhiyi_mcp`) is started by the AI app. It only passes
messages on: every check is made in the input method, by `McpService` (`server/src/mcp_service.h`). What
users and AI apps see is in [docs/settings-mcp.md](../../docs/settings-mcp.md).

* The rules for each setting are the C++ ones of `settings/` (library `cxxime-settings-model`,
  `cmake/ZhiyiMcp.cmake`), with `data/settings_catalog.json` as the list of what may be seen or changed.
  The settings program has its own Swift copy of the rules: change both.
* The switches (`playground.mcp`) are checked again inside the settings writer, and are not in the
  catalog, so an AI app cannot turn itself on.
* A change goes through the settings writer and is published like any other. The record is
  `ai_changes.json` in the user data folder and is part of a backup.
* A Mac has one graphics processor, so there are no card tests.
* The tests start `zhiyi-mcp-for-tests`, which takes `--socket`. It must never be in an app
  (`mac/package/mcp_checks.sh`).

## Voice input (ZYBVoice.mm, voice/)

`zhiyi-bridge` knows only the interfaces of `zyb_voice.h` and links nothing of `mac/voice`. Without
`ZHIYI_VOICE` the voice classes do nothing and `ZYBSystemVoiceDevices()` is nil. With it:

| Library | What |
|---|---|
| `zhiyi-bridge-voice` | `VoiceHooksMac` behind `zyb::VoiceFeature`, over any microphone; the voice key reader |
| `zhiyi-bridge-voice-system` | `ZYBSystemVoiceDevices`: the only reference to the real microphone, permission and voice bar |

The split keeps test programs free of any code that could reach a device;
`tests/no_devices_check.cmake` checks their symbols. A service started without `voiceDevices` has no
voice input.

* **The text while speaking** (`voice.text_in_box`): `-takeVoiceStatusWithTextInBox:` with YES answers the whole
  text so far while it listens or recognizes, and the voice bar does not show it. It may become shorter or
  empty; only a "done" state has the final text, once. The setting is read by the shell, from
  `runtimeConfigJSON`, because only the shell knows whether the box can show marked text.
* **The whole text in one string.** A recording gives up to 8000 bytes of UTF-8 (`kMaxVoiceTextBytes`, issue #124);
  Windows sends it in two fields to a client with `kClientCapabilityLongVoiceText`. Here the bridge sets that bit
  itself and `ZYBVoiceStatus.text` is all of it.
* **The voice key gives way** to a Shift or Control that picks a candidate: set
  `ZYBVoiceKeys.candidatesToPick` before each call but `-focusLost`, and give the key-up to the voice keys
  before the engine, which ends the composition with it.

**The voice sample** (`kOwnVoiceRequest`, `VoiceFeature::own_voice`). On Windows the settings program records it.
Here the input method does: the microphone's permission is its own, so the user is asked once, and the settings
program never touches a microphone. JSON both ways; neither the sound nor its place is in an answer.

| Request | What |
|---|---|
| `{"op":"status"}` | the answer below. While recording, ask several times a second: what nobody asks about for 5 s is dropped |
| `{"op":"record"}` | opens the microphone, for at most `voice.own_voice_sample_max_seconds` |
| `{"op":"stop"}` | checks what was recorded (`voice.own_voice_sample_min_ms` of speech) and saves it in place of the old one |
| `{"op":"cancel"}` | drops it; the old one stays |
| `{"op":"delete"}` | deletes the sample |

The answer is `{"ok":true,"model","model_version","sample","detector","permission","state","error","level","seconds","left"}`
or `{"ok":false,"error"}` with `invalid`, `unavailable` (no voice input), `busy` or `not_deleted`; the values are
in `mac/voice/include/zy_voice_sample.h`. `detector` false: no voice model is installed, and its speech detector is
what tells whether anything was said. `microphone_ask` means that the system is asking the user: record again after it.
The voice key drops a recording of the sample. A request may wait for the main thread, so the exit sequence ends
these requests before it waits for the control server.

## Offline translation

`SessionManager` asks `MachineTranslator` for the candidates the language pack has no translation for.
The model server is described in
[mac/core/tests/translation/README.md](../core/tests/translation/README.md). In the bridge:

* The translator's callback runs on its own thread and only queues to the main queue, where every
  session with `candidatesDidChange` is told. It must never wait for the main thread: the exit sequence
  joins the translator's thread from there. Refreshing keeps page, highlight and `candidateRevision`.
* The exit step calls `unload()`, not `stop()`: the process goes on with a new core after a data folder
  move, and no translation from the old folder's model may be shown then.
* A killed process runs no exit sequence. `llama-server` ends by itself, because the patched runtime
  watches the process named by `ZHIYI_PARENT_PID`.

## 高级模型 (ZYBUni.mm, ZYBCorrection.mm)

混输, 改错 and 记忆 share one `llama-server` behind `UniQueue`. It runs in the input method only, starts with
the first request and ends when it is not used. An installed or removed model is noticed when a session
gets the focus; the files are read on a worker, so `ZYBImeStatus.mixedReady` can follow a little later.

* **混输.** `ZYBKeyResult.mixedView` replaces the marked text and is there exactly while a line is typed.
  Its places are UTF-16 units. An answer of the model comes with `candidatesDidChange`, and
  `-refreshCandidates` can then carry a `commitText`: Enter was pressed before the answer. Declare
  `ZYBClientCapabilityLongText`, or a line is held to what 255 bytes can take.
* **The text after the caret** (`-setTextAfterCaret:`) is passed after `-setContext:`. A private box has none.
* **改错.** The shell reads the text, calls `-beginCorrection...` and passes every key through
  `-correctionKey:` while `correctionOpen` is YES. `take` means: write `correctionEdits` (the last one first)
  and report with `-correctionWritten:`. The window is a `ZYBCorrectionPanel`, told on the main queue
  only and never from inside a call. Losing the focus, another session's text, a switch in the settings
  and `-stop` close it.
* **Private boxes and terminals.** A box that is private, or that has not said, gets a message and its text
  goes nowhere. With `-setPluginsAllowed:NO` 高级模型, which runs on this Mac, goes on; 自动记忆 collects nothing.

`kUniRequest`, JSON both ways:

| Request | What |
|---|---|
| `{"op":"status"}` | the answer below |
| `{"op":"test","device":"cpu"\|"metal","threads":N}` | starts the speed test: ends the running server, times one conversion on the device and then on the processor. One at a time. For the 1.7B also `"context_tokens":N` (`playground.uni.large.context_tokens`) |
| `{"op":"cancel"}` | ends the test |
| `{"op":"unload"}` | ends the server once nothing runs, before its files are changed |

`status` and `test` are about the 0.5B, or with `"large":true` about the 1.7B (`playground.uni.model` "1.7b").
The answer is `{"ok":true,"installed","version","loaded","test","device","device_ms","cpu_ms"}`, `test` being
`none`, `running`, `done`, `failed` or `cancelled`, or `{"ok":false,"error"}` with `invalid`,
`not_installed`, `busy` or `stopped`. `loaded` is also true while the model is being loaded.

## Model plugins (kPluginRequest, ZYBPlugins.mm)

On Windows the settings program works on the plugin files itself. On macOS the input method does it,
because a confirmation lets **the input method** give typed text and the microphone to a program. JSON
both ways; answers are `{"ok":true,...}` or `{"ok":false,"error":CODE,"detail":TEXT}`.

| `op` | Fields | Answer |
|---|---|---|
| `status` | | `available`, `reason` (why this process runs no plugins), `plugins` (status by id, see below) |
| `list` | `offset` | `plugins` (id, valid, name, version, description, declares, slots, cloud, recorded, after_recorded, voice_recorded; for voice also voice_stream, voice_max_seconds; for translation also translate_sources, translate_targets), `next`, `more` |
| `reload` | | the plugins are read and started again |
| `inspect` | `id` | a job: command, env, program, signature, files, bytes, digest, declares, slots, cloud, `receives`, `consent` `granted`/`needed`, `consent_after`, `voice_ack` |
| `confirm` | `id`, `after` (optional, default false) | a job: **the input method asks on screen**; `asked`, `after`, `voice_ack_needed` |
| `confirm_voice` | `id` | a job: the second question, for voice input |
| `import` | `file` (a name in `<user data>/plugins/.incoming/`, put there by the settings program) | a job: `id`, `version`; state `exists` with `installed_version` and `keep_both_id` when there is one already. `__pycache__`, `.DS_Store` and `._*` are not installed, because the confirmation does not cover them |
| `import_commit` | `job`, `mode` `replace`/`keep_both` | the same job runs on |
| `import_cancel` | `job` | |
| `delete` | `id` | a job: out of the settings, stopped, folder and `local/plugin-data/<id>` to the Trash, consent forgotten. A program that has not ended in time leaves everything as it was (`trash_failed`; a replacing import: `replace_failed`) |
| `job` | `job` | `state` `running`/`waiting` (a question is on screen)/`exists`/`done`/`failed`, `result`, `error`, `done_bytes`, `total_bytes` |

Since 1.9.4 a plugin can also be the user's own 高级模型 (additive; an older caller sees the same as before):

* `declares` holds the names of the manifest: `next`, `rank`, `compose`, `translate`, `voice`, `convert`,
  `correct`, `remember`, each once. `slots` holds the keys under `plugins` of the settings it can be
  chosen for: the same names, and `advanced_rank` with `rank`, `advanced_next` with `next`.
* `cloud` is the manifest's top-level member: the plugin says it uses the network. `receives` holds the
  keys of `data/ui.*.json` the confirmation shows (`models.consent_convert`, `models.consent_after`, ...).
* `after`: whether the consent on record says that 高级选词 and 高级联想 also send the text after the
  caret. One given before 1.9.4 does not: the plugin runs on without that text. **Send `"after":true`
  with `confirm` when the plugin is being chosen for `advanced_rank` or `advanced_next`**: it is then
  asked for again unless `after` is on record. A plugin that is chosen for one of them already is
  treated so without it. `after_recorded` (`list`) reads the consent file only, `consent_after`
  (`inspect`) also checks that the consent covers the package. Every consent given now has it.
* A plugin's `status` has, when there is something to say, `trouble`: `{"<slot>":"<reason>"}` with the
  reasons `key`, `connect`, `model`, `quota`, `timeout`, `stopped`, `other` (the texts are
  `plugins.error_<reason>`; the slot's next good answer removes it), and `unused`:
  `{"<capability>":{"count":3,"reason":"did not match the keys"}}`, answers that came and could not be
  used. `last_error` goes away with the next good answer.

One job at a time (`busy`). No request can answer a question: the shell shows it
(`ZYBService.pluginQuestionHandler`, `mac/ime/App/PluginConfirmation.swift`), "do not allow" is the
default, and without an answer in ten minutes it is no. What was shown is checked again after a yes
(`changed`). Processes started below the plugin guard are turned away from the socket.

**Limit:** another program running as the same user can write the consent file itself, or ask over the
socket (the person then sees the question).

## User skins

The format and its checks are shared with Windows (`data/skins/spec`, `skin_package.h`). The macOS parts
are the file work (`shared/src/skin_files_mac.cc`, `skin_manage.cc`), the pictures (`skin_decode_mac.cc`,
ImageIO) and the tool `zhiyi-skin`. A skin zip and its pictures are untrusted input.

**In the input method.** The settings store loads the skin: the last good version stays while its files
are broken, and `skin_status.json` in `<user data>/local/` says what is wrong. Every picture is decoded
once when a skin loads. The runtime JSON then has `skin_applied`, the skin's colours, geometry and font,
and `skin_look` (pictures, shadow, colours with alpha), which the candidate window draws. The window
wraps its first decoding and drawing in `+[ZYBService beginSkinImageUse:]` / `endSkinImageUse:`: a
process that dies in between starts next time with that version's pictures off.

**For the settings program: `Contents/Helpers/zhiyi-skin`.** The settings program runs this tool and
never touches a skin folder itself. Run from inside the app, the tool finds the data, the user data
folder and the control channel from the `Info.plist` around it.

With `--json` the answer is one JSON value on standard output; exit status 0 is success, 2 an error.
With nothing on standard output, the error is a line on standard error. Messages are
`{"zh": ..., "en": ...}`.

| Command | Answer |
| --- | --- |
| `list --json` | an array: the looks `@light`, `@dark`, then the skins: `id`, `name`, `name_en`, `origin` (`look`, `user`, `built-in`), `ok`, `base`, `warnings`, `in_use`, `author`, `version`, `description`, `folder`, `renamable`, `deletable`, `look` (five `#RRGGBB` for a swatch), `patch` (what choosing it writes) or `problem`; looks also `following_system` |
| `import <zip\|folder> [--id <id>] [--replace\|--rename] --json` | `ok`, `id`, `folder`, `replaced`, `id_taken` with `suggested_id` (ask: replace or rename), `ignored_files`, `errors`, `warnings` (`pointer`, `zh`, `en`), `error` |
| `remove <id> --json` | `ok`, `error`; `in_use: true` when the skin is chosen (nothing is removed). The folder goes to the Trash |
| `rename <id> <name> --json` | `ok`, `error` |
| `validate <folder\|id> --json` | `ok`, `folder`, `id`, `errors`, `warnings` |
| `where` | the user's skins folder (plain text) |

Choosing is a settings patch, not a command: send the entry's `patch`. To follow the system send
`{"theme_follow_system":true,"skin":""}`. After replacing the skin in use send `{}`, so that it is read
again. Before removing the skin in use send `{"skin":""}`. From a terminal, `apply` and `reset` do the
same and `new` copies a template. There is no `preview` on macOS.

## Input schemes

Shuangpin and aux-code packs have the format, checks and management code of Windows (`scheme_package.h`,
`shuangpin_compiler.h`, `settings/scheme_manager.cc`, `scheme_choices.cc`). A scheme zip is untrusted
input. `engine.shuangpin_scheme` and `advanced.aux_code_scheme` name a built-in scheme or `custom:<id>`;
the engine loads the pack from `schemes/` of the data or the user data folder.

**For the settings program: `Contents/Helpers/zhiyi-scheme`.** One JSON object on standard output; exit
status 0 done, 1 refused, 2 usage. A message is a key of the text files with its `args`.

| Command | Answer |
| --- | --- |
| `list` | `ok`, `shuangpin` and `aux`: `ref` (the setting's value), `id`, `builtin`, `label_key`, `name`, `name_en`, `version`, `author`, `license`, `format`, `folder`, `state` (`ok`, `warnings`, `failed`, `changed`, `not_checked`, `no_data`), `warnings`, `error`, `can_delete`, `can_export`, `selectable` |
| `import <zip\|table> [--replace\|--rename] [--column <n>]` | `ok`, `kind` (`shuangpin`, `aux`), `id`, `ref`, `id_taken` with `free_id` (ask: replace or keep both), `replaced`, `renamed`, `issues` (`error`, `key`, `args`, `where`), `ignored_files`, `error_key`, `error_args` |
| `export <kind> <ref> <zip>` | `ok`, `error_key`, `error_args` |
| `remove <kind> <ref>` | `ok`, `fallback`. The folder goes to the Trash |
| `check <kind> <ref>` | `ok`, `issues` |
| `view <kind> <ref>` | shuangpin: `ok`, `error`, `keys` (`key`, `initials`, `finals`), `zero_initials`, `exceptions`, `single_key_codes`, `erhua_key`; aux: `ok`, `error`, `lines_read`, `skipped`, `characters`, `common_total`, `common_covered`, `max_code_len`, `samples` |

**Importing a file that is not a zip**: it is read as a plain aux-code table and converted. The answer
then also has `converted`, `format`, `encoding`, `chars`, `skipped`, `skipped_examples`, `dropped`,
`dropped_examples`, `reading` (the text key of the pinyin taken off the codes, or empty) and `no_aux`. A
CSV with several schemes answers `needs_column` and `columns` and does nothing: ask which, then import
again with `--column <n>`, 0 being the first.

Choosing is a settings patch. After replacing the pack in use send `{}`. Before removing the pack in use
save the default (`xiaohe_shuangpin`, `components`): the tool does not look at the settings.

`validate` and `compile` are the developer's commands; the dictionary build uses `compile`.

## Shape-code tables

`Contents/Helpers/zhiyi-table` (`tools/zhiyi_table`) previews, imports, exports and removes the files of
shape-code tables for the settings program, and edits a table's own words. It answers JSON;
`zhiyi-table` without arguments prints the commands. The settings (which table is on, its options) are
patches, as above.

## Moving the user data folder (ZYBDataMove.mm)

The settings program cannot stop the engine of another process, so **the input method moves its own
data**, asked with `kDataFolderRequest` (100) / `kDataFolderResult` (101). `ZYBDataMove.h` documents every
field and error.

**The pointer.** The data is in `~/Library/Application Support/<name>/`, or after a move in
`<chosen>/<name>/`. The choice is the preference `UserDataFolder.<name>` in the domain of the input
method's bundle identifier, so the channels never share it. A chosen folder that is missing or not
writable is logged and the default is used: typing never depends on the pointer.

**Operations.** `query` tells where the data is and how the last move went. `check` asks whether a folder
can take it. `move` does it, with a `mode`: `copy`, `use_existing` or `replace`.

**Folders that are refused**, and why where it is not obvious:

* the current folder's inside or parent, the app, system folders, temporary folders, caches;
* Desktop, Documents, Downloads, iCloud Drive and other protected folders: macOS would ask for
  permission, or another program owns them;
* a folder with the data of the other channel or of another app;
* network and removable volumes;
* a folder with a copy that did not finish, or with something of the user's under a name the data needs,
  such as a file `skins`. When the data has a link `local`, the folder `local/` there has to make way as a
  whole, so any file of the user's in it counts. Other files there are no obstacle;
* a folder that a link in the data leads into, or for `use_existing` one whose data has a link into the
  current folder (`linked_data`): one of the two is deleted, and the data would go with it;
* a folder that is not writable, or has less room than the data plus 64 MB.

**`existing`** says that the move would replace something a person may want to keep: settings, words, the
profile's numbers, or anything in one of Zhiyi's folders, `local/` included. What the program makes by itself
(`input_state.json`, logs, caches, updates, empty folders) does not count. The person is then asked; `copy`
is refused with `needs_mode`.

**What is moved.** Only what is Zhiyi's: the names in `shared/include/cxxime/data_files.h`, directly in the
data folder and in its `local/`. A folder on the list goes with everything in it. Any other file of the
user's stays where it is, in the old folder and in the new one. `last_move.other` names the old folders that
still hold some; `last_move.left` counts Zhiyi's files that could not be deleted, or that were written in the
old folder after they were copied and so were kept. Links are copied as links; one that would no longer lead
to the same thing from the new folder is adjusted.

**A new file or folder in the data folder** must be added to `data_files.h`, a name only the Mac has to its
`#ifndef _WIN32` lists. Never remove a name. `mac/package/uninstall.sh --purge` reads the same lists, and
`mac_data_files_check` fails for a name that is missing.

**The move.** The answer is sent before anything stops. Then: stop the core, copy (each file synced and
compared by size), write the pointer, start a core on the new folder, delete the old data, and the old
folder when nothing else is in it. The settings program sees the socket go away and come back with a new
epoch.

* `replace` first puts the Zhiyi data of the new folder aside, in a hidden folder next to it.
* A failure before the new core runs undoes everything: the copies are removed, the replaced data is put
  back, and the old folder is started again.
* `-stop` during the copy cancels it. After the switch nothing is undone: the new folder is the data.
* A copy has the file `.zhiyi-incomplete` until it is complete. A folder with it is not taken as Zhiyi
  data, so half a copy is never offered as "use the data there". It is not cleaned up by itself.
* While the data is copied the control server is down, so the settings program shows progress by
  measuring the target folder itself (`DataFolderMeasure`).
* When neither the new nor the old folder starts, the service is `engineLost`; the shell treats that as a
  failed start and tries again at the next session.
* The experience log starts a new run in the new folder (`ExperienceLog::begin_new_run`); otherwise it
  would write into the deleted one.

## Tests

```sh
mac/bridge/check_header.sh
cmake --build <build> && ctest --test-dir <build> -R 'zhiyi_bridge|mac_data_files' --output-on-failure
<build>/mac/bridge/tests/zhiyi_bridge_control_test --list    # the names; run one by naming it
```

How to configure `<build>` is in [platform/README.md](../../platform/README.md). The tests need the
dictionaries that the fixture `mac_core_data` makes; a program run by hand needs
`ZHIYI_TEST_DATA_DIR=<build>/mac-core-test-data`. They write only to new folders under `TMPDIR` and never
bind the user's real socket.

| Test | What |
|---|---|
| `zhiyi_bridge_test` | the service and its sessions: typing, settings, menu, reload |
| `zhiyi_bridge_control_test` | the control server over real sockets: patches, requests, stopping under load, a second process, an AI app's changes, `zhiyi-mcp` against the real engine |
| `zhiyi_bridge_control_leaks` | some of these under `leaks` (not in sanitizer builds) |
| `zhiyi_bridge_data_move_test` | every refusal, every kind of move, the user's own files in either folder, failures and stops at each step |
| `mac_data_files_check` | every name the sources put in the data folder is in `data_files.h`; reads the sources only. A name made at run time also needs an entry in the tables of `data_files_check.py` |
| `zhiyi_bridge_plugin_test`, `zhiyi_bridge_skin_test` | plugins (混输 and 改错 with the user's own model too) and skins through the whole process |
| `zhiyi_bridge_translation_test` | with `ZHIYI_TRANSLATION`: a fake `llama-server` |
| `zhiyi_bridge_uni_test` | 高级模型 with a fake model: 混输, one word of a sentence changed, another method, the tapped Shift, 改错 and its window, 记忆, the speed test, an installed or removed model, a second start |
| `zhiyi_bridge_voice_test` | with `ZHIYI_VOICE`: a made-up microphone, recognizer and voice bar |
| `zhiyi_bridge_bundle_link_check`, `..._symbols_check` | the archive links alone; test programs hold no device code |

The tools' own tests are `mac_skin_test`, `mac_scheme_manage_test` and, for `zhiyi-table`, `TableToolTests.swift` in `mac/settings`.
`zhiyi_bridge_control_test --bench N` measures typing while patches arrive; it asserts nothing.

Traps when a sanitizer run reports something here:

* **ThreadSanitizer** has one suppression in the control test, for nlohmann's `scan_number`. `errno` lives
  in memory that macOS reuses for a new thread, so a read and a write of two threads that never overlap
  look like a race. Another `errno` report of this kind would make a run fail.
* **Descriptors.** A sanitizer keeps three pipes open once it has symbolized a stack. The test symbolizes
  one frame at its start, so that they are not counted as leaks. If `atos` does not answer, use
  `symbolize=0`.
* "not judged" is printed, and is no failure, when the machine was too slow for a timed check.

## Known limits

* A change that arrives over the socket while `-startWithConfiguration:` has not returned is applied and
  published, but its `configDidChange` is lost; `runtimeConfigJSON` is right afterwards.
* A request that hangs delays `-stop`, and so the end of the input method.
* Not covered by tests: the default socket folder, the real answers of the system about removable and
  network volumes, the pointer under two real bundle identifiers, a process killed in the middle of a
  move, a backup import through the socket.
