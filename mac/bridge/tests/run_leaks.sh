#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# run_leaks.sh PROGRAM TEST...: runs the named tests of zhiyi_bridge_control_test under leaks(1)
# (--atExit: the heap is searched for blocks nothing points to when the program ends). Fails when
# the program fails or leaks finds a leaked block; 77 (skipped) when the program skips (no
# dictionary bundle). Not for sanitizer builds (CMakeLists.txt adds it only without -fsanitize).
program=$1
shift
out=$(/usr/bin/leaks --atExit -- "$program" "$@" 2>&1)
rc=$?
printf '%s\n' "$out"
case $out in
    *"ZHIYI_TEST_DATA_DIR is not set: skipped"*) exit 77 ;;
esac
if ! printf '%s\n' "$out" | /usr/bin/grep -q "^zhiyi_bridge_control_test: ok"; then
    echo "run_leaks: the program failed"
    exit 1
fi
if ! printf '%s\n' "$out" | /usr/bin/grep -Eq "^Process [0-9]+: 0 leaks for 0 total leaked bytes"; then
    echo "run_leaks: leaks found (or leaks did not run: status $rc)"
    exit 1
fi
[ "$rc" -eq 0 ] || { echo "run_leaks: leaks status $rc"; exit 1; }
exit 0
