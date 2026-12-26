# Privacy

[中文](privacy.md)

<a id="macos"></a>
What Zhiyi IME for macOS reads, keeps and sends.

- Typing, candidate choice, recommendations, the built-in translation, the built-in speech recognition and the
  advanced model all run on this Mac. What you type is not uploaded.
- The input method itself does not go online. Only the settings program does: to check for updates and to download the
  language packs, models and new versions you ask for.
- What you type can leave Zhiyi in one case: you chose a **model plugin** (a program written by someone else, which may go
  online). An **AI app** you connected sees Zhiyi's settings, not what you type. Both are off by default.
- What records typed content ("Allow collecting your input", "Diagnostic log") is off by default, and its records stay on
  this Mac.

Paths below are those of the published version. `<data folder>` is `~/Library/Application Support/ZhiyiIME/` by default,
or `<folder you chose>/ZhiyiIME/` when you changed the data location in Settings > General. A developer build of your own
uses `ZhiyiDev`.

## User experience improvement program (off by default)

It has two tiers. Nothing is recorded unless you turn them on in Settings > Privacy or in the Setup guide.

| Tier | Option | Setting |
|---|---|---|
| 1 | Join the user experience improvement program | `privacy.experience_program` |
| 2 | Allow collecting your input | `privacy.collect_input` |

