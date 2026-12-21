# Settings program (macOS)

`ZhiyiSettings`, the SwiftUI settings program of the macOS input method. It replaces `settings/` of
the Windows build (the Win32 panels `editor_*.cc`, `i18n.cc`). It talks to the input method through
`SocketBackend`, the client of the input method's control socket (below, "The control socket");
`FakeBackend` is for `--selftest`, `--fake-backend` and the tests. Further down: backup export and
import and the word lists page, whose files are handed over through a staging area ("Backup and word
lists"); the quick phrases editor, which edits the file itself, in the data folder ("Quick phrases");
the Learning, Voice input and Updates pages; the setup guide and the diagnostics export.

On an installed release (Apple silicon) the first run with the setup guide, downloading the
translation model and SenseVoice here, and then translating and speaking with them have been tried.
Upgrading, uninstalling and macOS 14 to 26 have not. The "Not covered" paragraphs below say what the
tests of this folder do not show.

```
Sources/Core/   Foundation + Combine only (no SwiftUI): the model and the logic of the controls
Sources/App/    SwiftUI and AppKit: the window, the pages, `--selftest` (Bindings.swift is also built
                into the tests; the rest compiles and is smoke-run by --selftest)
Resources/      ui.mac.zh-CN.json, ui.mac.en-US.json, ui.mac.zh-TW.json: the macOS overlay of the strings
Tests/          test runner and tests of Sources/Core (no XCTest); Tests/interop/: the C++ test server
                and the C++ phrase file and switch key oracles, and stand-ins for llama-server and
                zhiyi-asr-worker;
                Tests/alerts/: the pages' alerts clicked in a window that is never shown
Info.plist.template, build_settings.sh
```

## Build and test

Only `xcrun` and the macOS SDK are needed: no Xcode project, no XCTest, no SwiftPM, no third-party
code. Nothing outside the build directory is written; nothing is installed.

```sh
mac/settings/build_settings.sh                 # build directory: a new one under $TMPDIR (printed)
mac/settings/build_settings.sh /some/dir       # another one
mac/settings/build_settings.sh --repeat 20     # the tests 20 times
mac/settings/build_settings.sh --tsan          # the tests under ThreadSanitizer
mac/settings/build_settings.sh --filter model: # only tests whose name contains the text
mac/settings/build_settings.sh --no-selftest   # no app launch, no alert tests (both need a window server)
mac/settings/build_settings.sh --no-app        # tests only
mac/settings/build_settings.sh --typecheck-only
mac/settings/build_settings.sh --no-interop     # no C++ interop server, oracles or stand-ins (their tests are skipped)
```

It does, in order: stage the strings (`data/ui.*.json` and the overlays side by side in
`<build>/ui`), type-check Core and App (Swift 6, warnings are errors, deployment target from
`product.env`), build the app bundle `<build>/ZhiyiSettings.app` (the executable, an Info.plist made
from `product.env` and `Info.plist.template`, with `ZhiyiControlChannel` = the `CHANNEL` of
`product.env`; a placeholder left unfilled fails the build, so does a channel outside the socket
rule `[a-z0-9-]{1,32}` (`product_env.sh` also takes upper case and `_`, which would give an app
without a socket) and an Info.plist whose `ZhiyiControlChannel`, read back with `plutil -extract`,
is not that channel; the strings in `Contents/Resources/ui`),
build the C++ interop server `<build>/control-interop-server` with `/usr/bin/c++` and the SDK of
`xcrun` from `ipc/src/control_protocol.cc`, `control_socket_posix.cc`, `control_server_posix.cc` (as
they are) and `Tests/interop/control_interop_server.cc` (when it does not build, the run prints
`interop: SKIPPED` with the log's path and goes on), build the phrase oracle `<build>/phrase-oracle`
from `engine/src/custom_phrases.cc` (as it is) and `Tests/interop/phrase_oracle.cc` (its path is
passed in `ZHIYI_PHRASE_ORACLE`; without it the test program says SKIPPED), build the switch key
oracle `<build>/switch-key-oracle` from `settings/switch_keys.cc`, the engine's configuration reader
(as they are) and `Tests/interop/switch_key_oracle.cc` (`ZHIYI_SWITCH_KEY_ORACLE`, the same way),
build the pack and punctuation oracles the same way (below, "Language packs and models" and
"Custom punctuation"), the input oracle `<build>/input-oracle` from `settings/input_view_model.cc`
(with `aux_code_data.h`, `settings_view_model.h`, all three and `settings/switch_keys.cc` byte for
byte v1.9.1's) and `Tests/interop/input_oracle.cc` (`ZHIYI_INPUT_ORACLE`), and `<build>/zhiyi-table`
from `tools/zhiyi_table` (`ZHIYI_TABLE_TOOL`). The table tool and the switch key, punctuation and
input oracles are the comparisons with the C++ the Swift ports: when their sources are in the tree
and they do not build, the run FAILS (with the end of the build log); only sources that are not in
the tree are a skip, printed in a box of asterisks. Build the stand-ins of the trial runs `<build>/trial-llama-server`
(`Tests/interop/trial_llama_server.cc`) and `<build>/trial-asr-worker`
(`mac/voice/worker/worker_loop.cc` as it is, `Tests/interop/trial_asr_worker.cc`, and the sound
cut out of `engine/src/voice_recognizer.cc`; `ZHIYI_TRIAL_LLAMA`, `ZHIYI_TRIAL_WORKER`; SKIPPED
when they do not build), build and run the tests (they also build
`App/Bindings.swift`, which needs SwiftUI's `Binding` and no view; the interop server's path is
passed in `ZHIYI_INTEROP_SERVER`, and without it the test program prints `interop: SKIPPED`), and
run `ZhiyiSettings --selftest` once with `HOME` and `TMPDIR` inside the build directory, then build
and run the alert tests (below, "Alerts") the same way. The bundle
is a build product for the smoke run; packaging it into the input method
(`Contents/Helpers/ZhiyiSettings.app`, signing) is `mac/package`'s job and is not done here.

`ZhiyiSettings --selftest [--ui-dir <folder>] [--png-dir <folder>]` creates the `AppDelegate` (which
owns the model and the fake backend), builds the window in an `NSWindow` that is never shown,
selects each page of the sidebar in both languages (the interface language is switched through the
setting) and draws the detail pane alone, without the sidebar, into a bitmap. A page fails when its
pane is blank (fewer than eight colours, or less than 1% of its pixels differ from the background)
or has the same pixels as another page of that language, after up to 3 s of redrawing. Then it asks
`applicationShouldTerminate` to quit with an edit the debounce has not sent: the answer must be
"later", and the quit must be allowed only after the backend has the edit. It exits 0 when all of
that held. Before the quit it also makes a second `AppContext` without `--selftest`, pointed with
`--control-socket` at a socket in a folder that does not exist (`/private/var/empty/...`: nothing is
created): the app must use `SocketBackend` (not the fake), the load must end in "not running"
(`.failed(.serverUnavailable)`), an edit must be refused, and the "not running" pane must draw
(not blank); the setup guide and the About page, selected in that window, must each draw something
else than that pane. Then it makes a third `AppContext` with no argument at all, as the user launches the
app, and checks the path by which the shipped app finds the input method: it must use
`SocketBackend`, with the socket path `ControlSocketPath.path(channel:)` of the bundle's
`ZhiyiControlChannel` (nothing connects). The interface language is switched only through the
setting: the window follows it by itself (`Localizer.follow`, wired by `AppContext`). What it cannot see: a wrong control, a wrong text or a wrong binding on a page (that is
`ViewWiringTests`), and the sidebar (it only checks that the first pane holds the list of pages:
drawn this way the sidebar's glass and its selected row come out as a black box). It needs a window
server (a logged-in session). `--png-dir` writes the detail-pane bitmaps.

`ZhiyiSettings [--guide] [--page <id>] [--ui-dir <folder>] [--channel <name> | --control-socket <path>]
[--fake-backend]` shows the window (its title, also in the Window menu, is `window.title` of the
strings); without `--ui-dir` the strings are read from `Contents/Resources/ui`. The socket is
`<confstr(_CS_DARWIN_USER_TEMP_DIR)>/zhiyi-<channel>.sock` with the channel of the Info.plist key
`ZhiyiControlChannel`; `--channel` takes another channel, `--control-socket` another path (tests),
`--fake-backend` runs on the in-memory backend, and its phrase list on the folder
`$TMPDIR/zhiyi-fake-data` (so does `--selftest`, which makes that folder). No channel (an unbundled binary) or an invalid one is
not guessed: the window says it could not load (`EINVAL`).

## What is in it

| File | What |
|---|---|
| `Core/JSONValue.swift` | JSON value, strict RFC 8259 reader (true is not 1, surrogate pairs, depth limit), sorted writer |
| `Core/MergePatch.swift` | RFC 7386 `apply`, `diff(from:to:)` (smallest patch), `leafPaths` |
| `Core/ConfigSchema.swift` | what a key of the schema is (type, writable values, default, where the default is written) and the list of all of them: the areas' lists put together |
| `Core/Schema<Area>.swift` | one per page: `SchemaGeneral`, `SchemaFuzzy`, `SchemaKeys`, `SchemaSkin`, `SchemaDictionary`, `SchemaPhrases`, `SchemaLearning` (with `LearningRules`), `SchemaVoice` (with `VoiceRules`), `SchemaModels`, `SchemaAdvanced`, `SchemaPrivacy` (with `ConfigRules`), `SchemaAbout` (links): the page's keys, option lists and the texts of its choices |
| `Core/ConfigModel.swift` | the observable document, debounce, coalescing, rollback (below) |
| `Core/PageLogic.swift` | what the controls do: `request` (edit, or "ask first"), greyed-out rules (`ControlRules`), fuzzy pair toggles, font sizes, `perform` (buttons), `finishBeforeQuit` |
| `Core/ReduceTransparency.swift` | whether the system's Reduce Transparency is on, and the notification that it changed (the glassy window falls back to opaque while it is) |
| `Core/Scheduler.swift` | the clock of the debounce (a protocol: model tests move time by hand; `MainScheduler`, the real one, has its own tests) |
| `Core/SettingsBackend.swift`, `FakeBackend.swift` | what the window needs from the input method; the in-memory implementation |
| `Core/ControlWire.swift` | the bytes of the control channel (`ControlHeader`, frames, subscribe and mutation-result payloads), as `control_protocol.h` |
| `Core/ControlWireSocket.swift` | the transport, as `control_socket_posix.cc`: socket path and channel, folder and peer checks, framed reads and writes with deadlines, the wake-up pipe |
| `Core/SocketBackend.swift` | the backend over the control socket; `ControlChannelConfig` (where the socket is) |
| `Core/ControlRequests.swift` | the typed backup and word list requests (`ControlRequester`, implemented by `SocketBackend` and `FakeBackend`): their JSON, as `user_backup_control.cc` and `word_list_control.cc`, and the checks of the answers |
| `Core/MyWords.swift`, `MyWordsLogic.swift`, `FakeMyWords.swift` | the five My words requests (`preview_words`, `add_words`, `query_words`, `set_reading`, `remove_words`) and their limits; what the Add words and Edit dialogs do (below, "My words"); the fake's answers |
| `Core/StagingArea.swift` | the folder beside the socket where files are handed to and from the input method (below) |
| `Core/UserFilesLogic.swift` | what the backup card and the word lists page do (`BackupController`, `WordListsController`), their texts, the backup file name, the remembered folder |
| `Core/UIStrings.swift`, `Localizer.swift` | strings loader and language resolution; the observable current strings |
| `Core/SettingsError.swift` | errors and the errno-to-message mapping |
| `Core/ExperienceRecords.swift` | the Privacy page's two buttons: where the logs are, deleting them, the log folder (below, "Records, context recommendation, starting the input method") |
| `Core/InputMethodHost.swift` | the input method this app is packaged in: whether it has the context model, and starting it (same section) |
| `Core/SchemeChoices.swift` | the shuangpin and aux-code schemes offered (built in, and the imported ones found in `<data folder>/schemes/`), what is said about the chosen aux scheme's data, the user's aux tables in `<data folder>/auxcode/` (`SchemeCatalog`) |
| `Core/PageRegistry.swift` | the pages, the sidebar, `Router`, `--page` |
| `Core/HelperTool.swift`, `SkinLogic.swift`, `FakeSkinTool.swift` | the bundled tools and how they are run; what the Skins page lists, does and asks (`SkinController`; below, "The Skins page") |
| `Core/SchemeLogic.swift`, `FakeSchemeTool.swift` | what the scheme manager and the import of a pack list, do and ask (`SchemeController`; below, "Input schemes") |
| `Core/SettingsSearch.swift` | the search's entries, matching and ranking, the readings for pinyin, the box's state (`SearchController`; below, "Settings search") |
| `Core/PluginClient.swift`, `ModelRules.swift`, `ModelsLogic.swift`, `FakePlugins.swift` | `kPluginRequest` / `kPluginResult`; what a row of the Models page shows and writes; what the page does and asks (`ModelsController`; below, "The Models page") |
| `Core/SetupGuide.swift` | what the setup guide knows: the input source's state, first run, `--guide`, opening the Keyboard pane (`GuideController`) |
| `Core/DiagnosticsFilters.swift`, `DiagnosticsRedactor.swift` | what of each file may go into the diagnostics, and the taking out of paths and names |
| `Core/DiagnosticsCollector.swift`, `DiagnosticsLogic.swift`, `ZipWriter.swift` | collecting the files, where they are, what the card does (`DiagnosticsController`), the zip |
| `Core/CustomPhrases.swift` | the phrase file formats, as `engine/src/custom_phrases.cc`: encodings, Sogou's phrases.ini, Rime's custom_phrase.txt, reading and writing |
| `Core/PhraseDocument.swift` | a phrases.ini being edited, line by line, so that what is not changed stays |
| `Core/PhraseFile.swift` | reading and atomic replacing of `phrases/phrases.ini`; where the data folder is (`PhraseFolderLocator`) |
| `Core/PhrasesLogic.swift` | what the phrase list does (`PhrasesController`, `PhraseDraft`) |
| `Core/PackTrust.swift`, `PackManifests.swift` | language packs and models: the built-in key and address; the signed manifests and versions |
| `Core/PackSources.swift`, `PackDownloader.swift`, `PackArchive.swift` | the two download sources and when to change over; resumable download; offline packages (zip, folder) |
| `Core/PackStore.swift`, `PackFiles.swift` | what is installed and where; installing, removing, seeding; the file helpers |
| `Core/PackLogic.swift` | what the learning and voice pages do with downloads (`PackController`), and the check of the language packs when the window opens |
| `Core/ModelTrials.swift`, `TranslatorTrial.swift`, `SpeechTrial.swift` | the trial runs of the translation model and of SenseVoice: starting llama-server and zhiyi-asr-worker, asking them, timing them (below, "The Learning page", "Voice input") |
| `Core/LearningLogic.swift` | the Learning page's menus, preview, notes, translator controls, and what a download or removal changes in the settings (`LearningController`) |
| `Core/VoiceLogic.swift` | the Voice input page: the two model rows, notes, the way to the Microphone pane, and what a download or removal changes in the settings (`VoiceController`) |
| `Core/MyWordsFile.swift` | My words to a file and back: the exported text, the file's encodings, the boxes an import is added in (below, "My words") |
| `Core/SchemeKeyboard.swift` | the legends of a shuangpin panel's keyboard, from zhiyi-scheme's key map (below, "Input schemes") |
| `Core/UpdateManifest.swift`, `UpdateFeed.swift` | the application's own releases: the signed `latest-mac.json`, where it is, fetching the package (below, "Updates") |
| `Core/UpdateStore.swift`, `UpdateLogic.swift` | the skipped and pending versions and the downloads; what the Updates page does (`UpdateController`) |
| `Core/GlossaryReader.swift` | looking a word up in a language pack, for the preview (a port of `cxxime::Glossary`) |
| `Core/SwitchKeys.swift` | the switch keys: the rules of `shared/src/keyboard_shortcut.cc`, the boxes of `settings/switch_keys.cc`, what is written (below, "Switch keys") |
| `Core/KeyRecording.swift`, `SwitchKeysLogic.swift` | one recording of a key from the keyboard's events; what the card does and says (`SwitchKeysEditor`, `SystemShortcutAdvice`) |
| `Core/Punctuation.swift`, `PunctuationLogic.swift` | custom punctuation: the engine's rules; what the table does and writes (below, "Custom punctuation") |
| `Core/TableLogic.swift`, `TableTool.swift` | the shape-code tables: what a table's panel and the import do; the client of zhiyi-table (below, "Shape-code tables") |
| `App/*.swift` | `SettingsApp` (launcher; `AppDelegate` owns the model and saves before quitting), `RootView`, one `<Name>Page.swift` per page, `Bindings`, `Components`, `GlassTheme` (the glassy window), `SelfTest`; `BackupViews` (the backup card: file dialogs and questions), `WordListViews` (the word lists page), `MyWordsViews` (the Add words and Edit dialogs), `PhraseViews` (the phrase list and its dialog), `SwitchKeyViews` (the switch key card of the Keys and Voice input pages), `LearningViews` (the Learning page's language menus, preview, pack rows, built-in translator and alerts), `VoiceViews` (the Voice input page's notes, model rows and microphone card), `ShuangpinKeyboardView` (a shuangpin panel's keyboard), `InputPanels` (the Languages & input page's list and sub-pages), `SkinViews` (the skin list and its questions), `SchemeViews` (the Import and Manage buttons, the manager and its questions), `SearchViews` (the sidebar with the search box, the results, the mark on a row), `ModelsViews` (the Models page's rows, installed list and questions), `UpdateViews` (the Updates page's check and new version, and the reminder), `KeyRecorder` (the event monitor of a recording box), `PunctuationViews` (the custom punctuation card and its table) and `TableViews` (a table's panel, the import sheet, the add-word sheet); `GuidePage`, `GuideViews` (the setup guide), `SystemInputSources` (reading the input sources), `DiagnosticsViews` (the About page's diagnostics card), `SystemFacts` (what the diagnostics ask the system) |

A change to one page touches its `App/<Name>Page.swift` and `Core/Schema<Area>.swift`. Still shared
by all pages: `PageLogic.swift` (`ControlRules`), `PageRegistry.swift`, the strings files and the
tables in the tests.

### The pages

Sidebar: Languages & input, General, Skins, Keys, Dictionaries, Word lists (with My words), Quick
phrases, Voice input, Learning, Models, Advanced, Profile, Privacy, Updates, Setup guide, About (the
order of the Windows 1.9.0 window; the setup guide is the Mac's own). The search box is above them.

Profile (Windows 1.9.0, #78; `ProfileLogic.swift`, `ProfileController.swift`, `ProfilePage.swift`,
`ProfileViews.swift`): the counts of the input method's `profile_stats.json`, read from the data folder
it says it uses (as the phrases), at most 64 MB: the account's name (`NSFullUserName`, else
`NSUserName`) and day of use, the totals and streaks, the year's heatmap (daily, weekly, running
total; Monday first), a card per model with its acceptance, helped, adoption and median / 95% speed
over the period (today, yesterday, 7 or 30 days, this or last month, custom; Swift Charts), and the
insights. The fake backend shows a made-up year (`ProfileSample`, the Windows `sample_stats` with
real weekends). Privacy has the switch `profile.enabled` and "Clear statistics" (a destructive
confirmation, then lexicon `clear_profile_stats`; nothing is deleted here when the input method does
not answer).

The setup guide asks, while the user's settings have no `languages`, for the languages and input
methods and the simple settings of the Windows installer's two pages (`FirstRunLanguages.swift`,
`GuideLanguagesView.swift`: shuangpin scheme, fuzzy pinyin region, Traditional's glyph forms and
quotes, Traditional shuangpin, Zhuyin keyboard), preselected by the window's language and written once
as `set-languages` writes them, with `languages.zh_hant.auto_variant` from the Mac's region and first
preferred language. Its privacy card also asks about the Profile statistics.

Connected to configuration keys: Languages & input (below), General (emoji, slash symbols,
auto-pairing, the window's theme, interface language), Skins (the skin, the candidate box's colors, font
size, layout and page size; Windows has these on its Skin page too, and a skin chosen there greys
the color control), Models (which model serves word choice, sentences, next words, translation
and voice, and the text before the caret each gets), Voice input (the switch, the voice key, the
built-in models, language and numbers),
Keys (the four switch keys, below "Switch keys", what the language key tapped alone does, and the
two page keys), Dictionaries (self-learning;
"clear learning data" is a `SettingsAction`), Quick phrases (switch and three built-ins), Advanced
(U and V mode), Privacy (improvement program, input log, "delete all records"). The
Dictionaries page has the backup card (Export…, Import…) and the Word lists page its lists (switch,
readings, Remove, Import…) and the My words row (switch, Remove). The Quick phrases page has the
phrase list (below, "Quick phrases"), and the Word lists page adds and edits My words (below,
"My words"). The General page has the
data-folder card (`DataFolderCard()`; Core/DataFolder.swift has the typed `kDataFolderRequest`
client and `DataFolderFlow`, Tests/DataFolderTests.swift its tests; the move itself is described in
mac/bridge/README.md under "Moving the user data folder"). While the card's first question gets no
answer (the input method stops while it copies, or is not running) the card is disabled and asks
again, after 0.25 s and then twice as long each time up to every 2 s, until an answer comes, the
card goes away or 900 s have passed; a move it then finds under way is followed to its end. A
refusal or failure is shown in red above the card's buttons (under them it appeared below the part
of the page the window shows). Its
folder dialog opens in the folder that holds the data folder in use (the folder the user chose:
the data is `<chosen>/<name>/`). The General page has the recommendation (`laya.*`) controls
of the Windows 1.9.1 page (below), with the line that says which model ranks, composes and suggests
next words ("Change model" opens the Models page; a plugin that ranks or composes is named with
Windows' own `models.plugin_owns_laya`, unchanged although since 1.9.1 the switches cover plugins too).

Languages & input (Windows 1.9.0; App/InputPage.swift and InputPanels.swift, the rules in
Core/InputRules.swift, a port of `settings/input_view_model.cc`, and Core/InputLogic.swift): the
switch card, then the languages, ticked (in the switch) and ordered, each with its methods, ticked,
ordered and the one in use marked by a dot. A name opens its sub-page under a breadcrumb; ‹, Esc or
⌘[ go back. Each language's sub-page has its own punctuation table (below, "Custom punctuation");
Traditional's also the forms of the characters and its two punctuation presets. A pinyin or
shuangpin method has its scheme (and keyboard), fuzzy pinyin, aux codes, the Shift+letter key and
the English words (shuangpin also direct aux codes and the gather key, Windows 1.9.1 #93: the
gather key is never the lead key, its list leaves the lead key out, and changing the lead key to it
moves it to the other key; "Copy from…" keeps shuangpin's own; my table's row shows the file's format
and links its explanation); zhuyin, jyutping and English words have their own settings; a table method has
its own (below, "Shape-code tables"). "Copy from…" and "Restore defaults" (asked
first) sit at the foot of a method. Every edit writes `languages` and `methods` whole (a partial
object would merge with the file's older one) and the old flat keys of Simplified full pinyin
(`flat_from_input_methods`). Traditional, zhuyin and jyutping are shown only when the input
method's data manifest lists their files. The list's dot follows the input method's switches: it
posts `<bundle id>.inputStateChanged` (a distributed notification) and the page reads
`input_state.json` again. Tests/InputOracleTests.swift compares the rules with the Windows C++.
The Learning page has the `learning.*` keys of "The Learning page", the Voice input page the
`voice.*` keys of "Voice input". While
a language pack or a model is being fetched or installed the data-folder card is disabled and says
so. The Windows
"start when I sign in" switch is left out: the system starts the input method.

### Records, context recommendation, starting the input method

* **Delete all records** removes what `ExperienceLog::delete_all_logs`
  (`engine/src/experience_log.cc`) removes: `experience.jsonl`, `experience.1.jsonl` and every
  `input-*.jsonl` that is not a folder, in `<data folder>/logs/`. Everything else stays (a symbolic
  link of such a name is removed, also one to a folder; what it leads to stays). The data
  folder is what the input method answers to `kDataFolderRequest`, so a moved folder is found; the
  default folder and a chosen folder that is not in use are cleared too. Unlike the engine's
  function, a file that cannot be deleted and a chosen folder that cannot be reached are reported
  (the page then does not say the records were deleted), and nothing is deleted while a move of
  the data folder is copying. A running input method keeps its "already recorded the start" flag,
  as on Windows.
* **Open log folder** opens `<data folder>/logs/`, made when missing.
* **Recommendation controls** (Windows 1.9.1, issue #95; `general.js`, `settings_view_model.cc`
  `general::enabled`): three independent switches, pick words by context (`laya.rank`), compose
  long input by context (`laya.compose`) and next words (`laya.next_words`), each holding the
  built-in model and the plugin chosen for its scenario; "Put the pick" first or second
  (`laya.promote_position`, 1 or 2), greyed while `laya.rank` is off; "exact pinyin first", greyed
  while both `laya.rank` and `laya.compose` are off. No switch greys another. Greyed rows keep
  their value. All of them are greyed when the input method around this app has no model, by the
  engine's rule (`tokenizer.json`, a whole graph or a one graph with `unified_vocab.json`, ONNX
  Runtime), except the controls of a scenario a model plugin is chosen for
  (`ControlRules.servedByPlugin`). An app that is not inside an input method (a build directory)
  cannot tell and leaves them enabled. The packaged defaults are `mac/package/default.mac.json`'s
  (all three on in a build with the model, off without). The master switch `laya.enable` of before
  1.9.1 is no key of this program: the input method reads an old file's value as `laya.rank` and
  `laya.compose` and reports those, and this program never writes `enable`. Any switch on makes the
  input method read the text before the caret (`context_wanted`). Offline translation uses the end
  of that text as its context (`context.translate` on the Models page, default 32 characters); with
  all three off the context is what the input method committed before.
* **Move progress**: "{MB copied} / {MB} MB", every 200 ms, as `editor_data_folder.cc`. The input
  method does not answer while it copies, so this program counts the files that have arrived in the
  new folder (`DataFolderMeasure`) as long as it has the input method's marker of an unfinished copy
  (`.zhiyi-incomplete`); without the marker the last figure stays. Taking over data that is there
  copies nothing and has no figure.
* **Light and dark**: with `theme` "moon_dark" the whole program is dark, with another theme light,
  whatever the system is set to, as `apply_ui_theme` on Windows; before the settings are read it
  follows the system. Both are glassy (below, "The glassy window"); there is no option for it.
* **Links** open on a click and have "Copy link" in their context menu (`WebLink`; the Windows About
  page's links, and the other web links here).
* **Start the input method**: the "not running" pane has a button when this app is
  `<input method>.app/Contents/Helpers/ZhiyiSettings.app`, serves the same channel and was given no
  `--channel`/`--control-socket`. It opens that app with `NSWorkspace` unless a process of it
  exists. Otherwise the pane only says what to do.

### The glassy window

The light and the dark look of the window are both glassy now (`App/GlassTheme.swift`); General >
Settings window theme chooses between them or follows the system (`ui.settings_theme`; a file
without it follows the system), and nothing else was added: no third theme.

* The window is a blurred material over what is behind it (`glassWindow()` on the root view). The
  sidebar keeps the system's own sidebar material. The pages are the same grouped forms, with their
  own backdrop hidden (`glassPage()` in `PageScaffold`), so the window shows through between the
  cards; the light look gets a veil of 25% white under the cards, which would look muddy on a
  colourful background without it. The "not running" pane has an ultra thin material of its own
  (without a backdrop its symbol and button do not draw into the self-test's bitmap), and the
  Learning page's preview box is filled with a material.
* macOS 26 and later: the detail column is a floating tile of Liquid Glass (`GlassPane`: radius 24,
  a margin of 10 points right and below), over the material window.
* macOS 15: the material window is `containerBackground(for: .window)`, no tile.
* macOS 14, which has no `containerBackground`: the window is made see-through and an
  `NSVisualEffectView` (`.hudWindow`, behind the window, always active) blurs what is behind it.
* Reduce Transparency: the window's background is the system's opaque window colour, the pages show
  their own form background, the tile has neither glass, radius nor margin: as the window was
  before the look existed. The program follows the system switch while the window is open
  (`ReduceTransparency`, from `NSWorkspace.accessibilityDisplayShouldReduceTransparency` and
  `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`), and the pages keep their state when it
  turns: the same views are drawn in both looks, only their background and the tile change. On
  macOS 14 the window is made opaque again.
* Where an API needs the macOS 26 SDK (`glassEffect`) it is inside `#if compiler(>=6.2)` and
  `#available`, so an older Xcode still builds the program (without the tile).

**Not verified.** The look was seen only on macOS 27, with the glass on. The macOS 14 path
(`NSVisualEffectView`, the see-through window), the macOS 15 path (`containerBackground` alone) and
the macOS 26 path (the Liquid Glass tile) have not been run on those systems; they were written from
the documentation, and the fallbacks for them are the least certain part. Reduce Transparency was
forced (the opaque look drawn on purpose), not observed switching on a system where the user turned
it on; its live change while the window is open is checked only with a made-up notification
(`ReduceTransparencyTests`). `--selftest` draws the pages in a window that is never shown, which is
not how the glass looks on screen.

### ConfigModel: apply immediately

`document` is what the window shows, `confirmed` is what the backend last reported.

* An edit (`set`) changes `document` at once and schedules a save. Values are checked against the
  schema (`ConfigSchema.spec.accepts`): a key that no page edits, a wrong type or a value out of
  range is refused (returns false, nothing changes). Nothing can be edited before the load.
* The save sends `MergePatch.diff(confirmed, document)`: edits made within `debounce` (0.25 s) go
  out as one patch, two edits of one key send the last, an edit undone before the save sends
  nothing, and a key that is dragged on cannot hold the save back for more than `maxWait` (1 s).
  Patches are never composed (composing "remove x" and "set x to an object" has no single merge
  patch); the model diffs documents instead.
* One save is in flight at a time, so the backend sees patches in the order of the edits. An edit
  made while a save is out is sent right after it.
* When a save ends, the window shows `confirmed` with the edits made since the save started on top.
  A failure therefore puts the keys of the patch back, keeps newer edits (they are new requests)
  and sets `failure` (error plus the keys). A success shows the value the backend reports, which
  is how an engine that normalised a value shows up.
* `receive(external:)` (changes from the menu, another window) keeps the edits that are not saved
  yet on top of the new snapshot and never sends the outside change back.
* Keys that move together are written together (`ConfigRules`): allowing the input log also joins
  the improvement program, leaving the program ends the input log (the engine does the same on
  load). `reset` removes the user's value.
* `flush()` saves now and returns only when nothing is in flight and nothing is unsaved: it waits
  for the save in flight, for the save that one chains, and starts a save for edits made while the
  last one was out (their timer may still be running). There is no limit on the passes (a limit
  would return with edits unsaved): each pass follows a save that ended with newer edits on
  top, so it ends when the user stops editing. Quitting goes through `finishBeforeQuit`:
  `AppDelegate.applicationShouldTerminate` answers "later" while anything is unsaved or in flight
  and allows the quit after the flush. The delegate owns the `AppContext`, so the model it flushes
  is the model the window edits.

### The controls (Core/PageLogic.swift)

The views only say which control edits which key; what a control does is in Core and tested.

* Every binding writes through `ConfigModel.request`: allowing the input log
  (`privacy.collect_input` on) is not made but answered `needsConfirmation`; the page then shows
  `privacy.input_confirm` and its OK button sets the value (which also joins the program). A
  binding without a `confirm` handler cannot turn it on. Turning it off never asks.
* The candidate box's colors are one choice over `theme` and `theme_follow_system`
  (`ConfigModel.setBoxLook`): light and dark end following the system; following keeps `theme`.
* An imported scheme is listed when its folder and `scheme.json` are plain files with the right
  kind, id and name; the engine's full check of a pack is not repeated, and importing, checking and
  deleting packs is not in this window yet.
* Greyed out (`ControlRules.guardKey`, `.disabled(!model.isEnabled(key))` on the control): the
  shuangpin scheme unless the input style is shuangpin, spelling correction unless English words
  are on, the fuzzy pairs unless fuzzy pinyin is on (as editor_general_panel.cc), the three
  built-in phrases unless quick phrases are on. The guard is always a key of the same page. The
  Learning and Voice input controls have rules of their own (their sections below). So have the
  box colors (greyed out while a `skin` is chosen) and the recommendation switches: a model plugin
  chosen for their scenario (`plugins.enable` and `plugins.rank` / `compose` / `next`) keeps them
  usable without the built-in model. The aux code rows of a pinyin method's panel (Languages &
  input) are greyed out while that method's aux codes are off, as on Windows 1.9.0
  (`InputRules.enabled`).
* A fuzzy pair toggle keeps the list in the engine's order (`kFuzzyGroupNames`) whatever the order
  of the clicks; the font size picker writes 12, 14 or 17 points and shows the nearest choice.
* "Clear learning data" and "Delete all records" call `model.perform(action)` from their
  confirmation dialogs; a failure is shown like a failed save.

### Strings

`UIStrings` reads `ui.<code>.json` (shared with Windows: read, never modified) and the overlay
`ui.mac.<code>.json`. A key is looked up in `ui.mac.<lang>`, `ui.<lang>`, `ui.mac.en-US`,
`ui.en-US`, then it is the key itself (settings/i18n.cc does the same without the overlays).
Overlays are not languages (`ui.mac.zh-CN.json` has a dot in its code and is skipped by the language
list). The languages are listed as Windows lists them: the default first, then by code (简体中文,
English, 繁體中文). `ui.language` "auto" resolves through the system's preferred languages: Chinese
as the Windows `ui_table_for_locale` (zh-TW, zh-HK, zh-MO and zh-Hant-* go to zh-TW, other Chinese
such as zh-Hans-CN and zh-SG to zh-CN; macOS's Cantonese yue-Hant-* to zh-TW), other languages by
their first subtag (en-GB to en-US), anything else to English. `{0}` and `{name}` placeholders are
replaced in one pass.

`ui.mac.zh-TW.json` has the keys of `ui.mac.zh-CN.json`. It was made from it with OpenCC's
Simplified-to-Traditional tables (`data/opencc`) and then put in Taiwan's terms, checked against
`data/ui.zh-TW.json` (設定, 匯入/匯出, 資料夾, 檔案, 外掛, 快速鍵, 片語, 「」 quotes) and the macOS
Traditional Chinese names (Finder, 垃圾桶, 系統設定, 選單列). `StringsTests` checks that it has the same
keys and placeholders, no mainland term is left, and no text a page uses falls back to English. The
search finds a setting by its text in all three languages and by pinyin.

The overlay replaces texts that only make sense on Windows, and adds `mac.*` texts. Replaced keys,
and why:

| Keys | Why |
|---|---|
| `general.card_input` | "Input and startup": there is no startup switch on macOS, the system starts the input method |
| `general.data_bad_folder` | "inside ... the Windows folder" -> a system folder |
| `general.data_left` | "files in use ... delete after a restart" is a Windows file-locking case; now "delete them in Finder" |
| `keys.mod_ctrl`, `keys.mod_alt` | Ctrl -> Control, Alt -> Option |
| `keys.switch_hint`, `keys.capture_hint`, `keys.need_combo`, `keys.tap_only`, `keys.invalid` | shortcut names: Ctrl/Alt -> Control/Option |
| `keys.restore_confirm` | shortcut names, the macOS default of the style key is Control + ; (Control + Space is taken by the system, `engine/include/cxxime/config.h`), and there is no OK/Apply button |
| `keys.page_hint` | "PageUp / PageDown" -> Page Up / Page Down, fn + arrow on a laptop |
| `keys.conflict` | the Windows text names the Windows shortcut for switching to the input method; macOS does not use that setting |
| `wordlists.error_storage`, `phrases.more` | `wordlists\index.json`, `phrases\phrases.ini`: Windows path separators |
| `error.save_details` | `problems.log` / "Collect Diagnostics" are Windows; the input method logs to the unified log (Console) |
| `punct.table_hint` | a right click opens a menu instead of restoring at once; no beep (below, "Custom punctuation") |
| `learning.digits_translation`, `learning.keys_hint` | Ctrl -> Control |
| `learning.translator_missing` | the Mac downloads the model only (about 0.3 GB); Windows also its program |
| `learning.translator_hint` | the timing of a Windows processor is left out |
| `keys.voice_hint` | Ctrl and Alt, and a combination cannot be held on macOS; the switch is on the same page |
| `voice.usage` | the same for holding the key; the Windows text also names the Windows microphone setting |
| `privacy.doc_url`, `plugins.doc_url` | this repository's documents, not the Windows one's |
| `scheme.err_is_offline_pack` | the translation and voice models are imported on the Learning and Voice input pages |
| `models.privacy` | only secure keyboard entry is recognised, not a browser's private window |

Also replaced: `backup.exported` (the Windows text ends with the yes/no question "Open its
folder?"; here the alert has a Show in Finder button) and
`backup.backup_first` (the macOS button names Back Up First… / Import Without Backup / Cancel
instead of Yes/No/Cancel); added `mac.working`, `mac.backup.save_title`, `mac.backup.import_button`,
`mac.backup.backup_first_button`, `mac.backup.import_without_button`, `mac.backup.show_in_finder`,
`mac.wordlists.import_button` (the buttons of the questions; the Windows texts are message
boxes with Yes/No) and `mac.words.close` (the Edit dialog's Close button).

New keys (all `mac.*`): `mac.pending`, `mac.retry`, `mac.keys.*` (clear, the Command key, keys the
input method did not keep, a combination in hold mode, the notes about macOS shortcuts), `mac.voice.*` (below, "Voice input"), `mac.skin.*`,
`mac.models.*`,
`mac.error.*`
(errno texts), `mac.general.page_size` (the English `general.page_size` and `general.layout` are
both "Candidates:", which made two rows of the General page read the same; the Windows file is not
changed, the page uses the new key; `ViewWiringTests` now fails when two controls of a page have
the same title in either language). The phrase list added `mac.phrases.*` (why a change was
refused). Not replaced because the macOS pages never show them (allowlisted with the reason in
`StringsTests.swift`): `general.autostart`, `backup.apply_first`. `keys.note_system` and
`keys.sys_*` (Windows IME hotkeys, not caught by the check) are not shown: the card has notes of its
own (`mac.keys.advice_*`). The Learning page added `mac.learning.*` (the Mission Control note, a
chosen language without its pack, the two devices and a device from elsewhere, why the translator
does nothing, why the data folder cannot be moved now).

### Errors

`SettingsError` is what a backend throws (`.errno(code, path:)`, `.timedOut`, `.serverUnavailable`,
`.rejected`, `.fileWrite(path:)`, `.malformedReply`). `ErrorMessages` maps it to a text key plus
arguments and the text. errno without a path concerns the connection (`ENOENT`, `ECONNREFUSED`,
`EPIPE`, ... -> "the background service did not start"; `EAGAIN`/`ETIMEDOUT` -> "did not answer in
time"; `EACCES` -> "not allowed to talk to the input method"); with a path it concerns a file
(`ENOENT`, `EACCES` -> Files & Folders privacy hint, `ENOSPC`/`EDQUOT`, `EROFS`, `EBUSY`,
`ENAMETOOLONG`, `EIO`); anything else shows the system's text and the number. Reuses the Windows
keys where the text is right (`error.save_timeout`, `error.server_unavailable`,
`error.save_rejected`, `error.save_file`).

`.serverError(code)` is a result of the input method that says "failed" with an errno of
`ipc/include/cxxime/control_error_codes.h` (the `error_code` of a mutation or request result). It is
mapped as `settings/editor_app.cc` `save_error_message` maps the Win32 codes: `EADDRINUSE` ->
`error.hotkey_taken`; `ETIMEDOUT`, `EBUSY`, `EAGAIN` -> `error.save_timeout`; `EILSEQ`, `EINVAL`,
`EOVERFLOW` -> `error.save_rejected`; `ECANCELED` (the writer stopped: the input method is quitting)
-> `error.server_unavailable`; anything else -> `mac.error.server` (the system's text and the
number). The Windows "could not write the settings file: <path of default.json>" is not used: the
save error's mapping is not given the data folder (only the General page's card asks for it), so a
write failure shows the system's text instead.

## The control socket (SocketBackend)

The input method runs `cxxime::ControlServer` (`ipc/src/control_server_posix.cc`, `mac/control/`)
on `<confstr(_CS_DARWIN_USER_TEMP_DIR)>/zhiyi-<channel>.sock`. `SocketBackend` is the settings
program's client of it, in Swift, written from `control_protocol.h`, `control_protocol.cc` and
`control_socket_posix.cc` (it does not link the C++ code; the interop tests compare the two).

**Bytes** (`ControlWire.swift`). A frame is the 28-byte `ControlHeader` (magic `0x43434647`, version
1, message type, payload size, server epoch, revision; little-endian, packed) and the payload. The
reader takes 28 bytes and checks magic, version (any version >= 1, as `parse_control_packet`) and
size (<= 64 KiB) before it waits for or allocates the payload (`EILSEQ`, `EOVERFLOW`), then reads
exactly the payload. The encoder refuses a payload over 64 KiB (`build_control_packet`).
`ControlSubscribe` is process id, pointer size 8, reserved 0; `ControlMutationResult` is read by its
first 8 bytes (the prefixes are append-only); one shorter than 8 bytes ends the connection. A
`kPong` and a message type this program does not know are ignored (the connection stays, as in
`ControlClient`).

**Transport** (`ControlWireSocket.swift`, the rules of `control_socket_posix.cc`). The channel is
`[a-z0-9-]{1,32}`; the path must fit `sun_path` (103 bytes and the NUL). Before connecting, the
folder must be a real directory (`lstat`: a link is `ELOOP`) of the user without group or other
access (`EACCES`); after connecting, `getpeereid` must be the user (`EACCES`). Neither is retried.
Sockets are non-blocking, close-on-exec, `SO_NOSIGPIPE`; reads and writes loop over partial
transfers and wait with `poll` until a deadline or a stop pipe. Results are the errno values of the
C++ side (`ENOENT`/`ECONNREFUSED` nobody listens, `ETIMEDOUT`, `ECANCELED`, `ECONNRESET` the peer
closed, also mid-frame).

**Subscription.** `SocketBackend` has one thread of its own (never the main thread; the async
calls only wait on continuations). It connects, sends `kSubscribe`, and keeps the latest
`kConfigSnapshot`: within one server (epoch) a snapshot that is not newer than the kept one is
ignored, a snapshot of another epoch (the input method restarted) replaces it. A snapshot with a
zero epoch or revision, an empty payload or one that is not a JSON object, a frame that is not
complete `ioTimeout` (2 s) after the reader started on it, a bad header, and a `kMutationResult`
when no patch is in flight end the connection (as `ControlClient` does). When a connection ends
the thread connects again after a pause: `reconnectMin` (0.1 s), doubled after every attempt that
brought no snapshot (refused, or accepted and closed), up to `reconnectMax` (2 s), and back to
0.1 s after a connection that brought one: the rule of `ControlClient`, so a server that accepts and
hangs up is not hammered.

**SettingsBackend over it.**
* `loadConfig` returns the kept snapshot; before the first one it waits (at most `loadTimeout`,
  2 s; a connection that is up but sent no snapshot then gives `.timedOut`), and fails as soon as
  the connection attempt fails: `ENOENT`/`ECONNREFUSED` -> `.serverUnavailable`, `EACCES` ->
  `.errno(EACCES)` ("not allowed to talk to the input method"), a protocol error ->
  `.malformedReply`. A load while the last attempt failed (the window's "Try again") ends the
  thread's pause before its next attempt through a third pipe and waits for that attempt, so it
  finds an input method that started in the meantime at once instead of up to `reconnectMax` later;
  the pause after that attempt is the normal one (the signal is drained under the lock that the
  load signals under, so it cannot cut a later pause short). Without a socket path (no channel)
  there is no thread and a load fails at once with `.errno(EINVAL)`.
* `applyPatch` sends `kPatchUserConfig` on the subscribed connection, one at a time and only after
  that connection's first snapshot. The server answers `kMutationResult` with the generation of the
  configuration after the patch and pushes that snapshot after the result; the call returns the
  newest snapshot once it is that generation or newer (or of another epoch), so the window shows
  what the engine made of the value. A patch that changes nothing gets no new revision: the result's
  generation is the kept one and the call returns at once. A patch answered "done" whose snapshot
  never came because the input method quit returns with the first snapshot of the next server (an
  epoch of its own; that server read the file the old one wrote), and is not sent again. A result
  that says "failed" throws
  `.serverError(code)` (code 0: `.rejected`). A patch that no connection carried within
  `connectTimeout` (2 s) while no connection is live fails with `.serverUnavailable`; otherwise it
  has `patchTimeout` (10 s, the save time of `settings/editor_app.cc`) in all and then fails with
  `.timedOut` ("the settings may have been saved"). A patch whose result did not come before its
  connection ended is sent again on the next connection (at least once, as `ControlClient`: a merge
  patch applied twice gives the same configuration). A patch that timed out or was cancelled while
  on the wire stays "in flight" until its result comes, so that result is dropped instead of being
  taken for the next patch's. A task cancelled before its patch was queued throws
  `CancellationError` and sends nothing (the call's own ticket records it: no set of ids is kept).
  Over 64 KiB: `.serverError(EOVERFLOW)`, nothing is sent.
* `changes()` starts with the kept snapshot (under the lock, so no newer one can come first) and
  then gets each newer one, except while a patch is outstanding: then the patch's reply carries the
  newest snapshot, and if the patch fails, the snapshot held back is handed to the streams.
* `request(kind, payload, timeout)` / `requestJSON` are the one-request calls (`kLexiconRequest`,
  `kUserBackupRequest`, `kWordListRequest`): a connection of their own on a GCD thread, connect
  retried until `connectTimeout`, the answer must be the matching result type within `timeout`
  (`requestTimeout`, 30 s, when nil), cancellation ends the wait at once (`CancellationError`). A
  server that refuses a request closes the connection: `.errno(ECONNRESET)`.
* `perform(.clearLearningData)` is what Windows does (`editor_general_panel.cc`): lexicon
  `{"operation":"clear","kind":"pinyin"|"wubi","resource":"candidate_preference"}`, both kinds, the
  result's `succeeded`/`error_code` checked. `perform(.deleteExperienceRecords)` asks for the data
  folder and deletes the logs itself, as Windows does (there is no control message for it;
  `Core/ExperienceRecords.swift`).
* `info()` is the settings bundle's own version (the two ship together; there is no message for it).
* `stop()` ends the thread (it waits a moment; every wait of the thread also waits for the stop
  pipe), fails what still waits (patches and loads) with `.serverUnavailable` and finishes the
  streams. When a connection that brought snapshots ends, the status is `.connecting` during the
  pause (a patch then fails with `.serverUnavailable`, not with the errno of the hang-up). The app never
  stops it (the process ends).

**The window.** `AppContext` uses `SocketBackend` unless `--selftest` or `--fake-backend` is given.
When the load fails with `.serverUnavailable` the window shows `NotRunningView`
(`mac.not_running.title`/`.detail`, "Try again": a load, which makes the backend attempt at once),
never made-up settings; `ConfigModel.receive`
now takes a snapshot that arrives while nothing is loaded (`.notLoaded` or `.failed`) as the load,
and the app follows `changes()` also after a failed load, so the window loads by itself when the
input method starts. Other load errors show `LoadFailedView` as before. The interface language
follows `ui.language` of the model's document however it changes (`Localizer.follow`, set up by
`AppContext`), so a window loaded by an arriving snapshot is in the configured language too.

**Known gap:** `applyPatch`'s reply and the change stream reach the main
actor by two paths. If the server pushes an outside change in the microseconds between the reply
being taken and the model applying it, the model can apply that newer outside change first and then
the older reply, and show the older value of the outside change's keys until the next snapshot. It
needs an outside change at that instant; the model has no generation to order them by.

## Backup and word lists

As `settings/editor_backup.cc`, `editor_word_list_panel.cc` and `word_list_control.cc`, over the
requests `kUserBackupRequest`/`kWordListRequest` of the control socket (one connection per request,
`SocketBackend.requestJSON`). `Core/ControlRequests.swift` makes the requests and checks the
answers the way the C++ decoders do: the answer must be for the operation asked, `succeeded` a
boolean, `error_code` a number >= 0, a backup summary complete (all six members), a list's members
of their types; anything else is `.malformedReply`. A refused backup is `.serverError(code)`
(`.rejected` for code 0); a refused word list request is `WordListRefusal` (code, `existing_name`,
the file's language). Paths are at most 32768 bytes and not empty, ids at most 64 bytes and not
empty; these are refused before anything is sent.

* Backup: `export {path, components: 4063}` (kPortableUserBackupComponents of Windows 1.9.0,
  0xFDF: not the settings of this computer; tables, schemes, skins and model plugins included),
  `inspect {path}`, `import {path, components: 4063}`, each with 60 s to answer
  (`kBackupTimeoutMs`; 30 minutes for an export with over 50 MB of plugins or the import of a
  backup over 50 MB); word list requests use the default `requestTimeout`. When the data folder's
  `plugins` hold over 50 MB, Export… first asks whether to take them (`backup.plugins_size`: with,
  without = 0x7DF, or cancel). Back Up First… never takes them. After an import the message says
  how many items this computer kept under the same name (`backup.imported_skipped`), that the
  imported plugins must be allowed again (`backup.plugins_reconsent`), and names the new plugins whose
  plugin.json has no `command_macos` (`mac.backup.plugins_not_mac`: a Windows plugin cannot run
  here); the Skins, schemes and Models lists are read again. Export… first saves
  what the window has not saved (`ConfigModel.flush`), proposes `backup.file_prefix` +
  `YYYYMMDD-HHMM.zhiyi-backup` (local time; ` (2)`, ` (3)`... while the name is taken) in the last
  folder used, else Documents (`UserDefaults` key `backup.lastFolder`), and ends with "Exported to"
  and Show in Finder. Import… inspects the file and asks with its version, local time and size,
  then asks Back Up First… / Import Without Backup / Cancel; Back Up First… opens the save dialog
  (cancelled: the import is cancelled; a failed export: the import is not done). When the save
  before an export fails (`ConfigModel.failedSaves` grows during the flush: only a save counts, so
  a message the user dismisses meanwhile, or another page reports, changes nothing), nothing is
  exported and the page says so (`mac.backup.export_unsaved`), as `editor_backup.cc` stops when `save_config`
  fails; this holds for Back Up First… too (the import is then not done). After an import
  the window reloads the configuration (`ConfigModel.reload`). Refusals: `ENOENT` "missing",
  `EADDRINUSE` "the shortcut is taken", `EILSEQ` "not a backup", other codes "failed";
  connection problems the usual error texts. After "the backup was imported" is dismissed, the
  translation targets of the imported settings whose language packs are not installed are named
  (`backup.packs_missing`, as `editor_backup.cc`), with a button that goes to the Learning page;
  nothing is downloaded by the question itself.
* Word lists: `list`, `preview {path}`, `import {path}`, `set_enabled {id, enabled}`, `remove {id}`,
  `guessed {id}`. The open dialog shows only those kinds (`allowedContentTypes` from
  `WordListOps.extensions`; Windows' filter, without its "all files" choice) and the file's
  extension is checked here again (`.scel .yaml .yml .txt .csv .tsv`, ASCII case ignored: a type
  such as `public.plain-text` also takes in `.md`); a preview that adds nothing is a notice; the switch is shown at once and put
  back when refused; the readings question lists at most 40 words. The C++ codes
  `0x20000001`...`0x20000009` and `ENOENT` have their texts; others "failed". My words ("my-zh",
  "my-en") is one row: its switch is on while either list is, it sets both lists, Remove asks for
  both (a failed one does not stop the other; the lists are read again), its time is the later of
  the two. Known server-side gap (`server/src/word_list_service.cc`, not this program): the second
  "too many lists" check of the macOS import path does not set the refusal's `list.language`, so an
  English list that hits it reads "too many Chinese lists".

**The staging area.** The input method runs as another program and may not be allowed to read or
write where the user picked a file (sandbox, other folders' permissions), so files are handed over
in a folder of the user's temporary directory, beside the socket:
`<folder of the socket>/<socket name without .sock>-staging/<UUID>/<name>` (for the dev channel
`<getconf DARWIN_USER_TEMP_DIR>/zhiyi-dev-staging/…`; the name is the picked file's own for an
import, `export.zhiyi-backup` for an export). The root and each folder are made `0700`; the root
must be a real folder (not a link: `ELOOP`), of this user, closed to group and others (`EACCES`),
or nothing is staged. An import copies the bytes of the picked file (a link is followed) under the
name the user picked (the name whose extension was checked; a word list keeps it) into a new
`0600` file: only the data (`fcopyfile` `COPYFILE_DATA` into a file made with `O_EXCL`), so the
source's flags, ACL and extended attributes do not come along. A copy of the whole file
(`FileManager.copyItem`) would keep the `uchg` flag of a file locked in the
Finder, and that copy, a copy of the user's backup or word list, could then never be deleted. A
folder (`EISDIR`) or anything else that is not a file (`EINVAL`, a pipe is opened without
blocking) is refused and leaves nothing. A failed copy names the path that failed: the picked file
when it cannot be opened or read, the staged one when it cannot be made or written (of the copy's
own errors `ENOSPC`, `EDQUOT`, `EFBIG` and `EROFS` are taken for the staged side, the rest for the
picked one).

**Names and their limits.** APFS takes a name of up to 255 UTF-16 code units (255 CJK characters,
765 bytes), some other file systems up to 255 bytes. A name made longer out of a name at the limit
cannot be created, so none is made from the user's name:
* The staged copy has the picked name byte for byte. The path is joined as a string
  (`StagingArea.Item.path`): a URL made from a name decomposes it (NFD), which makes a Korean
  syllable three units and an accented letter two, so a 100-syllable name was refused.
* An export is staged as `export.zhiyi-backup` whatever the chosen name is. The input method writes
  a temporary file `<path>.tmp.<pid>.<n>` beside the path it is given
  (`platform/macos/file.cc` `write_file_atomically`), so a staged slot with the chosen name failed
  with `ENAMETOOLONG` for names near the limit.
* The hidden file beside the destination has a name of its own length (below).
Not covered: a destination or a picked URL that the system hands over already decomposed, and a
path longer than `PATH_MAX` (a destination folder within about 50 bytes of it leaves no room for
the hidden name).

The copy is deleted afterwards, on success, refusal, error and cancel alike (a backup's copy waits
between the questions and goes when they are answered or cancelled). Every removal
(`StagingArea.removeTree`: discard, `discardAll`, the stale sweep) clears the user's flags and
opens folders to their owner first, links not followed, so a locked file left by an older build or
by the input method goes too; a folder that still cannot be removed stays one of this run's, and
`discardAll` tries again at quit. An export gives the input method a path in a new folder; the file
it wrote must be a regular file (a link or folder is the input method's failure, `EIO`, and nothing
reaches the user's folder); it is moved beside the destination under a hidden name of a fixed
length (`.zhiyi-<UUID>.partial`, 51 characters) and renamed over the destination under the chosen
name (one step; when the rename fails the hidden file is removed); nothing written is a failure
(`EIO`). At launch, folders older than a day are removed (left by a run that did not end); at quit,
the folders of this run. Without a socket path nothing can be staged (`EINVAL`). `--selftest` and
`--fake-backend` stage in `$TMPDIR/zhiyi-fake-staging` (`StagingArea.fakeRoot`;
`NSTemporaryDirectory()` ignores `TMPDIR`).

## Quick phrases

The editor of `settings/editor_phrase_panel.cc`: the list (the first 150, then a line with the
count), Add, Edit, Remove, the place 1-9, Import (Sogou's phrases.ini or Rime's custom_phrase.txt;
those not there yet, by letters and text, are added), Export in either format, Clear. Remove and
Clear ask first. A phrase is one line in the dialog unless it already has several. Codes are up to 32
letters (the field takes no more) and, as on Windows, do not start with u or v.

The file is `phrases/phrases.ini` of the data folder the input method names now
(`DataFolderClient.query`, asked at each read and change; refused while the folder is being moved).
The engine's rules are in `Core/CustomPhrases.swift`, on bytes: UTF-8 with or without a BOM,
UTF-16LE with a BOM, otherwise GBK; position at most 9, at most 100,000 phrases, 90,000 bytes a
phrase, 64 MiB a file. It is always written as UTF-8 with a BOM. The input method sees the change by
the file's size and time and reads it again; there is no request to send.

Every change reads the file first, and replaces it only if it still holds what was read (temporary
file, `F_FULLFSYNC`, rename; a symbolic link stays one, a read-only file is refused). The list is
read when the page appears and when the app is activated; it does not watch the file in between.

Where it differs from Windows, on the side of keeping what the user has:

* comments, lines before the first entry and entries the input method skips stay in the file
  (Windows writes the file again from what it parsed);
* a file with bytes that cannot be decoded is listed but not changed; one that cannot be read (also
  a `phrases/` that is a link leading nowhere) shows an error, not an empty list;
* Edit, Remove and Clear are refused when the file changed since the list was shown;
* phrases beyond the 100,000th stay in the file: Remove and Clear work on the listed ones, the next
  ones then come into the list, and Clear's question says so (Windows writes only what it read);
* a new text of several lines whose first line starts with ";" or reads as "code,place=" is refused
  (Add, an Edit that changes the text; Import leaves such phrases out and counts them): the file
  could hold it, but `serialize_custom_phrases`, which the backup and the Windows editor write
  with, drops or splits it. One already in the file stays, and its letters and place can be changed;
* a GBK file that is changed keeps its old bytes as `phrases.ini.gbk-backup`;
* a text the format cannot hold (a later line that reads as an entry or a comment) or over the limit
  is refused with a message; leading empty lines are dropped and a lone CR becomes a line end;
* an export onto the file in use is refused; Rime's export is proposed as `custom_phrase.txt`.

Not covered by the tests: they ask no real input method for its data folder (a fake transport
answers); that the engine reads the written file again was checked with a harness around
`server/src/phrase_service.cc`, not with an installed input method; the open and save panels and the
Export menu are only read as source; nothing is typed into the dialog with an input method; the
formats are compared with the C++ code, not with a Windows machine. Quitting does not wait for a
phrase write still running (the write is atomic, so the file is the old one or the new one).

## Language packs and models

The logic of the Windows learning and voice input pages for their downloads (`update/`,
`settings/glossary_packs.cc`, the download parts of `editor_learning_panel.cc`,
`editor_translator.cc`, `editor_voice_panel.cc`, `editor_offline.cc`). The Learning and Voice input
pages use it (below). The app's own update is "Updates", further below.

**Trust.** `PackTrust.product` is the only trust of the built program's packs and models: the public
key of `update_public_key.inc` and `https://github.com/dd1000001000/zhiyi_ime/releases/download/`,
nothing from the environment, preferences or arguments (the app's own updates have a key and an
address of their own, `PackTrust.releases(at:publicKey:)`; neither key does the other's work). The manifest's signature (ECDSA P-256 over its exact
bytes) is checked before it is read; each file's size and SHA-256 before it gets its name. Redirects
are followed to any https address (GitHub redirects to its file servers; the hash decides).
`PackTrust.testing(publicKey:port:mirrorPort:)` (a server on 127.0.0.1) exists only when compiled with
`-D ZHIYI_PACK_TEST_TRUST`, which `build_settings.sh` gives the test program alone.

**Two sources** (`update/update_source.cc`, `update_http.cc`). The packs and models are also on a ModelScope
mirror (`PackTrust.mirrorDownloads`, laid out as `releases/<release>/...` with the models one folder per version);
the app's own update is not. A manifest is asked from both at once and the first one that is signed and parses
wins. A file comes from the side that last delivered in this run, else the side of the manifest, else GitHub, and
moves to the other on a failure, a 404, an HTML page, a wrong length or too slow a transfer (`PackTuning`). The
sizes and SHA-256 are those of the one signed manifest whichever side serves; a wrong or failing source installs
nothing. Tests: `PackSourceTests.swift` (two local servers).

**Where the files go** (`<data>` is the folder the input method names, as for the phrases):

| Path | What |
|---|---|
| `<data>/glossary/<source>-<target>.gloss` | a language pack |
| `<data>/glossary/state.json` | `{"removed": [ids]}`: built-in packs not copied back |
| `<data>/translator/translator.json`, `v<N>/<model>.gguf` | the translation model |
| `<data>/local/voice/voice.json`, `v<N>/` | SenseVoice |
| `<data>/local/voice-qwen3-asr/voice.json`, `v<N>/` | Qwen3-ASR |

The translator manifest's `runtime` entry is the Windows program: it is not read, downloaded or
asked of an offline package; the Mac's llama-server is `Contents/Helpers/llama-server` of the input
method (`translatorServerAvailable`). Built-in packs are looked for in its
`Contents/Resources/data/glossary/`, as `<id>.gloss` (`zh-en.gloss`, `en-zh.gloss`: the release's
files are named `<id>.v<N>.gloss`; `mac/package/build_app.sh` copies them there under the shorter
names).

**What a page does** with `PackController` (an `ObservableObject`, main actor):

* there is one per window, made by `UserFiles` over the same folder locator as the phrases (the fake
  folder with `--fake-backend` and in `--selftest`, which also have no application folder, so nothing
  is copied there);
* call `load()` when the page appears (seeds the built-in packs, reads what is installed);
  `refresh()` reads again. Until `ready`, show `problem` instead of what is installed; `problem` can
  also be set while `ready` (an unreadable `state.json`). Neither is stopped by the cancellation of
  the task that calls it (Cancel, or SwiftUI's `.task` when the page goes away): the input method
  is not asked from a cancelled task, which would hide everything read so far. A test's
  `PhraseFolderLocator` must refuse a cancelled task too (`PackFolder` does);
* draw `rows` (14 `PackRow`), `translator` and `voices[kind]` (`ModelCard`): `button.title`,
  `status`, `canRemove`. Whether the button can be pressed is `packs.canPress(row)` (and
  `canCheckAll`), `LearningController.canPressTranslator` and `VoiceController.canPress`: not while
  `.checking`, and while a package for that place is being opened or copied only Cancel (`press`
  would do nothing then). The three "Import from file…" buttons are enabled by
  `canImport(place)` (one button for both voice models, as on Windows); all texts are `LocalText`
  (`resolve(strings)`);
* actions: `press(subject)` (download, update, check or cancel, as the button says),
  `checkAllPacks()`, `askRemove(subject)`, `importPackage(url, from:)` with a URL from an open panel
  that allows `.zip`, `.json` and folders;
* show `question` with two buttons and call `answer(_:)`; show `notice` and set it to nil;
* `events` (`.installed(subject)`, `.removed(subject)`) says what arrived or went; the
  controller does not touch the configuration. As Windows 1.8.2 (`models_util.h`), a download or
  import chooses nothing and turns nothing on (R5): the Models page's controller says that the
  model is there to be chosen, and a model that is in use is tried again. A removed pack turns its
  language Off unless the translation plugin translates into it; a removed model that was chosen
  falls back to the other downloaded one, else its feature is turned off (R6). `events` has one
  subscriber chain: `LearningController` sets it, and `VoiceController` and `ModelsController`,
  made after it, pass every event on;
* `installedTargets(of:)` fills the two language menus; `isBusy` keeps the data folder from being
  moved: while something is downloaded, imported or removed and while the built-in packs are copied,
  not for a check for updates, which writes nothing and is never given the folder (Windows does not
  wait for one either); the link for offline packages is `PackTrust.offlinePackagesPage`.

**When the window opens**, with `update.notify` on, the installed language packs are checked for
newer versions (`start_pack_check(-1)` in `editor_app.cc`): once per start of the program, when the
settings have been read; no request with the setting off or with no pack installed; a failure is
said in the pack's row only. The setting is the reminder switch of the Updates page, shown in every
build, as on Windows; here it is titled "Check for updates when Settings opens", since a build
without an update address can tell of no new version, and the line under it says what is checked. The
built-in packs count as installed once they have been copied. Windows has no interval between such
checks, and neither has this. Not when the program was started with `--guide`, the installer's start:
installing asks nothing of the network that the user did not ask for (`PackController.opened`; the
application's own version is not checked there either, `UpdateController.opened`). Every request of the
packs carries `Accept-Language: *`, not the system's languages.

**Differences from Windows**, on the side of keeping what is there: a `state.json` that cannot be
read is not written over (removing a built-in pack is then refused, and no missing one is copied
back); in a model's folder only the record, `v<N>` folders and `download/` are removed; an offline
file is unpacked to `<name>.import`, so a partial download stays; partial model downloads are kept
under `download/<first 16 of the SHA-256>/`; a translator package needs no runtime; a model whose
`prompt` the engine does not know is refused before it is downloaded; the folder is asked again
before anything is put in place, and a move meanwhile stops it. A model that is not installed but
has files of an unfinished download or import (`download/`, `v<N>.new`) says so and offers Remove,
which deletes only those (Windows shows Remove for installed models only); a failed install takes
its `v<N>.new` away itself. `load()` copies no built-in pack that is being changed (one that is
only being checked is not), and changes of packs started meanwhile wait for the copying. Cancel on
a pack of an offline package stops the whole import and is not counted as a failure (Windows
imports without a Cancel). After Cancel the row is idle at once; what is installed is read again
afterwards. The program rewrites `state.json` one change at a time, so that two removals side by
side are both recorded (a second running copy of the program is not guarded against).

**A model's record** (`voice.json`): `version` is a whole number from 0 to 4294967295, or absent
(0). With anything else there is no model, here and in the engine
(`engine/src/voice_files.cc`). The translator's record is read
as before: such a `version` counts as 0.

**Tests** (`Pack*Tests`): the key is made for each run and the server is in the test program.
`PackOracleTests` has the engine's own code (`Tests/interop/pack_oracle.cc`, built by
`build_settings.sh`; `ZHIYI_PACK_ORACLE`) find what was installed. With
`ZHIYI_PACK_DOWNLOADS=<folder>` (`m6/manifests`, `m6/packs`, `m6/model`, `m7/manifests`,
`m7/sensevoice`, `m7/qwen3`) the published manifests are checked against the built-in key and the
files imported into a temporary folder (about 1.3 GB; give `ZHIYI_TEST_TIMEOUT` room).

Not covered by the tests: they fetch nothing from GitHub, load and run no model and try no proxy.

## Updates

`settings/editor_update_panel.cc` and the application part of `update/`, without Sparkle or any
other framework. The page: the reminder switch (`update.notify`, default on), the current version,
"Check now", and, when there is a newer release, its notes, "Update now" (Cancel while it
downloads) and, for releases on GitHub, a link to the release's page.

**Where, and with which key.** Two values of the application, Info.plist keys:

* `ZhiyiUpdateBaseURL`: a plain `https://` address ending in `/` (no user, query or fragment);
* `ZhiyiUpdatePublicKey`: the public key of the macOS updates, the base64 of X followed by Y of an
  ECDSA P-256 point. It is not the key of the language packs and models: that one is refused here,
  and there is no fallback to it.

Either empty, missing or unusable: the page says updates are not available in this build and nothing
of them is requested, read or written (the reminder switch stays: it also decides the language pack
check, "Language packs and models"). Neither an argument nor the environment changes them;
`--fake-backend` and `--selftest` have no updates at all. The template has both empty.
`build_settings.sh` and `mac/package/build_app.sh` fill them from `UPDATE_BASE_URL` and
`UPDATE_PUBLIC_KEY` of `mac/package/product.env`, and refuse the same values
(`mac/package/product_env.sh check`: stricter for the address than the program itself).

**Files on the server**, under that address:

| Path | What |
|---|---|
| `mac/latest-mac.json` | the manifest |
| `mac/latest-mac.json.sig` | its signature |
| `mac-v<version>/<PRODUCT_NAME>-v<version>.pkg` | the package, as `make_pkg.sh` names it |

The releases are on GitHub: the address is
`https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/`, `mac` is a release tag that
holds the manifest and its signature, and each `mac-v<version>` release (the tag that
`.github/workflows/macos-release.yml` builds) holds the package. The names differ from Windows'
`latest.json`, and a manifest naming a Windows installer, or another channel's package, is refused (as
Windows refuses a `.pkg`).

**The manifest** is the format of `update/include/cxxime/update.h`, UTF-8 JSON:

```json
{
  "version": "1.8.0",
  "file": "ZhiyiIME-v1.8.0.pkg",
  "url": "<base>mac-v1.8.0/ZhiyiIME-v1.8.0.pkg",
  "size": 12345678,
  "sha256": "<64 lowercase hex digits of the package>",
  "published": "2027-01-15",
  "notes": { "zh-CN": "...", "en-US": "..." }
}
```

`published` and `notes` are optional. `url` must be exactly the base address followed by
`mac-v<version>/<file>`; `<file>` must be `<PRODUCT_NAME>-v<version>.pkg`, where the product name is
the one the running program was built with (its `CFBundleName` without "Settings"). `version` has
three numbers; a pre-release (`1.8.0-rc.1`) is never offered.

**The signature** has the form of `latest.json`'s: ECDSA P-256 with SHA-256 over the exact bytes of
the manifest, written as the base64 of r followed by s (64 bytes), checked with
`ZhiyiUpdatePublicKey`. No private key is in this repository. The release workflow signs with the one
of the protected environment `update-signing`, which a person approves; whoever releases keeps the
original (`docs/macos/release.md`).

**To make a release**: `docs/macos/release.md`. `mac/release/make_update_key.sh` makes the key pair
once; the release workflow then signs the manifest of each published release
(`mac/release/ci_sign_manifest.sh`, with `mac/release/make_update_manifest.py`).
Any change to the manifest, a line ending included, needs a new signature.

**Behaviour**, as on Windows unless said:

* The check on opening happens once, when the configuration first arrives and `update.notify` is on;
  while the input method does not answer nothing is requested. It is silent about failures and "up to
  date". A newer version brings the reminder (Update now, Remind me later, Skip this version) once
  per start, not for a skipped version; the page still shows that one.
* A check downloads the manifest and its signature. Of this computer the requests carry only the
  program's version (`User-Agent: ZhiyiIME-Update/<version>`): no cookies, no identifier, and
  `Accept-Language: *` instead of the system's languages that URLSession would send by itself (so do
  the packs' requests).
* The package is downloaded with the packs' downloader (resumed from `.part`, system proxy), checked
  against size and SHA-256, and checked again right before it is handed over.
* **Installing**: the package is opened with `/System/Library/CoreServices/Installer.app`, nothing
  else. The program never runs an installer and asks for no rights. The Installer ends this program
  when it replaces the application (`pkg/preinstall`); the program does not close by itself.
* The download is not marked as quarantined (the app does not set `LSFileQuarantineEnabled`, which a
  test holds), so Gatekeeper does not stop an unsigned package; the signed manifest and the hash are
  what is checked.
* The next start of the version that was being installed says "Updated to ..." on this page and
  removes the packages. A newer pending version is kept (the Installer may still be open); Windows
  forgets it, because its installer closes Settings.
* A check by hand that finds nothing newer removes a version offered before (Windows keeps it).
* The page also opens when the input method does not answer (an update may be what repairs it).
* `update-state.json` is in `~/Library/Application Support/<settings bundle id>/`, the packages in
  `~/Library/Caches/<settings bundle id>/updates/` (Windows: both in the user data folder).
* The texts that name GitHub name the server instead when the address is elsewhere.

Not when the program was started with `--guide` (the installer's start): neither this check nor
that of the language packs is made then ("Language packs and models"); "Check now" still works.

**Tests** (`UpdateTests.swift`, with a server on 127.0.0.1 and a key made for the run; the reminder's
buttons in `Tests/alerts/`). Not covered: nothing is fetched from a real release; the Installer is
not opened (a closure stands for it); a downloaded package's quarantine mark is looked at in the
test program, not in the built app; no upgrade has been tried.

## The Learning page

`settings/web/pages/learning.js` of Windows 1.8.2, `docs/learning-mode.md`.
`App/LearningPage.swift` has the configuration controls, `App/LearningViews.swift` the rest.

| Key | Control | Rules (`LearningRules`, `ControlRules`) |
|---|---|---|
| `learning.chinese_target`, `learning.english_target` | the two language menus; a language without its pack is greyed, unless the chosen translation plugin's manifest lists it for those candidates ("(plugin)"); "translation is off" is said beside them while the switch is off | the layout is left as it is (Windows 1.8.2) |
| `learning.digits_type_translation` | switch | greyed while both are Off; goes off when the second one is turned Off |
| `learning.translator` | the translation switch, with the line of the model in use and "Change model" | greyed while it is off and the chosen model cannot serve (R3: not downloaded, no llama-server, a missing plugin); turning it on names the device "metal" unless "metal" or "cpu" is named (R4), and moves a paused plugin back (`plugins.translate_paused`) |
| `learning.translator_device` | menu: graphics processor (`metal`), `cpu` | greyed as Windows greys it; any other value is shown as an entry of its own |

* **Which model translates** is the Models page's choice (`plugins.translate`); this page has the
  switch, the built-in translator's row (download, check, update, cancel, remove), its device and
  the import of its offline package. The switch and the choice are independent (R7).
* **The preview** reads the chosen language's pack from the data folder (Chinese candidates, else
  English ones).
* **Language packs**: the two directions, each seven rows (download, check, update, cancel, remove),
  "Check all", "Import from file…" (any package: a translator package goes to its place) and the
  link to the offline packages.
* **Events** (`LearningController.handle`): a removed pack turns its language Off, unless the
  translation plugin still translates into it. A downloaded or imported translator turns nothing on
  (R5); when it is the model in use it is tried again. A removed translator in use: R6 (above).
* **The trial run** (`editor_translator.cc`): turning the translator on, choosing another device
  while it is on, and an update of the model in use start llama-server of the input method, translate
  a word and, on "metal", time three pages of seven words there and on the CPU. Meanwhile the card
  says so and its controls wait. A model or device that does not translate turns the translator off
  with `learning.translator_card_failed`; otherwise the card says which is faster. Nothing is tried
  in a build directory or with the fake backend, and not for a change made elsewhere.
* **Without llama-server** (the app is inside an input method that has none at
  `Contents/Helpers/llama-server`) the switch, the device, download, check, update and import are
  greyed and the card says why; Remove stays. A build directory cannot tell and leaves them usable.
* **Built-in packs** are copied to the data folder when the program opens and when the page does.

Different from Windows:

* The switch is saved before the trial (every change is saved at once), so the input method may
  start its own llama-server while the trial's runs; Windows tries on OK / Apply.
* A stored value is changed only by a choice: Windows shows Off for a language without its pack and
  saves that; here the menu keeps showing it, greyed, with a note. A graphics card's name from a
  Windows configuration stays until a device is chosen or the translator is turned on.
* The digits switch is greyed while nothing is translated (Windows leaves it usable and clears it
  when it saves).
* The questions have Remove / Cancel and Import / Cancel instead of Yes / No. A question and a
  notice never take each other's place: the later one follows.

Not covered by the tests: the page on screen (offscreen bitmaps and the alert tests only); the open
panel with folders; the buttons SwiftUI draws itself cannot be asked whether they are greyed (their
rules are tested, and that the views use them is read from the source); the trial runs against a
stand-in, not llama-server and a model; Control+number; the "about 1 GB of memory" of the model's
note is the Windows figure, not measured on a Mac.

## Shape-code tables

Issue #76 (Windows 1.9.0 `settings/web/input_tables.js`, `web_api_tables.cc`):
`Core/TableLogic.swift`, `Core/TableTool.swift`, `App/TableViews.swift`. Wubi 86, Traditional's
built-in tables and imported tables have one panel: name, file (import again, export, delete),
code length and commit rows, select keys, short codes first, words, code hints, temporary pinyin and
its lead key, and the table's own words. "Import a table…" under each Chinese language shows what
`Contents/Helpers/zhiyi-table preview` read of the picked file (format, encoding, code keys,
lengths, count, first lines, skipped lines and why), then imports it; the file panel allows every
file. The helper does the file work only (tools/zhiyi_table: `preview`, `import`, `reimport`,
`delete`, `discard`, `info`, `reset`, `words`, `word-code`, `add-word`, `delete-word`, `export-tsv`,
`export-original`); the settings (`shape_tables`, the table's options, the lists) are written here.

* An import that is not saved, or whose sheet was closed meanwhile, is removed again (`discard`).
* Delete takes the table out of the settings first (the method in use moves to the first ticked
  one), then moves its files to the Trash.
* A table the settings have no options for is typed with its file's options (Cangjie 5: five
  codes). The panel shows those, a change writes them whole with it, and "Restore defaults" writes
  them again. A built-in table's "short codes first" is greyed, as Wubi 86's.

Not covered by the tests: the file and save panels; the page on screen. The helper is tested on
files made by the tests (Tests/TableToolTests.swift), not on the built-in tables.

## The Skins page

`App/SkinPage.swift`, `App/SkinViews.swift`, `Core/SkinLogic.swift`; the contract is
mac/bridge/README.md "User skins". This program never reads or writes a skin folder: it runs
`Contents/Helpers/zhiyi-skin` of the input method it is inside (`list`, `validate`, `import`,
`rename`, `remove`, `where`) and writes the settings.

* A zip (or `skin.json`) the user picked is imported from a staged copy. An id that is taken is
  asked about: replace, keep both, or neither. Replacing the skin in use is followed by the patch
  that has it read again.
* Deleting the skin in use first saves `{"skin": ""}`, and removes nothing when that save failed.
* A build directory has no input method around it: the list says so and its buttons are greyed.

Not covered by the tests: the real tool (its commands and options are read from its source); the
file panel; the page on screen apart from the alerts.

## Input schemes

General > Shuangpin scheme and Aux-code scheme each have Import… and Manage… (the aux ones while
aux codes are on). `Core/SchemeLogic.swift`, `App/SchemeViews.swift`; the contract is
mac/bridge/README.md "Input schemes". This program reads no pack: it runs
`Contents/Helpers/zhiyi-scheme` and writes the settings.

* A picked zip is imported from a staged copy and the scheme is chosen in its picker. A taken id is
  asked about: replace, keep both, or neither.
* An aux scheme also takes a plain table (Windows 1.9.1, #91): the file panel offers packs and
  tables (`.zip .txt .tsv .csv .yaml`) or any file; the tool converts it, and the message says how it
  read (`aux_import.done`, a skipped line). A CSV of several schemes asks which (a button each,
  `--column <n>`; the answer is kept for "replace or keep both"); a table the tool refuses says its
  `aux_import.err_*`. A shuangpin scheme is still a zip only.
* Deleting the pack in use first saves the default scheme, and removes nothing when that save
  failed.
* Export writes into the staging area and moves the file to where the person chose.
* Without the tool (a build directory) the pickers still list the imported schemes found in the
  data folder (`SchemeCatalog`), and the buttons say there is no tool.
* **The keyboard** (Windows 1.8.2, `scheme_keyboard_json`, `general.js`): while the input style is
  shuangpin, a MacBook's main block under the scheme, the keys the scheme uses in blue with the
  initials and finals they type (not the key's own letter; ü for v, left out beside its u form) and
  the zero-initial key marked. The key map is `zhiyi-scheme view shuangpin <ref>`, asked once per
  scheme (again when the program comes to the front); one that cannot be read gives Xiaohe's, as the
  input method then uses it; without the tool the keys are plain. An answer for a scheme chosen
  before is dropped.

Not covered by the tests: the file panels; the sheet on screen apart from the alerts; the keyboard's
look (the self-test only checks that the shuangpin panel draws differently from the full pinyin one).

## Settings search

Command+F, or the box above the sidebar: the Windows search (`settings/web/search.js`) over the
pages and rows of this window. Chinese and English text whatever the interface language, pinyin of
the Chinese titles in full or by initials, the keywords and the config key; arrows and Return pick,
Esc clears. The chosen row is scrolled to and marked for a moment. The readings come from
`uv_chars.tsv` of the input method's data folder (`PackApplication.characterReadings`); without it
there is no pinyin matching.

A new row of a page needs an entry in `SettingsSearch.rows` and `.searchAnchor("…")` on its view
(Tests/SearchTests.swift checks both ways).

`Tests/alerts` presses the keys in the real window. Not covered by the tests: composing with an input method in
the search field.

## The Models page

`App/ModelsPage.swift`, `App/ModelsViews.swift`, `Core/ModelRules.swift`, `Core/ModelsLogic.swift`;
Windows 1.8.2 `settings/web/pages/models.js` and the rules of `models_util.h` (R1-R8).

* Five rows: word choice, sentences, next words, translation, voice. A row's menu lists what can be
  used now (R1): the built-in model, the built-in models that are downloaded, and the plugins that
  declare the role; a chosen one that is not downloaded stays shown as "not downloaded", a missing
  plugin as missing, with Fix (R2). A row with nothing usable says so with a way to the page that
  downloads one.
* A choice writes only the role's keys (R8): `plugins.*` (the word rows all five ids, so that one
  that showed as nothing does not come back), `voice.model` for a built-in voice model. Choosing
  never turns translation or voice input on or off (R7); the switches are on the Learning and Voice
  input pages, which show the model in use with "Change model". While a feature is off its plugin
  waits in `plugins.translate_paused` / `plugins.voice_paused`.
* A download chooses nothing (R5): the row says the model can be chosen now. A removed model that
  was chosen falls back to the other downloaded one, else the feature is turned off (R6).
* A plugin is written into the settings only after the input method confirmed it. The question is
  the input method's own window; no request of this program answers it. Microphone use asks a
  second time.
* Import copies the zip to `<data>/plugins/.incoming/`; the input method unpacks and removes it.
* Plugins do not work in terminal programs; the page says so.
* Windows 1.9.1 (issue #95, `web_api_models.cc` `row_off`, `builtin_running`): a word row whose
  General page switch is off is served by nothing, its plugin included. "Used for" lists it as off
  ("Word choice (off)") like translation and voice, the built-in model shows "not running" unless a
  switched-on word row has no plugin, and a chosen plugin whose switch is off adds
  `plugins.rank_off`, `plugins.compose_off` or `plugins.next_words_off` to the status lines
  (`ModelRules.rowOff`, `builtinWordModelRunning`).

Not covered by the tests: the input method's side of the plugin requests (`FakeBackend` stands in);
the confirmation window; the file panels; nothing is downloaded from the release server.

## Voice input

Windows 1.8.2 `settings/web/pages/voice.js`, `docs/voice-input.md`, `mac/voice/README.md`.
`App/VoicePage.swift`, `App/VoiceViews.swift`, `Core/VoiceLogic.swift`. The input method records and
recognizes; this program writes settings and fetches model files.

| Key | Control | Rules (`VoiceRules`, `ControlRules`) |
|---|---|---|
| `voice.enable` | the switch, with the line of the model in use and "Change model" | greyed while it is off and the chosen model cannot serve (R3: not downloaded, no recognizer, a missing plugin); turning it on moves a paused plugin back (`plugins.voice_paused`) |
| `voice.model` | "Use this" on a downloaded model's row; the Models page's Voice row | written alone (R7, R8) |
| `shortcuts.voice_input`, `voice.key_mode` | the voice key's box ("Switch keys") and the tap or hold menu, with its own Restore defaults | |
| `voice.language` | menu: `auto`, `zh`, `en`, `yue` | greyed with Qwen3-ASR; usable under a plugin |
| `voice.itn` | switch | greyed with Qwen3-ASR, which has its own number format |

* **Models**: both rows, SenseVoice and Qwen3-ASR (download, check, update, cancel, remove, "Use
  this"), one "Import from file…" for both and the link to the offline packages. Files go to
  `<data>/local/voice/` and `<data>/local/voice-qwen3-asr/` ("Language packs and models"), where the
  input method looks; `PackOracleTests` has the engine's `find_installed` find them there.
* **Events** (`VoiceController.handle`): a download or import chooses nothing and turns nothing on
  (R5); removing the chosen model falls back to the other downloaded one, else turns voice input off
  (R6).
* **Without recognition** (the app is inside an input method that lacks an executable
  `Contents/Helpers/zhiyi-asr-worker` or `Contents/Frameworks/libonnxruntime.dylib`) the built-in
  models cannot be used: the switch (for them), "Use this", the language menu, the number switch,
  download, check, update and import are greyed and the page says why (`mac.voice.no_recognizer`);
  Remove stays. A build directory cannot tell and leaves them usable. The voice key stays usable.
* **Microphone**: the permission belongs to the input method process. This program neither asks for
  it nor queries it (a test reads the sources for the calls); the card says where to allow it and its
  button opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone` through a
  closure that only the real app fills.
* **The trial run** (`start_voice_test`, `voice::time_recognition`): a downloaded or imported
  SenseVoice, when it is the chosen model, is loaded in zhiyi-asr-worker on the CPU and recognizes
  five computed seconds of sound four times; the row says how long one takes, or that the model does
  not run (voice input is left as it is, as on Windows). Meanwhile the model's controls wait.
  Qwen3-ASR is not tried. Nothing is recorded.

Different from Windows:

* No choice of a graphics card, so only the CPU is timed (no `voice-gpu.json`); `voice.device` is not
  written and stays as it is. `voice.max_seconds`, `voice.auto_stop_ms` and
  `voice.min_gpu_memory_mb` have no control (nor on Windows).
* Every change is saved at once; the question before a removal has Remove / Cancel.

Not covered by the tests: the page on screen; the open panel; the link to the Microphone pane (that
it shows that pane and that the input method is listed there); nothing is downloaded from the
release server and nothing is recorded; the trial runs against the worker's loop with a made-up
recognizer, not with a real model.

## Switch keys

The cards of the Keys page (Chinese/English, input style, punctuation, full/half width) and of the
Voice input page (the voice key), as Windows 1.8.2 (`keys.js`, `voice.js`); the Keys page says where
the voice key went, with a button that goes there. Click a box and press a key: a combination, or Shift,
Control or Option tapped alone (then the menu beside the box picks left, right or either). Escape
cancels. A key serves one switch (a tapped modifier whichever side); a taken one is refused with the
name of the switch that has it. The box of a recording says "press a key"; why a key was not taken
is a line of its own under the row; a key taken by the other page's switch names that page. Each
page's Restore defaults asks first and restores its own boxes (the voice key has no default, and
its menu goes back to tap); a box of the other page that holds a restored default is cleared, and
the card says which. The Mac default of the style key is
Control + ; (`default_style_shortcut`, `engine/include/cxxime/config.h`). The voice key has no
default; its row also has the tap or hold menu (`voice.key_mode`). In hold mode a combination gets a
note (`mac.keys.voice_hold_combo`): on macOS it works as a press that starts and a press that ends.

Written: `shortcuts.{ascii_toggle, english_style, punct_toggle, shape_toggle, voice_input}` and
`ascii_composer.switch_key.{Shift,Control,Alt}_{L,R}`, saved at once. The engine checks the switch
keys as one set and goes back to all defaults when they clash, so a patch that changes one of them
carries all of these the document has (`SwitchKeys.completing`): an older value in the user's file
cannot then undo what the window shows. If the input method still reports other keys after a save,
the card says so (`mac.keys.not_kept`). `activate_ime` and `Caps_Lock` are not written.

Recording uses a local event monitor (`App/KeyRecorder.swift`): it sees only events on their way to
this app, so it needs no permission, and a shortcut macOS or another program takes for itself never
arrives. Only the release of its modifier does, so before a modifier is taken as a tap the recorder
asks the login session for the seconds since the last key down
(`CGEventSource.secondsSinceLastEventType`, which needs no permission either): a key that went down
after the modifier means no tap, and the row says why (`mac.keys.taken_elsewhere`). Keys are
known by position (`NSEvent.keyCode`), as in `mac/ime/Adapter/KeyMap.swift`. Command is part of no
switch key (a key with it goes on to the app); Caps Lock is not taken; F12 and the keys outside the
engine's list are refused. A click, or leaving the window or the app, ends the recording.

Where it differs from Windows:

* only the keys of the switch that changed are rewritten, so a hand-written action such as
  `inline_ascii` stays (it moves with its switch to a new key). A box shows one key of a switch; a
  tap written by hand that no box shows (behind a combination, or a second modifier) is not given
  to the voice key, nor a hidden tap of the voice key to another switch: the choice is refused with
  the owner's name until that switch is cleared. Between the other four such a tap can still move.
  (Windows' Apply writes all six modifiers from its boxes, so a hidden tap is lost there.)
* a box is cleared with its button or its context menu, not by a right click alone;
* the note about a shortcut that is already in use is a fixed list of common macOS and text editing
  shortcuts; the user's system settings and other programs are not asked.

Not covered by the tests: typing on a keyboard into the real window (the tests hand synthetic events
to the application, in a window that is never shown, and call what the box and the Restore button
call, which take no synthetic click). Whether the left and right bits of a real keyboard are what
the recorder expects, other keyboard layouts and external keyboards, and the list of macOS shortcuts
have not been checked on screen. The count of seconds since the last key down was read in a process
with neither Input Monitoring nor Accessibility; that a key taken by a system or global shortcut is
counted has not been tried (it needs real key presses). The written keys are read back by the
engine's own code in the oracle.

## Custom punctuation

Each language's panel of the Languages & input page has its own table (Windows 1.9.0
`settings/web/punct_drawer.js`, `punctuation_table.cc`): Simplified's `punctuation.keys`,
Traditional's `punctuation.zh_hant.keys` (its defaults have 「」『』) and English's
`punctuation.en.keys` (every key types itself by default; its columns are just half and full
width). "Copy from…" fills the draft with what another language types. Traditional's panel has two
presets for " ' [ ] { } (corner or curly quotes), written at once; neither is lit once those keys
type something else. Until the user's file has Traditional's table, Traditional types Simplified's
keys (`config.cc`); the first write of either Chinese table writes Traditional's too, with what it
typed before, as the Windows program's first save does. A table has the 31 keys (every printable
ASCII symbol but `/`) with what each types at half and full width and what it does in the middle
of pinyin. A click on a value cell edits it in place (two
values with a space between are a pair, empty is the default), a click on "In pinyin" switches it,
"Reset all" asks first, OK saves at once, Cancel forgets. Return, Tab (also with Shift) and a
click elsewhere keep a box's text and close it. The engine's rules are ported in
`Core/Punctuation.swift`; the controller is `Core/PunctuationLogic.swift`, the views
`App/PunctuationViews.swift`.

The "In pinyin" cell of a page key (`shortcuts.page_up` / `page_down` as they are when the table is
opened) says "Page key" and cannot be switched; its menu still restores the default.

Differences from Windows: a right click (or Control click) opens a menu with "restore the default"
instead of restoring at once; a value that cannot be used is said in red instead of a beep, and OK
with such a value still in its box keeps the table open. `punct.table_hint` is replaced in
`ui.mac.*.json` for that reason.

The defaults shown are `data/punctuation.json`, copied beside the strings (`Contents/Resources/ui`)
by `build_settings.sh` and `mac/package/build_app.sh`; without it the table does not open.

Only changed cells are written. The snapshot of the input method holds what the engine understood,
and a patch replaces the whole list, so the list a change starts from is the one in the user's
`default.json` (data folder, only read here; writing stays with the input method). Items and members
the engine does not read stay where they are. Nothing is written, and the reason is shown, when that
file is not a JSON object or is over 1 MiB, when `punctuation.keys` is not a list, or when it does
not read as what the input method uses.

`build_settings.sh` also builds `<build>/punctuation-oracle` (`engine/src/config.cc`,
`punctuation.cc` and what they need, `server/src/config_store.cc`, and
`Tests/interop/punctuation_oracle.cc`; path in `ZHIYI_PUNCTUATION_ORACLE`). It compares the Swift
port with the engine on made lists (each language's table and Traditional's presets too) and puts
what the table writes through the real settings store.
Like the other C++ helpers it is skipped with `--no-interop` or when it does not build, and the run
says so.

Not tested: Tab while an input method is composing in a box (it is meant to stay the input
method's).

## The setup guide

Windows' installer registers the input method and the system switches to it; macOS does not add a
new input method by itself. The page "Setup guide" (`SettingsPage.guide`) says how:

* **The state**, read every 2 s while the page is shown and when the app becomes active, with
  `TISCreateInputSourceList` filtered by the input method's bundle identifier, installed sources
  included (`SystemInputSources`): not listed (not registered), registered but not added, added, in
  use. It needs no permission. Nothing enables, selects or registers a source (`GuideTests` reads
  the sources for those calls). A build that is not inside an input method says it cannot tell.
* **Adding it**: System Settings, Keyboard, Text Input, Edit, "+", Chinese (Simplified); a button
  opens the Keyboard pane (`x-apple.systempreferences:com.apple.Keyboard-Settings.extension`,
  through an injected closure, on a click only). When it is not under "+": reopen System Settings,
  log out, run the installer again (macOS lists it only after the installer registered it). The
  system's warning about input methods reading what is typed is explained.
* **Switching to it**: the input menu, Control + Space, the Globe key.
* **The privacy choice** the Windows installer asks:
  the two switches of the Privacy page, off unless chosen before, the input log only after its
  question. They are the input method's settings: while it does not answer, the card says so and
  offers to start it, and nothing is changed.

**When it is shown.** On the first run of a settings app that is inside an input method, until Done
(remembered in the app's preferences, key `guide.finished`); with `--guide` always; never by itself
with `--page`, with the fake backend or outside an input method. It stays in the sidebar, and the
window shows it and the About page also while the input method does not run.

**Packaging**: `mac/package/pkg/postinstall` starts the app as the logged-in user after the
registration, only when there was no earlier installation:
`open "<input method>.app/Contents/Helpers/ZhiyiSettings.app" --args --guide`. When that does not
work, the guide appears when the user first opens the settings from the input menu.

Not covered by the tests: the Keyboard pane's address; whether a running app sees the source's new
state after the user adds it (the tests read the state for Apple's own sources only); the installed
input method.

## Export Diagnostics

The About page's card, the counterpart of Windows' `collect_diagnostics.ps1`. "Export
Diagnostics…" collects into memory, lists every file with its size and what it is and says what is
never included; "Save…" then writes exactly those bytes into a zip the user names (proposed:
`zhiyi-diagnostics-<date>-<time>.zip` on the Desktop). Nothing is sent. With the fake backend the
button is disabled.

| In the zip | From | What is kept |
|---|---|---|
| `README.txt` | made | what the files are, what is never included, the list |
| `info.json` | made | versions and builds of the input method and this app, identifiers, macOS, model, processor, memory, preferred languages, whether the source is added, whether the input method runs and answers, whether the data folder was moved (not its path) |
| `files.txt` | the input method's bundle (this app's when there is none) | SHA-256, size and path of each file; links are not followed, a destination outside the bundle is not written |
| `logs/problems.log(.1)` | `<data folder>/logs/` (in use, chosen, default) and `~/Library/Logs/ZhiyiIME` | date, process, area, and the message only when it is one `DiagnosticsFilters` knows; paths cut to the file's name; a JSON error keeps its number only, because nlohmann's text quotes the input |
| `logs/experience(.1).jsonl` | the same folders | `start`, `config` and `health` records, listed keys only, short ASCII values |
| `crashes/<process>-N.ips` | `~/Library/Logs/DiagnosticReports` and `Retired` | the 10 newest of the input method, this app, `zhiyi-asr-worker` and `llama-server` whose identifier or path is the product's; exception, termination, stacks, loaded images; no registers, no memory, of the libraries' messages only the exception's type or the source line |

Never read: `input-*.jsonl`, `*-trace.jsonl`, the settings file, phrases, word lists, My words,
learning data, backups. A log that is a link is not opened. A log over 2 MiB is read from its end.
Home folders (also under `/System/Volumes/Data`), a moved data folder, other `/Users/<name>` and
`/Volumes/<name>`, the account's names and the computer's names are replaced; a computer name that
names nobody ("Mac") stays.

**A new `log_problem` message** has to be added to `DiagnosticsFilters`, after checking what it can
quote; `DiagnosticsTests` reads the calls of the sources and fails until it is. An unknown message
(a later or earlier version's) is written as left out.

Not covered by the tests: a real crash report (the fixtures are made to the format); the save panel
and Show in Finder; the card is drawn with its button disabled only; the file list of a packaged
input method.

## Tests

The tests are in `Tests/` and run by `build_settings.sh`. Those that need the C++ interop server,
the oracles or the stand-ins are skipped when these were not built; `ZHIYI_PACK_DOWNLOADS` adds the
checks of the published files. The tests' folders and socket folders go under `$TMPDIR` when it is set
(`NSTemporaryDirectory()` ignores `TMPDIR` on macOS), else the user's temporary folder (socket folders under `/private/tmp` when that
path is too long for `sun_path`); they are removed when the run ends normally. A run that hangs is killed
after `ZHIYI_TEST_TIMEOUT` seconds (default 480, the input oracle's edits alone take two and a half minutes; the alert tests, which take about five minutes,
600) and fails. The model tests do not depend on time:
the debounce clock is a `ManualScheduler`, in-flight saves are held and released by the test
(`FakeBackend.hold/release/releaseHeld/waitForPatches`), and the few waits for asynchronous work
poll for a condition with a deadline. Only `SchedulerTests`, `DataFolderTests` (the pauses of
`refresh` and of waiting for a move) and the socket tests (`SocketBackendTests`,
`InteropTests`: real sockets, real timeouts of fractions of a second) use the real clock (below);
the waits that a broken defence would turn into a hang have deadlines (a call that never returns
fails its test); the others are still caught by the run's watchdog, which fails the whole run.

* `ReduceTransparencyTests`: the system's switch is read at start and again at each notification, one publication per change, and the glass theme's wiring (the window, the pages, the tile, no environment switches).
* `GuideTests`: the states, first run and `--guide`, that only a click opens the pane, that no
  call enables or selects a source, the name from `InfoPlist.strings`, the privacy switches' wiring.
* `DiagnosticsTests`: each filter, the redaction, a package made from a made-up installation with
  canary words where the user's data is, the zip read back by `unzip`, `ditto` and `ZipReader`, the
  card's states.
* `JSONTests`, `MergePatchTests`: reader and writer (also fuzzed round trips with a seeded
  generator), RFC 7386 appendix A vectors, diff/apply round trip over 500 random pairs.
* `SchemaTests`: every key a page edits against `data/default.json`,
  `mac/package/default.mac.json`, the C++ defaults in `engine/include/cxxime/config.h` (members
  found by pattern, so a renamed member fails loudly) and the loader in `engine/src/config.cc`
  (the key and its section appear in it); options against `kFuzzyGroupNames`, `load_page_key`,
  the input style names, the clamps, the scheme ids of `data/schemes/shuangpin/` and `data/themes.json`.
* `StringsTests`: lookup order, missing key, missing language, broken files, overlay precedence,
  languages list, language resolution, placeholders; on the real files: overlay keys exist (or are
  `mac.*`) in both languages, same placeholders as the Windows text, no dead overlay key, every
  string-key literal in `Sources/` resolves in both languages, and no text of the pages' sections
  contains Windows wording (Windows, .exe, tray, Ctrl, Alt, backslash paths, PageUp, OK or Apply,
  ...) after the overlay, except an allowlist where each entry must really need it.
* `ErrorTests`: the errno table, every errno 1...106 gives a filled text in both languages.
* `PageTests`: the sidebar, hidden pages, titles, every configuration key belongs to one page and
  one schema entry, each page's view (`App/<Name>Page.swift`) writes exactly the keys its page
  owns, the choices have texts, the router.
* `ConfigModelTests`: the behaviour above, plus a model-based random run (60 rounds of random
  edits, refusals, outside changes, flushes: afterwards the window, the backend and the timers
  agree). `flush()` has a test for each way of returning early that we know of: the save chained
  by the save in flight (held, so `flush()` must still be waiting), a save in flight while nothing
  is unsaved (the user undid the edit it carries: the window equals what the backend confirmed
  last, but the save will confirm the edit, so `flush()` must wait and then send the undo), an
  edit made during the flush whose timer is still running when the save ends, and 70 saves in a
  row while the user keeps editing (more than any fixed limit of passes); after each, nothing is
  in flight or unsaved, no timer is left and the backend has the window's document. Also: an edit made while a save is out gets a full quiet time
  (the old edit's `maxWait` start is reset), and a cancelled follower of the backend's changes
  applies no snapshot, not even one already handed to it (`StreamBackend`, a test backend whose
  stream is fed synchronously).
* `PageLogicTests`: `ControlRules` (which control is greyed out by which key, always of its own
  page), the input log confirmation (nothing changes until it is confirmed), fuzzy pair order,
  font sizes, `perform` and its failure, `finishBeforeQuit` (quit at once when nothing is unsaved;
  otherwise not before the save ended, including an edit made while the quit waits, and a save in
  flight whose edit the user undid, where nothing is unsaved but the quit must still wait and send
  the undo), the length
  limit of a language code, the `Localizer` following `ui.language`.
* `BindingTests`: `App/Bindings.swift` built into the tests and used as a control uses it
  (`wrappedValue`): the input log switch only calls `confirm`, the fuzzy pair toggles keep the
  engine's order, the font size picker writes each choice's point size.
* `ViewWiringTests`: reads the `App/<Name>Page.swift` files (with a small bracket-matching reader
  that has a test of its own), checks that each page is a file of its own named after it, and checks every control's title against its key (two swapped bindings fail), that
  two controls of a page never read the same in either language, that each control is greyed out
  exactly by its key's rule, that each confirmation dialog performs its own action
  (`dictionary.clear_confirm` clears the learning data, `privacy.delete_confirm` deletes the
  records), that the input log is turned on only from `privacy.input_confirm` and its switch opens
  that dialog, and that `RootView` shows each page for its own entry.
* `LearningTests`: the languages, devices, part-of-speech labels and native names against the engine
  and the Windows panel; the rules and the patches they send; what is greyed; the menus, events,
  preview and notes; the translator check against made-up application folders; the pack reader on
  made-up and damaged files; the page's buttons by reading `LearningViews.swift`. With the pack oracle
  the reader is compared with `cxxime::Glossary` (`pack-oracle --lookup`) on those files, 300 damaged
  ones and, with `ZHIYI_PACK_DOWNLOADS`, entries across the two published packs.
* `PhraseTests`: the formats and encodings, the engine's fixtures
  (`mac/ime/Tests/headless/fixtures`) read and written back, what `PhraseDocument` preserves, the
  dialog's rules.
* `PhraseControllerTests`: add, edit, remove, clear, import, export against real files in a
  temporary folder: outside changes, a change just before the rename, damaged and unreadable files,
  read-only files and links, the GBK copy, a moved, missing or moving data folder.
* `PhraseViewTests`: reads `PhraseViews.swift`: which call each button and field makes.
* `VoiceTests`: the availability check, never on without a model, the model choice, download, update,
  removal and import against the test server, that a switch-off during a download or import stays,
  greying, the microphone button's opener, that no source asks for the microphone, the views' wiring.
  The `voice.*` defaults and written values are compared with the engine's reader in
  `SwitchKeyOracleTests`.
* `TrialTests`: when the two controllers try a model and what they do with the result, with answers
  the test gives; with the stand-ins, the two clients: the arguments, environment, requests and
  sound, failures, time limits, and that no process is left.
* `OpeningTests`: the language pack check when the window opens, light and dark, the links, the
  question about missing packs after an import, the progress of a data folder move.
* `PhraseOracleTests` (only when the oracle was built): `Core/CustomPhrases.swift` against
  `engine/src/custom_phrases.cc` on the fixtures, the limits, 6,000 seeded files and every GBK pair,
  and the C++ parser reads what this program writes as meant.
* `SchedulerTests`: `MainScheduler`, the clock of the shipping app, with the real clock and short
  delays: `now` never goes back and moves with the time, work runs once and never before its delay,
  cancelled work (at once, or while waiting) never runs, and the model on the real clock sends one
  patch a quiet time after the last of two edits. They check lower bounds only (a busy machine
  makes sleeps longer, not shorter) and wait for upper bounds with deadlines of seconds.
* `SwitchKeyTests`: reading, refusal, writing, Restore defaults, recording, the notes, the words in
  both languages, the editor over the fake, and the recorder's key table against
  `mac/ime/Adapter/KeyMap.swift`. `SwitchKeyOracleTests` (only when the oracle was built): the
  shortcut rules and spellings, the defaults, the boxes of `settings/switch_keys.cc` over 1,500 made
  configurations, and after each of 240 random changes the engine reads exactly the keys the window
  showed.
* `BackendTests`: the fake itself.
* `ControlWireTests`: the 28-byte header against offsets written out by hand, the reader's
  order of checks (magic, version, size, exact length), the subscribe and mutation-result payloads,
  the socket path rules (channel characters and length, `sun_path`), where the channel comes from
  (`--control-socket`, then `--channel`, then the Info.plist; nothing valid means no path), that
  `Info.plist.template` carries `@CHANNEL@` under `ControlChannelConfig.infoKey` and that the build
  fills and reads it back, the
  reconnect pause, what a failed connection means to the window, the result codes' texts in both
  languages, and `ConfigModel` taking a snapshot that comes while nothing is loaded.
* `SocketBackendTests`: `SocketBackend` against `FakeControlServer` (`Tests/FakeControlServer.swift`),
  a server in the test whose frames are made and read by its own code (`TestFrame`), not by
  `ControlWire.swift`: frames split byte by byte and several in one write, wrong magic, garbage,
  a header announcing more than 64 KiB (refused at once; exactly 64 KiB is read), version 0 and 2,
  a frame cut off, a frame that stalls past `ioTimeout`, patches (after the first snapshot only,
  the reply's snapshot, a refusal's code, a result nobody asked for, a timeout whose late result is
  not taken for the next patch, a cancel, a result whose snapshot never comes, a resend after the
  connection ended), stale and new-epoch snapshots, invalid snapshots, a restarted server, the
  pause before every attempt against a server that accepts and hangs up, nothing listening, the
  folder/link/peer checks (the peer check by giving the backend another expected uid), the
  one-request calls (answer, wrong type, silence, hang-up, cancel, too large, nobody), clearing the
  learning data, snapshots held back during a patch, `stop()` (and no descriptor left open), and
  `ConfigModel` on the socket from "not running" to saving. Also: a pong and
  an unknown type ignored, a 7-byte mutation result ending the connection (and the patch resent),
  a "done" patch answered by a restarted server's first snapshot, `stop()` ending a waiting load,
  a silent connection giving `.timedOut`, `.connecting` (not failed) after a good connection ends,
  "Try again" attempting at once (and the pause after it standing: exactly two attempts against a
  server that hangs up), no socket path failing at once, a patch cancelled before it was queued,
  and requests checking the folder before connecting and the peer after.
* `UserFilesTests`: the staging area (root name, copy under its own name with a non-ASCII
  name, `0700`, a link copied as a file, a missing file's `ENOENT` with its path, root refused when a
  link, open to others or of another uid, replace on deliver with nothing partial left, `EIO` when
  nothing was written, the stale sweep by age that spares this run's folders), file names and
  collisions, the time and size texts, the extension check, and every flow of both pages on the
  `FakeBackend` (`FakeBackend` implements the requests with a small backup file format and word
  lists read from files): export (flush first, components, 60 s, remembered folder, failures,
  cancel), import (question text, Back Up First… and its failure and cancel, reload, every refusal
  text), word lists (load, switch and its revert, My words, remove, readings, preview text,
  duplicate, nothing new, English, too many by language, cancel), and that the staging area is
  empty after each.
* `UserFilesSocketTests`: the same requests over the socket against `FakeControlServer`:
  the bytes of each request (read with `JSONSerialization`), the decoding of answers and the
  protocol errors, 60 s for backups against a short `requestTimeout`, the staged copy present under
  its own name when the server reads it and gone after success, refusal and cancel, an export
  written by the server into the staging area landing at the ` (2)` name, a non-ASCII `.scel` list.
* `SocketNitTests`: `SO_NOSIGPIPE` (`main.swift` sets `SIGPIPE` to its default action, so
  without it the run dies; a write to a closed peer is `EPIPE`, a request whose server hangs up
  mid-write fails with the errno), the reconnect pause back at `reconnectMin` after a connection
  that brought a snapshot, the subscription's connect being one attempt (a load fails at once when
  nobody listens), and a patch's reply snapshot not handed to the streams when a later patch fails.
* `UserFilesRepairTests`: a source locked in the Finder (`uchg`, with an
  extended attribute) gives an unlocked `0600` copy without the attribute, and nothing is left after
  discard, a word list import, cancel and refused preview, a backup import and cancel; a stale
  folder of an older build with locked files in a non-writable sub-folder is swept; a locked file
  in a slot goes by discard and `discardAll` and makes the export fail cleanly; a link is staged
  under the picked name; a folder and a pipe are refused; deliver refuses a link or folder in the
  slot; a failed rename leaves no hidden file; deliver to a chosen name at the limit (255 bytes,
  255 UTF-16 units); a negative
  `error_code` is malformed; a list without `enabled` is enabled; a cancelled Back Up First drops
  the waiting copy; a second word list pick (or a refused extension) drops the first copy; My words
  removal goes on after a failure, its switch and time take either list; an export stops when the
  save fails (also Back Up First…); the fake root follows `$TMPDIR` and the app uses it; the word
  list dialog's filter. `TestKit` clears flags before it removes the run's folders, so a test that
  leaves a locked file does not leave the folder behind.
* `UserFilesViewTests`: reads `BackupViews.swift` and `WordListViews.swift`: each question
  (`.alert` shown for its prompt case) has its buttons in order, each making its own controller
  call (swapped actions fail), Remove removes the list its question names, the pages show the new
  sections, the General page has the data-folder card, and the views never reach the IME except
  through the controllers.
* `MyWordsTests`, `MyWordsViewTests`, `MyWordsInteropTests`: the five requests' JSON and limits,
  both controllers (stale previews, paging, refusals and their texts), the wiring of the dialogs
  (read from the sources), and over the interop server that each request is byte for byte what the
  C++ codec writes back, that both sides refuse at the same limits, and a whole session through the
  real codec and `ControlServer`.
* `UserFilesNameTests`: an export is asked to write `export.zhiyi-backup` for destinations of any
  name (Back Up First… too) and arrives under the chosen one; a staged copy's name is the picked
  one byte for byte for names that would not fit decomposed or are at the limit, and discard and
  the stale sweep remove them; which path a failed copy names (a write failure is made by lowering
  `RLIMIT_FSIZE` for the one call, `SIGXFSZ` ignored); an export goes on when a message is
  dismissed or another failure reported during its flush, and stops when a save failed, also one
  already on its way and one whose message was dismissed.
* `DataFolderTests`: the data folder requests over the socket and `DataFolderFlow` (the move, the
  questions, refusals); `refresh` without an answer (asks again with a growing pause, ends on
  another error, at its deadline and when cancelled; a card opened while the server is down comes
  back by itself); where the folder dialog opens.
* `PageLogicTests` also checks `Localizer.follow`: the language of a snapshot that loads the window,
  of an edit, of an outside change under an unsaved edit, and of a reset.
* `InteropTests` (only when the C++ server was built): `Tests/interop/control_interop_server.cc`
  is the real `cxxime::ControlServer` and `control_protocol.cc` (built from `ipc/src`, not changed)
  around an in-memory configuration. `ControlSocketPath.path(channel:temporaryDirectory:)` gives the
  same path as `control_socket_path(channel, dir)` and refuses the same input (17 cases: slash or
  not, 32/33 characters, upper case, `_`, space, non-ASCII, `/`, a relative or empty folder, 103
  and 104 bytes). The frames this program makes are byte for byte the ones
  `build_control_packet` makes, `parse_control_packet` and this reader take and refuse the same 12
  packets, the payload decoders agree, and `SocketBackend` and `ConfigModel` work against the real
  server: load, a patch the server normalises, a patch that changes nothing, a refusal with
  `EADDRINUSE`, an outside change, requests (echo, a slow one timing out, a refused one), clearing
  the learning data (both kinds counted by the server; a failing lexicon), and a server killed with
  `kill -9` and started again over its stale socket file (new epoch). The server also includes
  `word_list_control.cc` and `user_backup_control.cc` as they are and answers with small file
  services; `WordListsController` and `BackupController` over `SocketBackend` against it: the paths
  the C++ decoders read are in the staging area with the file's own non-ASCII name, the flag and
  ids as sent, duplicate and unknown-id refusals, the export the C++ side wrote lands at the chosen
  file, import inspects and imports from the staged copy, a file that is not a backup is `EILSEQ`,
  and the staging area is empty after each. The server writes an export with the input method's
  own writer (`platform/macos/file.cc`, built as it is): it cannot write a name at the limit, and
  `BackupController` exports to such names all the same; a word list with a long Korean name is
  previewed from its staged copy. The backup half needs `shared/include` on the server's include
  path (`user_backup.h`), which `build_settings.sh` passes (the server's `features` command says
  which codecs were built).

`--selftest` sees neither a wrong debounce clock nor a wrong `flush()` loop; only the unit tests
guard those.

Not covered by the tests, for backup and word lists:
* The tests never start the input method. The bridge's control server hands these requests to the
  real services (`mac/bridge/ZYBControl.mm`: `UserBackupService`, `WordListService`); the
  pages are tested against `FakeBackend`,
  `FakeControlServer` and the interop server's small services, which use the real C++ codecs but
  not the real backup archive or word list reader.
* The backup interop half runs only when the interop server is built with `shared/include`
  (`build_settings.sh` passes it); without it the run says SKIPPED.
* The views are not built into `settings-tests`: the file dialogs (`NSSavePanel`, `NSOpenPanel`) and
  Show in Finder are checked by reading the sources (`UserFilesViewTests`), never opened. Of the
  alerts, those after a question are clicked by the alert tests (below); `--selftest` opens none.
* The staging sweep at launch and `discardAll` at quit (`AppDelegate`) are not run by any test (the
  `StagingArea` methods are); `DefaultsFolderMemory` (the real `UserDefaults`) is not tested, the
  tests use `InMemoryFolderMemory`.
* That the input method may read and write the staging folder (same user, `0700`) is assumed, not
  tested with a separate process of the real input method; deliver's one-step replace is shown by
  its result, not by a crash in the middle.
* Word list requests, the My words ones included, have the backend's `requestTimeout` (Windows:
  5 s for the list panel).
* That a folder whose removal fails stays one of this run's
  (`discard` keeps it in `live`) has no test, since the user cannot make a removal of their own
  file fail without root (a system flag such as `schg`, which `removeTree` cannot clear either);
  the `O_NONBLOCK` of the source's open (without it a picked pipe would hang the import: only the
  run's watchdog would catch it, not a check). The open dialog's filter is checked
  by reading `WordListViews.swift`, not by opening the dialog.
* That a failure of `fcopyfile` on the reading side names the picked file (a test cannot make a read
  of a regular file fail); what `NSSavePanel` and `NSOpenPanel` give for a long name that
  decomposes; the real `UserBackupService` and backup archive (the interop server uses the real file
  writer only).

### My words

The section's Add words… and Edit… buttons are shown whether or not there are words (Windows has
Edit only in the My words row). The dialogs follow `settings/editor_my_words.cc`; the server does
the checking and the storing (`server/src/word_list_service.cc`).

* **Add words.** One word a line, previewed 0.4 s after the last change; an answer for an older text
  is dropped, and Add previews first when the box changed since. The program checks the server's
  limits itself (100 word lines, 32 KiB), since the server closes the connection on a request it
  cannot decode. CR LF, CR and the Unicode line separators become LF. The box has the system's
  text substitutions off. Words that could not be added are reported before the dialog closes.
  Cancel drops the typed text without asking, as on Windows.
* **Edit.** Search (0.3 s after the last change), 100 words a page, change the reading of one word,
  remove the selected ones after a question. A page past the end (after removing) falls back to the
  last one; a failed change reads the page again. While a search is typed but its page not yet
  shown, Next, Back, a changed reading and a removal show the first page of that search.
* A request too large for one message (64 KiB; a box of quotes or backslashes doubles as JSON) is
  not sent and says what Windows says when a request fails (`words.error_load` and its siblings).
* Closing either dialog reads the word lists again (the server may leave the lists out of an answer
  that would be too long).
* **Export… and Import…** (Windows 1.8.2, issue #61; `Core/MyWordsFile.swift`). Export, shown while
  My words has words, reads every word 200 at a time and writes the header (`words.export_header`,
  each line a # comment), then the Chinese words ("word pinyin", or the word alone when it has only
  a Wubi code) and the English ones, each oldest first: UTF-8 without a BOM, CRLF. Import takes a
  file of at most 64 MB in UTF-16 (by its BOM), UTF-8 or GBK, asks with the number of word lines and
  adds them in boxes of at most 100 lines and 32 KiB (a longer line is skipped and counted). A box
  with nothing new counts as skipped; any other error stops there and says how many were added.
* Different from Windows: a Close button instead of the title bar's, and Command-Return adds (Return
  is a new line).
* Not tested: typing into the dialogs with an input method (in particular what Esc does during a
  composition in the Add box), the keyboard shortcuts, selecting with the mouse, and the sheets on
  screen. The buttons that are not in an alert are checked by reading `MyWordsViews.swift` and by
  calling the controllers, not by clicking. The interop test server's My words is a stand-in: it
  has the real codec, not the real word list service.

### Alerts

**The rule.** A button of a question moves the state on before it returns (`prompt = nil`, or
`DataFolderFlow.takeConfirmation`), and only then starts the work in a `Task`. Without that, the
state still names the question when the sheet closes: SwiftUI asks the question again, and when the
work's result arrives it takes that sheet away and does not present the result's alert. That is
what happened to "import finished" after "Import Without Backup": the controller held `.imported`
and no alert appeared until the page was made again. The same loses an alert when a result
replaces another alert that is on screen without a click.

**The test.** `Tests/alerts/` (its own program, `<build>/alert-tests`: Core, the views and the test)
hosts the real window in an `NSWindow` that is never shown. SwiftUI still asks it to begin a sheet
with a real `NSAlert` panel; the window takes the request itself, and AppKit's ordering calls are
replaced in that process so that nothing can appear. It clicks the questions' buttons (backup
import without backup, word list import, Remove, My words Remove, the data folder move) with the
work succeeding and failing, under three models of how a sheet closes, and checks which alerts are
presented. It also checks that the data folder card's refusal shows without scrolling at the end of
a page. It also clicks the phrase list's Add / Edit dialog and its Remove and Clear questions;
SwiftUI presents a `.sheet` only in a window that says it is visible, so for those the never-shown
window claims to be (`SheetSpy.claimsVisible`; the ordering calls stay replaced). For the switch key
card it also sends key events to the application (recorded, refused as taken, Escape, a tapped
modifier, a modifier whose other key went elsewhere, with a pretended keyboard, and that the row
grows by the reason), clicks a clear
button and answers Restore defaults. It types past the end of the phrase dialog's letters box and
presses Tab and Shift+Tab in a punctuation box. On the Learning page it checks which entries of the
language menus are greyed, chooses one, sees that a change from elsewhere is shown, answers the
Remove question both ways and has a notice arrive while the question is open and a question while a
notice is. For voice input it records, refuses and restores the voice key and answers the Voice input
page's Remove question both ways. It answers the question about missing language packs both ways
and sees the message of a translator whose trial failed; and it checks that the program's
appearance follows the theme and that a link's address is copied (to a pasteboard of its own). Not
covered: the links' context menu itself,
the tap or hold menu, AppKit's real sheet animation and timing, Back Up First… (a save panel). The alerts of the two My
words dialogs are clicked with the dialog's content put straight into the window, not as a sheet.

**Known limitation.** The word list rows stay enabled while a file is previewed or imported. A
Remove clicked in that time puts a question on screen that the import's own question or failure
then replaces without a click, and neither is presented until the page is made again.

Not covered: the views are not built into `settings-tests`; their wiring is checked by reading
the page files (`ViewWiringTests`), their bindings by `BindingTests`, and that they draw (detail pane
not blank, pages differ) and that quitting saves by `--selftest`. Layout, real clicks and keyboard
focus, accessibility and the sidebar's drawing are not tested; the real window (`ZhiyiSettingsApp`,
`App.main`) is only compiled.

Not covered by the tests, for the control socket:
* `SocketBackend` is tested against the two test servers above, not against the input method
  process.
* The race between a patch's reply and the change stream (Known gap, above).
* The partial-write, `EINTR`, `ENOBUFS` and `ENOTCONN` branches of the writer and the
  `EINPROGRESS` branch of connect are written as in `control_socket_posix.cc` but no test makes the
  kernel take them (local stream sockets accept 64 KiB writes and connect at once).
* `info()` is the bundle's own version.
* Deleting the records and opening the log folder are tested against a fake data folder answer,
  not an input method. Starting the input method is tested with closures in place of
  `NSWorkspace`, and the model check against made-up application folders.
* The one-request calls block a GCD thread for their whole wait (up to `requestTimeout`).
* `NotRunningView`'s "Try again" button and its text are drawn by the selftest (not blank) but no
  test clicks it: what the button calls (`model.load()` -> `loadConfig`, an attempt at once) is
  tested on the backend, the button's action only by reading `RootView.swift`.
* No test measures that nothing grows: the cancellation of a patch keeps no set (a ticket
  per call), which is shown by the code, not by a test.
* Timing claims are lower bounds plus generous upper bounds (seconds); the timeouts were not
  measured precisely.
