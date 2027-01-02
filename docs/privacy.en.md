# Privacy

[中文](privacy.md)

<a id="macos"></a>
What Zhiyi IME for macOS reads, keeps and sends.

- Typing, candidate choice, recommendations, the built-in translation, the built-in speech recognition and the
  advanced model all run on this Mac. What you type is not uploaded.
- The input method itself does not go online. Only the settings program does: to check for updates and to download the
  language packs, models and new versions you ask for.
- What you type can leave Zhiyi in one case: you chose a **model plugin** (a program written by someone else, which may go
  online), also for a feature of the advanced model. An **AI app** you connected sees Zhiyi's settings, not what you type. Both are off by default.
- What records typed content ("Allow collecting your input", "Diagnostic log") is off by default, and its records stay on
  this Mac.
- Voice input saves no recordings. Only the [voice sample](#voice-input-not-part-of-this-program) you record for "Type only what I say" is kept
  on this Mac, not encrypted, and it is in the backups you export.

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
| `laya_context` | the context the built-in recommendation model read to order the candidates shown last: the text before the caret, followed by the words already picked in this input. When the model read none (it is off, or a plugin is used), the end of the text before the caret. At most 128 Chinese or 192 English characters, and never more than the "Context" of the Word choice row. It is read from the text box, so it may hold text you did not type with Zhiyi, such as pasted text; where it cannot be read, it is what you committed with Zhiyi before |
| `plugin_ranked` | present only when a model plugin ordered that page |
| `duration_ms` | how long the input took, in milliseconds |

**`stats`: usage every 30 minutes**: length of the period, number of keys, distribution and maximum of the key handling time,
picks of candidates 1 to 10, picks while there was a recommendation and how many of them took it, and the recommendation
model's calls, changes and latest time. Pages a plugin ordered are counted apart.

Not recorded in tier 2 either:

- **Keys the input method does not handle**: letters that go straight to the program in English mode, shortcuts such as
  Command+C. If that text is before the caret, it appears in `laya_context`.
- **Password fields**: see the next section.
- **An input whose candidates included a quick phrase, a word alternative or the built-in date or time**: the whole record is left out.
- User name, computer name, IP address, hardware serial numbers and file paths (unless you typed them yourself).

## Input state per application (off by default; not part of this program)

With "Per app" chosen under "Input state memory" (Settings > Languages & input), Zhiyi tells applications apart by the bundle
identifier of the one you type into. All windows of an application share one record. It reads no window titles, addresses or
typed text, and you need not join the improvement program.

When you change the input state, Zhiyi writes the SHA-256 digest of the bundle identifier with the language, input methods,
punctuation, character width, English mode, language of Mixed typing and the state to return to when you leave Mixed typing to
`<data folder>/local/app_languages.json`. The file does not hold the bundle identifier itself, the time of a change or how often
you used an application, but someone who knows a bundle identifier can still recognize it by comparing digests. In a password
field, or when the application cannot be told, a change holds for the moment only and is not written.

A backup carries which of the two is chosen, not the records of the applications. Moving the data folder, or copying all of it
yourself, takes the file along. "Shared" stops using the records without deleting them; "Clear saved app states" empties the file.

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

"Use plugins in password fields and private browsing too" (Settings > General, off by default) changes nothing in this table on a Mac:
in secure keyboard entry the keys do not pass through Zhiyi and nothing is recorded, terminals never use plugins, and private
windows are not recognized, so plugins work there anyway. The switch is for this Mac only: backups do not carry it. An AI
you have given "Change models and plugins" can change it too.

## Learning data and dictionaries

Self-learning (Settings > Dictionary, on by default) remembers the words you picked so that they come first later. Learning
data, words you added, imported word lists, word alternatives and quick phrases are files in `<data folder>`; they are not uploaded. With
self-learning off nothing new is remembered; "Clear learning data" deletes what is there.

A [word alternative](custom-phrases.md#跟词候选) (in Chinese) is treated like a quick phrase: picking one is not learned or
counted and does not become part of the input method's own context. Once committed it is ordinary text of the document, so a model
may receive it when the text around the caret is read or when you correct text. If you also add the same text as an ordinary word,
that word can take part in learning and in word choice by a model.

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

How much each one uses: for the built-in models the number is fixed, at most 128 characters for word choice, 128 for sentences,
256 for next words and 32 for translation. For a row with a plugin it is the number picked under "Context" on the Models page,
from none to 1024. The model of a feature that is off gets no text.

The text is used in memory only: it is **not sent over the network and not written to a file**, except to `laya_context` as
listed above when tier 2 is on. Reading it needs no Accessibility permission. Where a program does not give its text, what you
committed with Zhiyi before is used.

The features of the advanced model read some text of their own, see [below](#advanced-model-off-by-default-not-part-of-this-program).

Besides that, to put a space before an English word and to complete paired symbols, Zhiyi looks at the character on each side
of the caret when you press a key, and forgets it at once.

## Model plugins (off by default; not part of this program)

Settings > Models lets a program you installed (a [model plugin](model-plugins.en.md)) do word choice, sentences, next words,
translation or speech recognition, and Settings > Playground > Advanced model lets it do the features of the advanced model. It
runs only after you choose it for one of these and click "Allow" in the window the input method shows; a voice plugin needs a second confirmation. While translation or voice input is off, its plugin does not run.

A plugin receives:

- **For word choice**: **every code, pinyin and candidate list** typed with it (with words you made or imported), and the text
  before the caret. Completion of English words belongs to word choice: the letters you typed and the words offered for them.
- **For sentences**: **every run of pinyin**, the few whole sentences the input method built without a model (up to 16), and the
  text before the caret.
- **For next words**: after each commit, the text before the caret and the language.
- **For translation**: the candidates the language pack has no translation for, or all of them with "Translate everything
  with the model" on (one page at most, with words you added), the
  languages, and the text before the caret.
- **For voice**: the whole microphone recording, or the recording while you speak (by the plugin's mode). With "Type only what I
  say" on, once the speaker model is downloaded and a voice sample recorded: only at the end, with other voices removed; if removing
  them fails, the whole recording. **Not** the text before the caret, and Zhiyi does not hand it your voice sample.
- **For mixed typing**: the line you type in it, the text before the caret and at most 128 characters after it, and those of your
  own words that match its readings (10 at most). With "Memory" on, also your notes (10 at most).
- **For correcting text**: the text to correct, at most 128 characters before it and 64 after it, and your own words that sound
  the same (5 at most). With "Memory" on, also your notes (10 at most).
- **For automatic notes**: at most 512 characters you typed lately with Mixed typing, and at most 8 of the notes there are.
- **For advanced word choice**: the same as for word choice, **and the text after the caret** (16 characters by default, up to 128
  in the settings file).
- **For advanced next words**: the same as for next words, for Chinese only, **and the text after the caret** (16 characters by
  default, up to 128 in the settings file).

The text before the caret is at most as long as the "Context" picked for that row: none, 32, 64, 128, 256, 512 or 1024. The
defaults are 128 for word choice, 128 for sentences, 256 for next words and 32 for translation. Those of the advanced model are
picked on its own page, by default 256 for advanced word choice, 512 for advanced next words and 512 for mixed typing. For
correcting text the number is fixed, and automatic notes sends no text before the caret. The text may hold what you did not type
with Zhiyi, and it **includes what you have just committed** (picked words, the text of quick phrases and word alternatives).

If the window in which you confirmed a plugin did not mention the text after the caret (confirmed in 1.9.3 or earlier), advanced
word choice and advanced next words do not send it until you confirm the plugin again. When a plugin declares that it sends what
it receives over the network, the window says so; that is its own statement, not a promise.

With a plugin for automatic notes, know this too:

- About 30 seconds after you stop typing, Zhiyi gives the text to the plugin in the background, and starts the plugin if it is not
  running. The text may come from several programs, and the notes given with it may have nothing to do with it.
- **Not noted does not mean not sent.** What looks like a password, an ID number or a health condition is not noted, but that is
  checked after the plugin has answered: it has received the text by then.

A plugin does **not** receive program names, window titles, settings, dictionary files or records, and it is not told which
candidate you picked. Nothing is sent to it from secure keyboard entry, terminals, or a text box whose program cannot be told.
What a plugin was chosen for no longer goes through the built-in model, also when the plugin gives no answer. Only while
the plugin is not on this Mac is the built-in model used instead. Advanced word
choice and advanced next words come on top: the model of that row on the Models page works as before.

**A plugin is a program that runs with your account's rights and is not sandboxed**: it may go online, read and write your
files and keep what it receives. It does not inherit Zhiyi's microphone or other privacy permissions. Zhiyi does not review
third-party plugins and cannot promise anything for them. Run only plugins you trust. See
[Security limits](model-plugins.en.md#security-limits).

The files Zhiyi writes for plugins hold nothing you typed:

- `<data folder>/local/plugin_consent.json`: the plugins, commands and times you allowed, with a digest of the whole plugin
  folder and this Mac's hardware identifier (so a confirmation holds on this Mac only);
- `<data folder>/local/plugin_status.json`: state, number of requests and times, why something failed and why an answer was not used;
- `<data folder>/local/plugin-data/<id>/`: the plugin's own data folder. `plugin.log` in it is what the plugin printed (about
  1 MB at most); what it holds is up to the plugin.

## Let AI change settings (off by default; not part of this program)

With "Let AI change settings (MCP)" on in Settings > Advanced and an AI app connected to `zhiyi-mcp` (see
[Let AI change settings](settings-mcp.en.md)), the AI gets the following when it calls a method that is on. AI apps usually
send it to their own provider.

| Method | What it gets |
|---|---|
| See settings | the settings open to AI and their current values, **also those whose method is off**: for example whether self-learning, typing statistics or input collection is on, and which plugin is chosen |
| The methods whose name starts with "Change" | the settings it changed, with the old and new values |
| See settings, while "Change models and plugins", "Change voice input" or "Change learning translations" is on | also the names of the plugins it can choose |
| See skins, Switch skins | the names of the installed skins and the one in use |
| See its changes | the settings the AI changed, not the ones you changed yourself |

- **Never given through MCP**: what you type, the dictionaries, word lists, word alternatives, phrase contents, the input state of each application,
  learning data, statistics, notes, logs, recordings, the voice sample, file paths and user names. Imported code tables, Shuangpin schemes and aux-code schemes go by a code instead of
  their name.
- `zhiyi-mcp` is a small program inside the application. The AI app starts it and it runs as your account. It talks only to
  the input method on this Mac, uses no network and writes no file.
- The AI can turn self-learning on or off; while it is on, words you pick are kept on this Mac.
- The AI cannot change anything on the Privacy and Playground pages, nor the switches of "Let AI change settings" itself.
- Six of the twelve methods are off by default. Think before you turn on "Change models and plugins":
  - The AI can hand word choice, sentences, next words, translation or voice to a plugin you
    have confirmed (see the section above). While this method is off, the AI cannot switch on something a plugin does; when it
    is already on, another input method can still let the plugin receive more.
  - The AI can turn on "Use plugins in password fields and private browsing too". Zhiyi tells it to do so only when you ask for
    exactly this, and to say first what it means, but cannot make sure that it does.
- The changes are recorded in `<data folder>/ai_changes.json`: time, the name the AI app gives itself, the method, what was
  changed, old and new values. The last 200 are kept.
- The switches only cover an AI that uses MCP. One that can read files or run commands on this Mac can read Zhiyi's files
  without it.

## Offline translation (not part of this program)

While translation on the Learning page is on, translations of the candidates are first looked up in the language packs on this
Mac. With the Zhiyi translation model, the candidates the packs lack (all candidates with "Translate
everything with the model" on and text before the caret) and the text before the caret (32 characters at most) are given to the
`llama-server` inside the application. It listens on 127.0.0.1 only, with a random key, and **uses no network**. Quick phrases
are not given to it. Translations are kept in memory only, not in a file.

## Advanced model (off by default; not part of this program)

The features in Settings > Playground > Advanced model are done by a built-in model you download to this Mac. If you chose a plugin
for one of them, the plugin gets the text; see [Model plugins](#model-plugins-off-by-default-not-part-of-this-program) above. What
follows is about the built-in model. The `llama-server` inside the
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

**With a plugin chosen for mixed typing, correcting text or automatic notes, the plugin receives the notes that apply while
"Memory" is on.** Plugins for advanced word choice and advanced next words do not get notes.

- **Automatic notes** is a choice of its own, "Read only" by default: the model uses the notes and changes none. With "Add" it
  can add new ones; with "Add, change, delete" it can also change and delete notes, but never the global ones;
  saying that something is no longer so ("I quit coffee") can delete its note without the word "forget".
- With either of these, Zhiyi keeps the last 512 characters you typed with Mixed typing in memory. After a pause of 30 seconds, if
  the advanced model is running, it turns them into notes on this Mac; with a plugin chosen, the plugin gets them. Then they are dropped. It does not look at ordinary typing,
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

**The voice sample**: "Type only what I say" needs a sample of about 10 seconds. It is recorded only when you click "Record" in
Settings > Voice input, and by the input method. Recording stops when you click "Done" or "Cancel", after 15 seconds, or when you
leave the page or close the window.

- The sample is a sound file, `<data folder>/local/own-voice-sample.wav`, by default in
  `~/Library/Application Support/ZhiyiIME/local/`, **not encrypted**. Zhiyi uses it only to find your voice, on this Mac. It is
  never uploaded or written to a log, and nothing derived from it is saved.
- Once recorded, **the recording is in every backup you export, not encrypted either**; see [Backups](#backups-not-part-of-this-program).
- Zhiyi does not hand it to plugins or AI apps. But plugins and other programs run under your account and can read your files
  themselves, this one included.
- If you keep Zhiyi's data in a folder that is synchronized, such as a cloud drive, the sample is synchronized with it.
- "Delete" in the same place deletes the file at once; the copy in a backup you exported stays there. Removing the speaker model
  does not delete it; the uninstall script with `--purge` does.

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

- "Download", "Update" and "Check" for language packs, the translation model, the voice models, the speaker model and the advanced model, and
  turning on a feature of the advanced model that uses the built-in model before its files are downloaded (the main switch
  downloads nothing), ask GitHub and ModelScope at
  once and download from the one that answered first; on a broken, missing or slow download the other takes over. Both see what
  is listed above. There is no setting for the source, and nothing guesses where you are.
- "Check now" fetches the version information and "Update now" the installer, both from GitHub only.

Every file is used only after its signature, size and SHA-256 are verified, so the mirror cannot forge anything. For a list only
the signature is checked, not its age: when a source that is behind answers first, you may not see an update for a while, or
download a slightly older version.

Links such as "Offline packages" open in the browser; "Import from file…" only reads a file on this Mac.

## Backups (not part of this program)

"Export…" in Settings > Dictionary writes settings, dictionaries, learning data, quick phrases, word lists, imported schemes and
code tables, the skins you installed, the Profile statistics, the record of AI changes and your notes into one file and, if you
recorded a voice sample, **that recording of your voice**. So it **holds words you typed**, and the word alternatives and phrases in it may hold phone numbers or addresses. It is not encrypted: keep it safe. To share only the ordinary words of "My words", export them as text on the Word lists page. It is written only where you choose and is not uploaded.
Model plugins and the data they saved are not in it, because they may hold keys: import and confirm them again on a new computer.

The four switches of the Privacy page (the two of the improvement program, the Profile statistics and the diagnostic log) and "Use
plugins in password fields and private browsing too" are not in it: importing a backup does not change the choices of this Mac, not
with a backup of an older version either. A new computer has the defaults: the statistics on, the others off. The settings of the
Playground page and the switches of "Let AI change settings" are in it, with the choice for "Automatic notes": after an import
they are as on the computer the backup came from, so turn off what you do not want. While the advanced model is not downloaded on
this Mac, the functions that use it do nothing; once it is, they work as set.

A voice sample this Mac already has is not replaced by an import.

## Diagnostic log (off by default; not part of this program)

"Diagnostic log" in Settings > Privacy (setting `diagnostics.trace_mode`) helps to track down slow typing. The improvement program
never turns it on, and an AI cannot switch it through MCP.

While it is on, `<data folder>/logs/server-trace.jsonl` is written: lookups that were slow or did not finish and a few samples,
with **the typed code** (for example `nihao`), the time of each step and the number of candidates, and why an answer of the
advanced model was not used (the reason and the time only). Committed text, candidates, the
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

**Never included**: input records (`input-*.jsonl`), the diagnostic log, the settings file, the notes of the advanced model, the voice sample, quick phrases, word lists and added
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
| Input state of each application | "Clear saved app states" on the Languages & input page |
| Notes | one by one, or "Clear all…", in Playground > Advanced model > Memory |
| Voice sample | "Delete" under "Type only what I say" on the Voice input page |
| Everything | Uninstalling keeps the data by default; to delete it see [Uninstalling](macos/README.en.md#uninstalling). With the uninstall script, `--purge` deletes all of Zhiyi's data, moved data too; files of your own in the data folder stay and are listed |