- Tier 2 needs tier 1: turning tier 2 on asks for confirmation and turns tier 1 on too; turning tier 1 off turns tier 2 off.
- **Records stay on this Mac and are never uploaded by themselves.** Others see them only if you send them the files.
- Turning an option off stops its recording at once and keeps the existing records. "Delete all records" on the Privacy page
  deletes the records of both tiers and the [diagnostic log](#diagnostic-log-off-by-default-not-part-of-this-program).

### Tier 1: basic information

The file is `<data folder>/logs/experience.jsonl`, one JSON record per line. At 1 MB it is renamed to `experience.1.jsonl`
(only that one old file is kept). Every record has `t` (UTC time) and `event` (its type).

| Record | Written | Contents |
|---|---|---|
| `start` | after the input method starts, or when first turned on | `version` of Zhiyi; `macos` system version; `cpu_count` processor cores; `memory_gb` memory (GB) |
| `config` | when first turned on and when settings change | `settings`: input method, pinyin and Shuangpin scheme, fuzzy pinyin and its pairs, self-learning, candidates per page, font size, theme, interface language, the three switches for word choice, sentences and next words, English spelling correction, English word typing, candidate layout, whether tier 2 is on, the update check, the 4 switch keys and what tapping Shift or Control does |
| `health` | checked every 30 minutes, written only after errors or when the state of the recommendation model changes | `errors` in that time; `laya` state of the recommendation model (off / ready / failed) |

Tier 1 does **not** include what you type, keys, the programs you use, or how much you type.

### Tier 2: input

The files are `<data folder>/logs/input-YYYYMMDD.jsonl`, one per UTC day. Only the last 7 days are kept, 10 MB in all at
most; the oldest files go first.

**`input`: one record per input**, from the first key the input method handles (for example the first pinyin letter) to the
commit or cancel:

| Field | Contents |
|---|---|
| `t` | time written (UTC) |
| `app` | bundle identifier of the program typed into, for example `com.apple.TextEdit` |
| `window_title` | always empty: window titles are not read on macOS |
| `mode` | kind of input: `pinyin`, `wubi`, `english`, `symbol`, `uv` |
| `keys` | the keys the input method handled, for example `["n", "i", "SPACE"]` (with backspace, arrows, paging and digits) |
| `code` | the typed code, for example `nihao` |
| `candidates` | the page of candidates before the commit, and which one was recommended |
| `picked` | the position picked (from 0; -1 when not picked from the candidates) |
| `committed` | the committed text (empty when cancelled) |
| `laya_context` | the text before the caret, at most 128 Chinese or 192 English characters. It is read from the text box, so it may hold text you did not type with Zhiyi, such as pasted text; where it cannot be read, it is what you committed with Zhiyi before |
| `plugin_ranked` | present only when a model plugin ordered that page |
| `duration_ms` | how long the input took, in milliseconds |

**`stats`: usage every 30 minutes**: length of the period, number of keys, distribution and maximum of the key handling time,
picks of candidates 1 to 10, picks while there was a recommendation and how many of them took it, and the recommendation
model's calls, changes and latest time. Pages a plugin ordered are counted apart.

Not recorded in tier 2 either:

- **Keys the input method does not handle**: letters that go straight to the program in English mode, shortcuts such as
  Command+C. If that text is before the caret, it appears in `laya_context`.
- **Password fields**: see the next section.
- **An input whose candidates included a quick phrase**: the whole record is left out.
- User name, computer name, IP address, hardware serial numbers and file paths (unless you typed them yourself).

## Password fields, terminals and private windows

On macOS Zhiyi recognizes only secure keyboard entry (system password fields turn it on; some programs let you turn it on by
hand) and the terminal programs below. It checks for secure keyboard entry at every key, at the voice key and when you use the
input menu, whatever is switched on and in every language.

| Place | What Zhiyi does |
|---|---|
| Secure keyboard entry | Keys do not reach the engine: no candidates, learning, counting, recording (the diagnostic log does not say what was typed either), reading of the text before the caret, plugins or voice recording |
| Terminals (Terminal, iTerm2, kitty, WezTerm, Alacritty, Ghostty, Warp, Hyper, Tabby, Rio, Wave, Termius) | The text before the caret is not read, plugins are not called and Automatic notes collects nothing. Learning, statistics and the records you turned on go on |
| A terminal inside an editor | Not recognized; treated as any text box |
| **A browser's private window** | **Not recognized; treated as any text box**: Zhiyi learns and counts as usual, reads the text before the caret and gives it to the plugins you chose, and with tier 2 on it records there too |

## Learning data and dictionaries

Self-learning (Settings > Dictionary, on by default) remembers the words you picked so that they come first later. Learning
data, words you added, imported word lists and quick phrases are files in `<data folder>`; they are not uploaded. With
self-learning off nothing new is remembered; "Clear learning data" deletes what is there.

## Profile statistics (on by default; not part of this program)

The input method adds up the numbers of Settings > Profile per **local day**, in `<data folder>/profile_stats.json`. They are
**not uploaded**. The switch "Keep Profile statistics" and the button "Clear statistics" are on the Privacy page (setting
`profile.enabled`); the Setup guide has the switch too. Turned off, nothing more is counted and the numbers stay. Clearing needs
the input method to be running. The last 400 days are kept (`profile.keep_days`).

One entry per day, numbers only:

| Field | Meaning |
|---|---|
| `typing.<language>.<method>`: `han`, `latin`, `commits` | Chinese characters, English words (a run of Latin letters is one word) and commits |
| `models.<provider>.word` / `sentence`: `use`, `top`, `helped` | Word choice, sentences: picks while there was a recommendation (✦), picks of ✦, picks of ✦ that the model had moved to the first place |
| `models.<provider>.next`: `shown`, `taken`, `first` | Next words shown, picked, and picks of the first one |
| `models.<provider>.translate.use` | Committed translations made by this translation model |
| `models.<provider>.voice`: `use`, `han` | Voice commits and their Chinese characters |
| `models.<provider>.<scene>`: `lat`, `timeout` | Calls per time bucket; plugin calls that timed out |

There are also `first_day` (the first day counted), `names` (plugin ids and names) and `latency_bounds_ms` (the bounds of the
time buckets). What you type with Mixed typing is counted under `mixed`. A provider is `builtin:<model name>` or `plugin:<plugin id>`.

**Never recorded**: what you typed, the words picked, the program, the time of day; the text of quick phrases and of the
built-in date and time is not counted either. Punctuation, symbols, emoji, digits and spaces are not counted. Letters that go
straight to the program in English mode do not pass through the input method and are not counted. When another plugin takes
over a plugin id, their numbers add up.

## Reading the text before the caret (not part of this program)

To recommend by context, Zhiyi reads the text before the caret when you start typing. It does so only while one of these is
in use, with a built-in model or a plugin alike:

- choosing words by context, composing long input by context or next words on the General page (`laya.rank`, `laya.compose`,
  `laya.next_words`);
- translation: a language to translate into is chosen on the Learning page, and "Translation" is on or a translation plugin is
  chosen.

Voice input does not use this text, and a voice plugin never gets it. But with a voice plugin chosen and one of the above in
use, pressing the voice key reads it too.

How much each one reads is the "Context" of its row on the Models page: by default 128 characters for word choice, 128 for
sentences, 256 for next words and 32 for translation, from 0 to 1024. A built-in model uses only part of a larger number (at
most 512 for word choice, 640 for sentences, 120 for translation). The model of a feature that is off gets no text.

The text is used in memory only: it is **not sent over the network and not written to a file**, except to `laya_context` as
listed above when tier 2 is on. Reading it needs no Accessibility permission. Where a program does not give its text, what you
committed with Zhiyi before is used.

The features of the advanced model read some text of their own, see [below](#advanced-model-off-by-default-not-part-of-this-program).

Besides that, to put a space before an English word and to complete paired symbols, Zhiyi looks at the character on each side
of the caret when you press a key, and forgets it at once.

## Model plugins (off by default; not part of this program)

Settings > Models lets a program you installed (a [model plugin](model-plugins.en.md)) do word choice, sentences, next words,
translation or speech recognition. It runs only after you choose it for one of these and click "Allow" in the window the input
method shows; a voice plugin needs a second confirmation. While translation or voice input is off, its plugin does not run.

A plugin receives:

- **For word choice**: **every code, pinyin and candidate list** typed with it (with words you made or imported), and the text
  before the caret. Completion of English words belongs to word choice: the letters you typed and the words offered for them.
- **For sentences**: **every run of pinyin**, the few whole sentences the input method built without a model (up to 16), and the
  text before the caret.
- **For next words**: after each commit, the text before the caret and the language.
- **For translation**: the candidates the language pack has no translation for (one page at most, with words you added), the
  languages, and the text before the caret.
- **For voice**: the whole microphone recording, or the recording while you speak (by the plugin's mode); **not** the text
  before the caret.

The text before the caret is at most as long as the "Context" of that row on the Models page; 0 sends none. It may hold text you
did not type with Zhiyi, and it **includes what you have just committed** (picked words, the text of quick phrases).

A plugin does **not** receive program names, window titles, settings, dictionary files or records, and it is not told which
candidate you picked. Nothing is sent to it from secure keyboard entry, terminals, or a text box whose program cannot be told.
What a plugin was chosen for no longer goes through the built-in model, also when the plugin gives no answer.

**A plugin is a program that runs with your account's rights and is not sandboxed**: it may go online, read and write your
files and keep what it receives. It does not inherit Zhiyi's microphone or other privacy permissions. Zhiyi does not review
third-party plugins and cannot promise anything for them. Run only plugins you trust. See
[Security limits](model-plugins.en.md#security-limits).

The files Zhiyi writes for plugins hold nothing you typed:

- `<data folder>/local/plugin_consent.json`: the plugins, commands and times you allowed, with a digest of the whole plugin
  folder and this Mac's hardware identifier (so a confirmation holds on this Mac only);
- `<data folder>/local/plugin_status.json`: state, number of requests and times;
- `<data folder>/local/plugin-data/<id>/`: the plugin's own data folder. `plugin.log` in it is what the plugin printed (about
  1 MB at most); what it holds is up to the plugin.

## Let AI change settings (off by default; not part of this program)

With "Let AI change settings (MCP)" on in Settings > Playground and an AI app connected to `zhiyi-mcp` (see
[Let AI change settings](settings-mcp.en.md)), the AI gets the following when it calls a method that is on. AI apps usually
send it to their own provider.

| Method | What it gets |
|---|---|
| See settings | the settings open to AI and their current values, **also those whose method is off**: for example whether self-learning, typing statistics or input collection is on, and which plugin is chosen |
| The methods whose name starts with "Change" | the settings it changed, with the old and new values |
| See settings, while "Change models and plugins", "Change voice input" or "Change learning translations" is on | also the names of the plugins it can choose |
| See skins, Switch skins | the names of the installed skins and the one in use |
| See its changes | the settings the AI changed, not the ones you changed yourself |

- **Never given through MCP**: what you type, the dictionaries, word lists, phrase contents, learning data, statistics, notes, logs,
  recordings, file paths and user names. Imported code tables, Shuangpin schemes and aux-code schemes go by a code instead of
  their name.
- `zhiyi-mcp` is a small program inside the application. The AI app starts it and it runs as your account. It talks only to
  the input method on this Mac, uses no network and writes no file.
- The AI can turn self-learning on or off; while it is on, words you pick are kept on this Mac.
- These two methods are off by default; think before you turn them on:
  - **Change privacy and logs**: the AI can turn on "Allow collecting your input" and the diagnostic log, which keep typed
    content on this Mac. No method reads those records, but an AI that can read files can look for itself.
  - **Change models and plugins**: the AI can hand word choice, sentences, next words, translation or voice to a plugin you
    have confirmed (see the section above). While this method is off, the AI cannot switch on something a plugin does; when it
    is already on, another input method can still let the plugin receive more.
- The changes are recorded in `<data folder>/ai_changes.json`: time, the name the AI app gives itself, the method, what was
  changed, old and new values. The last 200 are kept.
- The switches only cover an AI that uses MCP. One that can read files or run commands on this Mac can read Zhiyi's files
  without it.

## Offline translation (not part of this program)

While translation on the Learning page is on, translations of the candidates are first looked up in the language packs on this
Mac. With the Zhiyi translation model, the candidates the packs lack and the text before the caret are given to the
`llama-server` inside the application. It listens on 127.0.0.1 only, with a random key, and **uses no network**. Quick phrases
are not given to it. Translations are kept in memory only, not in a file.

## Advanced model (off by default; not part of this program)

The features in Settings > Playground > Advanced model are done by a model you download to this Mac. The `llama-server` inside the
application runs it. It listens on 127.0.0.1 only, with a random key, and **uses no network**. The text it is given is used in
memory only and written to no file or log. It is not used in secure keyboard entry. In terminals the text around the caret is
not read: Correct text does not work there, and the other features have only what you type and your notes.

Each feature is turned on separately. By default it is given:

| Feature | When | What |
|---|---|---|
| Mixed typing | while you type with it | the line you type, 512 characters before the caret and 128 after it, your own words and long dictionary words that match its readings (10 at most in all) |
| Correct text | only when you press its shortcut, once | the selected text, or without a selection the sentence before the caret; the 128 characters before it and the 64 after it; your own words that sound like a part of it (5 at most) |
| Advanced word choice | when candidates are shown | the letters you typed, the candidates and which of them are your own words (5 at most), 256 characters before the caret and 16 after it |
| Advanced next words | after a commit | 512 characters before the caret and 16 after it, the next words, your own words whose beginning you have just typed (3 at most) |

With "Memory" on, the notes that apply are given too. What you commit with Mixed typing counts in the Profile statistics and is
learned like other typing, also when you picked no word yourself.

### Memory

What you write in Settings > Playground > Advanced model > Memory is kept in `<data folder>/notes.json`, **not encrypted**. With
"Memory" on, the global notes and the notes whose reading matches (10 at most in all) are given to the advanced model on this Mac.

- **Automatic notes** is a choice of its own, "Read only" by default: the model uses the notes and changes none. With "Add" it
  can add new ones; with "Add, change, delete" it can also change and delete notes, but never the global ones.
- With either of these, Zhiyi keeps the last 512 characters you typed with Mixed typing in memory. After a pause of 30 seconds, if
  the advanced model is running, it turns them into notes on this Mac, and they are dropped. It does not look at ordinary typing,
  voice input, the text around the caret, quick phrases or translations. Going back to "Read only" drops them at once.
- What it changes takes effect directly. The page lists the last 50 changes, with the text before and after.
- In secure keyboard entry nothing is collected and no notes are used; in terminals nothing is collected. What looks like a password, an ID number
  or a health condition is not noted automatically, but not every case can be recognized.
- AI apps cannot read the notes or change these two settings. A backup has the notes. Neither removing the advanced model nor
  "Delete all records" deletes them: delete them on the Memory page.

## Voice input (not part of this program)

- Voice input is off by default. Once on, recording starts only when you press the voice key; the first press makes macOS ask
  for the microphone permission and records nothing. Only the input method uses the microphone, not the settings program.
- A recording ends when you press the voice key again (or release it, when holding), click the stop button, pause long enough
  or reach the longest length. It is thrown away on Esc, when you leave the text box or move to another program, when the
  display sleeps and on secure keyboard entry.
- With a built-in model the recording is handed in memory to the application's `zhiyi-asr-worker` and turned into text. It is
  **never saved and never sent anywhere**, and the text is not written to a log.
- With a voice plugin the recording goes to the plugin; one that declares `cloud` sends it over the network.

## Network

Of Zhiyi itself only the settings program goes online. Its requests carry no cookies, use no cache, hold nothing you typed and
no records, use the system proxy and follow https redirects only. The server sees your IP address, the program version
(User-Agent `ZhiyiIME-Update/<version>`) and the files asked for, which show the components this Mac has. `Accept-Language` is
always `*`, so the system's languages are not sent.

### When Settings opens

"Check for updates when Settings opens" in Settings > Updates decides (on by default, setting `update.notify`). With it on, each
start of the settings program checks once:

- **New version**: the version information `latest-mac.json` and its signature, from GitHub
  (`github.com/dd1000001000/zhiyi_ime_mac`). A build of your own without the update key does not check.
- **Language packs**: when a language pack is installed (the ones that come with the application count), the pack list
  `glossary.json` and its signature. It is asked **at the same time** from GitHub (`github.com/dd1000001000/zhiyi_ime`) and from the
  [mirror](https://www.modelscope.cn/models/dd1000001000/zhiyi_packages/files) at ModelScope (Alibaba Cloud); the first valid
  answer is used.

Only these lists are fetched; no installer or pack is downloaded by itself. The settings window that the installer opens after a
first installation does not check. If you want no checks later, that is a good moment to turn the switch off.

### When you click

Also with the switch off:

- "Download", "Update" and "Check" for language packs, the translation model, the voice models and the advanced model, and
  turning on the advanced model or one of its features before its files are downloaded, ask GitHub and ModelScope at
  once and download from the one that answered first; on a broken, missing or slow download the other takes over. Both see what
  is listed above. There is no setting for the source, and nothing guesses where you are.
- "Check now" fetches the version information and "Update now" the installer, both from GitHub only.

Every file is used only after its signature, size and SHA-256 are verified, so the mirror cannot forge anything. For a list only
the signature is checked, not its age: when a source that is behind answers first, you may not see an update for a while, or
download a slightly older version.

Links such as "Offline packages" open in the browser; "Import from file…" only reads a file on this Mac.

## Backups (not part of this program)

"Export…" in Settings > Dictionary writes settings, dictionaries, learning data, quick phrases, word lists, imported schemes and
code tables, the skins and plugins you installed, the Profile statistics, the record of AI changes and your notes into one file, so it **holds
words you typed**, and it is not encrypted. It is written only where you choose and is not uploaded.

The two options of the improvement program are not in it: importing a backup does not change the choices of this Mac. The switch
of the diagnostic log and the settings of the Playground page (with the main switch of "Let AI change settings") are in it: after
an import they are as on the computer the backup came from, so turn off what you do not want. Only the choice for "Automatic notes" stays as it was on this Mac. Plugin confirmations are not in it;
plugins have to be allowed again.

## Diagnostic log (off by default; not part of this program)

"Diagnostic log" in Settings > Privacy (setting `diagnostics.trace_mode`) helps to track down slow typing. The improvement program
never turns it on; an AI can, when "Change privacy and logs" is on in the Playground.

While it is on, `<data folder>/logs/server-trace.jsonl` is written: lookups that were slow or did not finish and a few samples,
with **the typed code** (for example `nihao`), the time of each step and the number of candidates. Committed text, candidates, the
text before the caret and program names are not recorded. The code and the number of candidates are written only when the text box
was checked and is not a password field; otherwise at most the times are, marked `"private":true`.

- Each file holds about 8 MB at most and is then renamed to `.1` to `.4`; one not written for 7 days is removed.
- "Delete all records" while it is on removes the files, and what follows goes to a new one. To stop recording, turn the switch
  off first.
- The settings file also takes `error` (only lookups that did not finish) and `verbose` (every lookup); the switch then shows on.

## Exporting diagnostics (not part of this program)

"Export Diagnostics…" on the About page first lists the files it will hold; only "Save…" writes the zip file. **Nothing is sent
anywhere**; whether you give it to someone is up to you.

| File | Contents |
|---|---|
| `README.txt` | what is inside |
| `info.json` | versions and build numbers, identifiers, macOS version, model, processor, core count, memory, up to 3 preferred languages, whether the input method is added and running, the folder the application is in, whether the data location is the default (not its path), the time |
| `files.txt` | SHA-256, size and relative path of every file of the application |
| `logs/problems.log` (`.1`) | why things failed; recognized messages only |
| `logs/experience.jsonl` (`.1`) | the tier 1 records, listed fields only |
| `crashes/` | the newest crash reports of the input method, the settings program, `zhiyi-asr-worker` and `llama-server`, up to 10 each: stacks, exception, loaded libraries; registers, memory and most library messages are removed |

**Never included**: input records (`input-*.jsonl`), the diagnostic log, the settings file, the notes of the advanced model, quick phrases, word lists and added
words, learning data, backups. The home folder is written as `~`; a moved data location, paths of other users and disks, the
account name and the computer's names are replaced (except generic names such as "Mac"). The replacement works by rules, so you
may unzip the file and look before sending it.

## Other files on this Mac

- `<data folder>/logs/problems.log`: one line per failure (time, program, step, description, possibly a file path), nothing you
  typed. Past 256 KB the older lines move to `problems.log.1`; a file not written for 7 days is removed.
- The system's unified log: the input method writes running information there (visible in Console), nothing you typed.
- The folders named `io.github.dd1000001000.inputmethod.zhiyi.settings` in `~/Library/Application Support/` and
  `~/Library/Caches/`, and the preferences of the same name: the settings program keeps the version you skipped, downloaded
  installers, the folder of the last backup and whether the Setup guide was finished.
- Temporary files of imports and exports are in the system's temporary folder for your account and are deleted after use.

## Deleting data

| What | How |
|---|---|
| Records of the improvement program, diagnostic log | "Delete all records" on the Privacy page |
| Profile statistics | "Clear statistics" on the Privacy page |
| Learning data | "Clear learning data" on the Dictionary page |
| Everything | Uninstalling keeps the data by default; to delete it see [Uninstalling](macos/README.en.md#uninstalling). With the uninstall script, `--purge` deletes all of Zhiyi's data, moved data too; files of your own in the data folder stay and are listed |
