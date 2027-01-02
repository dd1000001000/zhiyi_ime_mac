#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks check.sh itself and the phrases fixtures, without building the app (a few seconds):
#
#   mac/ime/Tests/headless/check_selftest.sh
#
# 1. check.sh against a stand-in app: a folder with an Info.plist and an executable that answers
#    each case from key_checklist_m3.expected.txt (as the real app would if nothing changed), or a
#    wrong answer. It must: pass a --match that selects a case, fail when the answer differs, FAIL
#    when --match selects no case (exit 1, "nothing was compared": a mistyped pattern must not look
#    like a green run), refuse --match with --update (exit 2). The stand-in also reads the user
#    default.json check.sh wrote for the case: unless laya.rank, laya.compose and laya.next_words are
#    false there (the pin of the
#    goldens) and the case's @config is in it, its answer differs; a copy of check.sh without the pin
#    must fail.
# 1b. The Laya smoke set against stand-ins: an app without the model is SKIPPED (exit 77 with --set
#    laya; the other sets still decide with --set all); with the "model" (a fake dylib and model file)
#    a stand-in that logs the load and answers passes, and one that does not log the load, logs a
#    failed load, a "disabled:" or a "no n-gram" line, ends with the status of a crash after the load,
#    answers fewer cases than it was given, answers without candidates, or exits 0 without the
#    app's line "the last case is answered" fails. An app that ships the n-gram fails unless the log
#    says the n-gram loaded. A stand-in that logs the load only after that line (the app waits for
#    the load before it exits) is tried again with more cases and passes once the load comes first;
#    one where it never does fails after three tries. A stand-in that ends with the status of a
#    SIGSEGV before the load ended fails at once, without another try. A stand-in reached through a
#    linked folder that logs the unresolved model folder passes. The stand-ins that "crash" exit
#    with status 139, they are not killed by a signal: the scripts see the same status, and macOS
#    writes no crash report and shows no dialog.
#    The hant set on an app without the Traditional data is SKIPPED (exit 77 with --set hant).
# 1c. The run with no --set on an app with the model, with one-case base, m3 and m6 sets of its own:
#    the smoke set runs after them and decides the exit status; not with --match or --update.
# 1d. When the translator check runs, with a stand-in translator_check.py that writes down how it
#    was called: without ZHIYI_TRANSLATOR_SERVER it is not run and check.sh says so (exit 77 with
#    --set translator; a run with no --set passes or fails by the rest); with it, it gets the app,
#    the server and, if set, the model, and its failure fails the run; not with --match or --update.
# 2. The phrases fixtures used by key_checklist_m3.txt are what their names say (CRLF line ends,
#    a UTF-8 BOM, UTF-16LE with a BOM, GBK that is not valid UTF-8) and hold the same phrases as
#    the LF file: a git setting that converted their line ends would otherwise leave the CRLF
#    cases testing nothing.
#
# Everything runs in a temporary folder (HOME and TMPDIR of check.sh are set there too); nothing
# else is written. Exit status 0 when every check passed, 1 otherwise.
set -u
# These would make check.sh run the real translator check; section 1d sets them itself.
unset ZHIYI_TRANSLATOR_SERVER ZHIYI_TRANSLATOR_MODEL
here=$(cd "$(dirname "$0")" && pwd)
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-checkself.XXXXXX") || exit 1
trap '/bin/rm -rf "$scratch"' EXIT
failures=0
ok() { echo "ok:   $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# make_app NAME MODE: a stand-in app; MODE replay (the expected answer) or wrong (text changed).
make_app() {
    app=$scratch/$1.app
    /bin/mkdir -p "$app/Contents/MacOS"
    /bin/cat >"$app/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>ZhiyiAppSupportDir</key><string>ZhiyiStandIn</string></dict></plist>
EOF
    /bin/cat >"$scratch/$1.py" <<EOF
import json, sys
MODE = "$2"
EXPECTED = "$here/key_checklist_m3.expected.txt"
case = open(sys.argv[sys.argv.index("--cases") + 1], encoding="utf-8").read().rstrip("\n")
for line in open(EXPECTED, encoding="utf-8"):
    row = json.loads(line)
    if row["line"] == case:
        break
else:
    sys.exit("stand-in app: no expected row for " + case)
# The case's user default.json (check.sh writes it): the model pinned off, the @config kept.
import os
user = os.path.join(os.environ["HOME"], "Library/Application Support/ZhiyiStandIn/default.json")
try:
    written = json.load(open(user, encoding="utf-8"))
except (OSError, ValueError):
    written = {}
pinned = isinstance(written.get("laya"), dict) and all(written["laya"].get(k) is False for k in ("rank", "compose", "next_words"))
def contains(big, small):
    if isinstance(small, dict):
        return isinstance(big, dict) and all(k in big and contains(big[k], v) for k, v in small.items())
    return big == small
kept = contains(written, row.get("config", {}))
head = row["candidates_head"]
out = {k: row[k] for k in ("line", "text", "marked", "composing", "passed", "indicator", "window",
                           "preedit_window", "highlighted", "labels", "page", "extent", "page_buttons")}
out["candidates"] = head + ["(more)"] * (row["candidate_count"] - len(head))
if MODE == "wrong":
    out["text"] += "X"
if not pinned:
    out["text"] += " (laya not pinned off)"
if not kept:
    out["text"] += " (@config lost)"
print(json.dumps(out, ensure_ascii=False))
EOF
    printf '#!/bin/sh\nexec /usr/bin/python3 -I "%s" "$@"\n' "$scratch/$1.py" >"$app/Contents/MacOS/standin"
    /bin/chmod +x "$app/Contents/MacOS/standin"
}

# run_check OUT_PREFIX ARGS...: check.sh with a temporary HOME and TMPDIR; sets rc.
run_check() {
    prefix=$1
    shift
    /bin/mkdir -p "$scratch/home/tmp"
    HOME=$scratch/home TMPDIR=$scratch/home/tmp "$here/check.sh" "$@" >"$prefix.out" 2>"$prefix.err"
    rc=$?
}

make_app replay replay
make_app wrong wrong
replay=$scratch/replay.app
wrong=$scratch/wrong.app

# A case that is in the m3 set once (the preview preedit block).
one='^wohenhao5$'
run_check "$scratch/r1" "$replay" --set m3 --match "$one"
if [ "$rc" -eq 0 ] && /usr/bin/grep -q '^check.sh: 1 m3 key cases match$' "$scratch/r1.out"; then
    ok "--match that selects one case: it runs and matches (exit 0)"
else
    fail "--match '$one' with the replaying stand-in: exit $rc"; /bin/cat "$scratch/r1.out" "$scratch/r1.err" >&2
fi

run_check "$scratch/r2" "$replay" --match "$one"
if [ "$rc" -eq 0 ] && /usr/bin/grep -q '^check.sh: 1 m3 key cases match$' "$scratch/r2.out"; then
    ok "--match over both sets: no base case, one m3 case (exit 0)"
else
    fail "--match '$one' over both sets: exit $rc"; /bin/cat "$scratch/r2.out" "$scratch/r2.err" >&2
fi

run_check "$scratch/w1" "$wrong" --set m3 --match "$one"
if [ "$rc" -eq 1 ] && /usr/bin/grep -q 'differs from the expected file' "$scratch/w1.err"; then
    ok "a different answer fails (exit 1)"
else
    fail "a different answer: exit $rc"; /bin/cat "$scratch/w1.out" "$scratch/w1.err" >&2
fi

for set in m3 base m6 all; do
    run_check "$scratch/z-$set" "$replay" --set "$set" --match 'zzzqqq_no_such_case'
    if [ "$rc" -eq 1 ] && /usr/bin/grep -q 'selects no case: nothing was compared' "$scratch/z-$set.err" &&
        ! /usr/bin/grep -q 'key cases match' "$scratch/z-$set.out"; then
        ok "--set $set --match that selects nothing fails (exit 1)"
    else
        fail "--set $set --match that selects nothing: exit $rc"
        /bin/cat "$scratch/z-$set.out" "$scratch/z-$set.err" >&2
    fi
done

run_check "$scratch/u1" "$replay" --update --match "$one"
if [ "$rc" -eq 2 ]; then
    ok "--match with --update is refused (exit 2)"
else
    fail "--match with --update: exit $rc"
fi

# The pin: a case with an @config (its expected row records it) passes only when check.sh wrote the
# @config AND the three laya switches false into the case's user default.json.
cfg_case='^nihao\{tab\}$'
run_check "$scratch/p1" "$replay" --set m3 --match "$cfg_case"
if [ "$rc" -eq 0 ] && /usr/bin/grep -q '^check.sh: 1 m3 key cases match$' "$scratch/p1.out"; then
    ok "a case with an @config: its user default.json has the @config and the laya switches false (exit 0)"
else
    fail "the pin with an @config case: exit $rc"; /bin/cat "$scratch/p1.out" "$scratch/p1.err" >&2
fi
# A copy of check.sh without the pin (the line that sets the laya switches) must fail on the same case.
/bin/mkdir -p "$scratch/nopin"
/bin/cp -R "$here/" "$scratch/nopin/"
/usr/bin/sed -i '' '/config.setdefault("laya", {}).update(rank=False, compose=False, next_words=False)/d' "$scratch/nopin/check.sh"
if /usr/bin/cmp -s "$here/check.sh" "$scratch/nopin/check.sh"; then
    fail "the mutant of check.sh without the pin differs from check.sh"
fi
for mutant_case in "$cfg_case" "$one"; do
    /bin/mkdir -p "$scratch/home/tmp"
    HOME=$scratch/home TMPDIR=$scratch/home/tmp "$scratch/nopin/check.sh" "$replay" --set m3 --match "$mutant_case" \
        >"$scratch/np.out" 2>"$scratch/np.err"
    if [ $? -eq 1 ] && /usr/bin/grep -q 'laya not pinned off' "$scratch/np.err"; then
        ok "mutant: check.sh without the pin fails on '$mutant_case' (the check above can fail)"
    else
        fail "mutant: check.sh without the pin still passes on '$mutant_case'"; /bin/cat "$scratch/np.out" "$scratch/np.err" >&2
    fi
done

# ---- 1b. the Laya smoke set ----
# make_laya_app NAME MODE [model|ngram]: a stand-in for --set laya. MODE: good (logs the load, answers
# every case with a candidate), noload (never logs the load), failed (logs a failed load), disabled
# and nongramline (good, and also the engine's "disabled:" or "no n-gram" line), short (good, but the
# last case is not answered; exit 0), crash (logs the load, answers, then exits 139), empty (no
# candidates), withngram (good, and logs the n-gram load), unresolved (good, but logs the model folder
# as it was reached, links and all), late (logs the load after the last-case line when it gets fewer
# than 30 cases; good otherwise), toolate (always after it), nomarker (good, but no last-case line),
# inflight (exits 139 before any log line or answer).
# "model" gives it the files of an app with the model; "ngram" those and
# Contents/Resources/ngram/zh.ngram.
# "Exits 139" is os._exit(128 + SIGSEGV): what the shell reports for a death by SIGSEGV, without one
# (a real one makes macOS write a crash report and show "Python quit unexpectedly").
make_laya_app() {
    lapp=$scratch/$1.app
    /bin/mkdir -p "$lapp/Contents/MacOS"
    /bin/cp "$replay/Contents/Info.plist" "$lapp/Contents/Info.plist"
    if [ "${3:-}" = model ] || [ "${3:-}" = ngram ]; then
        /bin/mkdir -p "$lapp/Contents/Frameworks" "$lapp/Contents/Resources/laya"
        : >"$lapp/Contents/Frameworks/libonnxruntime.dylib"
        : >"$lapp/Contents/Resources/laya/laya.feather.onnx"
    fi
    if [ "${3:-}" = ngram ]; then
        /bin/mkdir -p "$lapp/Contents/Resources/ngram"
        : >"$lapp/Contents/Resources/ngram/zh.ngram"
    fi
    /bin/cat >"$scratch/$1.py" <<EOF
import json, os, signal, sys
MODE = "$2"
def die_like_a_crash():
    os._exit(128 + signal.SIGSEGV)
APP = sys.argv[1].rsplit("/Contents/MacOS/", 1)[0]
cases = [l.rstrip("\n") for l in open(sys.argv[sys.argv.index("--cases") + 1], encoding="utf-8")]
assert os.environ.get("ZHIYI_LOG_STDERR") == "1", "the smoke set runs with the engine's log"
laya = os.path.realpath(APP) + "/Contents/Resources/laya"
if MODE == "unresolved":
    laya = APP + "/Contents/Resources/laya"
    assert os.path.realpath(APP) != APP, "the unresolved stand-in must be reached through a link"
if MODE == "inflight":
    die_like_a_crash()
late = MODE == "toolate" or (MODE == "late" and len(cases) < 30)
loaded_line = "[ZhiyiIME][laya] model loaded from " + laya + " in 1 ms (stand-in)\n"
if not late and MODE in ("good", "crash", "empty", "withngram", "unresolved", "late", "disabled",
                         "nongramline", "short", "nomarker"):
    sys.stderr.write(loaded_line)
if MODE == "withngram":
    sys.stderr.write("[ZhiyiIME][laya] n-gram loaded from " + os.path.realpath(APP) + "/Contents/Resources/ngram/zh.ngram (75 MB)\n")
if MODE == "failed":
    sys.stderr.write("[ZhiyiIME][laya] failed to load model from " + laya + ": stand-in\n")
if MODE == "disabled":
    sys.stderr.write("[ZhiyiIME][laya] disabled: stand-in.json not found (model dir " + laya + ")\n")
if MODE == "nongramline":
    sys.stderr.write("[ZhiyiIME][laya] no n-gram: stand-in.ngram missing or not a .ngram file\n")
if MODE == "short":
    cases = cases[:-1]
for case in cases:
    cands = [] if MODE == "empty" else ["候选"]
    print(json.dumps({"line": case, "composing": True, "candidates": cands}, ensure_ascii=False))
sys.stdout.flush()
if MODE != "nomarker":
    sys.stderr.write("headless-typing: the last case is answered\n")
if late:
    sys.stderr.write(loaded_line)
sys.stderr.flush()
if MODE == "crash":
    die_like_a_crash()
EOF
    printf '#!/bin/sh\nexec /usr/bin/python3 -I "%s" "$0" "$@"\n' "$scratch/$1.py" >"$lapp/Contents/MacOS/standin"
    /bin/chmod +x "$lapp/Contents/MacOS/standin"
}
make_laya_app lnomodel good
run_check "$scratch/l0" "$scratch/lnomodel.app" --set laya
if [ "$rc" -eq 77 ] && /usr/bin/grep -q 'laya smoke set SKIPPED: the app has no Laya model' "$scratch/l0.out"; then
    ok "--set laya on an app without the model: SKIPPED, and says so (exit 77)"
else
    fail "--set laya without the model: exit $rc"; /bin/cat "$scratch/l0.out" "$scratch/l0.err" >&2
fi
# The hant set (issue #62) on an app without the Traditional data: SKIPPED, and said so.
run_check "$scratch/h0" "$scratch/lnomodel.app" --set hant
if [ "$rc" -eq 77 ] && /usr/bin/grep -q 'hant set SKIPPED: the app has no Traditional data' "$scratch/h0.out"; then
    ok "--set hant on an app without the Traditional data: SKIPPED, and says so (exit 77)"
else
    fail "--set hant without the Traditional data: exit $rc"; /bin/cat "$scratch/h0.out" "$scratch/h0.err" >&2
fi
make_laya_app lgood good model
LAYA_SMOKE_CASES=12 run_check "$scratch/l1" "$scratch/lgood.app" --set laya
if [ "$rc" -eq 0 ] && /usr/bin/grep -q 'laya smoke set passed: 12 cases' "$scratch/l1.out"; then
    ok "--set laya with the model: a stand-in that loads it and answers passes (exit 0)"
else
    fail "--set laya, good stand-in: exit $rc"; /bin/cat "$scratch/l1.out" "$scratch/l1.err" >&2
fi
for bad in noload failed disabled nongramline short crash empty nomarker; do
    make_laya_app "l$bad" "$bad" model
    LAYA_SMOKE_CASES=4 run_check "$scratch/l-$bad" "$scratch/l$bad.app" --set laya
    case $bad in
        noload) reason='did not load' ;; failed) reason='the log says: .*failed to load model' ;;
        disabled) reason='the log says: .*\[laya\] disabled: ' ;; nongramline) reason='the log says: .*\[laya\] no n-gram: ' ;;
        short) reason='3 of 4 cases answered' ;;
        crash) reason='exited with status 139' ;; empty) reason='no candidate' ;;
        nomarker) reason='the log has no line .*the last case is answered' ;;
    esac
    if [ "$rc" -eq 1 ] && /usr/bin/grep -q "laya smoke set FAILED.*$reason" "$scratch/l-$bad.err"; then
        ok "--set laya with the model: a stand-in that $bad fails (exit 1)"
    else
        fail "--set laya, $bad stand-in: exit $rc"; /bin/cat "$scratch/l-$bad.out" "$scratch/l-$bad.err" >&2
    fi
