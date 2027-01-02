#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The key behaviour checklist (mac/ime/README.md "Key behaviours against the Windows
# documentation"): types every case of a checklist through the real adapter and the real engine of
# a BUILT app (build_app.sh) and compares the result with its expected file.
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app                  compare every set
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app --update        write the expected files
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app [--update] --set base|m3|m6
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app --set laya     the Laya smoke set alone
#   ZHIYI_TRANSLATOR_SERVER=SERVER \
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app --set translator   the translator check alone
#   mac/ime/Tests/headless/check.sh /path/to/ZhiyiDev.app [--set base|m3|m6] --match REGEX
#                            only the cases whose line contains a match of REGEX (a Python regular
#                            expression; directives always apply); the expected lines of the other
#                            cases are not compared. For a quick look after a change; not with
#                            --update (it would cut the expected file). When no case of the
#                            chosen sets matches, the run fails (exit 1): nothing was compared.
#   Exit status: 0 every case ran and matched; 1 a difference, a case that failed to run, or no
#   case at all; 2 wrong usage or a bad case file; 77 --set laya on an app without the model, or
#   --set translator without ZHIYI_TRANSLATOR_SERVER (nothing ran, and it says so).
#   Tests/headless/check_selftest.sh checks the options, the exit status, the laya pin, the smoke
#   set and when the translator check runs, against stand-in apps (no build needed).
#
# The offline translator is NOT checked by any of the sets below. translator_check.py (next to this
# script; its header says what it checks) does that, and this script runs it only when
# ZHIYI_TRANSLATOR_SERVER names the server program to put into a copy of the app: with --set
# translator, and as the last step of a run with no --set (without --match and --update). Without
# the variable such a run says "translator check NOT RUN" and its exit status is that of the rest.
#   ZHIYI_TRANSLATOR_SERVER  normally the stand-in of the translator's tests, no model needed:
#                            <build>/mac/core/tests/translation/mac_translation_fake_llama_server
#                            (a build with -DCXXIME_BUILD_TESTS=ON -DZHIYI_TRANSLATION=ON)
#   ZHIYI_TRANSLATOR_MODEL   optional, a released model (.gguf); the server must then be the real
#                            llama-server (scripts/llama_server_pos/build_macos.sh)
# The app must have been configured with -DZHIYI_TRANSLATION=ON (build_app.sh with
# ZHIYI_LLAMA_SERVER), else the check fails.
#
# Three sets, voice and uni (each: a case file and an expected file next to this script):
#   voice key_checklist_voice.txt -> key_checklist_voice.expected.txt   voice input, run by name only
#                               (--set voice), on the test program that
#                               mac/ime/Tests/voice/build_and_check.sh builds: a made-up microphone,
#                               permission, recognizer and voice bar. The input method's own binary
#                               has no voice input in headless runs.
#   uni   key_checklist_uni.txt -> key_checklist_uni.expected.txt   混输 and 改错, run by name only on the
#                               same test program, whose 高级模型 is made up and knows a few answers
#   base  key_checklist.txt     -> key_checklist.expected.txt      groups 1-17. Compared fields: text,
#                               marked, composing, passed, indicator (the fields that do not
#                               depend on candidate order). Every set also compares panel, which
#                               is written only while the expanded panel is drawn open (issue #69):
#                               the line of a case without it has no such field.
#   m3    key_checklist_m3.txt  -> key_checklist_m3.expected.txt   group 18 (punctuation keys, emoji,
#                               quick phrases, a phrases file, preview preedit, page size, candidate
#                               labels and page buttons, the typed apostrophe). The same fields, and
#                               also window, preedit_window, candidate_count, the first three
#                               candidates (candidates_head), highlighted, labels, page, extent and
#                               page_buttons (HeadlessTyping.swift): this set is about what the
#                               window shows.
#                               And mixed and correction while there is one: a model plugin that
#                               does not work (group 18p).
#                               And corrected, the typed keys that are read as other letters.
#   m6    key_checklist_m6.txt  -> key_checklist_m6.expected.txt   group 19 (learning mode with
#                               language packs: the translations of the page, Ctrl+number, the
#                               swapped keys, the automatic space, horizontal layout). The fields of
#                               base, and window, candidates, highlighted, page, glosses and
#                               drawn_glosses. It runs on any app: no translation model is involved
#                               (that is the translator check, above).
#   hant  key_checklist_hant.txt -> key_checklist_hant.expected.txt   issue #62: Traditional, Zhuyin and
#                               粵拼 typed with settings that tick Traditional (each case's @config).
#                               The fields of base, and window and candidates_head. Only for an app
#                               whose data folder has the Traditional data (pinyin-hant.dict.bin,
#                               zhuyin-tones.bin, zhuyin_layouts.json and jyutping.dict.bin, next to
#                               dictionary_manifest.json under Contents/Resources): otherwise it is
#                               SKIPPED and says so (exit 77 with --set hant; a dev build made without
#                               the table sources has none). With every set (no --set) it runs when
#                               the app has the data.
#   laya  key_checklist_laya.txt  (no expected file)   the Laya model smoke set: only for an app
#                               that has the model (Contents/Frameworks/libonnxruntime.dylib and
#                               Contents/Resources/laya/laya.feather.onnx, build_app.sh with
#                               LAYA_ORT_DIR and ZHIYI_LAYA_MODEL_DIR); otherwise it is SKIPPED and
#                               says so. Its cases run in ONE process with the bundled settings
#                               (laya on), repeated to LAYA_SMOKE_CASES lines (default 300; the
#                               model loads in about 0.4 s, the 300 cases take about 3 s), with the
#                               engine's log on stderr (ZHIYI_LOG_STDERR). It passes when the process
#                               exits 0, the log says "model loaded from <app>/Contents/Resources/laya"
#                               before the line "headless-typing: the last case is answered" that the
#                               app writes after its last case (and "n-gram loaded", anywhere, when
#                               the app has Contents/Resources/ngram/zh.ngram),
#                               no line says the model failed to load, was disabled or has no n-gram,
#                               every case is answered, and every case ends composing with a first
#                               candidate. (A first candidate is there without the model too: nothing
#                               here shows that a rerank ran after the load.) The logged folder is compared
#                               through symbolic links. When the model has not loaded by the last
#                               case (a slow machine; the app waits for the load before it exits, so
#                               the line may still come, after the last-case line), the set runs once
#                               more with three times the cases, twice at most. A process that does
#                               not exit 0 is a failure, one killed by a signal too, and so is a run
#                               of a process that exited 0 without the last-case line. It only runs
#                               with --set laya, or with all sets without --match and --update.
#
# The goldens of base, m3 and m6 were recorded with the model off. So that they hold for an app with
# the model as well, every case of these sets runs with laya.rank, laya.compose and laya.next_words false
# (issue #95: the model's three switches) in its user default.json
# (merged into the @config of the case, if any; the expected files record only the @config).
# Two expected files: since Windows 1.9.5 the order of the candidates comes from the n-grams of the app
# (Contents/Resources/ngram), also with those switches off. An app with them (what is published) is compared with
# <case file>.ngram.expected.txt, one without them (ci_tests.sh) with <case file>.expected.txt; --update writes the
# one of the app given, so a change needs a run with each app. Between the two only candidates and what follows from
# them may differ.
# style.language_notice (issue #128, off by default) is on unless the @config says otherwise, so that
# the field "indicator" records every switch of the language.
#
# Every case runs in its own process with its own empty user data folder (ZHIYI_HOME, HOME and
# TMPDIR are a fresh temporary folder), because the engine learns from what is committed and a
# shared run would reorder the candidates of the cases after it. Nothing is installed or written
# outside the temporary folder. The expected files depend on the bundled dictionary, so they are
# rewritten with --update (and the diff reviewed) when the dictionary changes.
#
# Case file: one script per line (the syntax of HeadlessTyping.swift); '#' lines and empty lines
# are skipped. A line that starts with @ is a directive, so a case cannot start with the key @
# (write {shift+2}). Directives (they hold for every case after them, until changed):
#   @config {json}       the user default.json of every case after it (the "shortcuts",
#                        "ascii_composer", "engine" and "style" blocks); "@config" alone clears it.
#   @file REL SRC        copies fixtures/SRC (next to this script) to REL under the case's user
#                        data folder (the app support folder), for example
#                        "@file phrases/phrases.ini key_checklist_m3.phrases.ini". "@file REL"
#                        removes that file again, "@file" alone removes all. REL is a plain relative
#                        path (letters, digits, . _ - and /, no ..); SRC a plain file name. A SRC
#                        named *.gloss.tsv is not copied but made into a language pack there
#                        (fixtures/make_gloss.py): "@file glossary/zh-en.gloss m6_zh-en.gloss.tsv".
#   @clock EPOCH         the clock of the app: time() answers EPOCH (seconds since 1970, an integer)
#                        and the time zone is UTC, so that the built-in date, time and weekday
#                        phrases (rq, sj, xq) are the same on every day. Done by a small dynamic
#                        library (fixtures/fake_clock.c, compiled into the temporary folder with
#                        /usr/bin/cc) loaded with DYLD_INSERT_LIBRARIES into the app of this case
#                        only. macOS ignores that variable for a program with the hardened runtime,
#                        which build_app.sh signs the app with: these cases then run a copy of the
#                        app made in the temporary folder and signed again ad-hoc without it (the
#                        same code and data; the app given is only read). Every other case runs the
#                        app given. "@clock" alone returns to the real clock. A directive line is
#                        not a case and is not counted; the expected file records what each case ran
#                        with (config, files, clock).
set -eu
app=${1:?usage: check.sh APP.app [--update] [--set base|m3|m6|hant|laya|voice|uni|translator|all] [--match REGEX]}
shift
mode=compare
only=all
match=
while [ $# -gt 0 ]; do
    case $1 in
        --update) mode=--update ;;
        --set) shift; only=${1:?--set needs base, m3 or m6} ;;
        --match) shift; match=${1:?--match needs a regular expression} ;;
        *) echo "check.sh: unknown argument: $1" >&2; exit 2 ;;
    esac
    shift
