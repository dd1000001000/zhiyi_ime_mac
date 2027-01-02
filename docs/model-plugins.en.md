# Model plugins

**English** | [中文](model-plugins.md)

A plugin is a **separate program** started by the Zhiyi input method; it can take the place of the model that
comes with Zhiyi. It can do the following and declares which:

| Capability | What it does |
|---|---|
| `rank` (word choice) | orders candidate words and English word completions |
| `compose` (sentences) | scores the whole sentences for long pinyin, or writes them |
| `next` (next words) | suggests what you may type after a committed word |
| `translate` (translation) | gives the glosses the language packs lack in learning mode, or all of them with "Translate everything with the model" on |
| `voice` (voice) | recognizes the recording of voice input |
| `convert` (mixed typing) | writes a whole line of pinyin and English as text |
| `correct` (correct text) | sets a piece of text right |
| `remember` (automatic notes) | finds what is worth noting in what was typed |

The last three belong to Settings > Playground > Advanced model and need Zhiyi 1.9.4 or newer. Advanced word choice and
advanced next words there use `rank` and `next` too.

It exchanges JSON-RPC 2.0 messages with the input method over standard input and output, so any language will
do. No plugin is used by default. The protocol is version 0 and may change incompatibly. The protocol and
`plugin.json` are those of the Windows version; one package can serve both systems (see `command_macos`).

