# Zhiyi IME for macOS

[中文](README.md)

The public releases are called **Zhiyi** (知意 on a Chinese system); the application is `ZhiyiIME.app`. A build from
source is the **developer build** by default: Zhiyi (Dev), `ZhiyiDev.app`, data folder `ZhiyiDev`. It can be installed
next to the release. This page uses the names of the release.

- How to use the settings: [Settings guide](../settings-guide.md) (Chinese)
- Features: [Auxiliary codes](../aux-code.en.md), [Skins](../skins.en.md), [Model plugins](../model-plugins.en.md),
  [Let AI change settings](../settings-mcp.en.md); in Chinese: [Input scheme packs](../schemes.md),
  [Zhuyin](../zhuyin.md), [Jyutping](../jyutping.md), [Shape-code tables](../shape-tables.md),
  [Next words](../next-words.md), [Learning mode](../learning-mode.md), [Voice input](../voice-input.md)
- [Release notes for 1.9.6](../release-notes/1.9.6.en-US.md); earlier ones are in the
  [release notes folder](../release-notes/)
- [Privacy notes](../privacy.en.md); in Chinese: [Building from source](build.md),
  [Licence inventory](licenses.md)

## Requirements

- A Mac with Apple silicon (arm64). Intel Macs are not supported.
- macOS 14 or later. **It has not been installed or run on macOS 14, 15 and 26 yet.**

## What a package holds

The released packages hold everything below. A build of your own needs the files prepared first (see
[Building from source](build.md)); a feature that was left out is greyed out or empty in Settings.

| Part | What it adds |
|---|---|
| Base | Simplified pinyin, shuangpin, Wubi and English input, auxiliary codes (the data of the three built-in schemes), imported shape-code tables, skins, the candidate window, the settings program, what runs model plugins, the command line tools `zhiyi-skin`, `zhiyi-scheme` and `zhiyi-table`, and `zhiyi-mcp` for AI apps |
| Traditional Chinese data (always in the package, no separate download) | Traditional pinyin, shuangpin, Zhuyin and Jyutping; Wubi 86 (Traditional), Cangjie 5, Cangjie 3, Quick and Array 30. It makes the package about 70 MB bigger, about 170 MB once installed |
| Recommendation model and ONNX Runtime (word n-grams optional, one each for Simplified, Traditional and Cantonese) | picking words by context, composing long input by context, next words (without the model the three are off by default and are only of use for a role with a plugin chosen) |
| `llama-server` and the Chinese-English and English-Chinese language packs | the built-in packs of learning mode, offline translation and the advanced model (the models are downloaded separately) |
| `zhiyi-asr-worker` and ONNX Runtime | voice input (the models are downloaded separately) |

## Installing