done
case $only in base | m3 | m6 | hant | laya | voice | uni | translator | all) ;; *) echo "check.sh: --set is base, m3, m6, hant, laya, voice, uni, translator or all" >&2; exit 2 ;; esac
if { [ "$only" = laya ] || [ "$only" = translator ]; } && { [ -n "$match" ] || [ "$mode" = --update ]; }; then
    echo "check.sh: --set $only has no expected file: not with --match or --update" >&2
    exit 2
fi
if [ -n "$match" ] && [ "$mode" = --update ]; then
    echo "check.sh: --match cannot be used with --update" >&2
    exit 2
fi

here=$(cd "$(dirname "$0")" && pwd)
exe=$(/usr/bin/find "$app/Contents/MacOS" -type f -perm -u+x | /usr/bin/head -n 1)
[ -x "$exe" ] || { echo "check.sh: no executable in $app" >&2; exit 1; }
support=$(/usr/libexec/PlistBuddy -c 'Print :ZhiyiAppSupportDir' "$app/Contents/Info.plist")
[ -n "$support" ] || { echo "check.sh: no ZhiyiAppSupportDir in Info.plist" >&2; exit 1; }
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-keycheck.XXXXXX")
trap '/bin/rm -rf "$scratch"' EXIT
fixtures=$here/fixtures
clock_lib=
clock_exe=