done
if /usr/bin/grep -q 'did not load within 36 cases (3 tries)' "$scratch/l-noload.err"; then
    ok "--set laya: a model that never loads is tried three times (4, 12, 36 cases)"
else
    fail "--set laya: the retries of a model that does not load"; /bin/cat "$scratch/l-noload.out" >&2
fi
# The n-gram: an app that ships it passes only when the log says it loaded.
make_laya_app lngrammissing good ngram
LAYA_SMOKE_CASES=4 run_check "$scratch/l-ngm" "$scratch/lngrammissing.app" --set laya
if [ "$rc" -eq 1 ] && /usr/bin/grep -q 'laya smoke set FAILED: the model loaded without its n-gram' "$scratch/l-ngm.err"; then
    ok "--set laya, an app with the n-gram: a stand-in whose log does not say the n-gram loaded fails (exit 1)"
else
    fail "--set laya, n-gram not loaded: exit $rc"; /bin/cat "$scratch/l-ngm.out" "$scratch/l-ngm.err" >&2
fi
make_laya_app lngram withngram ngram
LAYA_SMOKE_CASES=4 run_check "$scratch/l-ng" "$scratch/lngram.app" --set laya
if [ "$rc" -eq 0 ] && /usr/bin/grep -q 'laya smoke set passed: 4 cases' "$scratch/l-ng.out"; then
    ok "--set laya, an app with the n-gram: a stand-in that loads both passes (exit 0)"