The packages of the releases are on [the GitHub releases of this repository](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
(tags `mac-v<version>`). After a GitHub release the publisher uploads the same package by hand to ModelScope,
under `installers/mac/` of [zhiyi_packages](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files), for when
GitHub is slow or unreachable.

The application has **no Apple developer signature and is not notarized**: the released application is
signed with the project's own **fixed self-signed certificate** (Apple does not know it) and the `.pkg`
itself is unsigned; an application you build yourself is signed ad hoc by default. macOS blocks such a
package when it was downloaded. Only install a package from a source you trust (how to check one is in
[Building and releasing](release.md#核对下载到的文件), Chinese), or [build it yourself](build.md).

The following steps **have not been verified on a clean system**, and the wording of the dialogs may
differ between macOS versions:

1. Double-click the `.pkg`. When macOS says it cannot be opened, close the message. Do **not** choose
   "Move to Trash".
2. Open System Settings > Privacy & Security, scroll down to the message about the package and click
   "Open Anyway".
3. Confirm, enter an administrator password and finish the installation. The installer ends with a log out, after
   which the menu bar icon and the switch to ABC with Caps Lock work.
4. Add the input method (next section). The installer does not enable it for you.

A package downloaded with a browser is blocked every time, upgrades included. You do not need to turn
Gatekeeper off, and you should not.

It installs to `/Library/Input Methods/ZhiyiIME.app`, for all users of the Mac. The installer script
registers the input method with the system; the outcome is in `/var/log/install.log`, in the lines
that start with `zhiyi postinstall:`. A failed registration does not fail the installation.

## Adding the input method

1. Open System Settings > Keyboard > Text Input and click "Edit…".
2. Click "+", choose "Chinese, Simplified" on the left, find "Zhiyi" and add it.
3. Choose it in the input menu of the menu bar. Control + Space or the Globe (fn) key switch input
   methods too; what they do is set in System Settings > Keyboard.

Traditional Chinese is typed in "Zhiyi" too: tick it on the "Languages & input" page of Settings (or in the setup
guide), and tapping Shift cycles through the ticked languages; the menu of the menu bar button switches too. Zhiyi is
listed under Simplified Chinese only: there is nothing to add under Traditional Chinese. "Zhiyi" stays the input source
the system has selected whatever the language; 中 / 英 / 繁 on the menu bar button tells the one in use.

macOS warns that the developer can access anything typed with this input method. An input method has
to see your keys to work; this is so for input methods on macOS. Zhiyi asks for neither the
Accessibility nor the Input Monitoring permission.

If it is not listed under "+", try in this order:

1. Quit System Settings completely (Command + Q) and open it again.
2. Log out and in.
3. Run the installer again. Only a registered input method is listed, so copying the application into
   `/Library/Input Methods` by hand is not enough.
4. See whether the system cache mentions it (the result should be above 0):
   `grep -a -c "ZhiyiIME.app" /System/Library/Caches/com.apple.IntlDataCache.le.kbdx`

Then choose "Settings…" in the input menu. The first time, the settings program shows the "Setup guide" page (after a
first installation the installer tries to open it too):

- Whether Zhiyi is added and in use.
- "Languages and input methods": only while the settings have no language settings yet (a new install, or an upgrade from
  1.8.x before the "Languages & input" page was touched). Tick the languages and input methods you use, choose the
  shuangpin scheme, fuzzy pinyin, Traditional character forms and punctuation, Zhuyin keyboard and more; "Use These
  Settings" saves them at once, and later they are changed on the "Languages & input" page. With the Traditional Chinese
  interface, Traditional Chinese and English are preselected, otherwise Simplified Chinese and English. The Traditional
  character forms follow the Mac's region (Taiwan; Hong Kong and Macao), else the first preferred language, else
  "Standard".
- The privacy choices: the two of the improvement program and the Profile statistics.

**Upgrading**: run the new package, or click "Update now" on the "Updates" page. There is nothing to add again; the
installer asks for a log out here too. A text field opened before the upgrade may not reach the new process: open a new
window or reopen the program. A running `zhiyi-mcp` is ended, so an AI app may have to reconnect. Upgrading from 1.7.4 beta
has not been tried.

Every release is signed with the same certificate, so by design the microphone permission survives an upgrade, but macOS
may still ask again (see [Microphone permission](#microphone-permission)). An ad hoc signed build of your own has a new
identity every time, so the permission has to be given again after an upgrade; so it is when you change between a release
and a build of your own.

## Settings pages

The settings program talks to the running input method. While it is not running, most pages say so
and offer to start it; "Setup guide", "Updates" and "About" still open.

| Page | Contents |
|---|---|
| Languages & input | The first page. Tick languages and set their order (tapping Shift cycles through the ticked ones), and choose the input methods of each; "Import a table…". "Input state memory": shared by all applications (the default) or per app, and "Clear saved app states". The name of a language or input method opens its own settings: a language has its punctuation table, Traditional also "Character forms" and "Punctuation preset"; pinyin and shuangpin have the scheme, fuzzy pinyin, aux codes (with "Direct aux codes", "Words with an aux code first" and "Direct aux codes in sentences"), "Shift+letter", "Tab key", English words and "Space between Chinese and English"; Simplified Wubi 86 has "Sentence input"; Zhuyin, Jyutping, English and each table have settings of their own. Every input method has "Copy from…" and "Restore defaults". ‹, Esc or Command + [ go back. An application without the Traditional data lists no Traditional Chinese |
| General | emoji and symbol candidates, "Slash opens symbol input", "Auto-pair brackets and quotes"; recommendations by context: pick words by context, "Put the pick" first or second, compose long input by context, only fully typed words go first, show next words after a word; "Show the current language below the caret after switching languages" (off by default); the theme and language of the Settings window; the data location |
| Skins | the built-in light and dark looks and imported skins; "Follow the system's light / dark appearance", with a skin to "Use in light mode" and one to "Use in dark mode"; font size (six sizes), horizontal or vertical, candidates per page, "Show pinyin in the candidate box", "Down opens more candidates (horizontal layout)" |
| Keys | the four keys that switch language, input method, punctuation and full/half width (the last two are "None" in a new installation), what a key tapped alone does with the letters typed, two paging keys (`-` and `=` by default), the keys for the 2nd and 3rd candidate (off by default). The voice key is on the Voice input page |
| Dictionary | self-learning, clearing learned data, exporting and importing a backup (see "Backup" below) |
| Word lists | importing, switching and removing word lists (`.scel`, `.yaml`, `.yml`, `.txt`, `.csv`, `.tsv`); adding, editing, exporting and importing "My words"; "Alternatives and positions": texts offered after a word that can be picked on their own, and the place they start at |
| Phrases | the switch, the built-in date (also relative dates such as 下周二, next Tuesday), time and weekday; your own phrases: add, edit, remove, position, "Insert date", "Date template" and "Expression template", import (`phrases.ini` of Zhiyi and Sogou, Rime `custom_phrase.txt`), export, clear; the way to "Word alternatives" |
| Learning | the language Chinese and English candidates are translated into, typing translations with the number keys, downloading, checking and importing language packs; the offline translation switch, "Translate everything with the model, not the language packs", its model and its device (Metal or CPU) |
| Voice input | the switch, the voice key (press twice or hold), "Show the text in the input box while you speak" (off by default), downloading, using and deleting voice models, "Type only what I say" (off by default; downloading the speaker model, recording and deleting the voice sample), the language spoken, how numbers are written, the microphone permission |
| Models | the built-in model or a plugin for word choice, sentences, next words, translation and voice, and how much "Context" a plugin chosen for one of the first four gets; importing, deleting, reloading and inspecting plugins; a row whose plugin is not on this Mac uses the built-in model meanwhile and says so. The translation and voice switches are on their own pages |
| Advanced | U and V modes; "Let AI change settings (MCP)" (off by default): the main switch, a switch for every method, "Copy command", "Copy JSON", recent changes |
| Playground | "Advanced model" (off by default): the size, 0.5B or 1.7B, downloading, updating and removing the model, its device (Metal or CPU), and the switches, settings and models of its five features: Mixed typing, Correct text, Memory, Advanced word choice and Advanced next words (also the keys of Mixed typing and Correct text). See the [Settings guide](../settings-guide.md#高级模型) (Chinese) |
| Profile | a year's typing heatmap, characters typed, streaks, the built-in word model, "Other models" (translation, voice, plugins), which unfolds, and "Insights", up to a minute late |
| Privacy | the two switches of the improvement program, "Keep Profile statistics" and "Clear statistics", "Diagnostic log" (off by default), "Open log folder", "Delete all records" (the diagnostic log too) |
| Updates | "Check for updates when Settings opens", the current version, "Check now" and "Update now". A build of your own has no in-app updates by default: the page says "Updates are not available in this build." and the switch is about the language packs only |
| Setup guide | the state of the input method and how to add it, the first choice of languages, the privacy choices (see [Adding the input method](#adding-the-input-method)) |
| About | version, project links, the QQ group, data sources, "Export Diagnostics…" |

Changes apply at once; there are no "OK" or "Apply" buttons. Command + F searches the settings (by Chinese, English or pinyin
initials).

**Backup**: one `.zhiyi-backup` file with the settings, lexicon, learning records, word lists (with alternatives and positions) and phrases, imported schemes
and tables, the skins you installed, the Profile statistics, the record of AI changes, the notes of the advanced model, the voice sample
if you recorded one, the Playground settings (with the choice for "Automatic notes"), the switches of "Let AI change settings
(MCP)", and whether you were typing Chinese or English. The file is not encrypted. What was remembered per app is not in it. The four switches of the Privacy page stay on this
computer. Model plugins and their data are not in it, because they may hold keys. On import, items that cannot be used are skipped
and listed. **Version 1.9.2 and earlier cannot import a backup made by 1.9.3 or later**, one with a voice sample needs 1.9.5, and
a backup made by Windows 1.9.3 or later needs Mac 1.9.3 or later too. See the [Settings guide](../settings-guide.md#词库) (Chinese).

**Text before the caret**: the input method reads it when you start typing while picking words by context, composing long
input by context or next words is on (with the built-in model or a plugin alike), or learning mode has a target language and
translation is on (or a translation plugin is chosen). For the built-in models the number is fixed (128 characters for word choice, 128 for
sentences, 256 for next words, 32 for translation); for a plugin it is picked under "Context" on the "Models" page. Nothing is read in terminal programs or in secure keyboard entry; see
the [privacy notes](../privacy.en.md#reading-the-text-before-the-caret-not-part-of-this-program). The features of the advanced
model read text around the caret of their own, see [Advanced model](../privacy.en.md#advanced-model-off-by-default-not-part-of-this-program).

The built-in language packs are copied into the data folder when **the settings program has been
opened once**; before that learning mode has no translations.

**Network use when Settings opens**: "Check for updates when Settings opens" is on by default. Each start of the settings
program then fetches the language pack list once if a language pack is installed (no pack is downloaded), and a release
also looks for a new version of the application. The one start made by the installer after a first installation asks for
neither. With the switch off nothing is requested by itself; the download, update and check buttons still go online when
you click them. See the [privacy notes](../privacy.en.md#network).

**Where downloads come from**: language packs, the translation model, the voice models, the speaker model and the advanced model are on the GitHub
releases and on a mirror on ModelScope. The list is asked from both at once and the files come from the side
that answers first; a broken, missing or slow download moves to the other side. Whichever side a file comes
from, it must match the size and SHA-256 in the same signed list. Updates of the application itself come
from GitHub only.

The data folder cannot be changed while a language pack or model is being downloaded, imported,
copied or removed; a check for updates does not hold it up. Only Zhiyi's own data is moved: files of yours
in the folder stay where they are, and Settings says where. A `ZhiyiIME` folder that holds other files can be
chosen too, unless it has data from a move that did not finish or a file of yours under a name Zhiyi needs.

## Differences from Windows

### Keys

| Action | macOS default | Windows default |
|---|---|---|
| Language (cycles through the ticked languages) | tap Shift | tap Shift |
| Zhiyi / system English (ABC) | tap Caps Lock | none |
| Capitals locked | hold Caps Lock | Caps Lock |
| Input method (the ticked ones of the language in use; in English: words / letters) | **Control + ;** | Ctrl + Space |
| Chinese / English punctuation | none in a new installation; still Control + . after an update | none in a new installation; still Ctrl + . after an update |
| Full / half width | none in a new installation; still Shift + Space after an update | the same |
| Voice input | none, set your own | none, set your own |
| Into and out of Mixed typing (a feature of the advanced model, only once it is on) | **Control + Option + M** | Ctrl + Alt + M |
| Correct text (a feature of the advanced model, only once it is on) | Control + Option + G | Ctrl + Alt + G |
| Change one word of a sentence (full pinyin, shuangpin, Jyutping, Zhuyin sentences, Wubi with "Sentence input") | Up on the first candidate | Up on the first candidate |

- Control + Space is not the default because macOS uses it to switch input sources.
- Both uses of Caps Lock are handled by macOS, as for Apple's Pinyin: "Use Caps Lock to switch to and from ABC" has
  to be on in System Settings > Keyboard > Text Input > Edit (the wording differs a little between macOS versions and
  keyboards), with the ABC input source kept. With it off the key only locks capitals. A tap leads to the system's ABC,
  which has no Zhiyi English word mode; Zhiyi's own Chinese / English is still Shift. Pressed while typing (tapped or held),
  the pinyin letters typed so far are entered as they are.
- Combinations with Command always go to the program and cannot be bound. Option on its own with another key has one use
  by default: while typing full pinyin, shuangpin or Jyutping, Option + ← / → jumps one character (Ctrl + ← / → on Windows; macOS uses
  Control and the arrow keys to switch desktops by default); otherwise the program gets it as usual. F12, Caps Lock and shortcuts the system takes for itself cannot be recorded.
- A modifier held longer than 0.5 s, or with the selection moved meanwhile, does not count as a tap.
- Zhuyin and the shape-code tables read keys by their **position** (as on a US keyboard), whatever keyboard
  layout is in use.
- On a laptop keyboard Page Up / Page Down are fn + the arrow keys.
- Candidates page with `-` and `=` by default ("Keys" page). In the English
  word mode only Page Up / Page Down turn the page; the character page keys type as punctuation.
- In learning mode Control + a digit types the translation; if Mission Control holds Control + digits,
  change that in System Settings first.
- How Caps Lock, function keys and system shortcuts behave on a real system is **unverified**.

### Interface and behaviour

- The states, Settings…, About and Exit are in the input menu of the menu bar. While Zhiyi is the selected input
  source, the menu bar also has a status button (the counterpart of the Windows taskbar button) showing
  中 / 英 / 繁 / A (Caps Lock), or in Mixed typing 混, and 英 or 繁 with a line beneath for its English and Traditional: a click switches the language (what is being typed is committed first; in Mixed typing a click does nothing: leave it with Control + Option + M or the right-click menu), a right click or
  Control-click opens the state menu (with Settings…); it shows 知 while the engine is not running. The button
  cannot be turned off. With "Show the current language below the caret after switching languages" on (General page, off by default), 中 / 英 / 繁 / 混 (Simplified / English / Traditional / Mixed typing)
  shows briefly below the caret when you switch the language. Caps Lock, width and punctuation give no hint. When the program does not tell where the caret is, it shows by the mouse pointer.
- With "Per app" chosen, Zhiyi tells applications apart by their bundle identifier (on Windows by the application's identifier or
  the path of its program file); what is stored is in the [privacy notes](../privacy.en.md#input-state-per-application-off-by-default-not-part-of-this-program).
- The Traditional Chinese data is always in the package: there is no separate Traditional pack, nor buttons in Settings to
  install or remove one (on Windows it can be separate from 1.9.6 on).
- While the system is in secure keyboard entry (password fields, for example) keys do not reach the
  engine, what was being typed is dropped, no text is read, and nothing is learned, counted or logged. This is
  checked at every key, whatever is switched on. The state is system-wide: while another
  program holds it, Zhiyi does not work either.
- Text before the caret is not read in terminal programs (Terminal, iTerm2, kitty, WezTerm, Alacritty,
  Ghostty, Warp, Hyper, Tabby, Rio, Wave, Termius).
- The candidate box follows the first line of the pinyin: macOS tells the place reliably only at its start, so
  when the pinyin wraps onto the next line the box may cover that part (Windows follows the caret's line).
- Auto-pairing of brackets and quotes (General page, off by default): macOS gives an input method no call to
  move the caret, so after a pair Zhiyi types the opening half again in its place, which leaves the caret between
  the two. The first pair in an application is the try: where the caret does not get there the closing bracket is
  taken back (a pair of quotes stays, as one key types both halves in turn) and nothing is paired in that application until
  the input method next starts. Not every kind of application has been checked.
- A browser's private window is not recognised: there, as in any other box, the text before the caret is
  read, plugins are called, and input is recorded (tier 2) and learned. Only secure keyboard entry and
  terminal programs are recognised.
- The data folder can only move to an ordinary folder on the Mac's own disk: Desktop, Documents,
  Downloads, iCloud Drive, other applications' folders, removable and network disks and temporary
  folders are refused.
- The candidate window has a glass look: a translucent system material
  under a veil of the theme's background colour, and a larger window corner radius. The selected row is a
  solid accent-coloured pill with the built-in light and dark themes, and a soft translucent bar with any
  other colour scheme. The light theme takes the light material and the dark theme the dark one, whatever the system
  appearance is. Turning on "Reduce transparency" or "Increase contrast" in System Settings makes the window
  opaque again at once (the colours and corners of the Windows build), without a restart. **This look has
  only been seen on macOS 27. macOS 14, 15 and 26 use other system interfaces (an NSVisualEffectView
  material on 14 and 15, Liquid Glass from 26) and have not been verified.**

### Voice input

- Speech is recognized on this Mac in a separate process, `zhiyi-asr-worker`, on the CPU only (no
  graphics card choice); the model is unloaded after 10 idle minutes.
- The voice key can be tapped twice or held. Holding works with a lone Shift, Control or Option only:
  a combination gets no key release, so one press starts and the next stops.
- A recording is at most 2 minutes long; the voice bar counts the last 10 seconds.
- A result ended by the key, the stop button or the longest length first appears underlined, pending:
  Delete or Esc deletes it; Return keeps it (that Return makes no new line and sends nothing); any
  other key keeps it and then acts as usual. A result ended by a pause is typed at once.
- With "Show the text in the input box while you speak" on (off by default), Qwen3-ASR and plugins that recognize while you
  speak show the text so far underlined at the caret instead of on the voice bar. When you stop, the final text takes its place.
  It stays on the voice bar when text is selected as the first words come, when the program does not tell the caret or does not take
  underlined text, and after the program ends that text itself or the caret is moved away; the recording then goes on, and the final
  text goes to the new caret. With SenseVoice the text comes when you stop, so the switch does nothing.
- A recording is dropped when you move to another input box or program, the display sleeps or secure
  keyboard entry starts. Text shown in the input box while speaking is then removed. The same happens in programs that make the
  input method finish at once when you click elsewhere in the same box.
- The detection of a released held key and the voice
  bar and the text shown while speaking, in each kind of application are **not verified one by one**.
- "Type only what I say" (off by default) removes the voices of others from the finished recording before it is recognized, in the
  input method's process, on the CPU. It needs the speaker model and a voice sample. See [Voice input](../voice-input.md#只输入我的声音) (Chinese).
- A voice plugin also needs one built-in voice model downloaded (either one): the speech detector (Silero VAD) it
  uses comes with that download. With none, the Voice input page says so and downloads one.

### Not available

- Running the recommendation model or voice recognition on a graphics card (DirectML is a Windows
  component). The translation model and the advanced model can use the graphics processor (Metal).
- A skin preview in Settings (colour swatches only) and `zhiyi-skin preview`.
- A "start at sign-in" switch.
- Silent updates: an in-app update downloads the package and opens the system's Installer; you finish
  the installation (see "Updates" above).
- Whether backups can move between the Windows and macOS versions is **unverified**. A model plugin in a backup of 1.9.4 or earlier whose
  `plugin.json` gives no macOS command (`command_macos`) is imported but cannot run on the Mac; such plugins are listed
  after the import.
- The language, quick setup and Profile choices of the installer: on the Mac they are in the setup guide of Settings. The
  installer itself has no Traditional Chinese interface.

## Microphone permission

Only voice input and its voice sample use the microphone, and only the input method process does; the settings program
neither records nor asks for the permission: when you click "Record" in Settings, it is the input method that records. Only an application built with voice input declares that
it uses the microphone.

1. On the "Voice input" page download a built-in voice model (or choose a voice plugin on the "Models" page),
   turn voice input on, and set a voice key on the same page.
2. The first press of the voice key (or the first click on "Record") makes macOS ask. That press records nothing: allow it, then press
   again.
3. If you refused, turn Zhiyi on in System Settings > Privacy & Security > Microphone.

**Voice input does not work after an update**: macOS may ask for the microphone again; allow it as before. If it does not ask,
and the list shows Zhiyi as on while it still has no access (the entry belongs to the old version), turn Zhiyi off and on again
there; if that does not help, run `tccutil reset Microphone io.github.dd1000001000.inputmethod.zhiyi` in Terminal to clear the
entry, then press the voice key and allow it.

Turning it on again in the microphone list after refusing, and the two ways of clearing an old entry above, are **unverified**. How
recordings are handled is in the [privacy notes](../privacy.en.md#voice-input-not-part-of-this-program).

## Uninstalling

1. System Settings > Keyboard > Text Input > Edit…, select Zhiyi, click "−".
2. In Finder choose Go > Go to Folder…, enter `/Library/Input Methods`, and move `ZhiyiIME.app` to the
   Trash (administrator password needed).
3. Log out and in, so that the input method still running exits.

This keeps your settings and learned words. To delete them too, delete the folders listed under "Where
data lives" (take out files of your own first). These steps are **not yet verified**; the microphone permission record and the installer
receipt may remain.

### With the script (optional, needs the sources)

The script is about the developer build by default; to uninstall the release, put
`ZHIYI_CHANNEL=release` into the command:

```sh
sudo ZHIYI_CHANNEL=release mac/package/uninstall.sh --dry-run   # only list what would be done
sudo ZHIYI_CHANNEL=release mac/package/uninstall.sh             # uninstall, keep user data
sudo ZHIYI_CHANNEL=release mac/package/uninstall.sh --purge     # delete user data too (asks first)
```

The script also resets the application's privacy permissions, refreshes the input method cache (needs
the Xcode command line tools; without them, log out and in) and forgets the installer receipt.
`--purge` deletes the data, caches and preferences of the input method and the settings program under
`~/Library`, and `~/Library/Logs/ZhiyiIME`. If the data folder was moved, the data there is deleted too,
settings and learned words included. Note:

- In a data folder only what is Zhiyi's is deleted. Files of your own stay; they are listed before you confirm and
  at the end. Zhiyi's own subfolders (such as `skins` and `plugins`) go with everything in them.
- Symbolic links are not followed. A data folder that is itself a link, or a moved one that cannot be found
  (a disk that is not connected), is left alone, and the script says so.
- The preference domain `com.zhiyi.inputmethod.shared` is shared by the release and the developer
  build: the release's `--purge` deletes it, the developer build keeps it unless `--purge-shared` is
  given.

## Where data lives

The default data folder is `~/Library/Application Support/ZhiyiIME/`.

| What | Where (inside the data folder) |
|---|---|
| Settings | `default.json` |
| Lexicon and learning records | in the data folder |
| Custom phrases | `phrases/phrases.ini` |
| Word lists | `wordlists/` |
| Input state of each application (only with "Per app") | `local/app_languages.json`, digests instead of the applications' identifiers |
| Language packs | `glossary/` |
| Offline translation model | `translator/` |
| Advanced model | `uni/` (0.5B), `uni-1.7b/` (1.7B) |
| Notes of the advanced model | `notes.json`; an old file that could not be read is kept as `notes.broken.json` |
| Voice models | `local/voice/` (SenseVoice), `local/voice-qwen3-asr/`; the speaker model is in `local/voice-own/` |
| Voice sample | `local/own-voice-sample.wav`, not encrypted |
| Skins | `skins/` |
| Imported shuangpin and aux code schemes | `schemes/` |
| Imported shape-code tables (the original files), each table's user words and the words made | `tables/`; the compiled imported tables are in `local/tables/` |
| Profile statistics | `profile_stats.json` |
| Record of AI changes | `ai_changes.json` |
| My aux code tables | `auxcode/` |
| Model plugins | `plugins/`; plugin data and the confirmations are in `local/` |
| Logs and improvement program records | `logs/` |

The folder can be moved on the "General" page; the data is then in `<chosen folder>/ZhiyiIME/`, and
the place is recorded in the input method's preferences. When the recorded folder cannot be used, the
default is used.

Outside the data folder there are:

- the application with its dictionaries and models: `/Library/Input Methods/ZhiyiIME.app`;
- the socket between the input method and the settings program: the user's system temporary folder;
- the settings program's state and download cache: the folders named after the input method's bundle ID plus
  `.settings` under `~/Library/Application Support` and `~/Library/Caches`, and the preferences of that name;
- crash reports written by the system: `~/Library/Logs/DiagnosticReports/`.

## Reporting a problem

"Export Diagnostics…" on the "About" page lists the files it will include, writes a zip file when you
click "Save…" and sends nothing anywhere. See the [privacy notes](../privacy.en.md#exporting-diagnostics-not-part-of-this-program) for what it
holds.