hardened() { # file: whether it is signed with the hardened runtime
    /usr/bin/codesign -dv "$1" 2>&1 |
        /usr/bin/grep -E '^CodeDirectory .* flags=0x[0-9a-f]+\(([^)]*,)?runtime(,[^)]*)?\)' >/dev/null
}

# Sets clock_exe, the program the @clock cases run (see @clock at the top).
prepare_clock_exe() {
    clock_exe=$exe
    hardened "$exe" || return 0
    # The folder itself, not a link to it: what is signed below must be the copy.
    real_app=$(cd "$app" && pwd -P)
    copy=$scratch/clock-app/${real_app##*/}
    /bin/mkdir -p "$scratch/clock-app"
    /bin/cp -Rc "$real_app" "$copy" 2>/dev/null || { /bin/rm -rf "$copy"; /usr/bin/ditto "$real_app" "$copy"; }
    clock_exe=$copy/Contents/MacOS/${exe##*/}
    [ ! -L "$copy" ] && [ -f "$clock_exe" ] && [ ! -L "$clock_exe" ] ||
        { echo "check.sh: cannot copy the app for the @clock cases" >&2; exit 1; }
    /usr/bin/codesign --force --sign - "$copy" >/dev/null 2>&1 && ! hardened "$clock_exe" ||
        { echo "check.sh: cannot sign the copy of the app for the @clock cases" >&2; exit 1; }
    echo "check.sh: the app has the hardened runtime: the @clock cases run a copy of it signed without"
}

# Writes the compared fields of a case (stdin: the app's output, argv 1: the field list, the
# environment: CONFIG, FILES, CLOCK) as sorted JSON.
annotate='
import json, os, sys
fields = sys.argv[2].split()
for text in open(sys.argv[1], encoding="utf-8"):
    r = json.loads(text)
    out = {}
    for k in fields:
        if k == "candidate_count":
            out[k] = len(r.get("candidates", []))
        elif k == "candidates_head":
            out[k] = [c for c in r.get("candidates", [])[:3]]
        elif k == "preedit_window":
            out[k] = r.get("preedit_window", "")
        elif k == "highlighted":
            out[k] = r.get("highlighted", -1)
        elif k in ("panel", "mixed", "sentence", "correction", "corrected", "selection", "voice_live", "language"):
            # Only while there is one: the other lines stay as they were.
            if k in r:
                out[k] = r[k]
        else:
            out[k] = r[k]
    if os.environ["CONFIG"]:
        out["config"] = json.loads(os.environ["CONFIG"])
    if os.environ["FILES"]:
        out["files"] = dict(l.split(" ") for l in os.environ["FILES"].split("\n"))
    if os.environ["CLOCK"]:
        out["clock"] = int(os.environ["CLOCK"])
    print(json.dumps(out, ensure_ascii=False, sort_keys=True))
'

# run_set NAME CASES EXPECTED FIELDS
run_set() {
    name=$1 cases=$2 expected=$3 fields=$4
    raw=$scratch/raw-$name.jsonl
    : >"$raw"
    if [ -n "$match" ]; then
        MATCH=$match /usr/bin/python3 -I -c '
import os, re, sys
pattern = re.compile(os.environ["MATCH"])
for line in open(sys.argv[1], encoding="utf-8"):
    text = line.rstrip("\n")
    if not text or text.startswith("#") or text.startswith("@") or pattern.search(text):
        print(text)
' "$cases" >"$scratch/cases-$name.txt"
        cases=$scratch/cases-$name.txt
        MATCH=$match /usr/bin/python3 -I -c '
import json, os, re, sys
pattern = re.compile(os.environ["MATCH"])
for line in open(sys.argv[1], encoding="utf-8"):
    if pattern.search(json.loads(line)["line"]):
        sys.stdout.write(line)
' "$expected" >"$scratch/expected-$name.txt"
        expected=$scratch/expected-$name.txt
    fi
    config=
    files=
    clock=
    n=0
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            '' | '#'*) continue ;;
            '@config') config=; continue ;;
            '@config '*) config=${line#@config }; continue ;;
            '@clock') clock=; continue ;;
            '@clock '*)
                clock=${line#@clock }
                case $clock in '' | *[!0-9]*) echo "check.sh: @clock needs an integer: $line" >&2; exit 2 ;; esac
                if [ -z "$clock_lib" ]; then
                    clock_lib=$scratch/fake_clock.dylib
                    /usr/bin/cc -dynamiclib -o "$clock_lib" "$fixtures/fake_clock.c" ||
                        { echo "check.sh: cannot build fixtures/fake_clock.c" >&2; exit 1; }
                    prepare_clock_exe
                fi
                continue ;;
            '@file') files=; continue ;;
            '@file '*)
                rest=${line#@file }
                rel=${rest%% *}
                src=
                case $rest in *' '*) src=${rest#* } ;; esac
                case $rel in
                    '' | /* | *..* | *//* | */ | *[!A-Za-z0-9._/-]*)
                        echo "check.sh: bad path in: $line" >&2; exit 2 ;;
                esac
                # an earlier entry of the same path is replaced (or, without SRC, removed)
                files=$(printf '%s\n' "$files" | /usr/bin/awk -v rel="$rel" 'NF && $1 != rel')
                if [ -n "$src" ]; then
                    case $src in '' | *[!A-Za-z0-9._-]* | .*) echo "check.sh: bad file name in: $line" >&2; exit 2 ;; esac
                    [ -f "$fixtures/$src" ] || { echo "check.sh: no fixtures/$src for: $line" >&2; exit 2; }
                    files="${files:+$files
}$rel $src"
                fi
                continue ;;
            '@'*) echo "check.sh: unknown directive: $line" >&2; exit 2 ;;
        esac
        n=$((n + 1))
        d=$scratch/c$n
        /bin/mkdir -p "$d/Library/Application Support/$support"
        # The case's @config with the model pinned off (the goldens were recorded without it).
        CONFIG=$config /usr/bin/python3 -I -c '
