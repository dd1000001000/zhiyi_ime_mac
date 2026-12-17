# Zhiyi IME for macOS

[中文](README.md)

- [Building from source](build.md) (Chinese)
- [Licence inventory](licenses.md) (Chinese)
- [Privacy notes, macOS section](../privacy.en.md#macos)
- Release notes for [1.8.3](../release-notes/1.8.3.en-US.md), [1.8.1](../release-notes/1.8.1.en-US.md) and [1.8.0](../release-notes/1.8.0.en-US.md)
- Features: [Auxiliary codes](../aux-code.en.md), [Input scheme packs](../schemes.md) (Chinese), [Skins](../skins.en.md),
  [Next words](../next-words.md) (Chinese), [Model plugins](../model-plugins.en.md)

The public releases are called **Zhiyi** (知意 on a Chinese
system); the application is `ZhiyiIME.app`, the data folder name is `ZhiyiIME` and the bundle ID is
`io.github.dd1000001000.inputmethod.zhiyi`. These names are used below.

A build from source on your own machine is the **developer build** by default: Zhiyi (Dev)
(知意(开发)), `ZhiyiDev.app`, data folder `ZhiyiDev`. It can be installed next to the release; read the
names below accordingly (see [Building from source](build.md)).

The following have been tried on a Mac with Apple silicon: the first installation and the setup guide,
adding the input method without logging out, typing, next words, English word candidates, paging, the
menu bar button, downloading the translation model and the SenseVoice model in Settings, translation of
candidates and sentences, voice input with a real microphone, and typing in a browser, in Terminal, in
WeChat and in a password field. **Uninstalling, upgrading from 1.7.4 beta and macOS 14 to 26 have not been
tried.** The skins, auxiliary codes, imported schemes and model plugins new in 1.8.0 have automated tests but have
not been tried one by one in an installed application. The rest of this page was written from the sources and packaging scripts; what is marked "unverified" has
not been tried.

## Requirements

- A Mac with Apple silicon (arm64). Intel Macs are not supported.
- macOS 14 or later. That is the minimum set for the build and the package; it **has not been
  installed or run on macOS 14 to 26**.

## What a package holds

It depends on the files given to the build (see [Building from source](build.md)). A feature that was
left out is greyed out or empty in Settings.

| Part | What it adds |
|---|---|
| Base | Pinyin, Wubi, shuangpin and English input, auxiliary codes (the data of the three built-in schemes), skins, the candidate window, the settings program, what runs model plugins, the command line tools `zhiyi-skin` and `zhiyi-scheme` |
| Recommendation model and ONNX Runtime (word n-gram optional) | context-aware candidates, long-sentence composition, next words |
| `llama-server` and the Chinese-English and English-Chinese language packs | the built-in packs of learning mode, offline translation (the model is downloaded separately) |
| `zhiyi-asr-worker` and ONNX Runtime | voice input (the models are downloaded separately) |

## Installing

The packages of the releases are on [the GitHub releases of this repository](https://github.com/dd1000001000/zhiyi_ime_mac/releases)
(tags `mac-v<version>`). The same packages will also be offered on ModelScope, under `installers/mac/`
of [zhiyi_packages](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files), for when GitHub
is slow or unreachable; they are uploaded there by hand after the GitHub release.

The application has **no Apple developer signature and is not notarized**: the released application is
signed with the project's own **fixed self-signed certificate** (Apple does not know it) and the `.pkg`
itself is unsigned; an application you build yourself is signed ad hoc by default. macOS blocks such a
package when it was downloaded. Only install a package from a source you trust (how to check one is in
[Building and releasing](release.md), Chinese), or [build it yourself](build.md).

The following steps **have not been verified on a clean system**, and the wording of the dialogs may
differ between macOS versions:

1. Double-click the `.pkg`. When macOS says it cannot be opened, close the message. Do **not** choose
   "Move to Trash".
2. Open System Settings > Privacy & Security, scroll down to the message about the package and click
   "Open Anyway".
3. Confirm, enter an administrator password and finish the installation. The installer ends with a log out, after
   which the menu bar icon and the Caps Lock switch to ABC work.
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

macOS warns that the developer can access anything typed with this input method. An input method has
to see your keys to work; this is so for input methods on macOS. Zhiyi asks for neither the
Accessibility nor the Input Monitoring permission.

If it is not listed under "+", try in this order: quit System Settings completely (Command + Q) and
open it again; log out and in; run the installer again (only a registered input method is listed, so
copying the application into `/Library/Input Methods` by hand is not enough). The system cache should
mention it (a result above 0):
`grep -a -c "ZhiyiIME.app" /System/Library/Caches/com.apple.IntlDataCache.le.kbdx`

Then choose "Settings…" in the input menu. The first time, the settings program shows the "Setup
guide" page: whether the input method is added and in use, and the two privacy choices. After a first
installation the installer script also tries to open that page itself; the window the
installer opens checks neither for language pack updates nor for a new version of the application.

**Upgrading** (from 1.7.4 beta not tried yet): run the new package; there is nothing to add again; the installer ends with a log out here too. A text field that had the focus
before the upgrade may not reconnect: open a new window or reopen the program. Every release is signed
with the same certificate, so by design the microphone permission survives an upgrade, but macOS may still ask again after this
update (see [Microphone permission](#microphone-permission)). An ad hoc signed build of your own has a new identity every time, so the
permission is lost by an upgrade and has to be given again; so it is when you change between a release
and a build of your own.

## Settings pages

The settings program talks to the running input method. While it is not running, most pages say so
and offer to start it; "Setup guide", "Updates" and "About" still open.

| Page | Contents |
|---|---|
| General | Chinese input style, shuangpin scheme (with a drawing of its keyboard below), the aux code switch and shape code (both with "Import..." and "Manage…" for scheme packs), English word mode and spelling correction, auto space, English words inside pinyin sentences, emoji and symbol candidates, "Slash opens symbol input"; the three recommendation switches (greyed without the model and without a plugin that takes over) and the model "In use"; the theme of the settings window itself, interface language; moving the data folder |
| Skins | the built-in light and dark looks and imported skins (use, import, rename, delete, refresh, open the skins folder); "Follow the system's light / dark appearance" with a skin to "Use in light mode" and one to "Use in dark mode"; font size, horizontal / vertical, candidates per page, "Show pinyin in the candidate box", "Down opens more candidates (horizontal layout)". See [Skins](../skins.en.md) |
| Fuzzy pinyin | the switch and ten fuzzy pairs; presets by region (Sichuan-Chongqing, Hubei-Hunan, Jiangsu-Zhejiang-Shanghai, Fujian-Taiwan, Guangdong), and your own ticks can be "Save as preset" (up to 20) |
| Keys | the switch keys for Chinese/English, input style, punctuation and width, two paging keys (`-` and `=` by default); the voice key is on the Voice input page |
| Dictionary | self-learning, clearing learned data, exporting and importing a backup (`.zhiyi-backup`: settings, lexicon and learning records; not skins, input scheme packs, model plugins or auxiliary code tables of your own) |
| Word lists | switching, removing and importing word lists (`.scel`, `.yaml`, `.yml`, `.txt`, `.csv`, `.tsv`), adding, editing, exporting and importing your own words (UTF-8, UTF-16 or GBK) |
| Phrases | custom phrases: on/off, add, edit, remove, position, import (Sogou phrases, Rime `custom_phrase.txt`), export, clear |
| Learning | the translation language of Chinese and of English candidates, downloading / checking / importing language packs; the offline translation switch, downloading the built-in translation model, its device (Metal or CPU) and offline import. Translations are shown in both layouts |
| Voice input | the voice input switch, the model in use and "Change model"; the voice key (tap / hold) with this page's own "Restore defaults"; downloading, using and deleting the two built-in voice models, offline import; recognition language and numbers; the microphone permission |
| Models | which model serves word choice, sentences, next words, translation and voice (Zhiyi built-in or a plugin), and for the first four how much "Context" each gets; "Fix" on a row whose plugin is gone; importing, deleting, reloading and inspecting plugins. Only which model: the translation and voice switches are on their own pages. See [Model plugins](../model-plugins.en.md) |
| Advanced | U and V modes; the aux code lead key, which character, showing the code and "My code table" (see [Auxiliary codes](../aux-code.en.md)); the custom punctuation table, auto-pairing of brackets and quotes |
| Privacy | the two switches of the improvement program, deleting all records, opening the log folder; see the [privacy notes](../privacy.en.md#macos) |
| Updates | the "Check for updates when Settings opens" switch, the current version, "Check now" and "Update now". In-app updates exist only in a build made with both an update address and the public key of the updates; otherwise (the developer build, and builds made before the key is in `product.env`) the page says "Updates are not available in this build.", no new version of the application is looked for and the switch is about the language packs only |
| Setup guide | macOS only: the state of the input method and how to add it |
| About | version, project links, "Export Diagnostics…" |

Changes apply at once; there are no "OK" or "Apply" buttons. Command + F searches the settings (by Chinese, English or pinyin
initials).

**Text before the caret**: the input method reads it when you start typing while context recommendation is on
(the switch for recommending and composing by context on the "General" page, setting `laya.enable`), a model plugin
is chosen, or learning mode uses the built-in translation model. How much each model gets is set by "Context" in the
rows of the "Models" page (by default 128 for word choice, 128 for sentences, 256 for next words, 32 for translation).
Nothing is read in terminal programs or in secure keyboard entry; see the [privacy notes](../privacy.en.md#macos).

The built-in language packs are copied into the data folder when **the settings program has been
opened once**; before that learning mode has no translations.

**Network use when Settings opens**: "Check for updates when Settings opens" on the "Updates" page is
on by default. With it on, each start of the settings program fetches the language pack list once from
GitHub and its mirror on ModelScope when a language pack is installed; no pack is downloaded. A build
with in-app updates also asks the project's GitHub releases for a new version of the application. The one start made by the installer asks for neither. With the switch off nothing is
requested by itself; the download, update and check buttons still go online when you click them. What
the requests carry is in the [privacy notes](../privacy.en.md#macos).

**Where downloads come from**: language packs, the translation model and the voice models are on the GitHub
releases and on a mirror on ModelScope. The list is asked from both at once and the files come from the side
that answers first; a broken, missing or slow download moves to the other side. Whichever side a file comes
from, it must match the size and SHA-256 in the same signed list. Updates of the application itself come
from GitHub only.

The data folder cannot be changed while a language pack or model is being downloaded, imported,
copied or removed; a check for updates does not hold it up.

## Differences from Windows

### Keys

| Action | macOS default | Windows default |
|---|---|---|
| Chinese / English | tap Shift | tap Shift |
| Zhiyi / system English (ABC) | tap Caps Lock | none |
| Capitals locked | hold Caps Lock | Caps Lock |
| Input style (full pinyin, Wubi, shuangpin; in English: words / letters) | **Control + ;** | Ctrl + Space |
| Chinese / English punctuation | Control + . | Ctrl + . |
| Full / half width | Shift + Space | Shift + Space |
| Voice input | none, set your own | none, set your own |

- Control + Space is not the default because macOS uses it to switch input sources.
- Both uses of Caps Lock are handled by macOS, as for Apple's Pinyin: "Use Caps Lock to switch to and from ABC" has
  to be on in System Settings > Keyboard > Text Input > Edit (the wording differs a little between macOS versions and
  keyboards), with the ABC input source kept. With it off the key only locks capitals. A tap leads to the system's ABC,
  which has no Zhiyi English word mode; Zhiyi's own Chinese / English is still Shift. Pressed while typing (tapped or held),
  the pinyin letters typed so far are entered as they are.
- Combinations with Command always go to the program and cannot be bound. Option is not used by
  default. F12, Caps Lock and shortcuts the system takes for itself cannot be recorded.
- A modifier held longer than 0.5 s, or with the selection moved meanwhile, does not count as a tap.
- On a laptop keyboard Page Up / Page Down are fn + the arrow keys.
- Candidates page with `-` and `=` by default ("Keys" page); if you saved "Not used" in 1.7.4 beta it stays so. In the English
  word mode only Page Up / Page Down turn the page; the character page keys type as punctuation.
- In learning mode Control + a digit types the translation; if Mission Control holds Control + digits,
  change that in System Settings first.
- How Caps Lock, function keys and system shortcuts behave on a real system is **unverified**.

### Interface and behaviour

- The states, Settings…, About and Exit are in the input menu of the menu bar. While Zhiyi is the selected input
  source, the menu bar also has a status button (the counterpart of the Windows taskbar button) showing
  中 / 英 / A (Caps Lock): a click switches Chinese and English (what is being typed stays), a right click or
  Control-click opens the state menu (with Settings…); it shows 知 while the engine is not running. The button
  cannot be turned off. The hint at the caret shows only 中 / 英 / 大写 (Chinese / English / Caps Lock): switching
  width or punctuation gives no hint.
- While the system is in secure keyboard entry (password fields, for example) keys do not reach the
  engine, what was being typed is dropped and no text is read. The state is system-wide: while another
  program holds it, Zhiyi does not work either.
- Text before the caret is not read in terminal programs (Terminal, iTerm2, kitty, WezTerm, Alacritty,
  Ghostty, Warp, Hyper).
- The candidate box follows the first line of the pinyin: macOS tells the place reliably only at its start, so
  when the pinyin wraps onto the next line the box may cover that part (Windows follows the caret's line).
- Auto-pairing of brackets and quotes (Advanced page, off by default): macOS gives an input method no call to
  move the caret, so the first time a symbol is typed in an application Zhiyi moves the caret one character back
  and forth to find out whether it can, and keeps the answer until the input method next starts. In an empty
  box there is nothing to move over: the first pair itself is that try. Nothing is paired in an application
  where the caret cannot be moved, nor, before the try, for a symbol typed while pinyin is being composed.
  How it behaves in each kind of application is **not verified one by one**.
- A browser's private window is not recognised: there, as in any other box, the text before the caret is
  read, plugins are called, and input is recorded (tier 2) and learned. Only secure keyboard entry and
  terminal programs are recognised.
- The data folder can only move to an ordinary folder on the Mac's own disk: Desktop, Documents,
  Downloads, iCloud Drive, other applications' folders, removable and network disks and temporary
  folders are refused.
- The candidate window and the 中 / 英 hint at the caret have a glass look: a translucent system material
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
- A result ended by the key, the stop button or the longest length first appears underlined, pending:
  Backspace or Esc deletes it; Return keeps it (that Return makes no new line and sends nothing); any
  other key keeps it and then acts as usual. A result ended by a pause is typed at once.
- A recording is dropped when you move to another input box or program, the display sleeps or secure
  keyboard entry starts.
- Voice input has been tried with a real microphone. The detection of a released held key and the voice
  bar over each kind of application are **not verified one by one**.
- A voice plugin also needs one built-in voice model downloaded (either one): the speech detector (Silero VAD) it
  uses comes with that download. With none, the Voice input page says so and downloads one.

### Not available

- Running the recommendation model or voice recognition on a graphics card (DirectML is a Windows
  component).
- A skin preview in Settings (colour swatches only) and `zhiyi-skin preview`.
- A "start at sign-in" switch.
- Silent updates: an in-app update downloads the package and opens the system's Installer; you finish
  the installation (see "Updates" above).
- Whether a backup made on Windows imports on macOS, or the other way round, is **unverified**.

## Microphone permission

Only voice input uses the microphone, and only the input method process does; the settings program
neither records nor asks for the permission. Only an application built with voice input declares that
it uses the microphone.

1. On the "Voice input" page download a built-in voice model (or choose a voice plugin on the "Models" page),
   turn voice input on, and set a voice key on the same page.
2. The first press of the voice key makes macOS ask. That press records nothing: allow it, then press
   again.
3. If you refused, turn Zhiyi on in System Settings > Privacy & Security > Microphone.

**Voice input does not work after an update**: macOS may ask for the microphone again; allow it as before. If it does not ask,
and the list shows Zhiyi as on while it still has no access (the entry belongs to the old version), turn Zhiyi off and on again
there; if that does not help, run `tccutil reset Microphone io.github.dd1000001000.inputmethod.zhiyi` in Terminal to clear the
entry, then press the voice key and allow it.

Turning it on again in the microphone list after refusing, and the two ways of clearing an old entry above, are **unverified**. How
recordings are handled is in the [privacy notes](../privacy.en.md#macos).

## Uninstalling

1. System Settings > Keyboard > Text Input > Edit…, select Zhiyi, click "−".
2. In Finder choose Go > Go to Folder…, enter `/Library/Input Methods`, and move `ZhiyiIME.app` to the
   Trash (administrator password needed).
3. Log out and in, so that the input method still running exits.

This keeps your settings and learned words. To delete them too, delete the folders listed under "Where
data lives". These steps are **not yet verified**; the microphone permission record and the installer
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
`~/Library`, and `~/Library/Logs/ZhiyiIME`. Two exceptions:

- If the data folder was moved, only the downloaded translation and voice models there are deleted;
  settings and learned words stay, and the script says where.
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
| Language packs | `glossary/` |
| Offline translation model | `translator/` |
| Voice models | `local/voice/` (SenseVoice), `local/voice-qwen3-asr/` |
| Skins | `skins/` |
| Imported shuangpin and aux code schemes | `schemes/` |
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
click "Save…" and sends nothing anywhere. See the [privacy notes](../privacy.en.md#macos) for what it
holds.
