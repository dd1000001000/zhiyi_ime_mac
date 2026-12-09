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
| `ZYBService.mm`, `ZYBSession.mm`, `ZYBValues.mm` | the Objective-C classes |
| `CMakeLists.txt` | `zhiyi-bridge` and the merged archive `zhiyi-bridge-bundle` |
| `tests/zhiyi_bridge_test.mm` | the service and sessions (typing, settings, menu, reload ...) |
| `tests/zhiyi_bridge_control_test.mm` | the control server over real sockets (below) |
| `tests/zhiyi_bridge_data_move_test.mm` | moving the user data folder over the real engine and socket (below) |
| `tests/run_leaks.sh` | runs request and mutation tests of the control test under `leaks(1)` (ctest `zhiyi_bridge_control_leaks`) |
| `tests/bundle_link_check.m` | the merged archive links alone, as the Swift link does |
| `tests/zhiyi_bridge_translation_test.mm` | offline translations through the service, with a fake llama-server (below; `ZHIYI_TRANSLATION` builds only) |
| `check_header.sh` | `ZhiyiBridge.h` compiles from C and Swift 6 |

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
  (and writer, for the backup import). Other kinds are not answered (the server closes the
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
| `laya_log_only_without_the_model` | "the context model is not built" is logged only by a build without the model, and only with `laya.enable` on |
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
