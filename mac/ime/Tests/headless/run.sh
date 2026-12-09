#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Types the cases of cases.txt through the real adapter and engine of a BUILT app (build_app.sh)
# and prints one JSON line per case. Nothing is installed; the user data goes to a temporary folder
# (ZHIYI_HOME, HOME and TMPDIR are set to it), never to the real home.
#   mac/ime/Tests/headless/run.sh /path/to/ZhiyiDev.app [cases-file]
# Runs the app twice and fails when the two outputs differ (the run must be deterministic).
set -eu
app=${1:?usage: run.sh APP.app [cases]}
here=$(cd "$(dirname "$0")" && pwd)
cases=${2:-$here/cases.txt}
exe=$(/usr/bin/find "$app/Contents/MacOS" -type f -perm -u+x | /usr/bin/head -n 1)
[ -x "$exe" ] || { echo "run.sh: no executable in $app" >&2; exit 1; }
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-headless.XXXXXX")
trap '/bin/rm -rf "$scratch"' EXIT
for n in 1 2; do
    /bin/mkdir -p "$scratch/h$n"
    /usr/bin/env -i PATH=/usr/bin:/bin HOME="$scratch/h$n" TMPDIR="$scratch/h$n" ZHIYI_HOME="$scratch/h$n" \
        "$exe" --headless-typing --cases "$cases" >"$scratch/out$n.jsonl"
done
/usr/bin/cmp -s "$scratch/out1.jsonl" "$scratch/out2.jsonl" || { echo "run.sh: two runs differ" >&2; exit 1; }
/bin/cat "$scratch/out1.jsonl"
