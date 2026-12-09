#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# run_in_fresh_tmp_test.sh [WRAPPER]: checks mac/core/tests/laya_model/run_in_fresh_tmp.sh (or
# WRAPPER, a changed copy of it) with small stand-in tests: the exit status, the leftover check (a
# name with spaces is one name), the folder removed, LAYA_MODEL_TEST_KEEP, stdin, and SIGTERM and
# SIGHUP while the test runs. Everything is in a temporary folder; the only processes signalled are
# the ones started here, by pid. Exit status 0 when every check passed, 1 otherwise.
# mac/package/check_scripts.sh runs it.
set -u
here=$(cd "$(dirname "$0")" && pwd)
wrapper=${1:-$here/../../core/tests/laya_model/run_in_fresh_tmp.sh}
[ -f "$wrapper" ] || { echo "FAIL: no wrapper at $wrapper" >&2; exit 1; }
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-freshtmp.XXXXXX") || exit 1
trap '/bin/rm -rf -- "$scratch"' EXIT
unset LAYA_MODEL_TEST_KEEP
failures=0
ok() { echo "ok:   $*"; }
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }
outer=$scratch/outer
/bin/mkdir -p "$outer"
empty_outer() { [ -z "$(/bin/ls -A "$outer")" ]; }

# run SCRIPT: the wrapper around `sh -c SCRIPT`, its TMPDIR the folder `outer`; sets rc, err.
run() {
    TMPDIR=$outer /bin/sh "$wrapper" /bin/sh -c "$1" >"$scratch/out" 2>"$scratch/err"
    rc=$?
    err=$(/bin/cat "$scratch/err")
}

run 'printf %s "$TMPDIR" >"'"$scratch"'/seen"; mkdir "$TMPDIR/d"; rmdir "$TMPDIR/d"'
seen=$(/bin/cat "$scratch/seen")
if [ "$rc" -eq 0 ] && [ -z "$err" ] && empty_outer; then ok "a test that leaves nothing passes, and its folder is removed"
else fail "a clean test: exit $rc, said '$err', outer: $(/bin/ls -A "$outer")"; fi
case $seen in
    "$outer"/laya-model-tmp.*) ok "the test's TMPDIR is a new folder inside the caller's" ;;
    *) fail "the test's TMPDIR was '$seen'" ;;
esac
for status in 7 77; do
    run "exit $status"
    if [ "$rc" -eq "$status" ] && empty_outer; then ok "the test's exit status $status is passed on"
    else fail "exit status $status became $rc"; fi
done

run ': >"$TMPDIR/a name with  spaces"'
if [ "$rc" -eq 1 ] && [ "$(/usr/bin/grep -c . "$scratch/err")" -eq 2 ] &&
    /usr/bin/grep -q -x '  a name with  spaces' "$scratch/err" && empty_outer; then
    ok "a leftover fails the test and is named whole, spaces and all; the folder is removed"
else
    fail "a leftover with spaces: exit $rc, said '$err'"
fi
run ': >"$TMPDIR/left"; exit 77'
if [ "$rc" -eq 1 ]; then ok "a skipped test that left something fails"; else fail "skipped with a leftover: exit $rc"; fi
run ': >"$TMPDIR/left"; exit 7'
if [ "$rc" -eq 7 ] && /usr/bin/grep -q -x '  left' "$scratch/err" && empty_outer; then
    ok "a failed test keeps its status, and its leftover is named"
else
    fail "failed with a leftover: exit $rc, said '$err'"
fi

got=$(echo from-stdin | TMPDIR=$outer /bin/sh "$wrapper" /bin/cat 2>&1)
if [ "$got" = from-stdin ] && empty_outer; then ok "the test reads the caller's stdin"; else fail "stdin: got '$got'"; fi

LAYA_MODEL_TEST_KEEP=1 TMPDIR=$outer /bin/sh "$wrapper" /bin/sh -c ': >"$TMPDIR/kept"' >"$scratch/out" 2>"$scratch/err"
rc=$?
kept=$(/usr/bin/sed -n 's/^run_in_fresh_tmp: LAYA_MODEL_TEST_KEEP=1: the test.s TMPDIR is kept: //p' "$scratch/err")
if [ "$rc" -eq 0 ] && [ -n "$kept" ] && [ -f "$kept/kept" ]; then ok "LAYA_MODEL_TEST_KEEP=1 keeps the folder and says where"
else fail "LAYA_MODEL_TEST_KEEP=1: exit $rc, '$(/bin/cat "$scratch/err")'"; fi
/bin/rm -rf -- "$outer"; /bin/mkdir -p "$outer"

# signalled SIGNAL EXPECTED_STATUS STUBBORN: the wrapper gets SIGNAL while its test runs. The test
# writes its pid and sleeps 20 s (a STUBBORN one ignores SIGTERM first).
signalled() {
    signal=$1 want=$2 stubborn=$3
    /bin/rm -f "$scratch/testpid"
    prefix=
    [ "$stubborn" = no ] || prefix='trap "" TERM; '
    TMPDIR=$outer /bin/sh "$wrapper" /bin/sh -c "$prefix"': >"$TMPDIR/in use"; echo $$ >"'"$scratch"'/testpid.new"; mv "'"$scratch"'/testpid.new" "'"$scratch"'/testpid"; exec /bin/sleep 20' >"$scratch/out" 2>"$scratch/err" &
    wrapper_pid=$!
    i=0
    while [ ! -f "$scratch/testpid" ] && [ "$i" -lt 100 ]; do /bin/sleep 0.1; i=$((i + 1)); done
    test_pid=$(/bin/cat "$scratch/testpid" 2>/dev/null)
    [ -n "$test_pid" ] || { fail "SIG$signal: the stand-in test did not start"; return; }
    started=$(/bin/date +%s)
    kill -"$signal" "$wrapper_pid"
    wait "$wrapper_pid"
    rc=$?
    took=$(($(/bin/date +%s) - started))
    what="SIG$signal"
    [ "$stubborn" = no ] || what="SIG$signal, a test that ignores SIGTERM"
    if [ "$rc" -eq "$want" ] && [ "$took" -lt 10 ]; then ok "$what: the wrapper ends at once with status $want"
    else fail "$what: exit $rc after $took s"; fi
    if empty_outer; then ok "$what: the folder is removed"; else fail "$what: left $(/bin/ls -A "$outer")"; /bin/rm -rf -- "$outer"; /bin/mkdir -p "$outer"; fi
    i=0
    while kill -0 "$test_pid" 2>/dev/null && [ "$i" -lt 30 ]; do /bin/sleep 0.1; i=$((i + 1)); done
    if kill -0 "$test_pid" 2>/dev/null; then
        fail "$what: the test still runs"
        kill -KILL "$test_pid" 2>/dev/null # started above, by this check
    else
        ok "$what: the test was ended"
    fi
}
signalled TERM 143 no
signalled HUP 129 no
signalled TERM 143 yes

if [ "$failures" -eq 0 ]; then
    echo "run_in_fresh_tmp_test: all passed"
    exit 0
fi
echo "run_in_fresh_tmp_test: $failures failed" >&2
exit 1