else
    fail "--set laya, n-gram loaded: exit $rc"; /bin/cat "$scratch/l-ng.out" "$scratch/l-ng.err" >&2
fi
# A load that ends only after the last case (the app waits for it before it exits): not loaded in
# time, so tried again with more cases.
make_laya_app llate late model
LAYA_SMOKE_CASES=4 run_check "$scratch/l-late" "$scratch/llate.app" --set laya
if [ "$rc" -eq 0 ] && /usr/bin/grep -q 'laya smoke set passed: 36 cases' "$scratch/l-late.out" &&
    [ "$(/usr/bin/grep -c 'the model had not loaded by case [0-9]*; again with' "$scratch/l-late.out")" -eq 2 ]; then
    ok "--set laya: a load logged after the last case (4 and 12 cases) is tried again and passes with 36"
else
    fail "--set laya, load after the last case then in time: exit $rc"; /bin/cat "$scratch/l-late.out" "$scratch/l-late.err" >&2
fi
make_laya_app ltoolate toolate model
LAYA_SMOKE_CASES=4 run_check "$scratch/l-tool" "$scratch/ltoolate.app" --set laya
if [ "$rc" -eq 1 ] && /usr/bin/grep -q 'did not load within 36 cases (3 tries)' "$scratch/l-tool.err"; then
    ok "--set laya: a load that always ends after the last case fails after three tries"
