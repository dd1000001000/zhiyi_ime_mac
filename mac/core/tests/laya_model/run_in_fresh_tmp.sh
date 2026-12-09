#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# run_in_fresh_tmp.sh TEST [ARGS...]: runs one laya_model test (CMakeLists.txt here registers every
# test through this script) with TMPDIR at a new empty folder, and fails when the test leaves
# anything in it: the tests make their folders with mkdtemp under TMPDIR and must remove them at
# exit (laya_model_util.h remove_at_exit). The folder is removed afterwards, so a run leaves nothing
# in the caller's TMPDIR. When this script gets SIGHUP, SIGINT or SIGTERM, it ends the test (SIGTERM,
# SIGKILL half a second later), removes the folder and exits 128 + the signal. A SIGKILL of this
# script cannot be caught: the folder stays then. That is what ctest sends on a timeout, unless the
# test has the property TIMEOUT_SIGNAL_NAME (CMake 3.27).
#
# Exit status: the test's own (77, skipped, included); 1 when the test passed or was skipped but
# left something behind (it is named). LAYA_MODEL_TEST_KEEP=1 (the tests keep their folders then)
# turns the check off and keeps the folder; its path is printed.
#
# mac/package/tests/run_in_fresh_tmp_test.sh checks this script (mac/package/check_scripts.sh runs it).
set -u
base=${TMPDIR:-/private/tmp}
fresh=
child=
remove_fresh() {
    [ -z "$fresh" ] || [ "${LAYA_MODEL_TEST_KEEP:-}" = 1 ] || /bin/rm -rf -- "$fresh"
}
# ended SIGNAL: only the test this script started is signalled, by its pid.
ended() {
    trap '' HUP INT TERM
    if [ -n "$child" ]; then
        kill -TERM "$child" 2>/dev/null
        looks=0
        while [ "$looks" -lt 5 ] && kill -0 "$child" 2>/dev/null; do
            /bin/sleep 0.1
            looks=$((looks + 1))
        done
        kill -KILL "$child" 2>/dev/null
        wait "$child" 2>/dev/null
    fi
    exit $((128 + $1))
}
trap remove_fresh EXIT
trap 'ended 1' HUP
trap 'ended 2' INT
trap 'ended 15' TERM
fresh=$(/usr/bin/mktemp -d "$base/laya-model-tmp.XXXXXX") || exit 1
# In the background and waited for: a shell runs a trap only after a foreground command has ended.
# (fd 3: a background command would get /dev/null as its stdin.)
exec 3<&0
TMPDIR=$fresh "$@" <&3 3<&- &
child=$!
wait "$child"
status=$?
child=
exec 3<&-
if [ "${LAYA_MODEL_TEST_KEEP:-}" = 1 ]; then
    echo "run_in_fresh_tmp: LAYA_MODEL_TEST_KEEP=1: the test's TMPDIR is kept: $fresh" >&2
    exit "$status"
fi
left=$(/bin/ls -A "$fresh")
if [ -n "$left" ]; then
    echo "run_in_fresh_tmp: the test left this in its TMPDIR (it must remove its folders at exit):" >&2
    printf '%s\n' "$left" | /usr/bin/sed 's/^/  /' >&2
    if [ "$status" -eq 0 ] || [ "$status" -eq 77 ]; then
        exit 1
    fi
fi
exit "$status"