import json, os, sys
config = json.loads(os.environ["CONFIG"]) if os.environ["CONFIG"] else {}
config.setdefault("laya", {}).update(rank=False, compose=False, next_words=False)
# The language by the caret (issue #128) is off by default; on, "indicator" records every switch.
config.setdefault("style", {}).setdefault("language_notice", True)
# The UI language decides the wording of the notices; the goldens were recorded in Chinese.
# "auto" would follow the language of the machine that runs the check. An @config of the case wins.
config.setdefault("ui", {}).setdefault("language", "zh-CN")
sys.stdout.write(json.dumps(config, ensure_ascii=False))
' >"$d/Library/Application Support/$support/default.json" ||
            { echo "check.sh: the @config is not a JSON object: $config" >&2; exit 2; }
        if [ -n "$files" ]; then
            printf '%s\n' "$files" >"$d/files.list"
            while IFS=' ' read -r rel src; do
                /bin/mkdir -p "$d/Library/Application Support/$support/$(dirname "$rel")"
                case $src in
                    *.gloss.tsv)
                        /usr/bin/python3 -I "$fixtures/make_gloss.py" "$fixtures/$src" \
                            "$d/Library/Application Support/$support/$rel" ||
                            { echo "check.sh: cannot make a language pack of fixtures/$src" >&2; exit 2; } ;;
                    *) /bin/cp "$fixtures/$src" "$d/Library/Application Support/$support/$rel" ;;
                esac
            done <"$d/files.list"
        fi
        printf '%s\n' "$line" >"$d/case.txt"
        if [ -n "$clock" ]; then
            if ! /usr/bin/env -i PATH=/usr/bin:/bin HOME="$d" TMPDIR="$d" ZHIYI_HOME="$d" TZ=UTC \
                    DYLD_INSERT_LIBRARIES="$clock_lib" ZHIYI_FAKE_TIME="$clock" \
                    "$clock_exe" --headless-typing --cases "$d/case.txt" >"$d/out.jsonl" 2>"$d/err"; then
                echo "check.sh: case failed: $line" >&2
                /bin/cat "$d/err" >&2
                exit 1
            fi
        elif ! /usr/bin/env -i PATH=/usr/bin:/bin HOME="$d" TMPDIR="$d" ZHIYI_HOME="$d" \
                "$exe" --headless-typing --cases "$d/case.txt" >"$d/out.jsonl" 2>"$d/err"; then
            echo "check.sh: case failed: $line" >&2
            /bin/cat "$d/err" >&2
            exit 1
        fi
        CONFIG=$config FILES=$files CLOCK=$clock /usr/bin/python3 -I -c "$annotate" "$d/out.jsonl" "$fields" >>"$raw" ||
            { echo "check.sh: the answer of a case has not every field: $line" >&2; exit 1; }
        /bin/rm -rf "$d"
    done <"$cases"
    total=$((total + n))
    if [ "$mode" = "--update" ]; then
        /bin/cp "$raw" "$expected"
        echo "check.sh: wrote $n $name cases to $expected"
        return 0
    fi
    if [ "$n" -eq 0 ] && [ ! -s "$expected" ]; then
        echo "check.sh: no $name case selected, nothing compared"
    elif /usr/bin/diff -u "$expected" "$raw" >"$scratch/diff-$name.txt"; then
        echo "check.sh: $n $name key cases match"
    else
        /bin/cat "$scratch/diff-$name.txt" >&2
        echo "check.sh: the $name behaviour differs from the expected file" >&2
        return 1
    fi
}