else
    fail "--set laya, load always after the last case: exit $rc"; /bin/cat "$scratch/l-tool.out" "$scratch/l-tool.err" >&2
fi
# A death before the load is a failure at once: no crash is excused.
make_laya_app linflight inflight model
LAYA_SMOKE_CASES=4 run_check "$scratch/l-infl" "$scratch/linflight.app" --set laya
if [ "$rc" -eq 1 ] && /usr/bin/grep -q 'laya smoke set FAILED: the app exited with status 139' "$scratch/l-infl.err" &&
    ! /usr/bin/grep -q 'again with' "$scratch/l-infl.out"; then
    ok "--set laya: a stand-in that crashes while its model loads fails at once, with no second try"
else
    fail "--set laya, crash while loading: exit $rc"; /bin/cat "$scratch/l-infl.out" "$scratch/l-infl.err" >&2
fi
# Through a linked folder: the engine logs the folder it was given; it is compared through the links.
/bin/ln -s "$scratch" "$scratch/linked"
make_laya_app lunres unresolved model
LAYA_SMOKE_CASES=4 run_check "$scratch/l-unres" "$scratch/linked/lunres.app" --set laya
if [ "$rc" -eq 0 ] && /usr/bin/grep -q 'laya smoke set passed: 4 cases' "$scratch/l-unres.out"; then
    ok "--set laya: an app reached through a linked folder that logs the unresolved model folder passes"
