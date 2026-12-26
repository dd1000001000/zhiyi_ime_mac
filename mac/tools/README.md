<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# Tools for trying keys by hand

| Tool | Types into | Needs |
|---|---|---|
| `zhiyi-try` | the real engine and input method code of a built app, with a fake text field | nothing: no installed input method, no permission |
| `zhiyi-livekeys` | a real application, with the installed input method | the Accessibility permission |

Both take the key syntax described at the top of `mac/ime/App/HeadlessTyping.swift`: printable ASCII is typed as
on a US keyboard, other keys are in braces, such as `{space}`, `{enter}`, `{bs}`, `{kp/}` (the keypad's slash),
`{select:2}`, `{menu:shuangpin}`, `{option+left}`, `{shift+tab}`.

## zhiyi-try

    mac/tools/zhiyi-try 'vhgc/' 'nihao'
    echo 'vhgc/' | mac/tools/zhiyi-try
    mac/tools/zhiyi-try --method shuangpin --set methods.zh_hans.shuangpin.aux_direct=true 'vhgc/'
    mac/tools/zhiyi-try --app build-mac/package/stage/ZhiyiDev.app --model off --json 'ni'

It prints a block per case: the typed line, the page and its candidates, then the committed text, the keys passed
on to the application, the indicator's texts and an error, when there are any.

    vhgc/   preedit: vhgc/   page 1/19
      1. 张  2. 鞝  3. 长  4. 章  5. 掌

For 混输 it adds the line and its hint, for 改错 the changes and the keys of its window:

    mac/tools/zhiyi-try --uni mine --method mixed 'nihao{tab}{wait:mixed}'
    mac/tools/zhiyi-try --uni mine '{text:我以经到了。}{ctrl+alt+g}{wait:correct}{enter}'

`--uni mine` gives the run a copy of your downloaded 高级模型 (`--uni DIR`: of another folder) and switches 混输 and 改错 on, on Metal unless your settings name a device.
Without the model 混输 is not there and 改错 says that it is missing.

- `--app PATH.app`: the app to run; without it the installed `/Library/Input Methods/ZhiyiIME.app`.
- `--settings mine|default|FILE`: `mine` is a copy of your own settings (used when they exist), `default` no
  settings file, `FILE` a copy of a file. Your data folder is never written.
- `--set PATH=VALUE` (repeatable), for example `engine.input_style=shuangpin`. VALUE is JSON when it parses, else
  a string.
- `--method NAME`: puts `{menu:NAME}` before every case. Every case starts in full pinyin whatever the settings
  say, so this is how to type Shuangpin or Wubi.
- `--model off`: without the ranking model, for results that do not depend on it. With the model on, each process
  first types a few lines that commit nothing (about 1 s), so that the model has loaded before the first case.
- `--json`: the app's own JSON line for each case.
- `--fresh`: each case in its own process. Otherwise what the engine learns in one case carries over to the next.

Traps:

- Aux codes load in the background: start the first case that needs them with `{idle:1000}`.
- An argument cannot be empty or start with `#`: write `{shift+3}`. On standard input such lines are skipped.

Each run works in a new temporary folder that is removed at the end.

## zhiyi-livekeys

Posts real key events by virtual key code, so the installed input method gets exactly what a keyboard sends. Use it
for what the fake text field cannot show: the real candidate window and the text field of a real application.

    mac/tools/livekeys/build.sh            # prints build-mac/tools/zhiyi-livekeys
    build-mac/tools/zhiyi-livekeys --app com.apple.TextEdit --read 'vhgc/'
    build-mac/tools/zhiyi-livekeys --dry-run '{kp/}{ctrl+space}'

- `--app BUNDLE_ID` brings that running application to the front and types into it; `--front` types into whatever is
  in front. A live run needs one of them: with a default target, text and `{enter}` could run as a command in the
  terminal that started the tool. For the same reason it refuses terminals and editors with a terminal.
- `--read` prints the focused text field as JSON; `--shot FILE` takes a picture around the caret. Both also work
  without keys.
- `--dry-run` prints the events and posts nothing (no permission needed).
- `--hid` posts to the whole system instead of to the application's process.
- Several arguments or lines are typed one after the other; end one with `{esc}` or `{enter}` to start over.

Exit status: 0 done, 1 `--read` or `--shot` failed, 2 usage or key script error, 3 no Accessibility permission, 4 the
application is not running, not in front or not allowed. The permission belongs to the program that runs the tool
(the terminal, for example); the tool never asks for it. The full syntax is at the top of
`mac/tools/livekeys/main.swift`.

## Checking the tools

    mac/tools/zhiyi-try-selftest.sh        # a stand-in app; no build needed
    mac/tools/livekeys/selftest.sh         # builds it in a temporary folder, uses only --dry-run

`mac/release/ci_tests.sh scripts` runs both.