SDK, examples and a checking tool: <https://github.com/dd1000001000/zhiyi_ime_SDKs>. The protocol of `translate`
and `voice` is in section 7 of the SDK's `protocol.en.md`. For a chat service such as DeepSeek or Ollama, start from
[`plugins/examples/openai-compatible`](https://github.com/dd1000001000/zhiyi_ime_SDKs/tree/main/plugins/examples/openai-compatible) there.

> **Read this first.** A plugin receives the code, pinyin and candidates typed with it and the text around the
> caret; one for the advanced model may also receive your notes, and a voice plugin receives the microphone recording (see [privacy](privacy.en.md)). It runs with your
> account's rights and is **not sandboxed**: it may use the network and read and write files. Zhiyi does not
> review third-party plugins and cannot promise anything for them. Read [Confirming](#confirming) and
> [Security limits](#security-limits) first.

## Using plugins

Plugins are imported and chosen on Settings > Models; changes apply at once. Those for the advanced model are chosen in
Settings > Playground > Advanced model, see [The features of the advanced model](#the-features-of-the-advanced-model).

1. **Import**: click "Import…" and choose the plugin's .zip file (with `plugin.json` at the top level of the zip).
   Importing only checks and copies files; nothing is run. You can also put a folder into the plugins folder
   yourself ("Open plugins folder") and click "Reload".
2. **Choose**: under "Which model to use" pick the plugin for an item (only plugins that declare it are listed). The
   first time, the input method shows a [confirmation window](#confirming). For voice you confirm once more
   ("Confirm voice"), agreeing that it gets the recording.
3. **Update**: import a .zip of the same name again and choose "Replace (update)". The old folder goes to the
   Trash, and what used the plugin keeps using it; you are asked to confirm again when files changed. "Save under a
   new name" keeps both.
4. **Delete**: select it and click "Delete". What used it goes back to "Zhiyi built-in" (translation and voice to
   a downloaded built-in model, or off when there is none), the plugin stops, and its folder and data folder go to
   the Trash.
5. **Look**: "Details" shows the command, the working folder, the number and size of the files, the code signature
   and whether it is confirmed. "Open plugin data folder" holds its log `plugin.log` and what it saved.

### Word choice, sentences, next words

The three are independent: each uses "Zhiyi built-in" or one plugin, in any combination. "Zhiyi built-in" is
installed with the input method, starts no other program, needs no confirmation and cannot be deleted or renamed.

While the chosen plugin is **not on this computer** (for example after restoring settings from a backup), the built-in model is
used and Settings says so; once the plugin is imported and confirmed again, it serves again. This holds for every row.

**What has a plugin is left entirely to the plugin.** When it is there but gives no answer (not confirmed, crashed, timed out,
empty or an error) the built-in model is not used instead: words and sentences keep the default order (dictionary
and frequency), and no next words are shown. With plugins for all three the built-in model normally does not run.
**Word choice and sentences for Jyutping never use a plugin**: the built-in model orders them even when one is chosen.

The switches for word choice, sentences and next words on the General page hold for plugins too: with one off, its
plugin is not called.

A row with a plugin has "Context": how many characters before the caret go to the plugin at most, picked from none, 32, 64,
128, 256, 512 and 1024. The defaults are 128 for word choice, 128 for sentences, 256 for next words and 32 for translation.
With 64 or more, and enough text there, the plugin gets three quarters to all of that number, for the reason given under
[initialize](#initialize). A number in the config file that is not one of these goes down to the nearest one; 1–31 becomes 0.
The built-in models always use the default numbers, which cannot be changed; voice has no context.

### Translation and voice

These rows only choose the model: a downloaded built-in one, or a plugin that declares `translate` / `voice`. The
switches and the downloads are on the Learning page and the Voice input page.

- While the feature is off, the chosen plugin is not started and receives nothing.
- "Fix" switches to a downloaded built-in model, or turns the feature off when there is none; it never switches to
  another plugin.
- **With "Type only what I say" on** (Voice input page, off by default), a voice plugin gets the sound only after you have
  finished, with other voices muted. This goes for `"stream"` plugins too, so they show no text while you speak. Without the
  speaker model or a voice sample it is as if the switch were off. If the muting fails, the plugin gets the whole recording at the end.
- A recognition language the voice plugin lacks becomes "automatic"; when it lacks that too, the voice bar says the
  plugin does not support the language. More in [voice input](voice-input.md#语音插件) (in Chinese).
- Which languages a translation plugin can translate into is declared by the plugin.

### The features of the advanced model

In Settings > Playground > Advanced model, Mixed typing, Correct text, Advanced word choice and Advanced next words each have a
"Model" row; that of Automatic notes is on the Memory page. It is there only when a plugin that declares the capability is installed.

- Choosing and confirming a plugin turns the feature on. A feature with a plugin does not need the built-in advanced model
  downloaded, nor that this Mac can run it.
- **Advanced word choice and next words come on top.** They count half, the model of that row on the Models page the other half.
  So there is no need to choose one plugin in both places; if you do, it is asked only once and the advanced one has no effect.
- When the plugin gives no answer, mixed typing keeps the sentence Zhiyi composed itself, and nothing is corrected or noted. The
  built-in advanced model is not used instead.
- Mixed typing, Advanced word choice and Advanced next words have their own "Context", 512, 256 and 512 by default. Correct text has a
  fixed number and Automatic notes no context, see [privacy](privacy.en.md#model-plugins-off-by-default-not-part-of-this-program).
- Only here does `rank` or `next` get the text after the caret. A plugin confirmed before 1.9.4 gets it only once it is confirmed again.

### When a plugin has a problem

Typing goes on, and the candidate window shows a line "⚠ plugin name: reason". For Correct text it is in that window, for voice
on the voice bar, for Automatic notes in Settings only. It goes with the next proper answer.

| Reason | What to do |
|---|---|
| wrong key | enter the key as the plugin's instructions say |
| can't connect | check the network, or whether the local service (Ollama, say) is running |
| no such model | set another model name in the plugin's configuration |
| quota used up | look at your quota with the provider, or try again later |
| timed out | the service is too slow: use a faster model |
| plugin not running | see its state on the Models page and click "Reload" |
| error | read the plugin's log `plugin.log` |

### Folders

Plugins are in `~/Library/Application Support/ZhiyiIME/plugins/<id>/`, their data folders in
`~/Library/Application Support/ZhiyiIME/local/plugin-data/<id>/` (after changing the data location, both in the
`ZhiyiIME` folder there). `<id>` comes from the zip file's name: lower-case letters, digits, `.`, `_` and `-`,
starting with a letter or digit, 64 characters at most. `__pycache__` folders, `.DS_Store` and `._*` files are not
installed.

## Confirming

The confirmation window is shown by **the input method itself**, not by Settings: allowing lets the input method give
what you type (and, for a voice plugin, the microphone recording) to this program. The window lists the command that
will run, the working folder, the environment variables, the number and size of the files in the plugin's folder, what
the plugin will receive, and the code signature of the program that is started. "Don't Allow" is the default: Return,
Escape and closing the window all mean no, and so does no answer within 10 minutes. After "Allow" the input method
checks again; if what you were shown has changed meanwhile, the yes does not count.

The signature line describes **only the program file that is started** (with an interpreter running a script it speaks
about the interpreter, not the script). A signer's name is shown only for a certificate Apple issued; otherwise the line
says that who signed it cannot be told, or that there is no signer identity (ad-hoc), no signature, or an invalid one.

The confirmation is kept on this computer in `~/Library/Application Support/ZhiyiIME/local/plugin_consent.json`, not in backups, and
holds on this computer only. The backup exported on the Dictionary page has neither the plugins nor their data, because they
may hold keys. On another computer import the same plugin again and click "Reload" to confirm it: what had it chosen uses it
again. **It covers the whole plugin package**: any file in the plugin's folder added,
removed, renamed or changed (scripts, programs, models, `plugin.json`), or another program path, needs a new
confirmation (asked automatically on an update; after editing files by hand click "Reload"). This holds alike
for imported plugins and folders you put there yourself. Folders named `__pycache__`, `.DS_Store` and `._*` files
are left out. The plugin's folder may not hold symbolic links: with one the plugin
shows as unusable and cannot be confirmed. Zhiyi reads the whole folder before each start of the plugin (a
big model makes the start take a little longer; a plugin never confirmed is not read but shown as needing
confirmation), not while it runs: a folder changed while the plugin runs
keeps it running, and the next reload or IME restart asks for the confirmation again.

When the confirmation stops holding while the plugin runs (the consent file changed, or the confirmed program is gone,
say), it keeps running until the next reload ("Reload", a change of the plugin settings, the input method restarting),
and the Models page says so; after that it is not started until confirmed again.

## Security limits

- **No sandbox.** A plugin runs as your account: it can read and write what you can and use the network. What Zhiyi
  does is keep the plugin from inheriting the input method's privacy permissions (the microphone, for one) and end it
  when the input method ends.
- **A confirmation does not stop a hostile program of the same account.** Any program running as you (an already running
  plugin included) can rewrite the consent file, or change settings through the input method's control interface.
  Preventing that needs signing with an Apple developer team, which the project does not have.
- When a plugin crashes or exits on its own, a child process it started that has left its process group may keep running.
- `__pycache__`, `.DS_Store` and `._*` that you copy into a plugin's folder by hand are not covered by the confirmation,
  but the plugin can read them.
- Deleting or replacing a plugin that has not ended within 5 seconds fails and leaves everything as it was; try again.

## When plugins cannot run

- Only a build signed with the hardened runtime, as the released application is, and carrying the guard program
  `zhiyi-plugin-guard` runs plugins; nor do they run where the system cannot separate a plugin's permissions from the
  input method's. The Models page says which.
- The program started must be a Mach-O program: a script with `#!` cannot be started directly (name the interpreter as
  the first item of the command). A program marked as downloaded that Apple has not notarized is not started, and Zhiyi
  does not remove the mark. Zhiyi's own programs cannot be started as plugins.
- `env` may not set variables beginning with `DYLD_`.

## plugin.json

```json
{
  "protocol": 0,
  "name": "My model",
  "version": "0.1.0",
  "description": "optional",
  "command": ["python", "main.py"],
  "command_macos": ["python3", "main.py"],
  "capabilities": ["next", "rank", "compose"],
  "generate": false,
  "env": {"MY_MODEL": "model.gguf"}
}
```

| Field | Meaning |
|---|---|
| `protocol` | required, the integer 0 |
| `name`, `version` | required strings (256 and 64 bytes at most) |
| `description` | optional (2048 bytes at most) |
| `command` | required array of strings (64 at most); the first is a program or an interpreter |
| `command_macos` | optional, written like `command`; replaces it on macOS, so one package can serve both systems |
| `capabilities` | required: one or more of `"next"`, `"rank"`, `"compose"`, `"convert"`, `"correct"`, `"remember"`, `"translate"` (glosses) and `"voice"` (speech recognition; it needs `"voice": {"mode": "final"}` or `"stream"` too). `"final"` recognizes the whole recording when you stop, `"stream"` while you speak. An unknown name is skipped; 1.9.3 and older refuse the whole plugin for it, so one with `convert`, `correct` or `remember` needs 1.9.4 |
| `cloud` | optional boolean, default `false`. `true`: the plugin sends what it receives over the network, and the confirmation window says so (from 1.9.4) |
| `generate` | optional boolean, default `false`. `true`: I write whole sentences for composition (`sentences` in my answer): ask me even when the composer made only one sentence |
| `combine` | retired, new plugins do not write it. `"replace"` and `"add"` are accepted and have no effect |
| `env` | optional environment variables to add or override |

The file is UTF-8, 64 KB at most.

`command[0]` (on macOS the first item of `command_macos` when there is one) is resolved to an absolute path when you confirm:

- starting with `/` it is an absolute path;
- a relative path with a `/` starts at the plugin's folder;
- a bare name (such as `python3`) is looked for only in these folders, in this order: `/usr/bin`, `/bin`, `/usr/sbin`,
  `/sbin`, `/opt/homebrew/bin`, `/usr/local/bin` (not the plugin's folder, and not the `PATH` of your terminal).
  Without the Xcode command line tools `/usr/bin/python3` is skipped.

A plugin whose command line and environment are too long to be shown whole in the confirmation window (over 2000
characters) cannot be used; its `plugin.json` is refused when it is read ("too long to show whole").

## How it runs

- The working folder is the plugin's folder. The environment is **not** the input method's: it holds `HOME`, `USER`,
  `LOGNAME`, `SHELL`, `TMPDIR`, the locale variables and the fixed `PATH` (the folders above), plus `PYTHONUTF8=1`,
  `PYTHONUNBUFFERED=1`, `PYTHONPYCACHEPREFIX=<data folder>/pycache` and `env`.
- **A plugin must not write into its own folder** (caches, logs, downloaded models, user data): any write
  there needs a new confirmation. Write into the plugin's data folder
  `~/Library/Application Support/ZhiyiIME/local/plugin-data/<id>/` instead (`data_dir` in `initialize`, made by Zhiyi).
- The plugin and its child processes end when the input method does (for the exception see "Security limits").
- Started when first needed, stopped after 10 minutes without requests.
- **Standard output carries protocol messages only.** Log to standard error (kept as `plugin.log` in
  that data folder, about 1 MB at most).
- To stop it the input method sends `shutdown` and closes standard input; after about 2 seconds it is
  ended.
- `initialize` must be answered within 120 seconds of the start. A request waiting 60 seconds without
  any answer counts as hung and the process is ended. A `convert`, `correct` or `remember`
  not answered within 30 seconds is cancelled, and three in a row restart the plugin. Word choice, sentences and next
  words have no other time limit: a slow answer only shows later.
- After a crash, a hang or an over-long line it is restarted after a pause (1, then 5 seconds); three
  failures within 10 minutes turn it off until "Reload".

## Protocol 0

One UTF-8 JSON object per line, ended by `\n` (`\r\n` accepted), 1 MB per line at most, 64 levels of
nesting at most. Notifications from the plugin are ignored. An answer that is not valid UTF-8 (an invalid byte or a lone surrogate) fails at once and is not a crash; the same request is sent again at most twice, then given up, and the status names the cause (except the `initialize` answer: not sent again, a failed start). `NaN`, `Infinity` and a number outside
double range (`1e999`) count as `null` (that one score has no opinion). At
most one request per capability is with the plugin at a time; answers with a stale `id` are ignored.

### initialize

```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocol":0,"client":{"name":"zhiyi","version":"1.9.4"},"capabilities":["rank"],"data_dir":"/Users/me/Library/Application Support/ZhiyiIME/local/plugin-data/my-model"}}
{"jsonrpc":"2.0","id":1,"result":{"protocol":0}}
```

`capabilities` is what the user lets this plugin do (offered by the manifest and chosen in Settings).
`data_dir` is a folder the plugin may write in. An `error`, a `protocol`
other than 0, or an answer that is not valid UTF-8 is a failed start.
Ignore members you do not know.

`features` lists the further messages in use. It is there only when the plugin is chosen for translation, voice, mixed typing,
correcting text or automatic notes:

| Name | Sent with | Meaning |
|---|---|---|
| `cancel` | any of `translate`, `voice`, `convert`, `correct`, `remember` | Zhiyi sends a `cancel` notification for a request it no longer needs, see [below](#convert-correct-remember-the-advanced-model) |
| `voice.progress` | `translate` or `voice` | while a recording is recognized, the plugin may send `voice.progress` notifications to say it is still at work |

A recording given to a voice plugin is at most as long as the smaller of `voice.max_seconds` (120 seconds by default; it was 60) and
the manifest's `max_seconds`.

When `context` is full in the methods below, its first quarter goes at once, and then its start stays until it is full again
(not with a number below 64). So write a prompt as fixed instructions, then `context`, then the rest: only then is a
service's prefix cache of use. See 4.7 of the SDK's `protocol.en.md`.

### next (next words)

Called after a word is committed.

```json
{"jsonrpc":"2.0","id":2,"method":"next","params":{"lang":"en","context":"Thank you for ","count":5}}
{"jsonrpc":"2.0","id":2,"result":{"words":[{"text":"your","p":0.31},{"text":"the"}]}}
```

- `lang` is `"zh"` or `"en"`; `context` is the text before the caret (line breaks are `\n`). It may have
  several lines: continue only the end of the last one. It is no longer than the number the user picked (`context.next`, 256 by default);
  `count` is how many words at most (1–10: the candidates per page for next words, 10 for advanced next words).
- For advanced next words there is also `after`: the text behind the caret, 16 characters by default, `""` when there is none; it is absent
  when the user has not confirmed that it is sent. Give a `p` with every word. The list waits 0.2 seconds; a later answer is filled in
  if that page has not been touched.
- `words` are best first. Each is an object `{"text":…,"p":…}`: `p` is the probability (0 to 1), optional, left out when unknown (a plain
  string is still accepted for compatibility, but a new plugin should use objects only); with a `p` under
  `laya.next_min_probability` a word is dropped. Words over 32 UTF-16 units, with control characters
  (C1 included) or bidirectional controls, blank (nothing but spaces and invisible characters such as U+00A0,
  U+200B, U+FEFF) or repeated are dropped; a list with nothing left counts as empty.
- With a next-words plugin chosen, **all** words come from it; there are no built-in next words. An empty list, a `null` or malformed
  `result`, an error, a timeout or a plugin that is not up yet all mean no next words this time: the built-in model is **not** used instead.
  Next words wait for the plugin's answer and none are shown meanwhile, so answer quickly.
- Not called while "Show next words" is off on the General page. For Traditional Chinese `lang` is `"zh"` too.

### rank (word choice)

The **words** on the first page of candidates of pinyin (full, shuangpin, zhuyin) and shape tables (Wubi, Cangjie, Array,
imported ones), and the word completions of English typing (`scheme` `"english"`, below). Not called for Jyutping, nor for the
temporary pinyin of a table; not called
with fewer than two words to compare, nor when the first candidate covering the whole code is a
composed sentence (that is `compose`'s job). Word choice only **reorders** dictionary words; it never makes new ones.

```json
{"jsonrpc":"2.0","id":3,"method":"rank","params":{"scheme":"pinyin","input":"gongshi","pinyin":"gong'shi","context":"这道题要用",
  "candidates":[{"text":"公司","kind":"word"},{"text":"公式","kind":"word"},{"text":"攻势","kind":"word"}]}}
{"jsonrpc":"2.0","id":3,"result":{"scores":[-3.1,-0.2,null]}}
```

- `scheme` is `"pinyin"` (full, shuangpin, zhuyin), `"wubi"` (every shape table) or `"english"`. In the tables of Simplified Chinese only a word whose code is exactly `input` can go first (any word when none has it); with a single such word, or a word on the page the user picked before, the plugin is not called. `input` is the typed code (the typed letters for `english`); `pinyin` is the full pinyin of the
  first candidate covering the whole code (syllables separated by `'`; empty for tables; absent for `english`).
- `context` has at most the number of characters the user picked under "Context" of the Word choice row (`context.rank`, 128 by default;
  for `compose` the Sentences row's `context.compose`); unlike for next words, its line breaks may be `\r\n` or `\r`.
- `candidates` are those covering the whole code (up to two pages by default), without pinned words, in the **default order** (dictionary /
  frequency), not an order made by the built-in model;
  `kind` is `"word"` (a dictionary word; tolerate other values, for later versions).
- `scores` has one entry per candidate, higher is better (logits or ln p); `null` means no opinion on
  that candidate. A `null` `result`, or a wrong length or type, means no opinion at all. **Only a
  candidate with a score can go first**; to keep the default order answer `"result": null`.
- The scored candidate with the highest score goes first (with General > "Put the pick" set to Second, it goes second when it is not the default first candidate, which stays first; `laya.promote_position`).
- Only the winner moves; the others keep their order, and ties keep the order they had. When the pinyin of some
  candidates matches the input in full, only those can win in these cases: "Only fully typed words go first" is on (General page), Traditional
  Chinese is typed, or only two keys of shuangpin are typed.
- The default order is shown at once and refreshed when the plugin answers. If you typed on, paged
  or moved the highlight meanwhile, the answer is not used; Space always commits the first candidate
  that is shown. Without an answer the default order stays; the built-in model's order is not put in its place.
- The same input, context and candidates are answered from a cache without asking again. `null` is kept too, so a passing problem,
  such as a service that cannot be reached, must be an error.
- Score at least two words. For advanced word choice the scores are averaged with another model's, and a single one says nothing. To pick just
  one, answer `[-5, 0, -5]`.
- For advanced word choice the request also has `after`: the text behind the caret, 16 characters by default, `""` when there is none.
  `context` is then at most the "Context" of advanced word choice (256 by default).

#### English word completion (`scheme` `"english"`)

With a word-choice plugin chosen, the word completions of the letters typed in English word mode are ordered by that plugin too, with the
same `rank` method (the manifest needs nothing extra for it):

```json
{"jsonrpc":"2.0","id":5,"method":"rank","params":{"scheme":"english","input":"th","context":"Thank you for ","candidates":[{"text":"the","kind":"word"},{"text":"this","kind":"word"},{"text":"that","kind":"word"}]}}
{"jsonrpc":"2.0","id":5,"result":{"scores":[-0.4,-2.9,null]}}
```

- **There is no `pinyin` member**; `input` is the typed letters, `candidates` the words Zhiyi lists for them (at least 2, in word-frequency
  order, all `kind` `"word"`).
- The answer is one score per candidate, on the scale of word choice. **The ordering differs:** every candidate with a score is put in
  front, stably sorted by score (best first); candidates without a score (`null`) keep their relative order behind them. No score at all (or
  `result: null`) is no opinion: the words stay in frequency order.
- A scheme your model does not handle (it only knows Chinese, say) must be **abstained** on: answer `{"result": null}` or `null` for every
  entry. Do not answer with an error, and never with `-32601` (that turns off all of word choice).
- With a word-choice plugin chosen, English completion **never falls back to the built-in model**: when the plugin cannot answer (not
  confirmed, crashed, timed out, abstained, a private box) the words stay in frequency order.
- Nothing is sent from private or password boxes; the same (settings, letters, context, candidates) is answered from a cache.

### compose (sentence composition)

For **pinyin** input only (full, shuangpin, zhuyin; not Jyutping): when a long run of pinyin is typed and the first candidate covering the whole code is a sentence built by the
default composer (not a dictionary word), the pinyin has to become whole sentences. With a compose plugin chosen, **the plugin does that** and the built-in model does not take
part. It can **choose** (score the few whole sentences the default composer builds) or **write** (write sentences itself; Zhiyi checks
that they read as the typed pinyin before showing them), and may do both.

```json
{"jsonrpc":"2.0","id":4,"method":"compose","params":{"scheme":"pinyin","input":"jintiantianqihenhao","pinyin":"jin'tian'tian'qi'hen'hao","context":"周末出门前看了看窗外，",
  "candidates":[{"text":"今天天气很好","kind":"sentence"},{"text":"今天天气很号","kind":"sentence"},{"text":"金天天气很好","kind":"sentence"}]}}
{"jsonrpc":"2.0","id":4,"result":{"scores":[-12.4,-31.0,null],"sentences":[{"text":"今天天气很好啊","score":-9.8},{"text":"今天天气真好","score":-10.2}]}}
```

- When it is called: on the first pinyin page, when the first candidate covering the whole code is a
  composed sentence and there are at least 2 such sentences; a plugin whose manifest says `"generate": true` is asked with just one too.
  Not when the composer made no sentence, nor for shape tables, English or U / V mode, nor when that first candidate is a word, so on one page
  either word choice or composition is asked, never both.
- `candidates` are the **hints**: 1 to 16 whole sentences of the default composer (no model, frequency based; 2 to 16 for a plugin
  without `generate`), each at most 256 UTF-16 units; `input` is at most 128 bytes. Beyond that nothing is sent. The other fields are as
  for `rank`.
- `scores` (optional): one per hint, the rules of `rank` (higher is better, `null` is no opinion; a wrong length makes this member ignored).
- `sentences` (optional): sentences the plugin wrote, `[{"text":…,"score":…}]`, 16 read at most, 1 to 64 characters each. **Zhiyi checks that each
  one reads as the typed pinyin** (every character must be one of the readings the dictionary gives it for its syllable;
  the last unfinished syllable may be completed; fuzzy pinyin counts when on; `huar` may be written 花儿) and
  drops what does not, without showing it or reporting an error. Repeats of a hint or of another candidate are merged or dropped; at most
  `16 - number of hints` are added to the page. Once the hints and your sentences are ordered by score, **up to three sentences per reading stay
  in front**, up to five in total (`engine.shown_sentences` changes the total). Learned and pinned entries keep their places. The rest move to the end of the list. Give the best answer the highest score and list it first.
- `scores` and `sentences` share one scale: the sum of the characters' log-probabilities (not length-normalised). With nothing usable in
  either, there is no opinion.
- The hints and the written sentences are put in the order of their scores, highest first, and the first is marked as recommended; hints
  without a score come after the scored ones (so with `sentences` only and no scores for the hints, your sentences go in front of all of them). Words and pinned candidates (custom phrases, date, English, emoji) do not move. Timing and
  the cache are as for `rank`: the default order is shown first and refreshed when the plugin answers; Space always commits the first
  candidate that is shown.
- Without an answer the sentences stay in the default composer's order; the built-in model's composition is not put in its place.

### convert, correct, remember (the advanced model)

These need Zhiyi 1.9.4 or newer.

**convert (mixed typing)** writes a whole line of pinyin and English as text:

```json
{"jsonrpc":"2.0","id":5,"method":"convert","params":{"scheme":"pinyin","script":"hans","input":"wo jin tian  yao qu  Starbucks  kai hui","context":"下午好，","after":""}}
{"jsonrpc":"2.0","id":5,"result":{"text":"我今天要去 Starbucks 开会"}}
```

- `scheme` is `"pinyin"`, `"jyutping"` or `"english"` (nothing Chinese in the line: copy it, do not add, drop or change words); `script`
  is `"hans"` (write Simplified) or `"hant"` (Traditional).
- In `input` one space separates syllables, two are a space the user typed; a typed tone is a digit behind its syllable; `v` is `ü`;
  English, numbers and symbols stand as typed. 1024 characters at most.
- `context` is the text before the caret, at most the number the user picked (512 by default); `after` has at most 128 characters behind it.
  `words` (the user's own) and `notes` are absent when there are none. All of these are for reference only: do not write them again.
- The answer is one line of 1024 characters at most. With characters too many or too few, or a number lost, it is not used, and the
  sentence Zhiyi composed itself stays.

**correct** sets a piece of text right:

```json
{"jsonrpc":"2.0","id":6,"method":"correct","params":{"script":"hans","text":"我门明天在开会讨论一下。","context":"大家好。","after":"谢谢。"}}
{"jsonrpc":"2.0","id":6,"result":{"text":"我们明天再开会讨论一下。"}}
```

- `text` has at most 1024 characters, `context` and `after` 128 and 64; `words` and `notes` are as above.
- The answer is the whole piece set right, 2048 characters at most, line breaks allowed; `null` when nothing needs changing. How much to
  change is up to the plugin: the user looks at it before the text is replaced.

**remember (automatic notes)** finds what is worth noting in what was typed lately:

```json
{"jsonrpc":"2.0","id":7,"method":"remember","params":{"text":"以后不打羽毛球了，改打网球","notes":[{"id":1,"text":"喜欢打羽毛球"},{"id":2,"text":"我叫小明","locked":true}]}}
{"jsonrpc":"2.0","id":7,"result":{"edits":[{"op":"change","id":1,"text":"喜欢打网球"}]}}
```

- `op` is `"add"`, `"change"` or `"delete"`; 16 are read at most. A note has 4 to 256 characters and no line breaks; a `locked` one may
  not be touched. `null` when there is nothing to note.
- Zhiyi checks each edit and drops the unsuitable ones. Copy what was typed; use `change` only when it mentions the old note, else `add`, and `delete` only when it asks to forget or delete that note.

All three are due after 30 seconds (`playground.uni.own_model.timeout_ms`). Then, or when the answer is no longer needed, Zhiyi sends the
notification `{"jsonrpc":"2.0","method":"cancel","params":{"id":5}}`. The request must still be answered once within 10 seconds, error
`-32800` will do; otherwise the plugin is restarted.

### shutdown and errors

`{"jsonrpc":"2.0","method":"shutdown"}` is a notification, not answered. Report errors with a
JSON-RPC `error` object; `-32601` (method not found) means the capability is not offered, and it is
not asked again until "Reload". The text of an error is not recorded.

A plugin behind a remote service should use these codes; the candidate window and Settings then say what is wrong:

| Code | Reason |
|---|---|
| `-32020` | the key is missing or wrong |
| `-32021` | the service cannot be reached |
| `-32022` | the service has no such model |
| `-32023` | the quota is used up, or too many requests |

## When a plugin is not called

- in password fields and while "secure keyboard entry" is on (keys do not reach the engine, nothing is sent);
- in terminal programs (Terminal, iTerm2, kitty, WezTerm, Alacritty, Ghostty, Warp, Hyper, Tabby, Rio, Wave, Termius) and in text boxes whose program cannot be told. A terminal built into an editor is not recognised, and plugins work there as usual;
- word choice, sentences and advanced word choice for Jyutping (the built-in model stays for the first two); advanced word choice is not used for
  imported tables either, and advanced next words only for Chinese;
- while you [change one word of a sentence](settings-guide.md#只改句子里的一个词) (in Chinese);
- the temporary pinyin of a table, symbol input, U / V mode and the English candidates mixed into Chinese typing (English word completion is sent to a word-choice plugin only, see above);
- while it needs confirmation, cannot be used or is turned off after failures.

Except for Jyutping, what has a plugin **does not switch to the built-in model** in those cases: word choice and sentence composition stay in the default
order, no next words are shown, and mixed typing uses the sentence Zhiyi composed itself.

**A browser's private window is not recognised**: plugins are called there as in any other box and
receive the same. Where this page speaks of a private box, on macOS that means secure keyboard entry
only, and there the keys do not pass through Zhiyi. So with "Use plugins in password fields and private browsing too"
(General page, off by default) on, password fields and terminals on a Mac still use no plugin.

## Status

"Settings > Models" shows how the plugins are doing, from
`~/Library/Application Support/ZhiyiIME/local/plugin_status.json` (state, last error, request count, median and 95th
percentile time; also whether its consent was withdrawn while it still runs); nothing you typed is in it. When an answer
for mixed typing, correcting text or automatic notes was not used, `unused` has the count and the reason, and the page says ", N answers not
used"; `trouble` has the present problem of each item. After changing a plugin click "Reload".