else
    fail "--set laya through a linked folder: exit $rc"; /bin/cat "$scratch/l-unres.out" "$scratch/l-unres.err" >&2
fi
run_check "$scratch/l2" "$scratch/lgood.app" --set laya --match x
if [ "$rc" -eq 2 ]; then ok "--set laya with --match is refused (exit 2)"; else fail "--set laya --match: exit $rc"; fi

# The stand-ins that stand for a crash must not BE one: run them directly and look at how they ended.
# subprocess reports a death by signal as a negative number; an exit status as itself.
printf 'x\n' >"$scratch/one-case.txt"
for dying in lcrash linflight; do
    how=$(ZHIYI_LOG_STDERR=1 /usr/bin/python3 -I -c '
import subprocess, sys
print(subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode)
' "$scratch/$dying.app/Contents/MacOS/standin" --headless-typing --cases "$scratch/one-case.txt")
    if [ "$how" = 139 ]; then
        ok "the stand-in $dying exits with status 139 and is not killed by a signal (no crash report)"
    else
        fail "the stand-in $dying ended with $how (139 wanted; a negative number is a death by signal)"
    fi
done

# ---- 1c. every set (no --set) on an app with the model ----
# A copy of this folder whose base, m3 and m6 sets have one case each (rows of the real expected
# files; base and m3: without @config, @file or @clock; m6, whose rows all have them: with those
# taken out), so that the whole default run takes a moment. The stand-in replays them; in the smoke set (ZHIYI_LOG_STDERR) it logs the load and answers, with candidates
# (MODE good) or without (MODE empty).
all=$scratch/allsets
/bin/mkdir -p "$all"
/bin/cp -R "$here/" "$all/"
/usr/bin/python3 -I - "$all" <<'EOF' || { fail "the one-case sets cannot be made"; }
import json, os, sys
folder = sys.argv[1]
used = set()
for name in ("key_checklist", "key_checklist_m3"):
    for line in open(os.path.join(folder, name + ".expected.txt"), encoding="utf-8"):
        row = json.loads(line)
        if not any(k in row for k in ("config", "files", "clock")) and row["line"] not in used:
            break
    else:
        sys.exit("no plain row in " + name)
    used.add(row["line"])
    open(os.path.join(folder, name + ".txt"), "w", encoding="utf-8").write(row["line"] + "\n")
    open(os.path.join(folder, name + ".expected.txt"), "w", encoding="utf-8").write(line)
for line in open(os.path.join(folder, "key_checklist_m6.expected.txt"), encoding="utf-8"):
    row = json.loads(line)
    if row["line"] not in used:
        break
else:
    sys.exit("no row for the m6 set")
for key in ("config", "files", "clock"):
    row.pop(key, None)
open(os.path.join(folder, "key_checklist_m6.txt"), "w", encoding="utf-8").write(row["line"] + "\n")
open(os.path.join(folder, "key_checklist_m6.expected.txt"), "w", encoding="utf-8").write(
    json.dumps(row, ensure_ascii=False, sort_keys=True) + "\n")
EOF
# make_all_app NAME MODE: MODE of the smoke set: good or empty.
make_all_app() {
    aapp=$scratch/$1.app
    /bin/mkdir -p "$aapp/Contents/MacOS" "$aapp/Contents/Frameworks" "$aapp/Contents/Resources/laya"
    /bin/cp "$replay/Contents/Info.plist" "$aapp/Contents/Info.plist"
    : >"$aapp/Contents/Frameworks/libonnxruntime.dylib"
    : >"$aapp/Contents/Resources/laya/laya.feather.onnx"
    /bin/cat >"$scratch/$1.py" <<EOF
import json, os, sys
MODE = "$2"
APP = sys.argv[1].rsplit("/Contents/MacOS/", 1)[0]
cases = [l.rstrip("\n") for l in open(sys.argv[sys.argv.index("--cases") + 1], encoding="utf-8")]
if os.environ.get("ZHIYI_LOG_STDERR") == "1":
    sys.stderr.write("[ZhiyiIME][laya] model loaded from " + os.path.realpath(APP) + "/Contents/Resources/laya in 1 ms (stand-in)\n")
    for case in cases:
        print(json.dumps({"line": case, "composing": True, "candidates": [] if MODE == "empty" else ["候选"]}, ensure_ascii=False))
    sys.stdout.flush()
    sys.stderr.write("headless-typing: the last case is answered\n")
    sys.exit(0)
for name in ("key_checklist", "key_checklist_m3", "key_checklist_m6"):
    row = json.loads(open("$all/" + name + ".expected.txt", encoding="utf-8").readline())
    if row["line"] == cases[0]:
        break
else:
    sys.exit("stand-in app: no expected row for " + cases[0])
out = {k: v for k, v in row.items() if k not in ("candidate_count", "candidates_head")}
if "candidate_count" in row:
    out["candidates"] = row["candidates_head"] + ["(more)"] * (row["candidate_count"] - len(row["candidates_head"]))
print(json.dumps(out, ensure_ascii=False))
EOF
    printf '#!/bin/sh\nexec /usr/bin/python3 -I "%s" "$0" "$@"\n' "$scratch/$1.py" >"$aapp/Contents/MacOS/standin"
    /bin/chmod +x "$aapp/Contents/MacOS/standin"
}
# run_all OUT_PREFIX APP ARGS...: the check.sh of the one-case copy; sets rc.
run_all() {
    prefix=$1
    shift
    /bin/mkdir -p "$scratch/home/tmp"
    HOME=$scratch/home TMPDIR=$scratch/home/tmp LAYA_SMOKE_CASES=4 "$all/check.sh" "$@" >"$prefix.out" 2>"$prefix.err"
    rc=$?
}
all_match() { # prefix
    /usr/bin/grep -q '^check.sh: 1 base key cases match$' "$1.out" && /usr/bin/grep -q '^check.sh: 1 m3 key cases match$' "$1.out" &&
        /usr/bin/grep -q '^check.sh: 1 m6 key cases match$' "$1.out"
}
make_all_app allgood good
make_all_app allempty empty
run_all "$scratch/a1" "$scratch/allgood.app"
if [ "$rc" -eq 0 ] && all_match "$scratch/a1" && /usr/bin/grep -q 'laya smoke set passed: 4 cases' "$scratch/a1.out"; then
    ok "no --set on an app with the model: base, m3, m6 and the smoke set run and pass (exit 0)"
else
    fail "no --set, all good: exit $rc"; /bin/cat "$scratch/a1.out" "$scratch/a1.err" >&2
fi
run_all "$scratch/a2" "$scratch/allempty.app"
if [ "$rc" -eq 1 ] && all_match "$scratch/a2" && /usr/bin/grep -q 'laya smoke set FAILED.*no candidate' "$scratch/a2.err"; then
    ok "no --set: base, m3 and m6 match, the smoke set fails, and so does the run (exit 1)"
else
    fail "no --set with a failing smoke set: exit $rc"; /bin/cat "$scratch/a2.out" "$scratch/a2.err" >&2
fi
base_line=$(/usr/bin/head -n 1 "$all/key_checklist.txt")
pattern=$(/usr/bin/python3 -I -c 'import re, sys; print("^" + re.escape(sys.argv[1]) + "$")' "$base_line")
run_all "$scratch/a3" "$scratch/allempty.app" --match "$pattern"
if [ "$rc" -eq 0 ] && ! /usr/bin/grep -q 'laya smoke' "$scratch/a3.out" "$scratch/a3.err"; then
    ok "--match over every set does not run the smoke set (exit 0)"
else
    fail "--match and the smoke set: exit $rc"; /bin/cat "$scratch/a3.out" "$scratch/a3.err" >&2
fi
# The expected files of an app with the n-grams are the .ngram ones, and only those.
make_all_app allngram good
/bin/mkdir -p "$scratch/allngram.app/Contents/Resources/ngram"
: >"$scratch/allngram.app/Contents/Resources/ngram/zh.ngram"
/bin/cp "$all/key_checklist.expected.txt" "$all/key_checklist.ngram.expected.txt"
run_all "$scratch/a5" "$scratch/allngram.app" --set base
/usr/bin/sed -e 's/"text": "/&X/' "$all/key_checklist.expected.txt" >"$all/key_checklist.ngram.expected.txt"
first=$rc
run_all "$scratch/a6" "$scratch/allngram.app" --set base
second=$rc
run_all "$scratch/a7" "$scratch/allgood.app" --set base
if [ "$first" -eq 0 ] && [ "$second" -eq 1 ] && [ "$rc" -eq 0 ] && /usr/bin/grep -q 'differs from the expected file' "$scratch/a6.err"; then
    ok "an app with the n-grams is compared with the .ngram expected file, one without them with the other"
else
    fail "the two expected files: exits $first, $second and $rc (0, 1 and 0 wanted)"; /bin/cat "$scratch/a5.err" "$scratch/a6.err" "$scratch/a7.err" >&2
fi
run_all "$scratch/a4" "$scratch/allempty.app" --update
if [ "$rc" -eq 0 ] && /usr/bin/grep -q 'wrote 1 base cases' "$scratch/a4.out" && ! /usr/bin/grep -q 'laya smoke' "$scratch/a4.out" "$scratch/a4.err"; then
    ok "--update over every set does not run the smoke set (exit 0)"
else
    fail "--update and the smoke set: exit $rc"; /bin/cat "$scratch/a4.out" "$scratch/a4.err" >&2
fi

# ---- 1d. the translator check ----
# The one-case copy of 1c again, with a stand-in translator_check.py: it appends its arguments to
# translator.calls and ends with the status in translator.status.
/bin/cat >"$all/translator_check.py" <<'EOF'
import json, os, sys
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "translator.calls"), "a", encoding="utf-8") as calls:
    calls.write(json.dumps(sys.argv[1:]) + "\n")