# The Laya smoke set (see the top). Sets total; returns 1 when it fails, 0 when it passed or was
# skipped (only_laya: 77 then).
run_laya_smoke() {
    smoke_app=$(cd "$app" && pwd -P)
    if [ ! -f "$smoke_app/Contents/Frameworks/libonnxruntime.dylib" ] || [ ! -f "$smoke_app/Contents/Resources/laya/laya.feather.onnx" ]; then
        echo "check.sh: laya smoke set SKIPPED: the app has no Laya model (no Contents/Frameworks/libonnxruntime.dylib or Contents/Resources/laya/laya.feather.onnx; build it with LAYA_ORT_DIR and ZHIYI_LAYA_MODEL_DIR)"
        laya_skipped=1
        return 0
    fi
    want_ngram=0
    [ ! -f "$smoke_app/Contents/Resources/ngram/zh.ngram" ] || want_ngram=1
    count=${LAYA_SMOKE_CASES:-300}
    case $count in '' | *[!0-9]* | 0) echo "check.sh: LAYA_SMOKE_CASES must be a positive number" >&2; exit 2 ;; esac
    attempt=1
    while :; do
        d=$scratch/laya$attempt
        /bin/mkdir -p "$d"
        /usr/bin/python3 -I -c '
import sys
cases = [l.rstrip("\n") for l in open(sys.argv[1], encoding="utf-8") if l.strip() and not l.startswith("#")]
if not cases or any(c.startswith("@") for c in cases):
    sys.exit("check.sh: key_checklist_laya.txt must hold cases and no directive")
