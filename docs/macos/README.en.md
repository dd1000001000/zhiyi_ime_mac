# Zhiyi IME for macOS

[中文](README.md)

- [Building from source](build.md) (Chinese)
- [Licence inventory](licenses.md) (Chinese)
- [Privacy notes, macOS section](../privacy.en.md#macos)

The macOS version is still in development. The public releases are called **Zhiyi** (知意 on a Chinese
system); the application is `ZhiyiIME.app`, the data folder name is `ZhiyiIME` and the bundle ID is
`io.github.dd1000001000.inputmethod.zhiyi`. These names are used below.

A build from source on your own machine is the **developer build** by default: Zhiyi (Dev)
(知意(开发)), `ZhiyiDev.app`, data folder `ZhiyiDev`. It can be installed next to the release; read the
names below accordingly (see [Building from source](build.md)).

The following have been tried on a Mac with Apple silicon: the first installation and the setup guide,
adding the input method without logging out, typing, next words, English word candidates, paging, the
menu bar button, downloading the translation model and the SenseVoice model in Settings, translation of
candidates and sentences, voice input with a real microphone, and typing in a browser, in Terminal, in
WeChat and in a password field. **Upgrading, uninstalling and macOS 14 to 26 have not been tried.** The
rest of this page was written from the sources and packaging scripts; what is marked "unverified" has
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
| Base | Pinyin, Wubi, shuangpin and English input, the candidate window, the settings program |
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
3. Confirm, enter an administrator password and finish the installation.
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

**Upgrading** (not tried yet): run the new package; there is nothing to add again. A text field that had the focus
before the upgrade may not reconnect: open a new window or reopen the program. Every release is signed
with the same certificate, so the microphone permission **should survive** an upgrade. An ad hoc signed build of your own has a new identity every time, so the
permission is lost by an upgrade and has to be given again; so it is when you change between a release
and a build of your own.

## Settings pages

The settings program talks to the running input method. While it is not running, most pages say so
and offer to start it; "Setup guide", "Updates" and "About" still open.

| Page | Contents |
|---|---|
| General | Chinese input style, shuangpin scheme, English word mode and spelling correction, auto space, emoji candidates; the three recommendation switches (greyed without the model); theme (light / dark), font size, horizontal / vertical, candidates per page, interface language; moving the data folder |
| Fuzzy pinyin | the switch and ten fuzzy pairs |
| Keys | the switch keys for Chinese/English, input style, punctuation and width, the voice key (tap / hold), two paging keys |
| Dictionary | self-learning, clearing learned data, exporting and importing a backup (`.zhiyi-backup`: settings, lexicon and learning records) |
| Word lists | switching, removing and importing word lists (`.scel`, `.yaml`, `.yml`, `.txt`, `.csv`, `.tsv`), adding and editing your own words |
| Phrases | custom phrases: on/off, add, edit, remove, position, import (Sogou phrases, Rime `custom_phrase.txt`), export, clear |
| Voice input | on/off (off by default), model (SenseVoice or Qwen3-ASR), language, numbers and dates as digits (greyed for Qwen3-ASR), download / check / update / remove the model, import an offline package, a button to the system's microphone settings. Greyed without the recognizer |
| Learning | the translation language of Chinese and of English candidates, downloading / checking / importing language packs, offline translation and its device (Metal or CPU), the translation model. Translations are shown in the vertical layout only |
| Advanced | U and V modes, the custom punctuation table |
| Privacy | the two switches of the improvement program, deleting all records, opening the log folder; see the [privacy notes](../privacy.en.md#macos) |
| Updates | the "Check for updates when Settings opens" switch, the current version, "Check now" and "Update now". In-app updates exist only in a build made with both an update address and the public key of the updates; otherwise (the developer build, and builds made before the key is in `product.env`) the page says "Updates are not available in this build.", no new version of the application is looked for and the switch is about the language packs only |
| Setup guide | macOS only: the state of the input method and how to add it |
| About | version, project links, "Export Diagnostics…" |

**Text before the caret**: while context recommendation is on (the switch for recommending and composing
by context on the "General" page, setting `laya.enable`), the input method reads the text before the
caret when you start typing. Offline translation gives the last 32 characters of it, at most, to the
translation model along with the words to translate; the length is the setting
`learning.translator_context_chars` (default 32, at most 256, not in the Settings window). With context
recommendation off the input box is not read, and the translator's context is the text committed with
Zhiyi before. In the translation model's prompt each run of line breaks in that context becomes one
space, so that the model does not translate a line of the context instead of the candidate.
Nothing is read in terminal programs or in secure keyboard entry; see the
[privacy notes](../privacy.en.md#macos).

The built-in language packs are copied into the data folder when **the settings program has been
opened once**; before that learning mode has no translations.

**Network use when Settings opens**: "Check for updates when Settings opens" on the "Updates" page is
on by default. With it on, each start of the settings program fetches the language pack list once from
GitHub (`github.com` and the file servers it redirects to) when a language pack is installed; no pack
is downloaded. A build with in-app updates also asks the project's GitHub releases for a new version of
the application. The one start made by the installer asks for neither. With the switch off nothing is
requested by itself; the download, update and check buttons still go online when you click them. What
the requests carry is in the [privacy notes](../privacy.en.md#macos).

The data folder cannot be changed while a language pack or model is being downloaded, imported,
copied or removed; a check for updates does not hold it up.

## Differences from Windows

### Keys

| Action | macOS default | Windows default |
|---|---|---|
| Chinese / English | tap Shift | tap Shift |
| Input style (full pinyin, initials, Wubi, shuangpin; in English: words / letters) | **Control + ;** | Ctrl + Space |
| Chinese / English punctuation | Control + . | Ctrl + . |
| Full / half width | Shift + Space | Shift + Space |
| Voice input | none, set your own | none, set your own |

- Control + Space is not the default because macOS uses it to switch input sources.
- Combinations with Command always go to the program and cannot be bound. Option is not used by
  default. F12, Caps Lock and shortcuts the system takes for itself cannot be recorded.
- A modifier held longer than 0.5 s, or with the selection moved meanwhile, does not count as a tap.
- On a laptop keyboard Page Up / Page Down are fn + the arrow keys.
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
- The data folder can only move to an ordinary folder on the Mac's own disk: Desktop, Documents,
  Downloads, iCloud Drive, other applications' folders, removable and network disks and temporary
  folders are refused.
- The candidate window and the 中 / 英 hint at the caret have a glass look: a translucent system material
  under a veil of the theme's background colour, a soft translucent selection row and a larger window corner
  radius. The light theme takes the light material and the dark theme the dark one, whatever the system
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

### Not available

- Skins and plugins. The candidate window has the built-in light and dark colour schemes only.
- Running the recommendation model or voice recognition on a graphics card (DirectML is a Windows
  component).
- A "start at sign-in" switch.
- Silent updates: an in-app update downloads the package and opens the system's Installer; you finish
  the installation (see "Updates" above).
- Whether a backup made on Windows imports on macOS, or the other way round, is **unverified**.

## Microphone permission

Only voice input uses the microphone, and only the input method process does; the settings program
neither records nor asks for the permission. Only an application built with voice input declares that
it uses the microphone.

1. Turn voice input on and download a model on the "Voice input" page, and set a voice key on the
   "Keys" page.
2. The first press of the voice key makes macOS ask. That press records nothing: allow it, then press
   again.
3. If you refused, turn Zhiyi on in System Settings > Privacy & Security > Microphone.

Turning it on again in the microphone list after refusing is **unverified**. How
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