sys.exit(int(open(os.path.join(here, "translator.status")).read()))
EOF
# translator_calls: how often the stand-in ran since the last look, and with what (the last time).
translator_calls() {
    calls=0
    last_call=
    if [ -f "$all/translator.calls" ]; then
        calls=$(/usr/bin/grep -c . "$all/translator.calls")
        last_call=$(/usr/bin/tail -n 1 "$all/translator.calls")
        /bin/rm -f "$all/translator.calls"
    fi
}
printf '0' >"$all/translator.status"
good=$scratch/allgood.app

run_all "$scratch/t1" "$good" --set translator
translator_calls
if [ "$rc" -eq 77 ] && [ "$calls" -eq 0 ] && /usr/bin/grep -q '^check.sh: translator check NOT RUN: set ZHIYI_TRANSLATOR_SERVER' "$scratch/t1.out"; then
    ok "--set translator without ZHIYI_TRANSLATOR_SERVER: not run, and says so (exit 77)"
else
    fail "--set translator without a server: exit $rc, $calls calls"; /bin/cat "$scratch/t1.out" "$scratch/t1.err" >&2
fi
run_all "$scratch/t2" "$good"
translator_calls
if [ "$rc" -eq 0 ] && [ "$calls" -eq 0 ] && all_match "$scratch/t2" && /usr/bin/grep -q 'translator check NOT RUN' "$scratch/t2.out"; then
    ok "no --set without ZHIYI_TRANSLATOR_SERVER: the rest decides (exit 0), and it says the translator was not checked"
