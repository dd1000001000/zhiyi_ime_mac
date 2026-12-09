# Privacy: user experience improvement program

[中文](privacy.md)

What differs on macOS is in the [macOS](#macos) section at the end.

Zhiyi IME's user experience improvement program has two tiers. **Both are off by default**; nothing
is recorded unless you check them in the installer or in Settings > Privacy.

| Tier | Option | Setting (`%USERPROFILE%\zhiyi\default.json`) |
|---|---|---|
| 1 | Join the user experience improvement program | `privacy.experience_program` |
| 2 | Allow collecting your input | `privacy.collect_input` |

- Tier 2 needs tier 1: checking tier 2 asks for confirmation and checks tier 1 too; unchecking tier
  1 unchecks tier 2.
- **Everything stays on your computer and is never uploaded.** Others see it only if you send the
  files yourself (for example, a diagnostics bundle sent to the
  developers).
- Unchecking stops recording at once and keeps the existing records; "Delete all records" in
  Settings > Privacy deletes the records of both tiers.
- The records are written by the background service `zhiyi-server.exe`; see
  `engine/src/experience_log.cc`.

## Tier 1: basic information

File: `%USERPROFILE%\zhiyi\logs\experience.jsonl`, one JSON record per line; at 1 MB it is renamed
to `experience.1.jsonl` (only that one old file is kept). Every record has `t` (UTC time) and
`event` (the record type).

| Record | Written | Contents |
|---|---|---|
| `start` | when the background service starts | `version` IME version; `windows` Windows version number; `cpu_count` logical CPUs; `memory_gb` memory size (GB) |
| `config` | when first enabled and when settings change | `settings`: Chinese input (pinyin / Wubi), pinyin scheme, pinyin style (full / initials / shuangpin) and shuangpin scheme, fuzzy pinyin and its pairs, self-learning, candidates per page, font size, theme, interface language, recommendation model on/off, English spelling correction, English word mode, renderer, horizontal / vertical layout, whether input collection is allowed, the update reminder switch, the 4 switch keys and the tap Shift / Ctrl setting |
| `health` | checked every 30 minutes, written only after errors or when the recommendation model state changes | `errors` responses that could not be built (the key then reaches the program unhandled); `laya` recommendation model state (off / ready / failed) |

Tier 1 does **not** include anything you type, any keys, the programs you use, or usage counts.

## Tier 2: input

Files: `%USERPROFILE%\zhiyi\logs\input-YYYYMMDD.jsonl` (one per UTC day). Only the last 7 days are
kept, and 10 MB in all at most: the oldest files are deleted first.

### `input`: one record per input

From the first key the IME handles for an input (e.g. the first pinyin letter) to its commit or
cancel:

| Field | Contents |
|---|---|
| `t` | time written (UTC) |
| `app` | file name of the program typed into, e.g. `WINWORD.EXE` |
| `window_title` | title of its foreground window (often the document or page title) |
| `mode` | input mode: pinyin / wubi / mixed / english / symbol |
| `keys` | the keys the IME handled in this input, e.g. `["n", "i", "SPACE"]` (including backspace, arrows, paging and digit picks) |
| `code` | the typed code, e.g. the pinyin `nihao` |
| `candidates` | the page of candidates shown before the commit, and which one was recommended |
| `picked` | the position picked (from 0; -1 when not picked from the candidates) |
| `committed` | the committed text (empty when cancelled) |
| `laya_context` | the context given to the recommendation model: the text before the caret when this input started (up to 128 Chinese / 192 English characters). It is read from the input box, so it may contain text not typed with Zhiyi IME, such as pasted text or what the box already held; where the program does not allow reading it, the text committed with Zhiyi IME before |
| `duration_ms` | how long the input took, in milliseconds |

### `stats`: usage statistics every 30 minutes

`minutes` period length; `keys` keys handled by the IME; `latency_ms_buckets` key handling time
distribution (counts under 5, 10, 20, 50, 100, 200 ms and 200 ms or more); `max_latency_ms` longest
time; `picks_by_position` picks of candidates 1 to 10; `picks_with_recommendation` picks while a
recommendation was shown; `recommendation_picked` of those, picks of the recommendation;
`laya_calls`, `laya_reordered`, `laya_last_ms` recommendation model calls, reorderings and the
latest inference time.

### Never recorded, even in tier 2

- **Keys the IME does not handle**: letters typed straight into the program in English mode,
  shortcuts (such as Ctrl+C), and other keys pressed outside an input.
  (If such text is before the caret, it appears in `laya_context` as context.)
- **Password fields**: Windows turns the IME off in password fields, so those keys never reach it;
  the IME also never reads the text of password fields or other fields marked private.
- Identity information such as user name, computer name, IP address or hardware serial numbers,
  and full file paths.

## Context read by the recommendation model (not part of this program)

To recommend candidates by context, the IME reads up to 256 characters before the caret when you
start typing and gives them to the recommendation model running on your computer. The text is only
used in memory: **nothing is sent over the network or written to a file**; only tier 2 writes it to
`laya_context` as listed above. Password fields and fields marked private are never read. Turning
the recommendation model off (`laya.enable`) stops the reading too.
When a graphics card is chosen as the device on the General page, the model runs on it through
Microsoft's DirectML component; the text is still only processed in this computer's memory and
video memory. The IME turns off ONNX Runtime's own usage events; under its license terms DirectML
may collect usage information through Windows diagnostic data, which the Windows "Diagnostics &
feedback" settings control. It does not go through the IME and does not contain what you type.
Offline translation (see below) uses the same context.

## Offline translation (not part of this program)

With offline translation on (Settings > Learning), candidates the language pack lacks and up to 32
characters before the caret are given to the translation model running on this computer
(llama.cpp's `llama-server.exe`, listening on 127.0.0.1 only with a random key). 32 is the default; the
setting `learning.translator_context_chars` changes it, up to 256. The text before the caret is read from
the input box only while `laya.enable` is on; with it off this context is the text committed with Zhiyi
IME before. The text is only
processed in this computer's memory and video memory, **never sent over the network**; translations
are remembered in memory only, not written to a file. The model and its runtime are downloaded from
GitHub only on "Download" or "Update".

## Voice input (not part of this program)

Only after voice input is turned on in Settings > Voice input and the voice key is pressed does the
background service open the microphone; it closes it as soon as the key is pressed again, stop is
clicked, Esc is pressed or the input box is left (the microphone icon on the taskbar shows exactly
this time). The recording is turned into text in memory, **never saved and never sent anywhere**,
and the text is not written to any log. The voice model is downloaded from GitHub only when
"Download" or "Update" is clicked.

## Update check (not part of this program)

"Tell me when a new version is available" in Settings > Updates (on by default, setting
`update.notify`) downloads the version information of the latest release (`latest.json`) from
GitHub when Settings opens; "Check for updates" downloads it too. This is a plain file download:
**no IME data or records are sent**; GitHub sees only the visitor's IP address and the program
version (User-Agent). The installer is downloaded only after "Update now", and is started only
after its signature and SHA-256 are verified.

Language packs in Settings > Learning work the same way: the pack list (`glossary.json`) is
downloaded when Settings opens (with the reminder above on) and on "Check" or "Check all", a pack
file on "Download" or "Update to vN", and both are used only after their signature and SHA-256
are verified. Translations are looked up on this computer; nothing you type is sent.

## Backups (not part of this program)

A backup made with "Export…" in Settings > Dictionary holds the settings, the lexicon and the
learning records, so it holds words you typed; it is written only to the folder you choose and is
never uploaded. The two privacy choices are not in it: importing a backup from another computer
does not change this computer's choices.

## Problem log (not part of this program)

A failure such as settings that could not be saved adds one line to `problems.log` in the `logs`
folder: the time, which program, the step that failed and Windows' description of the error (for
example the path of a settings file that could not be written). No typed text is recorded. It stays
on this computer; past 256 KB the older lines move to `problems.log.1`, and a file not written for
7 days is removed. The diagnostics package from "Collect Diagnostics" in the Start menu includes it
for problem reports; the package is never uploaded by itself.

## Developer diagnostics (not part of this program)

`diagnostics.trace_mode` (default `off`) is a detailed developer trace that records typed codes,
written as `*-trace.jsonl` in the same `logs` folder. Settings has no switch for it, and the user
experience improvement program never turns it on.

## macOS

The sections above are written for Windows. On macOS the two tiers, both off by default, tier 2
needing tier 1, records staying on your computer and the limits (1 MB / 7 days / 10 MB) are the
same; the differences follow. The macOS version is still in development: this section was written
from the sources and has not been checked point by point on a real system. Paths use the public
release (`ZhiyiIME`); a developer build of your own uses `ZhiyiDev`.

### Where records go and what they hold

- The installer has no privacy options. Choose on the "Setup guide" or "Privacy" page of Settings.
- The records are written by the input method process itself; there is no separate background
  service.
- The settings are in `~/Library/Application Support/ZhiyiIME/default.json`, the records in `logs/`
  of the same data folder (in the new place if the folder was moved).
- The `start` record has no `windows` field; it has `macos` (the system version) instead.
- In `input` records `app` is the bundle identifier of the program typed into (for example
  `com.apple.TextEdit`) and `window_title` is always empty: window titles are not read.
- An input whose candidates included a custom phrase is not recorded at all (the same on Windows).
- While the system is in secure keyboard entry (password fields and the like) keys do not reach the
  engine and no text is read.
- "Delete all records" deletes `experience.jsonl`, `experience.1.jsonl` and `input-*.jsonl`.

### Text before the caret, offline translation

- Whenever context recommendation is on (`laya.enable`; off by default in an application without the
  model), up to 256 UTF-16 units before the caret are read when you start typing, for a model running
  on this Mac's CPU. The text is only used in memory; only with tier 2 on is the context given to the
  model also written to `laya_context` in the local input records, as listed above. Nothing is read in
  terminal programs or in secure keyboard entry. No Accessibility permission is needed.
- Offline translation is done by the `llama-server` inside the application: it listens on 127.0.0.1
  only, with a random key passed to it in an environment variable. It gets the candidates the
  language pack lacks and the context (custom phrase candidates are not given to it for translation);
  translations are kept in memory only. The context is at most 32 characters by default
  (`learning.translator_context_chars`, at most 256), taken from the text read as above; with
  `laya.enable` off, or where a program does not give its text, it is the text committed with Zhiyi
  before.
- Apart from talking to that local `llama-server`, the input method process uses no network.

### Microphone and voice input

- Only voice input uses the microphone, and only the input method process opens it; the settings
  program neither records nor queries the permission.
- With voice input on, recording starts only when the voice key is pressed. The first press makes
  macOS ask for the permission and records nothing.
- A recording ends on the next press (the release, when holding), the stop button, a pause or the
  longest length. It is dropped on Esc, leaving the input box, moving to another program, the
  display sleeping or secure keyboard entry.
- The recording is handed in memory to the local `zhiyi-asr-worker` process and turned into text,
  **never saved and never sent anywhere**; the text is not written to a log.
- What the system's microphone indicator shows has not been checked.

### Network: language packs, models, update checks

Only the settings program goes online.

**Requests made by themselves when Settings opens** depend on "Check for updates when Settings opens"
in Settings > Updates (on by default, setting `update.notify`). With it on, each start of the settings
program checks once, after the input method has handed over the settings (while the input method is
not running, it waits for it):

- The language pack list: `glossary/glossary.json` and its signature `glossary.json.sig` from
  `https://github.com/dd1000001000/zhiyi_ime/releases/download/`. Only the list is fetched, no pack.
  It is asked only when at least one language pack is installed (the application's built-in packs
  count once they are copied into the data folder).
- The application's own version information: only a build made with both an update address and the
  public key of the updates fetches `mac/latest-mac.json` and its signature `latest-mac.json.sig` from
  `https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/`. The list is verified with a key
  that is for macOS updates only. A developer build, and a build made without the key, **checks and
  downloads no application update**.
- The settings window the installer opens after a first installation (started with `--guide`) checks
  neither the language packs nor the application's version; later openings check as usual.
- To stop these requests, turn that switch off; opening Settings then makes none. The switch is on by
  default: unless you turned it off before (in the installer's window, for instance), the first time
  you open Settings yourself checks once.

**Requests made when you click**, also with the switch off:

- Language packs, the translation model and the voice models: on "Download", "Update", "Check",
  "Check all" and the like, the lists and files are fetched from the GitHub address above and used
  only after the manifest signature, size and SHA-256 are verified.
- In a build with in-app updates: "Check now" fetches the version information, "Update now"
  downloads the installer package.

These requests carry no cookies, use no cache and send no IME data or records. The server sees the IP
address and the User-Agent (`ZhiyiIME-Update/<version>`); `Accept-Language` is always `*`, so the
system's language preferences are not sent. GitHub redirects downloads to its file servers; the
settings program follows https redirects only. The system proxy settings apply.

The offline packages link opens a ModelScope page in the browser; importing from a file only reads a
local file.

### Diagnostics export

"Export Diagnostics…" on the "About" page collects in memory and lists every file first; "Save…"
writes the zip file (named `zhiyi-diagnostics-<date>-<time>.zip` by default). **Nothing is sent
anywhere**; whether you give it to someone is up to you. It holds:

| File | Contents |
|---|---|
| `README.txt` | what is inside |
| `info.json` | versions and build numbers, identifiers, macOS version, model, processor, core count, memory, up to 3 preferred languages, whether the input method is added and running, whether the data folder is the default or moved (not its path), the folder the application is in, the time |
| `files.txt` | SHA-256, size and relative path of every file of the application |
| `logs/problems.log` (`.1`) | recognized messages only, rewritten line by line, paths cut to file names; the last 2 MiB of a large file |
| `logs/experience.jsonl` (`.1`) | the tier 1 `start` / `config` / `health` records, listed fields only |
| `crashes/` | up to 10 newest system crash reports each of the input method, the settings program, `zhiyi-asr-worker` and `llama-server`: stacks, exception, loaded libraries; registers, memory and most library messages removed |

**Never included**: input records (`input-*.jsonl`), developer traces, the settings file, custom
phrases, word lists and "My words", learning records, backups. The home folder is written as `~`;
a moved data folder, paths of other users and disks, the account name and the computer's names are
replaced (very generic names such as "Mac" are kept). The replacement works by rules, so you may
unzip and look before sending. The filtering of a real crash report has not been verified.

### Other local files

- `logs/problems.log`: one line per failure (time, process, step, description, possibly a file
  path), no typed text; readable by this user only, rotated to `problems.log.1` past 256 KB, removed
  when not written for 7 days.
- The input method also writes running information to the system's unified log (visible in
  Console); by design no typed text goes there.
- `diagnostics.trace_mode` (default `off`, no switch in Settings), when on, likewise writes
  `server-trace.jsonl` with typed codes in `logs/`.
- Backup files hold what "Backups" above says.
- Uninstalling keeps the data by default; see [Uninstalling](macos/README.en.md#uninstalling).