for i in range(int(sys.argv[2])):
    print(cases[i % len(cases)])
' "$here/key_checklist_laya.txt" "$count" >"$d/cases.txt" || exit 2
        smoke_status=0
        /usr/bin/env -i PATH=/usr/bin:/bin HOME="$d" TMPDIR="$d" ZHIYI_HOME="$d" ZHIYI_LOG_STDERR=1 \
            "$exe" --headless-typing --cases "$d/cases.txt" >"$d/out.jsonl" 2>"$d/err" || smoke_status=$?
        verdict=$(/usr/bin/python3 -I -c '
import json, os, re, sys
out, err, status, laya_dir, want_ngram, count = sys.argv[1:7]
log = open(err, encoding="utf-8", errors="replace").read().splitlines()
# The model folder the engine logged, compared with the app'"'"'s through symbolic links (the app may be
# reached through a linked folder such as /tmp, and the engine logs the path it was given).
# Only what was logged before the last case was answered counts: the app waits for a model load
# before it exits (ProcessExit), so a later line says nothing about the cases.
marker = "headless-typing: the last case is answered"
end = next((i for i, l in enumerate(log) if l == marker), len(log))
loads = [m.group(1) for m in (re.search(r"\[laya\] model loaded from (.*) in [0-9]+ ms", l) for l in log[:end]) if m]
loaded = any(os.path.realpath(d) == os.path.realpath(laya_dir) for d in loads)
ngram = any("[laya] n-gram loaded from " in l for l in log)
bad = [l for l in log if "[laya]" in l and ("failed to load" in l or "disabled:" in l or "no n-gram" in l)]
problems = []
if status != "0":
    problems.append("the app exited with status " + status)
elif end == len(log):
    problems.append("the log has no line %r" % marker)
problems += ["the log says: " + l for l in bad]
rows = []
for line in open(out, encoding="utf-8"):
    try:
        rows.append(json.loads(line))
    except ValueError:
        problems.append("not JSON: " + line[:80])
if len(rows) != int(count):
    problems.append("%d of %s cases answered" % (len(rows), count))
for r in rows:
    cands = r.get("candidates") or []
    if r.get("error") or not r.get("composing") or not cands or not cands[0]:
        problems.append("case %r: no candidate (composing %r, %d candidates, error %r)" %
                        (r.get("line"), r.get("composing"), len(cands), r.get("error")))
        break
if problems:
    print("FAIL " + "; ".join(problems[:5]))
elif not loaded:
    print("NOTLOADED" + (": the log names another model folder, %s" % loads[0] if loads else ""))
elif want_ngram == "1" and not ngram:
    print("FAIL the model loaded without its n-gram")
else:
    print("PASS " + next(l for l in log if "[laya] model loaded from " in l).split("[laya] ", 1)[1][:160])
' "$d/out.jsonl" "$d/err" "$smoke_status" "$smoke_app/Contents/Resources/laya" "$want_ngram" "$count")
        total=$((total + count))
        case $verdict in
            PASS*)
                echo "check.sh: laya smoke set passed: $count cases in one process, ${verdict#PASS }"
                /bin/rm -rf "$d"
                return 0 ;;
            NOTLOADED*)
                if [ "$attempt" -ge 3 ]; then
                    /bin/cat "$d/err" >&2
                    echo "check.sh: laya smoke set FAILED: the model did not load within $count cases (3 tries)${verdict#NOTLOADED}" >&2
                    return 1
                fi
                echo "check.sh: laya smoke: the model had not loaded by case $count${verdict#NOTLOADED}; again with $((count * 3))"
                /bin/rm -rf "$d"
                count=$((count * 3)) attempt=$((attempt + 1)) ;;
            *)
                /bin/cat "$d/err" >&2
                echo "check.sh: laya smoke set FAILED: ${verdict#FAIL }" >&2
                return 1 ;;
        esac
    done
}