else
    fail "no --set without a server: exit $rc, $calls calls"; /bin/cat "$scratch/t2.out" "$scratch/t2.err" >&2
fi
ZHIYI_TRANSLATOR_SERVER="$scratch/a server" run_all "$scratch/t3" "$good" --set translator
translator_calls
if [ "$rc" -eq 0 ] && [ "$calls" -eq 1 ] && [ "$last_call" = "[\"$good\", \"--server\", \"$scratch/a server\"]" ] &&
    /usr/bin/grep -q 'translator check passed (with the stand-in server: no real model was run)' "$scratch/t3.out"; then
    ok "--set translator with a server: the check runs with the app and the server, no model (exit 0)"
else
    fail "--set translator with a server: exit $rc, $calls calls $last_call"; /bin/cat "$scratch/t3.out" "$scratch/t3.err" >&2
fi
ZHIYI_TRANSLATOR_SERVER=/s ZHIYI_TRANSLATOR_MODEL="$scratch/a model.gguf" run_all "$scratch/t4" "$good" --set translator
translator_calls
if [ "$rc" -eq 0 ] && [ "$last_call" = "[\"$good\", \"--server\", \"/s\", \"--model\", \"$scratch/a model.gguf\"]" ] &&
    /usr/bin/grep -q 'translator check passed (with the model of ZHIYI_TRANSLATOR_MODEL)' "$scratch/t4.out"; then
    ok "--set translator with a model: it is passed on (exit 0)"
