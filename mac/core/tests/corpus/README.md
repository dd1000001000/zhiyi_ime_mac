<!-- Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only. -->

# The differential corpus

Key sequences typed through `zhiyi-cli` (platform/README.md), for comparing the engine between two
builds: the macOS build against a Windows baseline of the same sources, or one macOS build against
another (before and after a change in the engine, a dictionary, a compiler or a sanitizer). Written
for this repository; the words and phrases are original.

| File | Schema | What it types |
|---|---|---|
| `pinyin_full.txt` | full | words, phrases and sentences, apostrophes and ambiguous syllables, selection by digit, `{enter}` / `{bs}` / `{esc}` / `{pgdn}`, invalid and capitalised input, learning (the same word twice, `{reload}`) |
| `pinyin_initials.txt` | full | abbreviations (`nh`, `zgr`, ...), Shift+letter, editing. Typed in the initials style until Windows 1.8.3 removed it (#79); full pinyin reads the same abbreviations |
| `wubi.txt` | wubi | one to four codes, auto commit, selection, Shift+U / Shift+V. Not `gggg`: its empty candidate is a private-use glyph, hidden on macOS on purpose (platform/README.md) |
| `shuangpin_{xiaohe,ziranma,microsoft,sogou,abc,shoudao}.txt` | the scheme | whole words as codes, committed or not, and a few lone keys. Every code was checked against the engine when the file was made: the word is on the first page |
| `english.txt` | english | English mode: words, capitals, punctuation and digits |
| `uv_mode.txt` | full | U mode (strokes, components, `uu` symbols) and V mode (numbers, dates, arithmetic, code points) |
| `punctuation.txt` | full | every punctuation key alone, after letters and after a commit; paired quotes; the `/` symbol menu; Ctrl+. and Shift+Space |
| `digits.txt` | full | digits idle, after letters, after a commit, with Shift (symbols), full width |
| `editing.txt` | full | Backspace, Delete, arrows, Home, End, Tab, PageUp / PageDown, Esc, Enter, Space, a key pressed several times, Shift / Control / Option combinations, Shift and Control taps (no Caps Lock, no auto-repeat) |

`manifest.txt` says which schema each file is typed in. A case is one line (the syntax of
platform/README.md); `#` lines are comments; a line is unique within its file.

**Left out on purpose.** The built-in date, time and weekday phrases (`rq`, `sj`, `xq`, `riqi`,
`shijian`, `xingqi` and their abbreviations, in every scheme and in the `/` menu) read the clock.
`selftest.sh` proves the corpus gives the same answers under two fake clocks a year apart. The
keys that `zhiyi-cli` cannot type (keypad, function keys, Caps Lock, Option taps, repeats,
non-ASCII characters) are in the headless key checklist (`mac/ime/Tests/headless`), not here.

## Running it

```sh
OUT=...   # a runtime data folder, platform/README.md "Runtime data" (default.json, dictionaries, ...)
mac/core/tests/corpus/run_corpus.sh --cli build-mac/release/platform/cli/zhiyi-cli \
    --data-dir "$OUT" --out /tmp/mac.jsonl            # about 2 minutes: one fresh data folder per case
# for a Windows baseline: the same script with a Windows build's zhiyi-cli, then
scripts/mac_corpus_diff.py baseline.jsonl /tmp/mac.jsonl
```

`run_corpus.sh` prints one JSON object per case: the `zhiyi-cli` fields plus `file`. Options:
`--session` (through SessionManager and the dispatch code; `--capabilities`), `--files a.txt,b.txt`.
Exit status 2 means some case had an `error` (the output is complete anyway).

`scripts/mac_corpus_diff.py BASELINE CANDIDATE` compares them case by case (`file` + keys, a
repeated key sequence matched in order): committed text, composing, preedit, highlight, page,
`more`, `chinese`, `passed` and the candidates in order with their comments and learned flags.
It prints a summary, the count per file and per field, and for every different case the fields
that differ (for candidates: same candidates in another order, or which ones are only on one
side). `--ignore passed` when one side is the session mode (the two modes list passed keys
differently, platform/README.md), `--only`, `--top N` (only the first N candidates),
`--known FILE` (cases expected to differ, `file<TAB>keys`; a known case that no longer differs is
reported as stale and fails, so the list cannot rot), `--json FILE`, `--max-report N`. Exit status:
0 same, 1 different (or a case on one side only, or a stale known case), 2 unreadable input.

## What is proven

`mac_corpus_diff.py --self-test` (no engine needed): every kind of difference is found in a
synthetic pair, and the exit status of every outcome. `selftest.sh --cli ... --data-dir ...` runs
the real thing: two runs of the whole corpus are byte for byte equal and the diff says "same";
a mutated copy (`mac_corpus_diff.py --mutate`: two candidates swapped, a committed text changed,
a candidate dropped, a comment changed, a case dropped) is reported, and the report names exactly
those five cases; the corpus gives the same answers under two fake clocks (and the clock does
change `rq`); the engine mode and the session mode without client capabilities differ, and the
diff reports it. What is **not** proven: that the corpus is equal to anything on Windows, because
no Windows baseline exists yet. Until one does, the corpus is a regression guard for the macOS
build against itself.

## The sanitizer script (`scripts/mac_sanitize.sh`)

Configures, builds and runs every ctest target of the macOS build (platform, the mac core tests,
the control socket and laya tests, the bridge test, `zhiyi_cli_help`; `ctest -N` in a build folder
lists them) under AddressSanitizer +
UndefinedBehaviorSanitizer and under ThreadSanitizer, each in its own build folder, with
`HOME`, `TMPDIR` and `ZHIYI_HOME` in the work folder for configure, build and test (`--work`,
default a new temporary folder; one inside the source tree is refused before anything is made):

```sh
scripts/mac_sanitize.sh                 # both, in a new folder under $TMPDIR (printed)
scripts/mac_sanitize.sh tsan --work /private/tmp/zhiyi-san --jobs 6
scripts/mac_sanitize.sh --selftest      # proves the script itself (about 20 s, no repository build)
```

Exit status: 0 clean; 2 configure or build failed; 3 a sanitizer report is in the output of a test
(also when that test passed: UBSan reports and goes on, a test can hide an exit status); 1 a test
failed without a report; 4 no test found or a test skipped itself; 64 usage (also a refused
`--work`). A full run takes tens of minutes, most of them ThreadSanitizer's (the dictionary bundle
of the tests is made once per sanitizer). `--selftest` runs the script on small made-up projects (a passing test, a
failing one, a skipping one, none, a build error, a heap use after free that the test survives
and one that kills it, a signed overflow, a data race, and a clean threaded program that must
not be reported) and checks each exit status. It also proves the isolation: in one project the
configure step, the build step and the test check that `HOME`, `TMPDIR` and `ZHIYI_HOME` are the
work folder's `home-asan` / `home-tsan` (and the test that it is a Debug build with the sanitizer
compiled in), and the `ctest -V` log must show the 1800 s timeout. And it proves the `--work`
check: inside the source (directly, nested, `.`, relative, through a symbolic link, in other
letter case) and `..` in a part that does not exist yet give 64 and leave nothing behind. It is not
a test of the engine: the Swift code and
the window server are not covered (see the header of the script).