# Whether the app's data folder (the one of dictionary_manifest.json under Contents/Resources) has
# the Traditional data the hant set types with.
app_has_hant() {
    manifest=$(/usr/bin/find "$app/Contents/Resources" -maxdepth 2 -name dictionary_manifest.json | /usr/bin/head -n 1)
    [ -n "$manifest" ] || return 1
    data=$(dirname "$manifest")
    for name in pinyin-hant.dict.bin zhuyin-tones.bin zhuyin_layouts.json jyutping.dict.bin; do
        [ -s "$data/$name" ] || return 1
    done
}

# translator_check.py (see the top). Returns 1 when it fails, 0 when it passed or was not run
# (translator_skipped=1 then).
run_translator_check() {
    if [ -z "${ZHIYI_TRANSLATOR_SERVER:-}" ]; then
        echo "check.sh: translator check NOT RUN: set ZHIYI_TRANSLATOR_SERVER (the stand-in <build>/mac/core/tests/translation/mac_translation_fake_llama_server is enough, no model needed; see the top of check.sh)"
        translator_skipped=1
        return 0
    fi
    if /usr/bin/python3 -I "$here/translator_check.py" "$app" --server "$ZHIYI_TRANSLATOR_SERVER" \
            ${ZHIYI_TRANSLATOR_MODEL:+--model "$ZHIYI_TRANSLATOR_MODEL"}; then
        if [ -n "${ZHIYI_TRANSLATOR_MODEL:-}" ]; then
            echo "check.sh: translator check passed (with the model of ZHIYI_TRANSLATOR_MODEL)"
        else
            echo "check.sh: translator check passed (with the stand-in server: no real model was run)"
        fi
    else
        echo "check.sh: translator check FAILED" >&2
        return 1
    fi
}