else
    fail "--set translator with a model: exit $rc, call $last_call"; /bin/cat "$scratch/t4.out" "$scratch/t4.err" >&2
fi
ZHIYI_TRANSLATOR_SERVER=/s run_all "$scratch/t5" "$good"
translator_calls
if [ "$rc" -eq 0 ] && [ "$calls" -eq 1 ] && all_match "$scratch/t5" && /usr/bin/grep -q 'translator check passed' "$scratch/t5.out"; then
    ok "no --set with a server: the translator check runs after the sets (exit 0)"
else
    fail "no --set with a server: exit $rc, $calls calls"; /bin/cat "$scratch/t5.out" "$scratch/t5.err" >&2
fi
printf '1' >"$all/translator.status"
for with in all translator; do
    ZHIYI_TRANSLATOR_SERVER=/s run_all "$scratch/t6" "$good" --set "$with"
    translator_calls
    if [ "$rc" -eq 1 ] && [ "$calls" -eq 1 ] && /usr/bin/grep -q '^check.sh: translator check FAILED$' "$scratch/t6.err"; then
        ok "a failing translator check fails the run (--set $with, exit 1)"
    else
        fail "a failing translator check (--set $with): exit $rc, $calls calls"; /bin/cat "$scratch/t6.out" "$scratch/t6.err" >&2
    fi
done
ZHIYI_TRANSLATOR_SERVER=/s run_all "$scratch/t7" "$good" --match "$pattern"
translator_calls
if [ "$rc" -eq 0 ] && [ "$calls" -eq 0 ]; then
    ok "--match over every set does not run the translator check (exit 0)"
else
    fail "--match and the translator check: exit $rc, $calls calls"; /bin/cat "$scratch/t7.out" "$scratch/t7.err" >&2
fi
ZHIYI_TRANSLATOR_SERVER=/s run_all "$scratch/t8" "$good" --set translator --update
translator_calls
if [ "$rc" -eq 2 ] && [ "$calls" -eq 0 ]; then
    ok "--set translator with --update is refused (exit 2)"
else
    fail "--set translator --update: exit $rc, $calls calls"
fi

# ---- the phrases fixtures ----
/usr/bin/python3 -I - "$here/fixtures" <<'EOF' || failures=$((failures + 1))
import os, sys
folder = sys.argv[1]
def read(name):
    return open(os.path.join(folder, name), "rb").read()
bad = []
def expect(name, condition):
    print(("ok:   " if condition else "FAIL: ") + name)
    if not condition:
        bad.append(name)
def phrases(text):  # the phrase lines, comments left out
    return [l for l in text.split("\n") if l and not l.startswith(";")]
lf = read("key_checklist_m3.phrases.ini")
expect("key_checklist_m3.phrases.ini: UTF-8, LF only", b"\r" not in lf and not lf.startswith(b"\xef\xbb\xbf"))
want = phrases(lf.decode("utf-8"))
files = {
    "phrases_windows_crlf.ini": (b"", "utf-8"),
    "phrases_utf8_bom_crlf.ini": (b"\xef\xbb\xbf", "utf-8"),
    "phrases_utf16le_crlf.ini": (b"\xff\xfe", "utf-16-le"),
    "phrases_gbk_crlf.ini": (b"", "gbk"),
}
for name, (bom, encoding) in files.items():
    data = read(name)
    expect(f"{name}: starts with {bom.hex() or 'no BOM'}", data.startswith(bom) and
           (bom or not data.startswith((b"\xef\xbb\xbf", b"\xff\xfe"))))
    text = data[len(bom):].decode(encoding)
    lines = text.split("\n")
    expect(f"{name}: every line ends in CRLF", text.endswith("\r\n") and
           all(l.endswith("\r") for l in lines[:-1]) and lines[-1] == "")
    expect(f"{name}: the same phrases as the LF file", phrases(text.replace("\r\n", "\n")) == want)
    if bom:  # the first line is a phrase, so that a BOM left in place breaks it
        expect(f"{name}: the first line after the BOM is a phrase", text.split("\r\n")[0] == want[0])
gbk = read("phrases_gbk_crlf.ini")
try:
    gbk.decode("utf-8")
    expect("phrases_gbk_crlf.ini is not valid UTF-8 (so the GBK branch is the one that reads it)", False)
except UnicodeDecodeError:
    expect("phrases_gbk_crlf.ini is not valid UTF-8 (so the GBK branch is the one that reads it)", True)
sys.exit(1 if bad else 0)
EOF

if [ "$failures" -eq 0 ]; then
    echo "check_selftest: all passed"
    exit 0
fi
echo "check_selftest: $failures failed" >&2
exit 1
