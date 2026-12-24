<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# The differential corpus

Key sequences typed through `zhiyi-cli`, for comparing two builds of the engine: before and after a change in the engine,
a dictionary or the compiler. It is a guard against unwanted changes, not a list of right answers. The words and phrases
were written for this repository.

| File | Schema | What it types |
|---|---|---|
| `pinyin_full.txt` | full | words, phrases, sentences, ambiguous syllables, selection, invalid input, learning |
| `pinyin_initials.txt` | full | abbreviations (`nh`, `zgr`), Shift+letter, editing |
| `wubi.txt` | wubi | one to four codes, auto commit, selection, Shift+U / Shift+V |
| `shuangpin_{xiaohe,ziranma,microsoft,sogou,abc,shoudao}.txt` | the scheme | whole words as codes, and a few lone keys |
| `english.txt` | english | words, capitals, punctuation and digits |
| `uv_mode.txt` | full | U mode and V mode |
| `punctuation.txt` | full | every punctuation key, paired quotes, the `/` menu, Ctrl+. and Shift+Space |
| `digits.txt` | full | digits idle, after letters, after a commit, with Shift, full width |
| `editing.txt` | full | editing and paging keys, modifier combinations, Shift and Control taps |

`manifest.txt` says which schema each file is typed in. A case is one line, in the key syntax of
[platform/README.md](../../../../platform/README.md); `#` lines are comments; a line is unique within its file.

Left out on purpose:

* the date, time and weekday phrases (`rq`, `sj`, `xq` ...), because they read the clock;
* `gggg` in Wubi: its candidate is a private-use glyph, hidden on macOS;
* keys `zhiyi-cli` cannot type (keypad, function keys, Caps Lock, Option taps). They are in the headless key checklist,
  `mac/ime/Tests/headless`.

## Running it

```sh
# DATA is a runtime data folder: platform/README.md, "Runtime data"
mac/core/tests/corpus/run_corpus.sh --cli <build>/platform/cli/zhiyi-cli --data-dir "$DATA" --out /tmp/new.jsonl
scripts/mac_corpus_diff.py /tmp/old.jsonl /tmp/new.jsonl
```

A run takes about two minutes, because every case has a fresh data folder. It prints a JSON object per case. `--session` goes
through `SessionManager` and the dispatch code; `--files a.txt,b.txt` types only some files. Exit status 2: some case had an
`error`; the output is complete anyway.

`mac_corpus_diff.py` compares case by case and shows the fields that differ.

| Option | What |
|---|---|
| `--ignore passed` | needed when only one side is `--session`: the two modes list passed keys differently |
| `--top N` | only the first N candidates |
| `--known FILE` | cases expected to differ, `file<TAB>keys`. One that no longer differs fails too, so the list cannot rot |
| `--only`, `--json FILE`, `--max-report N` | part of the cases; the result as JSON; how many are printed |

Exit status: 0 same, 1 different, 2 unreadable input.

The scripts check themselves: `mac_corpus_diff.py --self-test` needs no engine, `selftest.sh --cli ... --data-dir ...` runs the
corpus twice, under two clocks, and with made-up differences.

There is no Windows baseline. The corpus compares macOS builds with each other.

## The sanitizer script

`scripts/mac_sanitize.sh` builds and runs every ctest of the macOS build under AddressSanitizer + UndefinedBehaviorSanitizer and
under ThreadSanitizer, each in its own build folder, with `HOME`, `TMPDIR` and `ZHIYI_HOME` in the work folder.

```sh
scripts/mac_sanitize.sh                 # both, in a new folder under $TMPDIR (printed)
scripts/mac_sanitize.sh tsan --work /private/tmp/zhiyi-san --jobs 6 --regex mac_core
scripts/mac_sanitize.sh --selftest      # checks the script itself, about 20 s
```

A full run takes tens of minutes. A `--work` folder inside the source tree is refused.

Exit status: 0 clean; 1 a test failed without a report; 2 configure or build failed; 3 a sanitizer report, also of a test that
passed; 4 no test found or one skipped itself; 64 usage. The Swift code is not covered.
