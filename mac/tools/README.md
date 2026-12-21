<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# Tools for trying keys by hand

Two ways to type exact keys into the input method and read what happens. Both use the key syntax
of the header of `mac/ime/App/HeadlessTyping.swift`: printable ASCII is typed as on a US keyboard,
other keys in braces (`{space}`, `{enter}`, `{bs}`, `{kp/}` the keypad slash, `{select:2}`,
`{menu:shuangpin}` ...).

## zhiyi-try

Runs the real engine and the real InputAdapter of a built app (`--headless-typing`) with a fake
text field, and prints the field and the candidate window after each case. No window server
session, no installed input source and no screen control are needed, and a key is exactly the key
written: `/` is the main-keyboard slash, `{kp/}` the keypad one.

    mac/tools/zhiyi-try 'vhgc/' 'nihao'
    echo 'vhgc/' | mac/tools/zhiyi-try
    mac/tools/zhiyi-try --method shuangpin --set methods.zh_hans.shuangpin.aux_direct=true 'vhgc/'
    mac/tools/zhiyi-try --app build-mac/package/stage/ZhiyiDev.app --model off --json 'ni'

Output, one block per case:

    vhgc/   preedit: vhgc/   page 1/19
      1. 张  2. 鞝  3. 长  4. 章  5. 掌

then, when there is something to show, the committed text, the keys the input method passed on to
the application, the indicator texts and an error.

- `--app PATH.app`: the app to run; default the installed `/Library/Input Methods/ZhiyiIME.app`.
- `--settings mine|default|FILE`: `mine` is a copy of the user's
  `~/Library/Application Support/ZhiyiIME/default.json` (the default when it exists), `default` no
  settings file, `FILE` a copy of a file. The user's data folder is never written.
- `--set PATH=VALUE` (repeatable): `engine.input_style=shuangpin`; VALUE is JSON when it parses,
  else a string; missing objects are made.
- `--method NAME`: `{menu:NAME}` before every case. Every case starts in full pinyin whatever the
  settings say, so this (or `{menu:NAME}` in the case) is how to type Shuangpin or Wubi.
- `--model off`: the ranking model off (laya.rank, laya.compose, laya.next_words false), for results
  that do not depend on it. With the model on and an app that has it, each process first types a
  few lines that commit nothing (about 1 s, not printed), so that the model, which loads in the
  background on first use, is there for the first case; without them the first cases kept the
  order without the model.
- `--json`: the app's JSON line of each case as it is (fields in the header of HeadlessTyping.swift).
- Cases come from the arguments, or from standard input one per line (there empty lines and lines
  starting with `#` are skipped). An argument cannot be empty or start with `#`, which the app
  would skip: write `{shift+3}` or put a key before it.
- `--fresh`: each case in its own process. Without it all cases run in one process, and what the
  engine learns from a commit in one case carries over to the next ones.

Each run works in a new temporary folder (HOME, TMPDIR and ZHIYI_HOME of the app) that is removed
at the end. `mac/tools/zhiyi-try-selftest.sh` checks the options and the output against a stand-in
app (no build needed); `mac/release/ci_tests.sh scripts` runs it.

## zhiyi-livekeys

`zhiyi-livekeys` posts real macOS key events, by virtual key code, with the same key syntax, so
the installed input method gets exactly what a keyboard sends (the main keyboard's / is key 44,
the keypad's is key 75). It is for testing the installed input method in a real application, where
the headless run cannot go (the real candidate window, the real text field of an application).
It is source code in `mac/tools/livekeys/`; build it first:

    mac/tools/livekeys/build.sh            # prints build-mac/tools/zhiyi-livekeys
    build-mac/tools/zhiyi-livekeys --app com.apple.TextEdit --read 'vhgc/'
    build-mac/tools/zhiyi-livekeys --dry-run '{kp/}{ctrl+space}'

- `--app BUNDLE_ID` brings that running application to the front and types into it. A live run
  needs `--app` or `--front` (types into whatever is in front): there is no default target, so the
  keys never land in the terminal that started the tool, where text and `{enter}` would run as a
  shell command. It also refuses (exit 4) when the application in front is the terminal or app it
  runs in, or a terminal, an editor with a terminal, or the Claude app.
- `--read` prints a JSON line about the focused text field (value, selection, marked text);
  `--shot FILE` takes a picture around the caret, with the candidate window. Both work without
  keys, to read back after typing by hand.
- `--dry-run` prints the events and posts nothing (no permission needed).
- Several arguments or input lines are typed one after the other as one script; end a line with
  `{esc}` or `{enter}` to start over.
- Every `{hold:K}` needs its `{release:K}`; a modifier the tool pressed is released again on
  Ctrl-C, SIGTERM or an error.

- The events go to the process of the target application, which works when the program that
  runs the tool may control only chosen apps (macOS's "System & App Protection Override" with
  that app picked); `--hid` posts them to the system's HID event tap instead, which needs control
  of the whole Mac.

Exit status: 0 done, 1 `--read` or `--shot` failed, 2 usage or key script error, 3 no
Accessibility permission, 4 the application is not running, not in front or not allowed. Posting
key events needs the Accessibility permission for the program that runs it (the terminal, for
example); the tool never asks for it. The full syntax is in the header of
`mac/tools/livekeys/main.swift`. `mac/tools/livekeys/selftest.sh` builds it into a temporary folder
and checks the events with `--dry-run`; `mac/release/ci_tests.sh scripts` runs it.
