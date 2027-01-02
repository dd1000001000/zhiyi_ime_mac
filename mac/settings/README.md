# Settings program (macOS)

`ZhiyiSettings`, the SwiftUI settings program. It is a second app inside the input method, `Contents/Helpers/ZhiyiSettings.app`, and talks to the
running input method over a Unix domain socket. The input method owns the settings and most of the data; this program shows them and asks for
changes.

**Read first**: [Build and test](#build-and-test), [Structure](#structure), [Common changes](#common-changes), [Rules](#rules-that-are-easy-to-break).

**By subject**

| How it works | Pages |
|---|---|
| [ConfigModel](#configmodel-changes-apply-immediately) | [Languages & input](#languages--input), with [Input schemes](#input-schemes), [Shape-code tables](#shape-code-tables), [Custom punctuation](#custom-punctuation) |
| [The control socket](#the-control-socket-socketbackend) | [General](#general), [Skins](#skins), [Keys](#switch-keys) |
| [Strings](#strings) | [Dictionaries and backup](#backup-and-word-lists), [Word lists and My words](#my-words), [Quick phrases](#quick-phrases) |
| [Staging area](#the-staging-area) | [Learning](#learning), [Voice input](#voice-input), [Models](#models) |
| [Language packs and models](#language-packs-and-models) | [Playground](#playground), [Profile](#profile), [Privacy](#privacy) |
| [Alerts](#alerts) | [Updates](#updates), [Setup guide](#setup-guide), [Export Diagnostics](#export-diagnostics) |
| [Glassy window](#glassy-window), [Search](#settings-search) | [Tests](#tests) |

## Build and test

Needs only Xcode; no Xcode project, no XCTest, no third-party code. Nothing is installed or written outside the build directory.

```sh
mac/settings/build_settings.sh [dir]            # everything; without dir a new folder under $TMPDIR (printed)
mac/settings/build_settings.sh --typecheck-only
mac/settings/build_settings.sh --no-app         # tests only
mac/settings/build_settings.sh --no-selftest    # no app launch and no alert tests (both need a login session; the alert tests take several minutes)
mac/settings/build_settings.sh --no-interop     # without the C++ helpers; their tests are skipped
mac/settings/build_settings.sh --filter model:  # tests whose name contains the text
mac/settings/build_settings.sh --repeat 20
mac/settings/build_settings.sh --tsan
```

It builds `<dir>/ZhiyiSettings.app`, the C++ helpers the tests compare with, and the tests; runs the tests; runs the app with `--selftest`; runs the alert
tests. Placing and signing the app is `mac/package`'s job; it uses the script's `--build-only` mode, so the compiler flags are in one place.

Run it by hand:

```sh
<dir>/ZhiyiSettings.app/Contents/MacOS/ZhiyiSettings --fake-backend --page keys
```

| Option | What |
|---|---|
| `--fake-backend` | settings in memory, files in `$TMPDIR/zhiyi-fake-data`; no input method needed |
| `--page <id>` | the page to open: a case of `SettingsPage` (`Core/PageRegistry.swift`) |
| `--guide` | open on the setup guide |
| `--channel <name>`, `--control-socket <path>` | another input method than the one in `Info.plist` |
| `--ui-dir <folder>` | the text files, instead of `Contents/Resources/ui` |
| `--selftest [--png-dir <folder>]` | draw every page in a window that is never shown, and exit. `--png-dir` keeps the pictures |

Without a channel nothing is guessed: the window says that it could not load.

## Structure

```
Sources/Core/   Foundation and Combine only: the model and everything a control does. Tested.
Sources/App/    SwiftUI and AppKit: only which control edits what. `Bindings.swift` is also built into the tests.
Resources/      ui.mac.<language>.json: texts that replace or add to data/ui.<language>.json
Tests/          tests of Core, with a small runner
Tests/interop/  C++ programs the Swift code is compared with, and stand-ins for llama-server and zhiyi-asr-worker
Tests/alerts/   the real window, never shown, with its questions clicked
```

**Logic belongs in `Core/`.** The views are not built into the tests; tests read their source to check the wiring.

| Subject | Files in `Core/` (views: `App/` files with the same first word) |
|---|---|
| The settings document | `ConfigModel`, `ConfigSchema`, `Schema<Area>`, `MergePatch`, `JSONValue`, `Scheduler` |
| What the controls do, when they are greyed | `PageLogic` (`ControlRules`) |
| Pages, sidebar, search | `PageRegistry`, `SettingsSearch` |
| Connection | `SettingsBackend` (the protocol), `SocketBackend`, `ControlWire`, `ControlWireSocket`, `ControlRequests`, `FakeBackend`, `SettingsError` |
| Texts | `UIStrings`, `Localizer` |
| Languages & input | `InputRules` (the rules, as `settings/input_view_model.cc`), `InputMethods`, `InputLogic`, `FuzzyLogic`, `ZhuyinKeyboard` |
| Schemes, tables, punctuation | `SchemeChoices`, `SchemeLogic`, `SchemeKeyboard`; `TableLogic`, `TableTool`; `Punctuation`, `PunctuationLogic` |
| Skins | `SkinLogic`; the bundled tools are run by `HelperTool` |
| Keys | `SwitchKeys`, `SwitchKeysLogic`, `KeyRecording` |
| Files of the user | `UserFilesLogic` (backup, word lists), `StagingArea`, `MyWords*`, `RimeTables`, `ImportText`, `CustomPhrases`, `Phrase*`, `DataFolder` |
| Downloads | `Pack*`, `LearningLogic`, `VoiceLogic`, `OwnVoice`, `ModelTrials`, `TranslatorTrial`, `SpeechTrial`, `GlossaryReader` |
| Models and plugins | `ModelsLogic`, `ModelRules`, `PluginClient` |
| Playground, Profile, Privacy | `PlaygroundLogic`, `AdvancedLogic`, `UniStore`, `UniService`, `MemoryClient`, `MemoryLogic`; `ProfileLogic`, `ProfileController`; `ExperienceRecords` |
| Updates | `Update*` |
| Guide, diagnostics | `SetupGuide`, `FirstRunLanguages`, `InputMethodHost`; `Diagnostics*`, `ZipWriter` |

`Fake*.swift` are the stand-ins for `--fake-backend`, `--selftest` and the tests.

## Common changes

**A new setting**

1. Add the key with its type, allowed values and default to `Core/Schema<Area>.swift`. `SchemaTests` compares it with `data/default.json`,
   `mac/package/default.mac.json` and the engine's `config.h` and `config.cc`.
2. Put the control on `App/<Name>Page.swift`, with its texts from `data/ui.*.json`.
3. Add a row to `SettingsSearch.rows` and `.searchAnchor("...")` to the view. `SearchTests` checks both ways.
4. When it depends on another key, add the rule to `ControlRules` and `.disabled(!model.isEnabled(key))` to the control.
5. A setting an AI app may change is also in `data/settings_catalog.json`, whose rules are C++ (`settings/`). Change both.

**A new text**: see [Strings](#strings). **A new `log_problem` message** in the engine: see [Export Diagnostics](#export-diagnostics).

**A change of the control protocol**: `ControlWire.swift` is written from `control_protocol.h` and does not link it. Change both; `InteropTests` compares them.

## Rules that are easy to break

* A key belongs to one page and one schema entry.
* A question's button changes the state *before* it returns ([Alerts](#alerts)).
* Never ask the system for the microphone, enable an input source, or run an installer from here. Tests read the sources for the calls.
* Files the user picked go through the [staging area](#the-staging-area).
* No Windows words in a text a page shows (Ctrl, Alt, OK, Apply, backslash paths). `StringsTests` looks for them.
* Name what the program cannot do and why; do not hide the control. An app outside an input method (a build directory) cannot tell what the input method
  has, and leaves controls usable.

## ConfigModel: changes apply immediately

There is no OK or Apply button. `document` is what the window shows, `confirmed` what the input method last reported.

* An edit changes `document` at once and schedules a save. A key outside the schema, a wrong type or a value out of range is refused.
* The save sends the difference between the two as one merge patch: edits within 0.25 s go together, and a control that is dragged cannot hold the save back
  for more than 1 s. **The model compares documents and never combines patches**: "remove x" and "set x to an object" have no single merge patch.
* One save is in flight at a time. When it fails, its keys go back and newer edits stay. When it succeeds, the window shows what the input method made of
  the value.
* A change from outside goes under the unsaved edits and is never sent back.
* Keys that belong together are written together (`ConfigRules`): allowing the input log also joins the improvement program; leaving the program ends the
  log.
* `flush()` returns only when nothing is unsaved or in flight. Quitting waits for it (`finishBeforeQuit`).

Controls write through `ConfigModel.request`. It answers `needsConfirmation` for the input log; only the question's button turns that on.

**`default.json` changed by hand.** The input method reads the file again before each save and keeps what was changed there. When the window opens it
sends the empty patch (`takeHandEdits`), so that `document` has those changes too. A change made in the file while the window is open can still be
overwritten where the window sends more than the edited key: `languages`, `methods` and `shape_tables` together, the switch keys, the numbers of the
context, and lists.

**Known gap.** A patch's reply and the change stream reach the main thread by two ways. An outside change in the microseconds between them can be covered by
the older reply until the next snapshot.

## The control socket (SocketBackend)

The socket is `<user temporary folder>/zhiyi-<channel>.sock`, with the channel from `ZhiyiControlChannel` in `Info.plist`. The protocol, its limits and
the errors are in [mac/control/README.md](../control/README.md), the requests in [mac/bridge/README.md](../bridge/README.md).

* **Subscription**: one thread keeps a connection and the newest snapshot. A snapshot that is not newer is ignored, unless it is of a new epoch, which means
  that the input method started again. After a lost connection it tries again after 0.1 s, doubled up to 2 s.
* **Patches** go over that connection, one at a time, after its first snapshot. The call returns when the configuration with the patch has arrived. A patch whose
  answer was lost with its connection is sent again, which is harmless for a merge patch. After 10 s it fails with "the settings may have been saved".
* **Requests** (word lists, backup, data folder, plugins, AI changes) have a connection of their own and 30 s unless said otherwise.
* **Not running**: the window says so, never shows made-up settings, and connects by itself when the input method starts. The button that starts it is there
  only when this app is inside an input method.

Errors are `SettingsError`; `ErrorMessages` turns them into texts. An errno without a path is about the connection, one with a path about a file, and
`.serverError(code)` is the input method's answer.

## Strings

`UIStrings` reads `data/ui.<language>.json`, shared with Windows and never changed for the Mac alone, and `Resources/ui.mac.<language>.json`. A key is looked up in
`ui.mac.<language>`, `ui.<language>`, `ui.mac.en-US`, `ui.en-US`; without a text the key itself is shown.

* The overlay **replaces** shared texts that are wrong on a Mac: key names (Control, Option), paths, buttons Windows has and the Mac has not. New texts of the
  Mac are `mac.*`: a key that only the overlays have must begin so.
* A key put together at run time (`"fuzzy.region_" + name`) must be in the list in `StringsTests`, with all its endings.
* All three overlays must have the same keys and placeholders. Traditional uses Taiwan's terms (設定, 匯入, 資料夾, 垃圾桶), not converted characters alone.
* The input method reads the overlays too, for what it tells an AI app.
* `ui.language` `auto` follows the system: Chinese of Taiwan, Hong Kong and Macao gives Traditional, other Chinese Simplified, any other language English.
* A replacement without a use, a missing key and Windows words fail `StringsTests`. Exceptions are in its list, each with a reason.

## Pages

### Languages & input

Languages are ticked and ordered, and so are the methods of each. A name opens its own page; Esc and Command-[ go back. The rules are a port of the Windows C++
(`InputRules.swift`), and `InputOracleTests` compares the two.

* **Every edit writes `languages` and `methods` whole.** A partial object would mix with an older one in the file. The old flat keys of Simplified full pinyin
  are written with them.
* Traditional and its own methods are offered only when the input method has their data.
* The dot marks the method in use. The input method posts `<bundle id>.inputStateChanged`, and the page reads `input_state.json` again.
* Aux codes, the Tab key and direct aux codes are per method. Shuangpin's gather key is never the same as its lead key.
* "Copy from…" and "Restore defaults" are at the foot of a method.

#### Input schemes

`Contents/Helpers/zhiyi-scheme` does the file work ([mac/bridge/README.md](../bridge/README.md), "Input schemes"); this program writes the settings.

* A picked file is imported from a staged copy. A taken name asks: replace, keep both, or neither.
* An aux-code scheme may also be a plain table. The message says how it was read and what was left out; a CSV with several schemes asks which.
* Deleting the scheme in use saves the default first, and removes nothing when that save failed.
* The keyboard picture asks the tool for the key map once per scheme. A scheme that cannot be read shows Xiaohe's, which the engine then uses too.

#### Shape-code tables

`Contents/Helpers/zhiyi-table` previews, imports, exports and deletes; this program writes `shape_tables` and the options.

* An import that is not saved, or whose sheet was closed meanwhile, is discarded.
* Importing again keeps the user's options. A longest code the user never changed follows the new file.
* Deleting takes the table out of the settings first, then moves its files to the Trash.
* A table without options in the settings uses those of its file; a change writes them whole.

#### Custom punctuation

Each language has a table of 31 keys (every ASCII symbol but `/`). OK saves the table; Cancel forgets it.

* Only changed cells are written. A patch replaces the whole list, so the change starts from the list in the user's `default.json`, which is only read here. Items
  the engine does not understand stay. When that file cannot be read as what the input method uses, nothing is written and the reason is shown.
* Until Traditional has a table of its own it types Simplified's. The first change of either writes both.
* A key that turns pages says "Page key" in the "In pinyin" column.

### General

* **The recommendation switches** (`laya.rank`, `laya.compose`, `laya.next_words`) are independent, and each covers the built-in model and a plugin. They are greyed
  when the input method has no model and no plugin serves them. Any of them makes the input method read the text before the caret.
* **The data folder** is moved by the input method ([mac/bridge/README.md](../bridge/README.md), "Moving the user data folder"). It does not answer while it copies,
  so the card counts the files that arrive and asks again until an answer comes. The card is locked while a pack or model is being installed.
  Files in the folder that are not Zhiyi's stay where they are: after the move the card names the folders that still hold some (`other` of the answer).
* `plugins.in_private_boxes` is the engine's setting. macOS shows no private windows to an input method, and in a password field no key reaches it, so the switch
  changes nothing here now; its hint says so.
* **The window's theme** (`ui.settings_theme`): light, dark or like the system.

### Skins

`Contents/Helpers/zhiyi-skin` does everything with a skin folder ([mac/bridge/README.md](../bridge/README.md), "User skins"). Replacing the skin in use is
followed by the patch that has it read again. Deleting it first saves `{"skin": ""}`, and removes nothing when that save failed. The colour choice of the candidate
box is one choice over `theme` and `theme_follow_system`, greyed while a skin is chosen.

### Switch keys

The Keys page has four switches, and the correction key while correction is on; the voice key is on the Voice input page. A box takes a combination, or Shift, Control or Option tapped alone.

* **A patch that changes one switch carries all of them** (`SwitchKeys.completing`). The engine checks them as a set and goes back to all defaults when two clash, so
  an old value in the user's file could undo what the window shows.
* A key serves one switch; a taken one is refused with the name of its owner, also when that is on the other page.
* Mixed typing has a key of its own (Control+Option+M), beside its switch on the advanced model's page. It must be a combination. When it clashes the others stay valid:
  mixed typing alone cannot be entered, and its row says why.
* Only the changed switch's keys are rewritten, so an action written by hand (`inline_ascii`) stays.
* Restore writes the engine's `reset_switch_keys`: the punctuation and width switches have no key then.
* Recording uses an event monitor of this app alone and needs no permission. A shortcut the system takes never arrives, only the release of its modifier does.
  So before a modifier counts as a tap, the recorder asks how long ago the last key went down (`secondsSinceLastEventType`).
* Keys are known by position, as in `mac/ime/Adapter/KeyMap.swift`. Command, Caps Lock and F12 are not taken.
* The keys of the second and third candidate (`shortcuts.select_second_third`) may be a switch's or the voice key too, as on Windows: they pick only while there are
  candidates, so nothing is refused or noted.
* The notes about shortcuts of the system come from a fixed list; the user's own system settings are not read.

### Quick phrases

The editor changes `phrases/phrases.ini` of the data folder itself. The input method notices the new file.

* The format is a port of `engine/src/custom_phrases.cc`, compared by `PhraseOracleTests`. Limits: 32 letters a code, position 1-9, 100,000 phrases, 64 MiB a file.
* Every change reads the file again and replaces it only when it still holds what was read. Edit, Remove and Clear are refused when it changed since the list was shown.
* **Nothing of the user's is lost**: comments, entries the engine skips and phrases beyond the limit stay. A file that cannot be decoded is shown but not changed. A GBK or
  Big5 file is rewritten as UTF-8 and its old bytes are kept as `phrases.ini.gbk-backup` or `.big5-backup`.
* Import takes Sogou's `phrases.ini` and Rime's `custom_phrase.txt` and says what it left out.
* "Insert date" writes a variable at the caret (and the `#` in front that switches them on); below, the editor shows what the phrase would type now. `PhraseDates`
  is a port of the engine's expansion with ISO week numbers, compared by `PhraseOracleTests`.
* **Templates** (`PhraseTemplates`) are a comment line `; zhiyi-template-v1={...}` below our heading, so other programs pass them by. A date template is an expression the
  controls can write and read back as it is; anything else is shown as an expression. Nothing here evaluates one: the input method does (`kListToolsRequest`), and Add or
  Save waits until every output works. A template the engine cannot compile is still listed, to be corrected. Rime's format has none: an export says how many it left out.

### Backup and word lists

* **Export** saves the window's changes first, and stops when that fails. It holds everything except the settings of this computer, the voice sample too. Plugins
  stay out. It says what was left out.
* **Import** shows the backup's version, time and size, then asks: Back Up First…, Import Without Backup, Cancel. Afterwards it says what could not be taken,
  which chosen plugins are not on this Mac (the built-in models serve until they are imported again), and what an older backup's plugins need. Missing language packs
  are named, not downloaded.
* **Word lists** (`.scel .yaml .yml .txt .csv .tsv`) are previewed before the import, with the reasons for words that are left out. A Rime dictionary's `import_tables` are
  copied beside it (`RimeTables.swift`); macOS may ask for access to that folder.
* **Mixed files** (`ListTools`, `Followers`): a `.txt`, `.tsv` or `.csv` may hold words, alternatives and places. The input method divides it and keeps it for 15 minutes under
  a token; the lines that can be read both ways are asked about first, then the usual question comes. One file at a time. Replace puts a file in the place of a list and
  keeps its switch, its order and the places of the words that stay.
* A change of a list names the revision it was read at. When the lists changed since, it is refused and must be done again.
* The alternatives of an imported list cannot be edited, only their place; those of My words can.
* **Known limitation**: the rows stay enabled during a preview or an import. A Remove clicked then puts up a question that the import's own question replaces.

#### The staging area

The input method may not be allowed to read a file where the user keeps it, so files are handed over in
`<user temporary folder>/zhiyi-<channel>-staging/<UUID>/`, folders 0700, files 0600.

* Only the data of a file is copied. A copy with its flags would keep the lock of a file locked in the Finder and could not be deleted.
* Names are never made longer than what the user picked, and are not decomposed: a name near the limit of 255 units would fail. An export is always staged as
  `export.zhiyi-backup` and renamed at the end.
* The copy is removed on every way out; leftovers older than a day are removed at launch.

#### My words

One word a line, previewed as you type. The program checks the server's limits itself (100 lines, 32 KiB), because the server closes the connection on a
request it cannot read. Export writes all words; Import adds a file (64 MB at most) in boxes of that size.

### Learning

* The language menus grey a language without its pack, unless the chosen plugin translates into it. A value that is stored but not available stays shown, with a note.
* The translation switch and the choice of the model (Models page) are independent.
* `learning.translator_only`: every language can be chosen without a pack. Turning it off, or losing the model, takes away the languages whose pack is missing.
* **The trial run**: turning the translator on, another device, or an update starts the input method's `llama-server`, translates a word and compares the graphics
  processor with the CPU. A model that does not work turns the translator off. Nothing is tried in a build directory.
* Without `llama-server` in the input method the controls are greyed and the card says why.

### Voice input

The input method records, also the voice sample; this program only writes settings, fetches models and asks for the sample.

* The microphone permission belongs to the input method. This program neither asks for it nor queries it; its button opens the system's page.
* Without `zhiyi-asr-worker` or ONNX Runtime in the input method the built-in models cannot be used, and the page says why. The voice key stays usable.
* `voice.text_in_box` is never grey: with SenseVoice it does nothing. `voice.max_seconds` has no control.
* **Only my own voice** (`voice.own_voice`, `OwnVoiceController`): the speaker model is a package like the voice models. The sample is recorded, checked, kept and deleted
  by the input method (`kOwnVoiceRequest`, 106; [mac/voice/README.md](../voice/README.md)); the page shows its level and never opens the file. A recording that is not
  asked about for 5 s is dropped, and leaving the page cancels it. The switch may be on before both are there; the page then says what is missing.
* A downloaded SenseVoice that is the chosen model is tried with computed sound and the row says how long it takes. Qwen3-ASR is not tried.

### Models

Which model serves word choice, sentences, next words, translation and voice, and how much text before the caret a plugin gets (one of the engine's `kContextSteps`; the built-in models' is fixed). The rules (R1-R8, `ModelRules.swift`):

* **A choice writes only its role's keys and turns nothing on or off. A download chooses nothing.**
* A removed model that was chosen gives way to another downloaded one; without one the feature is turned off.
* While translation or voice is off, its plugin waits in `plugins.translate_paused` / `plugins.voice_paused`.
* A plugin is written into the settings only after the input method confirmed it, in its own window. No request from here can answer that question.
  A plugin that is to get the text after the caret too (advanced choice, advanced predictions) is confirmed with `"after": true`.
* The functions of the advanced model can use a plugin as well (`ModelRole.advanced`). Their rows are on its page; a plugin's status, uses and removal stay here.

### Playground

What is still being tried: the advanced model. Letting an AI app see and change settings ([docs/settings-mcp.md](../../docs/settings-mcp.md)) is on the Advanced page; its keys
kept their names.

* `playground.mcp.enable` is off by default; each method has a switch. **These keys must never get into `data/settings_catalog.json`**, or an AI app could reach the
  switches that hold it back.
* The names and order of the methods are those of `settings/mcp_methods.cc`; a test compares them.
* The connection texts name `Contents/Helpers/zhiyi-mcp` of the input method around this program. Outside one there is no command.
* The list of changes is asked for with `kMcpRequest`, operation `history`. This program sends no other operation.

**The advanced model** (`AdvancedController`, `playground.uni.*`) is a base model and a small file (LoRA) for each function: mixed typing, correction, memory, advanced
choice and advanced predictions. There are two, 0.5B and 1.7B (`playground.uni.model`, `UniModelKind`), each with a manifest, versions and a folder of its own; the page
shows and changes the files of the chosen one. The rules are those of `settings/web_api_uni.cc`.

* The main switch downloads and tests nothing. A function without its file downloads it when it is turned on, the first one together with the base. Cancelling turns that
  function off; what came is kept, and the next download goes on from there. The download button brings the base with mixed typing and the files of the functions that are
  on, and turns nothing on.
* A function that is on without its file in the chosen model stays on and its row says what to download. Removing the last model that has the file turns it off.
* Each function but memory can use a plugin instead (`plugins.convert`, `correct`, `remember`, `advanced_rank`, `advanced_next`). Choosing one turns the function on, unless
  another switch must be on first, and downloads nothing. Back on the downloaded model, the function stays on only with its file. While a chosen
  plugin is not on this Mac the downloaded model serves.
* The input method runs the program (`kUniRequest`, `UniService`): this program asks it to end the servers before files change, and to time the chosen device. A device
  that does not work turns off the functions that use the downloaded model, as a removal and a failed download do; those with a plugin go on. The processor is never chosen
  in its place.
* The notes are asked for with `kMemoryRequest` (`ipc/include/cxxime/memory_control.h`). Their changes act at once and are not part of the settings document.
* `playground.uni.*` stays out of `data/settings_catalog.json`, as the switches above. Three settings of mixed typing are in it: `methods.mixed.en`, `space` and
  `expand_on_down`.

### Profile

The page draws `profile_stats.json` of the data folder.

* The built-in word model has one card. Its name changes with each version, so the counts of all versions are added up under the newest name, by date.
  This happens in memory only; the file keeps them apart.
* Translation, voice and plugins are in the group "Other models", folded at first. It stays as the user left it while the window is open, and a search
  result inside it unfolds it.

The switch `profile.enabled` and "Clear statistics" are on the Privacy page; clearing is done by the input
method.

### Privacy

* **Delete all records** removes `experience*.jsonl`, `input-*.jsonl` and the diagnostic log (`server-trace.jsonl` and its older parts, `tsf-<n>-trace.jsonl`, `host-<name>.jsonl`) from `logs/` of the data folder in use, the
  chosen one and the default one. `problems.log` stays. What cannot be deleted is reported, and nothing is deleted while the data folder is moving.
* **The diagnostic log** (`diagnostics.trace_mode`) is off by default. The switch writes `normal`, and keeps a mode written by hand while it is on. In a
  private input box the input method logs neither what was typed nor counts that would tell it.

### Setup guide

macOS does not add a new input method by itself, so the guide shows how and watches the state (every 2 s while it is shown). It enables, selects and registers
nothing.

* It opens on the first run until Done, and always with `--guide`, which the installer uses after a first installation.
* It asks for languages and methods while the user has no `languages`, and for the privacy choices, which are off unless chosen.
* When the installer started the program, nothing is asked of the network.

## Language packs and models

The downloads of the Learning, Voice input, Models and Playground pages. `PackController` does the work; one per window.

**Trust.** The public key and the addresses are built in (`PackTrust.product`). A manifest's signature (ECDSA P-256 over its exact bytes) is checked before it is read, and
each file's size and SHA-256 before it gets its name. Nothing from the environment or arguments changes this; the test key exists only in the test program
(`-D ZHIYI_PACK_TEST_TRUST`).

**Two sources**: GitHub and a mirror on ModelScope. A manifest is asked from both, and the first that is signed and readable wins. A file moves to the other source when one
fails or is slow. The sizes and hashes are those of the signed manifest whichever source serves.

| Path in the data folder | What |
|---|---|
| `glossary/<source>-<target>.gloss` | a language pack |
| `glossary/state.json` | built-in packs the user removed, so that they are not copied back |
| `translator/translator.json`, `v<N>/` | the translation model |
| `local/voice/`, `local/voice-qwen3-asr/` | SenseVoice, Qwen3-ASR |
| `local/voice-own/` | the speaker model of "only my own voice" |
| `uni/uni.json`, `v<N>/`; `uni-1.7b/` | the advanced model, 0.5B and 1.7B (`shared/include/cxxime/uni_files.h`) |

* The data folder is asked for again before anything is put in place; a move meanwhile stops it. `isBusy` keeps the folder from being moved.
* An unreadable `state.json` is not written over. An unfinished download is kept and offered for removal.
* The `runtime` entry of the translator's and the advanced model's manifests is the Windows program and is ignored.
* When the window opens and "Check for updates when Settings opens" is on, the installed packs are checked once. Requests carry `Accept-Language: *`, not the system's
  languages.

`ZHIYI_PACK_DOWNLOADS=<folder>` with `build_settings.sh` also checks published files you downloaded (`Tests/PackOracleTests.swift`).

## Updates

The app's own updates, without another framework. How a release is made is in [docs/macos/release.md](../../docs/macos/release.md).

**Address and key** are `ZhiyiUpdateBaseURL` and `ZhiyiUpdatePublicKey` of `Info.plist`, filled from `mac/package/product.env`. The key is not the one of the packs, and there is no
fallback to that. When either is empty or unusable the page says that this build has no updates, and nothing is requested.

| Under the address | What |
|---|---|
| `mac/latest-mac.json`, `mac/latest-mac.json.sig` | the manifest and its signature |
| `mac-v<version>/<PRODUCT_NAME>-v<version>.pkg` | the package |

```json
{
  "version": "1.8.0",
  "file": "ZhiyiIME-v1.8.0.pkg",
  "url": "<base>mac-v1.8.0/ZhiyiIME-v1.8.0.pkg",
  "size": 12345678,
  "sha256": "<64 lowercase hex digits>",
  "published": "2027-01-15",
  "notes": { "zh-CN": "...", "en-US": "..." }
}
```

`published` and `notes` are optional. `url` must be exactly the address, `mac-v<version>/` and the file, and the file must have this build's product name. Pre-releases are
never offered. The signature is the base64 of r and s over the exact bytes, so any change, even of a line end, needs a new one.

* The check on opening happens once, says nothing about failures, and reminds of a new version once per start. The request carries only this program's version.
* The package is checked again right before it is opened with the system's Installer. **This program never runs an installer and asks for no rights.**
* The download has no quarantine mark, so Gatekeeper does not judge it; the signed manifest and the hash are what is checked.
* The page also opens when the input method does not answer, because an update may repair it.
* State: `~/Library/Application Support/<settings bundle id>/update-state.json`. Packages: `~/Library/Caches/<settings bundle id>/updates/`.

## Export Diagnostics

A card on the About page. It collects into memory, lists every file, and writes exactly those bytes where the user says. Nothing is sent.

| In the zip | What is kept |
|---|---|
| `README.txt`, `info.json` | what the files are; versions, macOS, model, memory, whether the input method answers |
| `files.txt` | hash, size and path of each file in the app |
| `logs/problems.log` | only messages `DiagnosticsFilters` knows; paths cut to the file's name |
| `logs/experience.jsonl` | `start`, `config` and `health` records, listed keys only |
| `crashes/` | the 10 newest reports of each of the product's own programs, without registers and memory |

**Never read**: the input log, the diagnostic log, the settings file, phrases, word lists, learned words, backups. Home folders, other users' names, volumes and the computer's name
are replaced.

**A new `log_problem` message** in the engine must be added to `DiagnosticsFilters`, after checking what it can quote. `DiagnosticsTests` fails until it is.

## Settings search

Command-F searches titles, descriptions, options, keywords and keys in all three languages, and the Chinese titles by pinyin. The readings come from the input method's
`uv_chars.tsv`; without it there is no pinyin search.

## Glassy window

`App/GlassTheme.swift`. The window is a blurred material, light and dark; there is no setting for it.

| System | How |
|---|---|
| macOS 26 and later | the pages are a tile of Liquid Glass over the material |
| macOS 15 | `containerBackground(for: .window)` |
| macOS 14 | a see-through window over an `NSVisualEffectView` |
| Reduce Transparency | opaque, on every system, also when it is switched while the window is open |

What needs the macOS 26 SDK is inside `#if compiler(>=6.2)`, so an older Xcode still builds the program.

**Seen only on macOS 27.** The paths for macOS 14, 15 and 26 were written from the documentation.

## Alerts

**The rule.** A button of a question moves the state on before it returns (`prompt = nil`, or `DataFolderFlow.takeConfirmation`), and only then starts the work in a `Task`.

Otherwise the state still names the question when the sheet closes. SwiftUI shows it again, and when the work's result arrives, takes that sheet away without showing the
result. The same loses an alert when a result replaces another alert that is on screen.

`Tests/alerts/` clicks the questions in the real window, which is never shown; AppKit's ordering calls are replaced in that process.

## Tests

`build_settings.sh` runs them all. A hanging run is stopped after `ZHIYI_TEST_TIMEOUT` seconds (900, for the alert tests 1200) and fails; under load, or with
`ZHIYI_PACK_DOWNLOADS`, set it higher.

| Kind | Tests | Trap |
|---|---|---|
| Model and rules | `ConfigModel`, `PageLogic`, `Binding`, `InputRules`, `Models`, ... | the clock is a `ManualScheduler`; never wait for real time |
| Settings and texts | `Schema`, `Strings`, `Page`, `Search` | they read `data/`, the C++ sources and the app's sources, so a change there can fail them |
| Wiring of the views | `ViewWiring`, `*ViewTests` | they read `App/*.swift` as text; a control built in an unusual way may not be recognized |
| Connection | `ControlWire`, `SocketBackend`, `SocketNit`, `UserFilesSocket` | real sockets; the server in the tests makes its own frames |
| Compared with C++ | `Interop`, `*Oracle`, `TableTool` | see below |
| Downloads | `Pack*`, `Update` | a local server and a key made for the run; nothing is fetched |
| Trial runs | `Trial` | stand-ins for `llama-server` and `zhiyi-asr-worker` |

**The C++ helpers** (`Tests/interop/`) compile the engine's or the Windows program's own files. When the sources of the phrase, switch key, punctuation and input helpers or of the table tool
are in the tree and do not build, the run **fails**; the others are skipped with a message.

**What the tests cannot show**

* No test starts the input method. The real services behind the requests are tested in `mac/bridge` and `mac/core`.
* The pages are drawn off screen: layout, focus, accessibility and the sidebar's look are not tested, and the open and save panels are never opened.
* No real release, model or proxy is used, and the Installer is not opened.
* Typing with an input method into the fields of this program.
* The addresses of the system's settings pages, and the state of a source right after the user added it.
