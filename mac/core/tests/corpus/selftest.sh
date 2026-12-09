#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Proves that the corpus run and scripts/mac_corpus_diff.py can tell things apart:
#   1. the comparison tool's own unit checks (mac_corpus_diff.py --self-test);
#   2. the corpus run twice gives the same output, and the diff of the two says "same" (exit 0):
#      the run is deterministic and the comparison does not invent differences;
#   3. a deliberately mutated copy of one run (candidates swapped, a committed text changed, a
#      candidate dropped, a comment changed, a case dropped: mac_corpus_diff.py --mutate) is
#      reported (exit 1), and the cases the report names are exactly the mutated ones;
#   4. the corpus does not read the clock: two runs under a fake clock set a year apart are
#      byte for byte equal (and the fake clock does take effect: the same two clocks change the
#      answer of "rq", which is left out of the corpus; macOS only);
#   5. a real difference of the product: the same corpus through SessionManager without the
#      macOS client capabilities (--session --capabilities none) differs from the engine mode in
#      some cases (platform/README.md, "Session mode"), and the diff reports them; so the corpus
#      does reach code that can change an answer.
#
#   selftest.sh --cli PATH/zhiyi-cli --data-dir DIR [--files a.txt,b.txt] [--work DIR]
#
# macOS only (the clock check uses DYLD_INSERT_LIBRARIES).
# Nothing is written outside the work folder (default: a new temporary folder, removed at the end;
# a given one is kept). Exit status: 0 everything behaved, 1 something did not.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
diff_tool=$root/scripts/mac_corpus_diff.py
cli=
data=
files=
work=
keep=0
while [ $# -gt 0 ]; do
    case $1 in
        --cli) cli=${2:?}; shift 2 ;;
        --data-dir) data=${2:?}; shift 2 ;;
        --files) files=${2:?}; shift 2 ;;
        --work) work=${2:?}; keep=1; shift 2 ;;
        *) echo "selftest: unknown argument: $1" >&2; exit 1 ;;
    esac
done
[ -n "$cli" ] && [ -n "$data" ] || { echo "usage: selftest.sh --cli PATH --data-dir DIR [--files LIST] [--work DIR]" >&2; exit 1; }
[ -n "$work" ] || work=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-corpus-selftest.XXXXXX")
/bin/mkdir -p "$work"
[ "$keep" -eq 1 ] || trap '/bin/rm -rf "$work"' EXIT
fail=0
ok() { echo "ok:   $1"; }
bad() { echo "FAIL: $1" >&2; fail=1; }
run() {  # run OUT [extra run_corpus args]
    out=$1; shift
    "$here/run_corpus.sh" --cli "$cli" --data-dir "$data" ${files:+--files "$files"} --out "$out" "$@"
}

/usr/bin/python3 -I "$diff_tool" --self-test >"$work/tool-selftest.txt" 2>&1 && ok "mac_corpus_diff.py --self-test" ||
    { bad "mac_corpus_diff.py --self-test"; /bin/cat "$work/tool-selftest.txt" >&2; }

run "$work/a.jsonl" || { bad "the corpus run a"; exit 1; }
run "$work/b.jsonl" || { bad "the corpus run b"; exit 1; }
cases=$(/usr/bin/wc -l <"$work/a.jsonl" | /usr/bin/tr -d ' ')
[ "$cases" -ge 500 ] || bad "only $cases cases ran (the corpus must have 500 or more)"
if /usr/bin/python3 -I "$diff_tool" "$work/a.jsonl" "$work/b.jsonl" >"$work/same.txt"; then
    ok "two runs of $cases cases: same"
else
    bad "two runs of the same corpus differ"; /bin/cat "$work/same.txt" >&2
fi
/usr/bin/cmp -s "$work/a.jsonl" "$work/b.jsonl" && ok "the two outputs are byte for byte equal" || bad "the two outputs are not byte for byte equal"

/usr/bin/python3 -I "$diff_tool" --mutate "$work/a.jsonl" "$work/m.jsonl" 2>"$work/notes.txt"
if /usr/bin/python3 -I "$diff_tool" "$work/a.jsonl" "$work/m.jsonl" --json "$work/m.json" >"$work/m.txt"; then
    bad "a mutated copy was not reported"
else
    ok "a mutated copy is reported (exit 1)"
fi
/usr/bin/python3 -I - "$work/m.json" "$work/notes.txt" <<'PY' && ok "the report names exactly the mutated cases" || { bad "the report does not name exactly the mutated cases"; /bin/cat "$work/m.txt" >&2; }
import json, sys
report = json.load(open(sys.argv[1]))
named = {(d["file"], d["keys"]) for d in report["different"]} | {(d["file"], d["keys"]) for d in report["only_baseline"]}
mutated = set()
for line in open(sys.argv[2], encoding="utf-8"):
    kind, file, keys = line.rstrip("\n").split(": ", 3)[1:]
    mutated.add((file, keys))
assert len(mutated) == 5, mutated
assert named == mutated, (named ^ mutated)
PY

# 4. the clock (fake_clock.c is the one of the headless checklist)
clock_source=$root/mac/ime/Tests/headless/fixtures/fake_clock.c
if /usr/bin/cc -dynamiclib -o "$work/fake_clock.dylib" "$clock_source" 2>"$work/cc.err"; then
    case_file=$work/rq.txt
    printf 'rq{select:2}\nsj{select:2}\n' >"$case_file"
    for epoch in 1767225600 1798761600; do
        /usr/bin/env HOME="$work" TMPDIR="$work" ZHIYI_HOME="$work" TZ=UTC DYLD_INSERT_LIBRARIES="$work/fake_clock.dylib" \
            ZHIYI_FAKE_TIME=$epoch "$cli" --data-dir "$data" --cases "$case_file" >"$work/rq-$epoch.jsonl"
    done
    if /usr/bin/cmp -s "$work/rq-1767225600.jsonl" "$work/rq-1798761600.jsonl"; then
        bad "the fake clock has no effect on rq (so the clock check below would prove nothing)"
    else
        ok "the fake clock changes the answer of rq"
    fi
    for epoch in 1767225600 1798761600; do
        ( DYLD_INSERT_LIBRARIES="$work/fake_clock.dylib"; ZHIYI_FAKE_TIME=$epoch; TZ=UTC
          export DYLD_INSERT_LIBRARIES ZHIYI_FAKE_TIME TZ
          run "$work/clock-$epoch.jsonl" ) || bad "the corpus run under the clock $epoch"
    done
    /usr/bin/cmp -s "$work/clock-1767225600.jsonl" "$work/clock-1798761600.jsonl" &&
        ok "the corpus answers the same under two different clocks" ||
        bad "the corpus answers differently under two clocks: it reads the clock"
else
    echo "skip: cannot build fake_clock.c ($(/bin/cat "$work/cc.err"))"
fi

run "$work/s.jsonl" --session --capabilities none || { bad "the corpus run in session mode"; exit 1; }
if /usr/bin/python3 -I "$diff_tool" "$work/a.jsonl" "$work/s.jsonl" --ignore passed --quiet >"$work/s.txt"; then
    bad "the session mode run (no capabilities) is not different from the engine mode: the corpus reaches no difference"
else
    ok "the engine mode and the session mode without capabilities differ: $(/bin/cat "$work/s.txt")"
fi
[ "$fail" -eq 0 ] && echo "selftest: all passed" || echo "selftest: FAILED" >&2
exit "$fail"
