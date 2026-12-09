#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Types the whole corpus (manifest.txt: every file with its schema) through a zhiyi-cli and prints
# one JSON object per case: the fields zhiyi-cli prints, plus "file" (the corpus file). Two such
# outputs are compared with scripts/mac_corpus_diff.py (a Windows build of zhiyi-cli gives the
# baseline, platform/README.md says how the tool is built and what its data folder is).
#
#   run_corpus.sh --cli PATH/zhiyi-cli --data-dir DIR [--session] [--capabilities LIST]
#                 [--files a.txt,b.txt] [--out FILE]
#
#   --cli           the zhiyi-cli to run (any build: this is what makes the comparison portable)
#   --data-dir      the runtime data folder (dictionaries and default.json, platform/README.md)
#   --session       zhiyi-cli --session: through SessionManager and the dispatch code (macOS only)
#   --capabilities  with --session, passed on
#   --files         only these corpus files (names as in manifest.txt)
#   --out           write the output here (default: standard output)
#
# zhiyi-cli keeps its per-case user data under $TMPDIR and removes it; this script sets HOME,
# TMPDIR and ZHIYI_HOME to a new temporary folder, so nothing of the user's is read or written
# (and it is removed at the end). Exit status: 0 every case ran; 1 usage or the CLI could not
# start; 2 some case had an "error" (the output is complete anyway).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
cli=
data=
session=
capabilities=
files=
out=
while [ $# -gt 0 ]; do
    case $1 in
        --cli) cli=${2:?--cli needs a path}; shift 2 ;;
        --data-dir) data=${2:?--data-dir needs a folder}; shift 2 ;;
        --session) session=--session; shift ;;
        --capabilities) capabilities=${2:?--capabilities needs a list}; shift 2 ;;
        --files) files=${2:?--files needs a list}; shift 2 ;;
        --out) out=${2:?--out needs a file}; shift 2 ;;
        *) echo "run_corpus: unknown argument: $1" >&2; exit 1 ;;
    esac
done
[ -x "$cli" ] || { echo "run_corpus: --cli is not an executable: $cli" >&2; exit 1; }
[ -d "$data" ] || { echo "run_corpus: --data-dir is not a folder: $data" >&2; exit 1; }
scratch=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-corpus.XXXXXX")
trap '/bin/rm -rf "$scratch"' EXIT
result=$scratch/result.jsonl
: >"$result"
status=0
ran=0
while read -r file schema; do
    case $file in '' | '#'*) continue ;; esac
    if [ -n "$files" ]; then
        case ",$files," in *",$file,"*) ;; *) continue ;; esac
    fi
    [ -f "$here/$file" ] || { echo "run_corpus: manifest names a missing file: $file" >&2; exit 1; }
    ran=$((ran + 1))
    rc=0
    # shellcheck disable=SC2086
    /usr/bin/env HOME="$scratch" TMPDIR="$scratch" ZHIYI_HOME="$scratch" \
        "$cli" --data-dir "$data" --schema "$schema" --cases "$here/$file" $session \
        ${capabilities:+--capabilities "$capabilities"} >"$scratch/one.jsonl" 2>"$scratch/one.err" || rc=$?
    case $rc in
        0) ;;
        2) status=2 ;;
        *) echo "run_corpus: $cli failed on $file (status $rc):" >&2; /usr/bin/head -n 5 "$scratch/one.err" >&2; exit 1 ;;
    esac
    /usr/bin/python3 -I -c '
import json, sys
name = sys.argv[1]
for text in sys.stdin:
    record = json.loads(text)
    record["file"] = name
    print(json.dumps(record, ensure_ascii=False, sort_keys=True))
' "$file" <"$scratch/one.jsonl" >>"$result"
done <"$here/manifest.txt"
[ "$ran" -gt 0 ] || { echo "run_corpus: no corpus file selected" >&2; exit 1; }
if [ -n "$out" ]; then /bin/cp "$result" "$out"; else /bin/cat "$result"; fi
exit "$status"