# Which expected files base, m3, m6 and hant are compared with (see "Two expected files" above).
order=
[ ! -f "$app/Contents/Resources/ngram/zh.ngram" ] || order=.ngram

status=0
total=0
hant_skipped=0
laya_skipped=0
translator_skipped=0
if [ "$only" = translator ]; then
    run_translator_check || exit 1
    [ "$translator_skipped" = 0 ] || exit 77
    exit 0
fi
if [ "$only" = laya ]; then
    run_laya_smoke || exit 1
    [ "$laya_skipped" = 0 ] || exit 77
    exit 0
fi
if [ "$only" = all ] || [ "$only" = base ]; then
    run_set base "$here/key_checklist.txt" "$here/key_checklist$order.expected.txt" \
        "line text marked composing passed indicator panel language" || status=1
fi
if [ "$only" = all ] || [ "$only" = m3 ]; then
    run_set m3 "$here/key_checklist_m3.txt" "$here/key_checklist_m3$order.expected.txt" \
        "line text marked composing passed indicator window preedit_window candidate_count candidates_head highlighted labels page extent page_buttons panel mixed correction corrected" || status=1
fi
if [ "$only" = all ] || [ "$only" = m6 ]; then
    run_set m6 "$here/key_checklist_m6.txt" "$here/key_checklist_m6$order.expected.txt" \
        "line text marked composing passed indicator window candidates highlighted page glosses drawn_glosses panel" || status=1
fi
if [ "$only" = all ] || [ "$only" = hant ]; then
    if app_has_hant; then
        run_set hant "$here/key_checklist_hant.txt" "$here/key_checklist_hant$order.expected.txt" \
            "line text marked composing passed indicator window candidates_head panel" || status=1
    else
        echo "check.sh: hant set SKIPPED: the app has no Traditional data (pinyin-hant.dict.bin, zhuyin-tones.bin, zhuyin_layouts.json or jyutping.dict.bin missing next to dictionary_manifest.json; build_app.sh makes it with ZHIYI_TABLE_SOURCES)"
        hant_skipped=1
    fi
fi
if [ "$only" = hant ] && [ "$hant_skipped" = 1 ]; then exit 77; fi
# Only by name: it needs the voice test program (mac/ime/Tests/voice/build_and_check.sh), not a
# built app.
if [ "$only" = voice ]; then
    run_set voice "$here/key_checklist_voice.txt" "$here/key_checklist_voice.expected.txt" \
        "line text marked composing passed voice_shown voice_live voice_active recordings mic_open bar messages" || status=1
fi
if [ "$only" = uni ]; then
    run_set uni "$here/key_checklist_uni.txt" "$here/key_checklist_uni.expected.txt" \
        "line text marked caret selection composing passed indicator window candidates_head mixed sentence correction language" || status=1
fi
if [ "$only" = all ] && [ -z "$match" ] && [ "$mode" != --update ]; then
    run_laya_smoke || status=1
    run_translator_check || status=1
fi
# A run that typed nothing proved nothing (a --match that selects no case, an empty case file):
# it fails, so that a mistyped pattern cannot look like a green run.
if [ "$total" -eq 0 ]; then
    if [ -n "$match" ]; then
        echo "check.sh: --match '$match' selects no case: nothing was compared" >&2
    else
        echo "check.sh: no case was run: nothing was compared" >&2
    fi
    exit 1
fi
exit "$status"
