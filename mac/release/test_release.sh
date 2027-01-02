#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks of the release scripts that need no network and no build: fetch_inputs.sh fails closed
# (a stand-in downloader, made-up pins and a stand-in model server), asks for https only and removes
# nothing of others; build_release.sh refuses a work folder that is not its own and, run with
# stand-ins for every tool that builds, leaves the files it says, builds the channel it is asked for
# and refuses an app that is not signed with the certificate it was told; ci_keychain.sh, with a
# stand-in for `security`, imports, cleans up and fails as it says; the helpers of the person who
# releases make certificates and keys with openssl under a made-up folder; ci_sign_manifest.sh signs
# the update manifest of a made-up package with such a key and hands nothing on when anything does
# not match; the macOS workflows name every action by a full commit id, grant no write at the top and
# read secrets only in the one step that signs a release and the one that signs the update manifest,
# whose later steps run here with a function in place of gh.
#
# No keychain is read or changed: `security` is never run, and the certificates and keys made here are
# thrown away with the scratch folder (their passwords are made up for the run).
#
#   mac/release/test_release.sh
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
scratch=$(mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-release-test.XXXXXX") || exit 1
trap 'case $scratch in */zhiyi-release-test.*) rm -rf -- "$scratch" ;; esac' EXIT

failures=0
checks=0
expect() { # description, command...
    local description=$1
    shift
    checks=$((checks + 1))
    if "$@" >/dev/null 2>&1; then echo "ok   $description"; else
        echo "FAIL $description"
        failures=$((failures + 1))
    fi
}

# ---- fetch_inputs.sh ---------------------------------------------------------------------------
# The stand-in downloader: the file served for an address is the file of that name in $SERVED.
served="$scratch/served"
mkdir -p "$served"
cat >"$scratch/curl" <<'FAKE'
#!/bin/sh
out=
url=
printf '%s\n' "$@" >"$SERVED/../args"
while [ $# -gt 0 ]; do
    case $1 in
        -o) out=$2; shift 2 ;;
        http://* | https://*) url=$1; shift ;;
        *) shift ;;
    esac
done
echo "$url" >>"$SERVED/../requests"
[ -f "$SERVED/${url##*/}" ] || exit 22
cp "$SERVED/${url##*/}" "$out"
FAKE
chmod 755 "$scratch/curl"

pin_line() { # name, file
    echo "$1 $(shasum -a 256 <"$2" | cut -d' ' -f1) $(stat -f %z "$2") https://example.invalid/$1"
}
fetch() { # cache, pins, part
    SERVED="$served" ZHIYI_CURL="$scratch/curl" ZHIYI_PINS="$2" "$here/fetch_inputs.sh" --only "$3" "$1"
}
refused() { ! fetch "$@"; }
nothing_under() { [ -z "$(find "$1" -type f 2>/dev/null)" ]; }

printf 'the source archive' >"$served/llama.cpp-b11480.tar.gz"
pin_line llama.cpp-b11480.tar.gz "$served/llama.cpp-b11480.tar.gz" >"$scratch/pins"
expect "a matching file is accepted" fetch "$scratch/c1" "$scratch/pins" llama
expect "... and is under its name" cmp "$served/llama.cpp-b11480.tar.gz" "$scratch/c1/downloads/llama.cpp-b11480.tar.gz"
# What the downloader was asked: no ~/.curlrc (-q must be first), https only, redirects included.
https_only() { # file with the arguments, one per line
    [ "$(head -n 1 "$1")" = -q ] &&
        [ "$(awk 'before == "--proto" { print } { before = $0 }' "$1")" = "=https" ] &&
        [ "$(awk 'before == "--proto-redir" { print } { before = $0 }' "$1")" = "=https" ]
}
expect "the downloader is asked for https only, redirects included, without a curlrc" https_only "$scratch/args"
without_option() { # name, sed expression: a copy of fetch_inputs.sh without it must fail the check above
    mkdir -p "$scratch/mutant-$1"
    sed "$2" "$here/fetch_inputs.sh" >"$scratch/mutant-$1/fetch_inputs.sh"
    ! cmp -s "$here/fetch_inputs.sh" "$scratch/mutant-$1/fetch_inputs.sh" || return 1
    rm -f "$scratch/args"
    SERVED="$served" ZHIYI_CURL="$scratch/curl" ZHIYI_PINS="$scratch/pins" \
        bash "$scratch/mutant-$1/fetch_inputs.sh" --only llama "$scratch/mutant-$1/cache" || return 1
    [ -f "$scratch/args" ] && ! https_only "$scratch/args"
}
expect "... a script without -q is caught" without_option q 's/"$curl" -q /"$curl" /'
expect "... one without --proto is caught" without_option proto "s/--proto '=https' //"
expect "... one without --proto-redir is caught" without_option redir "s/--proto-redir '=https'//"
: >"$scratch/requests"
expect "a matching cached file is accepted again" fetch "$scratch/c1" "$scratch/pins" llama
expect "... without a download" test ! -s "$scratch/requests"
printf 'THE SOURCE ARCHIVE' >"$scratch/c1/downloads/llama.cpp-b11480.tar.gz"
expect "a changed cached file is downloaded again" fetch "$scratch/c1" "$scratch/pins" llama
expect "... and the right one is there" cmp "$served/llama.cpp-b11480.tar.gz" "$scratch/c1/downloads/llama.cpp-b11480.tar.gz"

cp "$served/llama.cpp-b11480.tar.gz" "$scratch/good"
printf 'THE SOURCE ARCHIVE' >"$served/llama.cpp-b11480.tar.gz" # same size, other bytes
expect "other bytes of the same size are refused" refused "$scratch/c2" "$scratch/pins" llama
expect "... and nothing is left" nothing_under "$scratch/c2"
printf 'short' >"$served/llama.cpp-b11480.tar.gz"
expect "another size is refused" refused "$scratch/c3" "$scratch/pins" llama
expect "... and nothing is left" nothing_under "$scratch/c3"
rm "$served/llama.cpp-b11480.tar.gz"
expect "a failed download is refused" refused "$scratch/c4" "$scratch/pins" llama
expect "... and nothing is left" nothing_under "$scratch/c4"
printf 'THE SOURCE ARCHIVE' >"$scratch/c1/downloads/llama.cpp-b11480.tar.gz"
expect "a changed cached file and a failed download are refused" refused "$scratch/c1" "$scratch/pins" llama
expect "... and the changed file is gone" test ! -e "$scratch/c1/downloads/llama.cpp-b11480.tar.gz"
cp "$scratch/good" "$served/llama.cpp-b11480.tar.gz"
sed 's#https://#http://#' "$scratch/pins" >"$scratch/pins-http"
expect "an address that is not https is refused" refused "$scratch/c5" "$scratch/pins-http" llama
expect "... before anything is asked for" nothing_under "$scratch/c5"
: >"$scratch/pins-empty"
expect "a file without a pin is refused" refused "$scratch/c6" "$scratch/pins-empty" llama
cat "$scratch/pins" "$scratch/pins" >"$scratch/pins-twice"
expect "a file pinned twice is refused" refused "$scratch/c7" "$scratch/pins-twice" llama

# The ONNX Runtime package is unpacked only whole.
make_package() { # out, names...
    local out=$1
    shift
    /usr/bin/python3 -I -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for name in sys.argv[2:]:
        z.writestr(name, "made up")
' "$out" "$@"
}
all="LICENSE ThirdPartyNotices.txt runtimes/osx-arm64/native/libonnxruntime.dylib build/native/include/onnxruntime_cxx_api.h"
# shellcheck disable=SC2086
make_package "$served/onnxruntime.nupkg" $all runtimes/win-x64/native/onnxruntime.dll
pin_line onnxruntime.nupkg "$served/onnxruntime.nupkg" >"$scratch/pins-ort"
export PYTHON=/usr/bin/python3
expect "the ONNX Runtime package is unpacked" fetch "$scratch/o1" "$scratch/pins-ort" onnxruntime
expect "... the macOS library, not the Windows one" test -f "$scratch/o1/onnxruntime/runtimes/osx-arm64/native/libonnxruntime.dylib" -a ! -e "$scratch/o1/onnxruntime/runtimes/win-x64"
make_package "$served/onnxruntime.nupkg" LICENSE ThirdPartyNotices.txt
pin_line onnxruntime.nupkg "$served/onnxruntime.nupkg" >"$scratch/pins-ort"
expect "a package without the library is refused" refused "$scratch/o1" "$scratch/pins-ort" onnxruntime
expect "... and no unpacked folder is left under the name the build reads" test ! -e "$scratch/o1/onnxruntime"
# shellcheck disable=SC2086
make_package "$served/onnxruntime.nupkg" $all runtimes/osx-arm64/../../../escape
pin_line onnxruntime.nupkg "$served/onnxruntime.nupkg" >"$scratch/pins-ort"
expect "a package with .. in a name is refused" refused "$scratch/o2" "$scratch/pins-ort" onnxruntime
expect "... and nothing is written outside" test ! -e "$scratch/escape" -a ! -e "$scratch/o2/escape"

expect "... and no half-unpacked folder either" test -z "$(find "$scratch/o1" "$scratch/o2" -name '*onnxruntime.*' -type d)"

# A cache folder may be any folder: only what fetch_inputs.sh made there is changed or removed.
# shellcheck disable=SC2086
make_package "$served/onnxruntime.nupkg" $all
pin_line onnxruntime.nupkg "$served/onnxruntime.nupkg" >"$scratch/pins-ort"
for name in glossary.json zh-en.v2.gloss en-zh.v2.gloss; do
    printf 'made up %s' "$name" >"$served/$name"
    pin_line "$name" "$served/$name"
done >"$scratch/pins-gloss"
theirs() { # file: someone's own file
    mkdir -p "${1%/*}" && echo keep >"$1"
}
kept() { [ "$(cat "$1" 2>/dev/null)" = keep ]; }
theirs "$scratch/u1/onnxruntime/mine"
expect "an onnxruntime folder it did not make is refused" refused "$scratch/u1" "$scratch/pins-ort" onnxruntime
expect "... and left as it was" kept "$scratch/u1/onnxruntime/mine"
theirs "$scratch/u2/glossary/mine"
expect "a glossary folder it did not make is refused" refused "$scratch/u2" "$scratch/pins-gloss" glossary
expect "... and left as it was" kept "$scratch/u2/glossary/mine"
theirs "$scratch/u3/downloads/llama.cpp-b11480.tar.gz"
expect "a downloads folder it did not make is refused" refused "$scratch/u3" "$scratch/pins" llama
expect "... and a file of the same name in it is left" kept "$scratch/u3/downloads/llama.cpp-b11480.tar.gz"
theirs "$scratch/u4/onnxruntime.part/mine"
theirs "$scratch/u4/.onnxruntime.mine/mine"
theirs "$scratch/u4/other"
expect "other things in the cache folder do not stop it" fetch "$scratch/u4" "$scratch/pins-ort" onnxruntime
expect "... and are left" kept "$scratch/u4/onnxruntime.part/mine"
expect "... all of them" test -f "$scratch/u4/.onnxruntime.mine/mine" -a -f "$scratch/u4/other"
theirs "$scratch/u5-target/mine"
mkdir -p "$scratch/u5" && ln -s "$scratch/u5-target" "$scratch/u5/glossary"
expect "a link in place of a folder is refused" refused "$scratch/u5" "$scratch/pins-gloss" glossary
expect "... and what it points to is left" kept "$scratch/u5-target/mine"
mkdir -p "$scratch/u6/downloads" "$scratch/u6/glossary"
expect "empty folders are taken" fetch "$scratch/u6" "$scratch/pins-gloss" glossary
expect "... and its own folders again on the next run" fetch "$scratch/u6" "$scratch/pins-gloss" glossary
expect "... with the glossary there" cmp "$served/zh-en.v2.gloss" "$scratch/u6/glossary/zh-en.v2.gloss"

# The hant part: the sources of the Traditional shape tables, made-up files under the real names,
# laid out as data/tools/build_builtin_tables.py reads them.
hant_names="cangjie5.dict.yaml cangjie5.base.dict.yaml cangjie5.stem.dict.yaml cangjie5.extended.dict.yaml cangjie3.txt quick3.txt array30_main.dict.yaml array30_phrases.dict.yaml"
for name in $hant_names; do
    printf 'made up %s' "$name" >"$served/$name"
    pin_line "$name" "$served/$name"
done >"$scratch/pins-hant"
# laid_out CACHE: every file build_builtin_tables.TABLES names is under CACHE/tables/<repository>/,
# with the bytes served under its name.
laid_out() {
    /usr/bin/python3 -I - "$root/data/tools" "$1/tables" "$served" <<'PY'
import filecmp, os, sys
sys.path.insert(0, sys.argv[1])
from build_builtin_tables import TABLES
for table in TABLES.values():
    names = set(table["files"]) | ({table["encoder_file"]} if table.get("encoder_file") else set())
    for name in names:
        path = os.path.join(sys.argv[2], table["repository"], name)
        if not os.path.isfile(path) or not filecmp.cmp(path, os.path.join(sys.argv[3], name), shallow=False):
            sys.exit("not laid out: " + path)
PY
}
expect "the hant part fetches the table sources" fetch "$scratch/h1" "$scratch/pins-hant" hant
expect "... laid out as build_builtin_tables.py reads them" laid_out "$scratch/h1"
expect "... in folders that carry the marker of this script" test -f "$scratch/h1/tables/.zhiyi-fetch-inputs" -a -f "$scratch/h1/tables/rime-cangjie/.zhiyi-fetch-inputs" -a -f "$scratch/h1/tables/ibus-table-chinese/.zhiyi-fetch-inputs" -a -f "$scratch/h1/tables/rime-array/.zhiyi-fetch-inputs"
expect "... with the times of the checked downloads (the dictionaries' stamp reads them)" test "$(stat -f %m "$scratch/h1/tables/rime-array/array30_main.dict.yaml")" = "$(stat -f %m "$scratch/h1/downloads/array30_main.dict.yaml")"
expect "... and again on the next run" fetch "$scratch/h1" "$scratch/pins-hant" hant
cp "$served/quick3.txt" "$scratch/good-quick3"
printf 'MADE UP quick3.txt' >"$served/quick3.txt" # same size, other bytes
expect "a table source with other bytes is refused" refused "$scratch/h2" "$scratch/pins-hant" hant
expect "... and no tables folder is left" test ! -e "$scratch/h2/tables"
expect "... nor the file" test ! -e "$scratch/h2/downloads/quick3.txt"
cp "$scratch/good-quick3" "$served/quick3.txt"
theirs "$scratch/h3/tables/rime-array/mine"
expect "a table folder it did not make is refused" refused "$scratch/h3" "$scratch/pins-hant" hant
expect "... and left as it was" kept "$scratch/h3/tables/rime-array/mine"
# A folder or file of someone's own next to the three, in a tables folder this script made: refused,
# and nothing in it removed.
expect "control: a tables folder of this script's" fetch "$scratch/h4" "$scratch/pins-hant" hant
theirs "$scratch/h4/tables/my-own-tables/mine"
theirs "$scratch/h4/tables/notes.txt"
expect "an unknown folder in the tables folder is refused" refused "$scratch/h4" "$scratch/pins-hant" hant
expect "... and left as it was, with the file next to it" test "$(kept "$scratch/h4/tables/my-own-tables/mine" && kept "$scratch/h4/tables/notes.txt" && echo yes)" = yes
expect "... and the table sources too" laid_out "$scratch/h4"
rm -rf "$scratch/h4/tables/my-own-tables"
expect "an unknown file alone in it is refused too" refused "$scratch/h4" "$scratch/pins-hant" hant
expect "... and left" kept "$scratch/h4/tables/notes.txt"
rm -f "$scratch/h4/tables/notes.txt"
expect "without them it runs again" fetch "$scratch/h4" "$scratch/pins-hant" hant

# The model: scripts/fetch_model.py writes a file before it checks it. A copy of fetch_inputs.sh
# with, as its fetch_model.py, the real one with made-up pins and a stand-in for the download.
tree="$scratch/model-tree"
model_served="$scratch/model-served"
model_good="$scratch/model-good"
mkdir -p "$tree/mac/release" "$tree/scripts" "$model_served" "$model_good"
cp "$here/fetch_inputs.sh" "$tree/mac/release/"
cat >"$tree/scripts/fetch_model.py" <<'PY'
import os
import urllib.request

with open(os.environ["REAL_FETCH_MODEL"], encoding="utf-8") as f:
    exec(compile(f.read().replace('if __name__ == "__main__":', "if False:"), os.environ["REAL_FETCH_MODEL"], "exec"))
FILES = {name: sha256(os.path.join(os.environ["GOOD"], name)) for name in FILES}
NGRAM_SHA256 = sha256(os.path.join(os.environ["GOOD"], NGRAM_FILE))
HANT_NGRAM_SHA256 = sha256(os.path.join(os.environ["GOOD"], HANT_NGRAM_FILE))
HANT_NGRAM_ZIP_SHA256 = sha256(os.path.join(os.environ["GOOD"], HANT_NGRAM_ASSET))
YUE_NGRAM_SHA256 = sha256(os.path.join(os.environ["GOOD"], YUE_NGRAM_FILE))
urllib.request.urlopen = lambda url, timeout=None: open(os.path.join(os.environ["SERVED"], url.rsplit("/", 1)[1]), "rb")
if __name__ == "__main__":
    sys.exit(fetch())
PY
model_files="laya.feather.onnx next_rows.json tokenizer.json unified_vocab.json"
serve_model() { # every file as pinned
    local name
    for name in $model_files; do
        printf 'made up %s' "$name" >"$model_good/$name"
        cp "$model_good/$name" "$model_served/$name"
    done
    printf 'made up n-gram' >"$model_good/zh.ngram"
    serve_ngram "$model_good/zh.ngram"
    printf 'made up Traditional n-gram' >"$model_good/zh-Hant-free.ngram"
    hant_zip "$model_good/zhiyi-ngram-zh-Hant-1024.zip" "$model_good/zh-Hant-free.ngram"
    cp "$model_good/zhiyi-ngram-zh-Hant-1024.zip" "$model_served/"
    printf 'made up Cantonese n-gram' >"$model_good/zh-yue.ngram"
    cp "$model_good/zh-yue.ngram" "$model_served/"
}
hant_zip() { # zip, file stored in it as zh-Hant.ngram
    /usr/bin/python3 -I -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.write(sys.argv[2], "zh-Hant.ngram")
' "$1" "$2"
}
serve_ngram() { # file served as zh.ngram
    /usr/bin/python3 -I -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.write(sys.argv[2], "zh.ngram")
' "$model_served/zhiyi-ngram-zh-1017.zip" "$1"
}
fetch_model() {
    REAL_FETCH_MODEL="$root/scripts/fetch_model.py" GOOD="$model_good" SERVED="$model_served" \
        ZHIYI_PINS="$scratch/pins" "$tree/mac/release/fetch_inputs.sh" --only model "$scratch/model-cache"
}
model_refused() { ! fetch_model; }
nothing_unverified() { # nothing under a name the build reads that is not the pinned content
    local name
    for name in $model_files; do
        [ ! -e "$tree/models/laya/$name" ] || cmp -s "$tree/models/laya/$name" "$model_good/$name" || return 1
    done
    [ ! -e "$tree/models/ngram/zh.ngram" ] || cmp -s "$tree/models/ngram/zh.ngram" "$model_good/zh.ngram" || return 1
    [ ! -e "$tree/models/ngram/zh-Hant-free.ngram" ] || cmp -s "$tree/models/ngram/zh-Hant-free.ngram" "$model_good/zh-Hant-free.ngram" || return 1
    [ ! -e "$tree/models/ngram/zh-yue.ngram" ] || cmp -s "$tree/models/ngram/zh-yue.ngram" "$model_good/zh-yue.ngram"
}
no_staging() { [ -z "$(find "$tree/models" -name '.fetch-*')" ]; }
all_there() {
    local name
    for name in $model_files; do cmp -s "$tree/models/laya/$name" "$model_good/$name" || return 1; done
    cmp -s "$tree/models/ngram/zh.ngram" "$model_good/zh.ngram" &&
        cmp -s "$tree/models/ngram/zh-Hant-free.ngram" "$model_good/zh-Hant-free.ngram" &&
        cmp -s "$tree/models/ngram/zh-yue.ngram" "$model_good/zh-yue.ngram"
}
serve_model
printf 'not the tokenizer' >"$model_served/tokenizer.json"
expect "a model file with other content is refused" model_refused
expect "... and is not left where a build reads it" nothing_unverified
expect "... nor a folder it was written into" no_staging
serve_model
printf 'not the n-gram' >"$scratch/other.ngram"
serve_ngram "$scratch/other.ngram"
rm -rf -- "${tree:?}/models"
expect "an n-gram with other content is refused" model_refused
expect "... and is not left where a build reads it" nothing_unverified
serve_model
printf 'not the Traditional n-gram' >"$scratch/other-hant.ngram"
hant_zip "$model_served/zhiyi-ngram-zh-Hant-1024.zip" "$scratch/other-hant.ngram"
rm -rf -- "${tree:?}/models"
expect "a Traditional n-gram archive with other content is refused" model_refused
expect "... and nothing of it is left where a build reads it" test ! -e "$tree/models/ngram/zh-Hant-free.ngram"
serve_model
printf 'not the Cantonese n-gram' >"$model_served/zh-yue.ngram"
rm -rf -- "${tree:?}/models"
expect "a Cantonese n-gram with other content is refused" model_refused
expect "... and is not left where a build reads it" test ! -e "$tree/models/ngram/zh-yue.ngram"
serve_model
rm -rf -- "${tree:?}/models"
mkdir -p "$tree/models/laya"
echo old >"$tree/models/laya/rl_agent_config.json"
expect "the pinned model and n-grams are accepted" fetch_model
expect "... and are in models/laya and models/ngram (zh.ngram, zh-Hant-free.ngram, zh-yue.ngram)" all_there
expect "... the files of earlier models are gone, as fetch_model.py removes them" test ! -e "$tree/models/laya/rl_agent_config.json" -a -z "$(find "$tree/models" -name '*.unverified')"
expect "... and nothing else is left" no_staging
mv "$model_served" "$scratch/model-served-off"
mkdir "$model_served"
expect "what is there and right is not downloaded again" fetch_model
printf 'left by a run by hand' >"$tree/models/laya/next_rows.json"
expect "a wrong file already there and a failed download are refused" model_refused
expect "... and the wrong file is no longer under its name" nothing_unverified
expect "... but kept aside" test -f "$tree/models/laya/next_rows.json.unverified"
expect "... while the right ones stay" cmp "$tree/models/laya/tokenizer.json" "$model_good/tokenizer.json"
# fetch_model.py itself: an n-gram whose archive is the pinned one but whose member is not (its pin
# changed here) is never written under its name, not even for a moment, and no temporary file is left.
member_refused() { # folder, function, pin name
    mkdir -p "$1"
    GOOD="$model_good" SERVED="$model_served" REAL_FETCH_MODEL="$root/scripts/fetch_model.py" \
        /usr/bin/python3 -I -B - "$tree/scripts/fetch_model.py" "$1" "$2" "$3" <<'PY'
import runpy, sys
script, folder, function, pin = sys.argv[1:5]
module = runpy.run_path(script, run_name="stand_in")[function].__globals__
module["NGRAM_DEST"] = folder
module[pin] = "0" * 64
sys.exit(0 if module[function]() == 1 else 2)
PY
}
serve_model
expect "fetch_model.py: a Traditional n-gram member that does not match is refused" member_refused "$scratch/member-hant" fetch_hant_ngram HANT_NGRAM_SHA256
expect "... and nothing is written in its folder" test -z "$(ls -A "$scratch/member-hant")"
expect "fetch_model.py: so is an n-gram member that does not match" member_refused "$scratch/member-zh" fetch_ngram NGRAM_SHA256
expect "... and nothing is written in its folder either" test -z "$(ls -A "$scratch/member-zh")"
expect "fetch_model.py: so is a Cantonese n-gram that does not match" member_refused "$scratch/member-yue" fetch_yue_ngram YUE_NGRAM_SHA256
expect "... and nothing is written in its folder either" test -z "$(ls -A "$scratch/member-yue")"

# The real pins are well formed: four fields, a SHA-256, a size, https.
expect "inputs.pins is well formed" awk '
    /^#/ || NF == 0 { next }
    NF != 4 || length($2) != 64 || $2 ~ /[^0-9a-f]/ || $3 !~ /^[1-9][0-9]*$/ || $4 !~ /^https:\/\// || seen[$1]++ { bad = 1 }
    { n++ }
    END { exit bad || n != 13 }' "$here/inputs.pins"
# ... and the eight sources of the Traditional tables carry the SHA-256 of Windows' deps.lock.json
# (group hant, v1.9.0), copied here so that a changed pin is noticed.
hant_pinned() {
    local line
    for line in \
        "cangjie5.dict.yaml 1514afcfb56dc347db596a6602c8dfefee798fa504e35d10eaa1e11536648d3a" \
        "cangjie5.base.dict.yaml 0b7a801720bbf04cea06c55577c159e2e67b9bbb763bf00026a8520497772799" \
        "cangjie5.stem.dict.yaml a15208351dbc33d5ade8d16ece75907ef2a7310e3962f4e54003dab9bbd49b8a" \
        "cangjie5.extended.dict.yaml a6a0b06427c599d9fa7fc1e02a618bf234eb1dc9fc9b6b92f3292fc02213b3cd" \
        "cangjie3.txt a42088dd77ca37121988e51ea586dfbae90f954f2380348f55af3440c46f9a79" \
        "quick3.txt ec1f606cf0a6569e5b4a20dd128f5cf7291fa69774c2214e797a9d76507209c2" \
        "array30_main.dict.yaml 92dc90f1a6bab7f9af2cc68bbf94b55d878ff54cde43bec98b498108ba7a00a4" \
        "array30_phrases.dict.yaml 5346d3be27a518569e6305ea601aa3ec17d98c3795136daeacf1c8e60682374d"; do
        [ "$(awk -v n="${line% *}" '$1 == n { print $1 " " $2 }' "$here/inputs.pins")" = "$line" ] || return 1
    done
}
expect "the table sources are pinned as Windows pins them" hant_pinned
hant_ngram_pinned() {
    /usr/bin/python3 -I - "$root/scripts/fetch_model.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("fetch_model", sys.argv[1])
model = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model)
assert model.HANT_NGRAM_ZIP_SHA256 == "c3e26b75450e5374accebb42162926db3b6af6b235c08ef1bb8c354a6ba3d5ca"
assert model.HANT_NGRAM_SHA256 == "d13f8840572599855cd8778fe3c7b6754a87908a22198baace25f9c35c6b1fb8"
assert model.HANT_NGRAM_URL.startswith("https://github.com/dd1000001000/zhiyi_models/releases/download/ngram-ml-1024/")
assert (model.HANT_NGRAM_FILE, model.HANT_NGRAM_MEMBER) == ("zh-Hant-free.ngram", "zh-Hant.ngram")
PY
}
expect "the Traditional n-gram is pinned in fetch_model.py as Windows pins it" hant_ngram_pinned
# The model and the Cantonese n-gram: the pins of Windows' deps.lock.json (laya-model, ngram-yue, v1.9.5).
model_pinned() {
    /usr/bin/python3 -I - "$root/scripts/fetch_model.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("fetch_model", sys.argv[1])
model = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model)
assert model.HF_URL == "https://huggingface.co/zhiyi-ime/zhiyi-zhen-feather-E25M/resolve/74b1a710010a4e4124a361728da1d331043d070b/onnx/"
assert model.FILES == {
    "laya.feather.onnx": "7537f02420c77e34d5232c3e1f8a1004062a1ba81d4f7419b30eda44bbc66524",
    "next_rows.json": "bb0bd3c29fb60d7306e2a93e4583764e9ce5fc3385f869b9d49b80d66a450416",
    "tokenizer.json": "c15b29233af2d53707b61d999037bef16433b48a652651521f038220eb4cf814",
    "unified_vocab.json": "196812c096c7d2a54e5d1be020ca0850601ad21dca849f92dc53a766643cfb53"}
assert model.YUE_NGRAM_URL == "https://github.com/dd1000001000/zhiyi_models/releases/download/ngram-yue-1229/zh-yue.ngram"
assert model.YUE_NGRAM_SHA256 == "5e48d949e1ef2c5d952bbcbc7202e0b9f78d9b4d129ec39100442e0adf9ef2f8"
PY
}
expect "the model and the Cantonese n-gram are pinned in fetch_model.py as Windows pins them" model_pinned

# ---- build_release.sh ----------------------------------------------------------------------------
# These stop before anything is fetched, built or removed. Each must stop for its own reason: the
# message is checked.
mkdir -p "$scratch/not-mine/stage"
echo keep >"$scratch/not-mine/stage/file"
refuses_work() { # message, folder
    local said
    said=$("$here/build_release.sh" --work "$2" 2>&1) && return 1
    printf '%s\n' "$said" | grep -q -F -- "build_release: $1"
}
expect "build_release.sh refuses a folder with other things in it" refuses_work "the work folder is not empty" "$scratch/not-mine"
expect "... and removes nothing there" test -f "$scratch/not-mine/stage/file"
expect "build_release.sh refuses the repository" refuses_work "not a work folder" "$root"
expect "build_release.sh refuses a source folder" refuses_work "a work folder inside the repository must be under build-mac/" "$root/mac"
expect "build_release.sh refuses a path with .." refuses_work "the work folder must not contain .." "$root/build-mac/../mac"

# A whole run in a made-up tree: the script and the reader of product.env are the real ones, every
# tool that fetches, builds or packages is a stand-in.
rel="$scratch/rel"
mkdir -p "$rel/mac/release" "$rel/mac/package" "$rel/mac/ime/Tests/headless" "$rel/scripts/llama_server_pos" "$rel/bin"
cp "$here/build_release.sh" "$here/check_signature.sh" "$here/inputs.pins" "$rel/mac/release/"
cp "$root/mac/package/product_env.sh" "$rel/mac/package/"
echo 1.2.3 >"$rel/VERSION"
printf 'CHANNEL=dev\nCOMMON.DATA_SUBDIR=data\ndev.PRODUCT_NAME=Made\nrelease.PRODUCT_NAME=MadeRelease\nrelease.SOURCE_URL=https://example.invalid/source\n' >"$rel/mac/package/product.env"
printf 'CHANNEL=dev\ndev.PRODUCT_NAME=FromTheEnvironment\n' >"$scratch/other.env"
stand_in() { # file: a shell script from stdin
    { echo '#!/bin/bash'; echo 'set -eu'; cat; } >"$1"
    chmod 755 "$1"
}
stand_in "$rel/mac/release/fetch_inputs.sh" <<'FAKE'
root=$(cd "$(dirname "$0")/../.." && pwd)
mkdir -p "$1/downloads" "$1/llama.cpp-b11480" "$root/models/laya" "$root/models/ngram"
echo made >"$1/llama.cpp-b11480/CMakeLists.txt"
/usr/bin/tar -czf "$1/downloads/llama.cpp-b11480.tar.gz" -C "$1" llama.cpp-b11480
for name in laya.feather.onnx next_rows.json tokenizer.json unified_vocab.json; do echo made >"$root/models/laya/$name"; done
echo made >"$root/models/ngram/zh.ngram"
echo made >"$root/models/ngram/zh-Hant-free.ngram"
echo made >"$root/models/ngram/zh-yue.ngram"
mkdir -p "$1/tables"
FAKE
: >"$rel/scripts/llama_server_pos/apply_patch.py"
stand_in "$rel/scripts/llama_server_pos/build_macos.sh" <<'FAKE'
printf '#!/bin/sh\necho made-up server\n' >"$2"
chmod 755 "$2"
FAKE
stand_in "$rel/mac/package/build_app.sh" <<'FAKE'
env >"$ZHIYI_APP_DIR.env"
name=$("$(dirname "$0")/product_env.sh" get PRODUCT_NAME)
app="$ZHIYI_APP_DIR/$name.app/Contents"
mkdir -p "$app/Resources/laya" "$app/Resources/ngram" "$app/Frameworks" "$app/Helpers/ZhiyiSettings.app" \
    "$app/Resources/data/tables" "$app/Resources/data/opencc"
for file in Resources/laya/laya.feather.onnx Resources/ngram/zh.ngram Resources/ngram/zh-Hant.ngram Resources/ngram/zh-yue.ngram \
    Resources/data/pinyin-hant.dict.bin Resources/data/tables/cangjie5.dict.bin Resources/data/jyutping.dict.bin \
    Resources/data/zhuyin-tones.bin Resources/data/opencc/STPhrases.txt \
    Frameworks/libonnxruntime.dylib Helpers/zhiyi-asr-worker Helpers/zhiyi-plugin-guard Helpers/zhiyi-skin Helpers/zhiyi-scheme \
    Helpers/zhiyi-table Helpers/zhiyi-mcp Resources/data/settings_catalog.json; do
    echo made >"$app/$file"
done
# FAKE_LEAVE_OUT: a part of the app this stand-in does not make.
[ -z "${FAKE_LEAVE_OUT:-}" ] || rm -f "$app/$FAKE_LEAVE_OUT"
cp "$ZHIYI_LLAMA_SERVER" "$app/Helpers/llama-server"
/usr/bin/plutil -create xml1 "$app/Info.plist"
/usr/bin/plutil -insert CFBundleVersion -string 7 "$app/Info.plist"
[ -z "${FAKE_TEST_BUILD:-}" ] || /usr/bin/plutil -insert ZhiyiTestBuild -bool true "$app/Info.plist"
FAKE
stand_in "$rel/mac/ime/Tests/headless/check.sh" <<'FAKE'
echo "check.sh: laya smoke set passed (stand-in)"
echo "check.sh: translator check passed (stand-in)"
FAKE
stand_in "$rel/mac/package/make_pkg.sh" <<'FAKE'
env >"$(dirname "$2")/make_pkg.env"
name=$(basename "$2" .app)
echo made >"$6/$name-v$4.pkg"
mkdir -p "$6/$name-v$4.dSYMs/$name.dSYM/Contents"
echo made >"$6/$name-v$4.dSYMs/$name.dSYM/Contents/Info.plist"
FAKE
stand_in "$rel/bin/pkgutil" <<'FAKE'
name=$(basename "$2" .pkg)
mkdir -p "$3/component.pkg/Payload"
cp -R "$(dirname "$(dirname "$2")")/stage/${name%-v*}.app" "$3/component.pkg/Payload/"
FAKE
# Signed with the certificate in $FAKE_CERT (none: ad-hoc), but a path ending in $FAKE_ODD with the one
# in $FAKE_ODD_CERT; every signature verifies.
stand_in "$rel/bin/codesign" <<'FAKE'
case ${1:-} in
    -d)
        case ${2:-} in
            --extract-certificates=*)
                certificate=${FAKE_CERT:-}
                case $3 in *"${FAKE_ODD:-no-such-path}") certificate=$FAKE_ODD_CERT ;; esac
                [ -z "$certificate" ] || cp "$certificate" "${2#--extract-certificates=}0" ;;
        esac ;;
esac
FAKE
stand_in "$rel/bin/cmake" <<<'echo "cmake version made up"'
stand_in "$rel/bin/xcodebuild" <<<'printf "Xcode 27.2\nBuild version made\n"'
stand_in "$rel/bin/xcrun" <<<'echo "Swift version made up"'
stand_in "$rel/bin/dwarfdump" <<<'echo "UUID: 00000000-0000-0000-0000-000000000000 (arm64) $2"'
release_run() {
    env PATH="$rel/bin:$PATH" HOME="$scratch" ZHIYI_PRODUCT_ENV="$scratch/other.env" ZHIYI_JOBS=1 \
        "$rel/mac/release/build_release.sh" >"$scratch/rel.log" 2>&1
}
listed() { [ "$(LC_ALL=C ls "$1" | tr '\n' ' ')" = "$2" ]; }
release_run
release_status=$?
expect "build_release.sh runs to the end with stand-ins ($(tail -n 1 "$scratch/rel.log"))" test "$release_status" -eq 0
out="$rel/build-mac/release"
expect "ZHIYI_PRODUCT_ENV does not choose what is built" test -f "$out/dist/Made-v1.2.3.pkg"
expect "... and does not reach the build" bash -c '[ -s "$1" ] && ! grep -q "^ZHIYI_PRODUCT_ENV=" "$1"' _ "$out/stage.env"
expect "build_app.sh must build the Traditional data, from the fetched table sources, with the Traditional and the Cantonese n-gram" bash -c '
    grep -q -x "ZHIYI_REQUIRE_HANT=1" "$1" && grep -q -x "ZHIYI_TABLE_SOURCES=$2/cache/tables" "$1" &&
        grep -q -x "ZHIYI_NGRAM_HANT_PATH=$3/models/ngram/zh-Hant-free.ngram" "$1" &&
        grep -q -x "ZHIYI_NGRAM_YUE_PATH=$3/models/ngram/zh-yue.ngram" "$1"' _ "$out/stage.env" "$(cd "$out" && pwd)" "$(cd "$rel" && pwd)"
expect "build-info.txt lists the Traditional and the Cantonese n-gram and the table sources" bash -c '
    grep -q " models/ngram/zh-Hant-free.ngram$" "$1" && grep -q " models/ngram/zh-yue.ngram$" "$1" && grep -q "^  [0-9a-f]\{64\}  quick3.txt$" "$1"' _ "$out/dist/build-info.txt"
# (The script writes the folder as cd and pwd give it: TMPDIR may end in "/", so $out may hold "//".)
expect "make_pkg.sh is told where the licences of ONNX Runtime and llama.cpp came from" bash -c '
    grep -q -x "LAYA_ORT_DIR=$2/cache/onnxruntime" "$1" && grep -q -x "ZHIYI_LLAMA_DIR=$2/llama/llama.cpp-b11480" "$1"' _ "$out/stage/make_pkg.env" "$(cd "$out" && pwd)"
expect "dist holds the package, the build information and their checksums, no debug symbols" listed "$out/dist" "Made-v1.2.3.pkg SHA256SUMS build-info.txt "
expect "... and SHA256SUMS names the two files" bash -c '[ "$(awk "{ print \$2 }" "$1" | tr "\n" " ")" = "Made-v1.2.3.pkg build-info.txt " ]' _ "$out/dist/SHA256SUMS"
expect "the debug symbols are in symbols-dist with their own checksum" listed "$out/symbols-dist" "Made-v1.2.3-dSYMs.tar.gz Made-v1.2.3-dSYMs.tar.gz.sha256 "
expect "... which matches" bash -c 'cd "$1" && shasum -a 256 -c Made-v1.2.3-dSYMs.tar.gz.sha256' _ "$out/symbols-dist"

# The channel is asked for with --channel; the environment does not choose it.
signing_line() { grep -x -F -- "signing: $1; the .pkg is not signed" "$out/dist/build-info.txt"; }
expect "without a certificate build-info.txt says ad-hoc" signing_line ad-hoc
expect "... and that this build has no updates" grep -q '^updates: none' "$out/dist/build-info.txt"
channel_run() { # work folder name, arguments of build_release.sh; the environment is the caller's
    local work="$rel/build-mac/$1"
    shift
    env PATH="$rel/bin:$PATH" HOME="$scratch" ZHIYI_JOBS=1 "$rel/mac/release/build_release.sh" --work "$work" "$@" >"$scratch/rel.log" 2>&1
}
expect "--channel release builds the release product" channel_run c-release --channel release
expect "... under its name" test -f "$rel/build-mac/c-release/dist/MadeRelease-v1.2.3.pkg"
env_channel_run() { ZHIYI_CHANNEL=release channel_run c-env; }
expect "a run with ZHIYI_CHANNEL in the environment" env_channel_run
expect "... which does not choose the channel" test -f "$rel/build-mac/c-env/dist/Made-v1.2.3.pkg"
run_refused() { # message, arguments of channel_run
    local message=$1
    shift
    ! channel_run "$@" && grep -q -F -- "$message" "$scratch/rel.log"
}
expect "another channel name is refused" run_refused "--channel is dev or release" c-other --channel nightly
for part in Contents/Resources/ngram/zh-Hant.ngram Contents/Resources/ngram/zh-yue.ngram Contents/Resources/data/pinyin-hant.dict.bin Contents/Resources/data/tables/cangjie5.dict.bin \
    Contents/Helpers/zhiyi-table Contents/Helpers/zhiyi-mcp Contents/Resources/data/settings_catalog.json; do
    left_out() { FAKE_LEAVE_OUT=${1#Contents/} channel_run "c-left-$(basename "$1")" && return 1; grep -q -F -- "the app lacks $1" "$scratch/rel.log"; }
    expect "an app without $part is refused" left_out "$part"
done
test_build_run() { FAKE_TEST_BUILD=1 channel_run c-testbuild && return 1; grep -q -F -- "the app is marked as a test build" "$scratch/rel.log"; }
expect "an app marked as a test build is refused" test_build_run
asked_test_build() { ZHIYI_TEST_BUILD=1 channel_run c-asktest && ! grep -q "^ZHIYI_TEST_BUILD=" "$rel/build-mac/c-asktest/stage.env"; }
expect "ZHIYI_TEST_BUILD in the environment does not reach the build" asked_test_build
printf 'a made-up certificate' >"$scratch/cert.der"
printf 'another made-up certificate' >"$scratch/odd.der"
cert_sha=$(shasum -a 256 <"$scratch/cert.der" | cut -d' ' -f1)
other_sha=$(shasum -a 256 <"$scratch/odd.der" | cut -d' ' -f1)
signed_run() { # work folder name, expected SHA-256, the certificate codesign finds ("" for none)
    SIGN_IDENTITY=made-identity ZHIYI_EXPECTED_CERT_SHA256="$2" FAKE_CERT="${3-$scratch/cert.der}" channel_run "$1" --channel release
}
expect "signed with the expected certificate, it runs" signed_run c-signed "$cert_sha"
out="$rel/build-mac/c-signed"
expect "... and build-info.txt names the certificate" signing_line "certificate SHA-256 $cert_sha"
signed_refused() { # message, then the arguments of signed_run
    local message=$1
    shift
    ! signed_run "$@" && grep -q -F -- "$message" "$scratch/rel.log" && [ ! -e "$rel/build-mac/$1/dist/build-info.txt" ]
}
expect "another certificate than expected stops the build" signed_refused "signed with another certificate" c-wrong "$other_sha"
expect "an ad-hoc app where a certificate was expected stops the build" signed_refused "signed ad-hoc" c-adhoc "$cert_sha" ""
expect "an expected certificate that is no SHA-256 is refused" signed_refused "is not 64 lowercase hex digits" c-badsha ABC
no_identity_run() { SIGN_IDENTITY= ZHIYI_EXPECTED_CERT_SHA256="$cert_sha" channel_run c-noid; }
no_identity_refused() { ! no_identity_run && grep -q -F "SIGN_IDENTITY is not" "$scratch/rel.log"; }
expect "an expected certificate without SIGN_IDENTITY is refused" no_identity_refused

# ---- check_signature.sh --------------------------------------------------------------------------
made="$scratch/signed/Made.app"
mkdir -p "$made/Contents/MacOS" "$made/Contents/Frameworks" "$made/Contents/Resources" "$made/Contents/Helpers/Nested.app/Contents/MacOS"
for file in MacOS/Made Frameworks/lib.dylib Helpers/Nested.app/Contents/MacOS/Nested; do
    printf '\317\372\355\376 made up' >"$made/Contents/$file"
done
echo text >"$made/Contents/Resources/text"
stood_check() { # the odd one out ("" for none)
    PATH="$rel/bin:$PATH" FAKE_CERT="$scratch/cert.der" FAKE_ODD="$1" FAKE_ODD_CERT="$scratch/odd.der" \
        "$here/check_signature.sh" "$made" "$cert_sha"
}
all_looked_at() { stood_check "" | grep -q "5 signed item(s) of Made.app"; }
expect "check_signature.sh looks at the app, the apps inside and every Mach-O file" all_looked_at
odd_found() { ! stood_check "$1"; }
for odd in Contents/Frameworks/lib.dylib Contents/MacOS/Made Contents/Helpers/Nested.app; do
    expect "... one item with another certificate is found ($odd)" odd_found "$odd"
done
# With the system's codesign: a program signed by Apple, and one signed ad-hoc here (no keychain).
ls_sha=$("$here/check_signature.sh" --of /bin/ls)
expect "the certificate of a signed program is read" test "${#ls_sha}" -eq 64
expect "... and accepted as the expected one" "$here/check_signature.sh" /bin/ls "$ls_sha"
another_refused() { ! "$here/check_signature.sh" /bin/ls "$cert_sha"; }
expect "... while another is refused" another_refused
cp /bin/ls "$scratch/adhoc-program"
expect "a program can be signed ad-hoc here" codesign --force --sign - "$scratch/adhoc-program"
no_certificate() { codesign --verify "$scratch/adhoc-program" && ! "$here/check_signature.sh" "$scratch/adhoc-program" "$ls_sha"; }
expect "... and an ad-hoc signed program is refused" no_certificate

expect ".gitignore has build-mac/" grep -q -x 'build-mac/' "$root/.gitignore"

# ---- the helpers of the person who releases ------------------------------------------------------
# openssl only, in the scratch folder, with passwords made up for the run.
password="throwaway-$RANDOM$RANDOM$RANDOM"
helper() { # script, typed text, arguments
    local script=$1 typed=$2
    shift 2
    printf '%s' "$typed" | env -u ZHIYI_PRODUCT_ENV -u ZHIYI_CHANNEL HOME="$scratch" "$here/$script" "$@" >"$scratch/helper.log" 2>&1
}
helper_refuses() { # message, script, typed text, arguments
    local message=$1
    shift
    ! helper "$@" && grep -q -F -- "$message" "$scratch/helper.log"
}
twice="$password"$'\n'"$password"$'\n'
certs="$scratch/certs"
expect "make_signing_cert.sh makes the files" helper make_signing_cert.sh "$twice" "$certs"
cp "$scratch/helper.log" "$scratch/certs.log"
expect "... three of them" listed "$certs" "zhiyi-mac-signing.cer zhiyi-mac-signing.p12 zhiyi-mac-signing.p12.base64 "
owner_only() { [ "$(stat -f %Lp "$1" "$1"/* | sort -u | tr '\n' ' ')" = "600 700 " ]; }
expect "... readable by their owner only" owner_only "$certs"
not_in() { ! grep -q -F -- "$1" "$2"; }
expect "... without showing the password" not_in "$password" "$scratch/certs.log"
signing_sha=$(shasum -a 256 <"$certs/zhiyi-mac-signing.cer" | cut -d' ' -f1)
expect "... and says the fingerprint" grep -q -x "certificate SHA-256: $signing_sha" "$scratch/certs.log"
expect "... and the secrets' names" bash -c 'grep -q MACOS_SIGNING_P12_BASE64 "$1" && grep -q MACOS_SIGNING_P12_PASSWORD "$1"' _ "$scratch/certs.log"
expect "... the base64 text is the .p12" bash -c 'cmp -s <(/usr/bin/base64 --decode <"$1.base64") "$1"' _ "$certs/zhiyi-mac-signing.p12"
expect "... a certificate for code signing, not an authority" bash -c '
    text=$(/usr/bin/openssl x509 -inform DER -in "$1" -noout -text) &&
    printf "%s" "$text" | grep -q "Code Signing" && printf "%s" "$text" | grep -q "CA:FALSE"' _ "$certs/zhiyi-mac-signing.cer"
expect "... valid for more than 15 years" /usr/bin/openssl x509 -inform DER -in "$certs/zhiyi-mac-signing.cer" -noout -checkend $((15 * 365 * 86400))
# The algorithms macOS `security import` reads (those OpenSSL 3 uses by default it does not).
old_algorithms() {
    local said
    said=$(printf '%s\n' "$password" | /usr/bin/openssl pkcs12 -in "$certs/zhiyi-mac-signing.p12" -info -noout -passin stdin 2>&1) || return 1
    [ "$(printf '%s\n' "$said" | grep -c "pbeWithSHA1And3-KeyTripleDES-CBC")" = 2 ] &&
        /usr/bin/openssl asn1parse -inform DER -in "$certs/zhiyi-mac-signing.p12" | grep -q -E 'OBJECT +:sha1$'
}
expect "... in a .p12 with triple DES and a SHA-1 MAC" old_algorithms
cp "$certs/zhiyi-mac-signing.p12" "$scratch/first.p12"
expect "nothing is overwritten" helper_refuses "nothing is overwritten" make_signing_cert.sh "$twice" "$certs"
expect "... the first file stays" cmp "$scratch/first.p12" "$certs/zhiyi-mac-signing.p12"
expect "two different passwords are refused" helper_refuses "the two passwords differ" make_signing_cert.sh "$password"$'\n'"other-$password"$'\n' "$scratch/certs2"
expect "a short password is refused" helper_refuses "shorter than 12" make_signing_cert.sh $'short\nshort\n' "$scratch/certs3"
expect "... and nothing is written" nothing_under "$scratch/certs2"
ln -s "$root/mac" "$scratch/into-repository"
for script in make_signing_cert.sh make_update_key.sh; do
    expect "$script refuses a folder in the repository" helper_refuses "outside the repository" "$script" "$twice" "$root/build-mac/keys-test"
    expect "$script ... also through a link" helper_refuses "outside the repository" "$script" "$twice" "$scratch/into-repository/keys-test"
done
expect "... and nothing is made there" test ! -e "$root/build-mac/keys-test" -a ! -e "$root/mac/keys-test"

keys="$scratch/update-keys"
expect "make_update_key.sh makes the pair" helper make_update_key.sh "$twice" "$keys"
cp "$scratch/helper.log" "$scratch/keys.log"
update_public=$(cat "$keys/zhiyi-mac-update.pub")
expect "... prints the line for product.env" grep -q -x -F "  release.UPDATE_PUBLIC_KEY=$update_public" "$scratch/keys.log"
expect "... without showing the password" not_in "$password" "$scratch/keys.log"
expect "... a key product_env.sh accepts" "$root/mac/package/product_env.sh" check UPDATE_PUBLIC_KEY "$update_public"
expect "... the private key encrypted" grep -q "BEGIN ENCRYPTED PRIVATE KEY" "$keys/zhiyi-mac-update.key.pem"
expect "... and the owner's only" owner_only "$keys"
expect "... and nothing else is left" listed "$keys" "zhiyi-mac-update.key.pem zhiyi-mac-update.pub "
expect "the update key is not replaced" helper_refuses "nothing is overwritten" make_update_key.sh "$twice" "$keys"

# make_update_manifest.py. What the application reads of its output is checked with the application's
# own code in mac/settings/Tests/UpdateTests.swift; here what it refuses.
release_env="$scratch/manifest.env"
manifest_env() { # the public key's line
    printf 'CHANNEL=dev\nrelease.PRODUCT_NAME=Made\nrelease.UPDATE_BASE_URL=https://example.invalid/releases/download/\nrelease.UPDATE_PUBLIC_KEY=%s\n' "$1" >"$release_env"
}
printf 'a made-up package' >"$scratch/Made-v1.2.3.pkg"
cp "$scratch/Made-v1.2.3.pkg" "$scratch/Made-v1.2.3-rc.1.pkg"
manifest() { # package, password
    rm -rf -- "${scratch:?}/manifest-out"
    printf '%s\n' "$2" | ZHIYI_PRODUCT_ENV="$release_env" /usr/bin/python3 -I "$here/make_update_manifest.py" --pkg "$1" \
        --key "$keys/zhiyi-mac-update.key.pem" --out "$scratch/manifest-out" >"$scratch/helper.log" 2>&1
}
manifest_refused() { # message, package, password
    ! manifest "$2" "$3" && grep -q -F -- "$1" "$scratch/helper.log" && [ ! -e "$scratch/manifest-out" ]
}
manifest_env "$update_public"
expect "make_update_manifest.py signs a package" manifest "$scratch/Made-v1.2.3.pkg" "$password"
expect "... two files" listed "$scratch/manifest-out" "latest-mac.json latest-mac.json.sig "
expect "... without showing the password" not_in "$password" "$scratch/helper.log"
expect "... with the address of the tag mac-v<version>" grep -q -F '"url": "https://example.invalid/releases/download/mac-v1.2.3/Made-v1.2.3.pkg"' "$scratch/manifest-out/latest-mac.json"
expect "a pre-release package is refused" manifest_refused "must be named" "$scratch/Made-v1.2.3-rc.1.pkg" "$password"
expect "a wrong password signs nothing" manifest_refused "reading the private key" "$scratch/Made-v1.2.3.pkg" "not-$password"
manifest_env ""
expect "without UPDATE_PUBLIC_KEY in product.env nothing is signed" manifest_refused "has no UPDATE_PUBLIC_KEY" "$scratch/Made-v1.2.3.pkg" "$password"
/usr/bin/openssl ecparam -name prime256v1 -genkey -noout -out "$scratch/other-key.pem" 2>/dev/null
manifest_env "$(/usr/bin/openssl ec -in "$scratch/other-key.pem" -pubout -outform DER 2>/dev/null | tail -c 64 | /usr/bin/base64)"
expect "a key that is not the pair of product.env's is refused" manifest_refused "not the key of release.UPDATE_PUBLIC_KEY" "$scratch/Made-v1.2.3.pkg" "$password"
# The signature's two forms, with numbers whose first byte is zero or has the high bit set.
expect "the signature keeps r and s of any size" /usr/bin/python3 -I -B -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("m", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
numbers = [bytes(31) + b"\x01", b"\x00" + b"\x80" * 31, b"\x80" + bytes(31), b"\xff" * 32, b"\x7f" * 32, bytes(2) + b"\x11" * 30]
for r in numbers:
    for s in numbers:
        assert m.raw_signature(m.der_signature(r + s)) == r + s
' "$here/make_update_manifest.py"

# ---- ci_sign_manifest.sh -------------------------------------------------------------------------
# make_update_manifest.py --verify, and the signing script of the release workflow, run in a made-up
# tree with the keys made above, on a package that holds nothing but the Info.plist it looks at.
sign="$scratch/sign"
mkdir -p "$sign/mac/release" "$sign/mac/package" "$sign/docs/release-notes" "$sign/runner"
cp "$here/ci_sign_manifest.sh" "$here/make_update_manifest.py" "$sign/mac/release/"
cp "$root/mac/package/product_env.sh" "$sign/mac/package/"
made_address=https://example.invalid/releases/download/
printf 'CHANNEL=dev\nrelease.PRODUCT_NAME=Made\nrelease.UPDATE_BASE_URL=%s\nrelease.UPDATE_PUBLIC_KEY=%s\n' \
    "$made_address" "$update_public" >"$sign/mac/package/product.env"
echo '- made-up notes' >"$sign/docs/release-notes/1.2.3.zh-CN.md"
made_package() { # folder, the app's public key, the app's address
    local contents="$1/payload/Made.app/Contents/Helpers/ZhiyiSettings.app/Contents"
    mkdir -p "$contents" "$1/dist"
    printf '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict><key>ZhiyiUpdatePublicKey</key><string>%s</string><key>ZhiyiUpdateBaseURL</key><string>%s</string></dict></plist>\n' \
        "$2" "$3" >"$contents/Info.plist"
    pkgbuild --root "$1/payload" --identifier invalid.example.made --version 1.2.3 \
        --install-location /private/var/empty "$1/component.pkg" >/dev/null &&
        productbuild --package "$1/component.pkg" "$1/dist/Made-v1.2.3.pkg" >/dev/null &&
        echo made >"$1/dist/build-info.txt" &&
        (cd "$1/dist" && shasum -a 256 Made-v1.2.3.pkg build-info.txt >SHA256SUMS)
}
other_public=$(/usr/bin/openssl ec -in "$scratch/other-key.pem" -pubout -outform DER 2>/dev/null | tail -c 64 | /usr/bin/base64)
expect "a made-up package with the app's key" made_package "$sign/good" "$update_public" "$made_address"
expect "... one whose app has another key" made_package "$sign/app-key" "$other_public" "$made_address"
expect "... one whose app asks elsewhere" made_package "$sign/app-url" "$update_public" https://example.invalid/elsewhere/
mkdir -p "$sign/changed" && cp -R "$sign/good/dist" "$sign/changed/dist" && printf x >>"$sign/changed/dist/Made-v1.2.3.pkg"
key_text=$(cat "$keys/zhiyi-mac-update.key.pem")
other_key_text=$(printf '%s\n' "$password" | /usr/bin/openssl pkcs8 -topk8 -v2 aes-256-cbc -in "$scratch/other-key.pem" -passout stdin 2>/dev/null)
ci_sign() { # folder of the package, further variables or the script
    local dist="$sign/$1/dist" script="$sign/mac/release/ci_sign_manifest.sh"
    shift
    case ${1:-} in *.sh) script=$1; shift ;; esac
    rm -rf -- "${sign:?}/out"
    env -u ZHIYI_PRODUCT_ENV -u ZHIYI_CHANNEL HOME="$scratch" GITHUB_ACTIONS=true GITHUB_EVENT_NAME=push \
        GITHUB_REF=refs/tags/mac-v1.2.3 RUNNER_TEMP="$sign/runner" MACOS_UPDATE_KEY_PEM="$key_text" \
        MACOS_UPDATE_KEY_PASSPHRASE="$password" ${1+"$@"} "$script" "$dist" "$sign/out" >"$sign/said" 2>&1
}
ci_refused() { # message, arguments of ci_sign: refused for that reason, nothing handed on or left
    local message=$1
    shift
    ! ci_sign "$@" && grep -q -F -- "$message" "$sign/said" && [ ! -e "$sign/out" ] && [ -z "$(ls -A "$sign/runner")" ]
}
expect "ci_sign_manifest.sh signs the package of a tag" ci_sign good
expect "... two files" listed "$sign/out" "latest-mac.json latest-mac.json.sig "
expect "... with the address of the tag" grep -q -F "\"url\": \"${made_address}mac-v1.2.3/Made-v1.2.3.pkg\"" "$sign/out/latest-mac.json"
expect "... and the release notes of the version" grep -q -F '"zh-CN": "- made-up notes"' "$sign/out/latest-mac.json"
expect "... leaves no key behind" nothing_under "$sign/runner"
secret_unsaid() { not_in "$password" "$sign/said" && not_in "$(sed -n 2p "$keys/zhiyi-mac-update.key.pem")" "$sign/said" && not_in "PRIVATE KEY" "$sign/said"; }
expect "... and prints neither the key nor its password" secret_unsaid
cp -R "$sign/out" "$sign/signed"
check_signed() { # folder, public key
    /usr/bin/python3 -I -B "$here/make_update_manifest.py" --verify "$1" --public-key "$2"
}
expect "--verify accepts it with the app's key" check_signed "$sign/signed" "$update_public"
another_key_refused() { ! check_signed "$sign/signed" "$other_public"; }
expect "... not with another key" another_key_refused
printf ' ' >>"$sign/signed/latest-mac.json"
changed_manifest_refused() { ! check_signed "$sign/signed" "$update_public"; }
expect "... and not a manifest changed by one byte" changed_manifest_refused
expect "without the key nothing is signed" ci_refused "are not both set" good MACOS_UPDATE_KEY_PEM=
expect "... nor without the password" ci_refused "are not both set" good MACOS_UPDATE_KEY_PASSPHRASE=
expect "a wrong password signs nothing" ci_refused "latest-mac.json was not signed" good MACOS_UPDATE_KEY_PASSPHRASE="not-$password"
expect "another key pair than product.env's signs nothing" ci_refused "not the key of release.UPDATE_PUBLIC_KEY" good MACOS_UPDATE_KEY_PEM="$other_key_text"
expect "an app built with another key gets no manifest" ci_refused "another ZhiyiUpdatePublicKey" app-key
expect "... nor one that asks another address" ci_refused "another ZhiyiUpdateBaseURL" app-url
expect "a package that is not the one of SHA256SUMS is refused" ci_refused "not those of SHA256SUMS" changed
expect "a pre-release tag gets no manifest" ci_refused "only a tag mac-v" good GITHUB_REF=refs/tags/mac-v1.2.3-beta.1
expect "... nor a branch" ci_refused "only a tag mac-v" good GITHUB_REF=refs/heads/main
expect "... nor a run by hand" ci_refused "only a pushed tag" good GITHUB_EVENT_NAME=workflow_dispatch
expect "... nor a pull request" ci_refused "only a pushed tag" good GITHUB_EVENT_NAME=pull_request
expect "outside a GitHub Actions job it signs nothing" ci_refused "GitHub Actions job only" good GITHUB_ACTIONS=
# A signature that does not verify: a copy that changes the manifest between signing and checking.
awk '{ print } /^rm -f -- "\$\{work:\?\}\/key\.pem"$/ { print "printf x >>\"$work/signed/latest-mac.json\"" }' \
    "$here/ci_sign_manifest.sh" >"$sign/mac/release/changed_after_signing.sh"
chmod 755 "$sign/mac/release/changed_after_signing.sh"
unverified_not_handed_on() {
    ! cmp -s "$here/ci_sign_manifest.sh" "$sign/mac/release/changed_after_signing.sh" &&
        ci_refused "does not verify with the public key built into the app" good "$sign/mac/release/changed_after_signing.sh"
}
expect "a signature that does not verify is not handed on" unverified_not_handed_on

# ---- ci_keychain.sh ------------------------------------------------------------------------------
# A copy whose `security` is a stand-in. It is only run when no line of it names the real one.
kc="$scratch/keychain"
mkdir -p "$kc/mac/release" "$kc/mac/package" "$kc/runner"
cp "$root/mac/package/product_env.sh" "$kc/mac/package/"
printf 'CHANNEL=dev\nrelease.SIGNING_CERT_SHA256=\n' >"$kc/mac/package/product.env"
sed "s#^security=/usr/bin/security\$#security=$kc/security#" "$here/ci_keychain.sh" >"$kc/mac/release/ci_keychain.sh"
chmod 755 "$kc/mac/release/ci_keychain.sh"
stand_in "$kc/security" <<'FAKE'
log=$(dirname "$0")/log
printf '%s\n' "$*" >>"$log"
case $1 in
    list-keychains)
        if [ "$#" = 3 ]; then printf '    "%s"\n' /made/login.keychain-db "/made/two words.keychain-db"; fi ;;
    create-keychain) : >"$4" ;;
    delete-keychain) rm -f -- "$2" ;;
    import)
        [ -f "$2" ] || exit 1
        [ "${FAKE_IMPORT:-}" != fail ] || exit 1 ;;
    find-identity) printf '  1) %s "made up" (CSSMERR_TP_NOT_TRUSTED)\n' "${FAKE_IDENTITY:-NONE}" ;;
esac
FAKE
stand_in_only() { # the copy names no other security, and calls it only through the variable
    ! cmp -s "$here/ci_keychain.sh" "$kc/mac/release/ci_keychain.sh" &&
        grep -q -x "security=$kc/security" "$kc/mac/release/ci_keychain.sh" &&
        ! grep -v '^[[:space:]]*#' "$kc/mac/release/ci_keychain.sh" | grep -E '/usr/bin/security|(^|[;&|({!])[[:space:]]*security[[:space:]]'
}
expect "ci_keychain.sh calls security through one variable (replaced for these checks)" stand_in_only
if stand_in_only >/dev/null 2>&1; then
    blob=$(cat "$certs/zhiyi-mac-signing.p12.base64")
    signing_sha1=$(shasum -a 1 <"$certs/zhiyi-mac-signing.cer" | cut -d' ' -f1 | tr 'a-f' 'A-F')
    keychain() { # ref, base64, password, create|delete
        : >"$kc/log"
        : >"$kc/output"
        env -u ZHIYI_PRODUCT_ENV GITHUB_ACTIONS=true RUNNER_TEMP="$kc/runner" GITHUB_OUTPUT="$kc/output" GITHUB_REF="$1" \
            MACOS_SIGNING_P12_BASE64="$2" MACOS_SIGNING_P12_PASSWORD="$3" FAKE_IDENTITY="${FAKE_IDENTITY-$signing_sha1}" \
            "$kc/mac/release/ci_keychain.sh" "$4" >"$kc/said" 2>&1
    }
    nothing_left() { [ -z "$(ls -A "$kc/runner")" ]; }
    keychain_refused() { # message, ref, base64, password
        ! keychain "$2" "$3" "$4" create && grep -q -F -- "$1" "$kc/said" && nothing_left
    }
    outside_actions() {
        : >"$kc/log"
        ! env -u GITHUB_ACTIONS RUNNER_TEMP="$kc/runner" "$kc/mac/release/ci_keychain.sh" create && [ ! -s "$kc/log" ] && nothing_left
    }
    expect "outside a GitHub Actions job it does nothing" outside_actions
    expect "a tag without the secrets fails" keychain_refused "a tag release needs the secrets" refs/tags/mac-v1.2.3 "" ""
    expect "... without touching a keychain" test ! -s "$kc/log"
    expect "a rehearsal without the secrets is ad-hoc" keychain refs/heads/main "" "" create
    expect "... and says so" grep -q '^::warning.*ad-hoc' "$kc/said"
    outputs() { [ "$(tr '\n' ' ' <"$kc/output")" = "$1" ]; }
    expect "... with no identity for the build" outputs "mode=adhoc identity= certificate= "
    expect "one secret without the other fails" keychain_refused "set both, or neither" refs/heads/main "$blob" ""
    expect "a wrong password fails and leaves nothing" keychain_refused "do not give a certificate" refs/tags/mac-v1.2.3 "$blob" "not-$password"
    expect "... before any keychain is made" test ! -s "$kc/log"
    expect "with the secrets it makes the keychain" keychain refs/tags/mac-v1.2.3 "$blob" "$password" create
    expect "... and names the identity and the certificate" outputs "mode=certificate identity=$signing_sha1 certificate=$signing_sha "
    expect "... in the job's folder, put before the others in the search list" grep -q -x -F -- \
        "list-keychains -d user -s $kc/runner/zhiyi-signing/signing.keychain-db /made/login.keychain-db /made/two words.keychain-db" "$kc/log"
    expect "... the key for codesign only" grep -q -E '^import .* -f pkcs12 -P .* -T /usr/bin/codesign$' "$kc/log"
    expect "... the certificate file is gone after the import" test ! -e "$kc/runner/zhiyi-signing/certificate.p12"
    secrets_not_shown() { not_in "$password" "$kc/said" && not_in "$password" "$kc/output" && not_in "${blob:0:60}" "$kc/said" && not_in "${blob:0:60}" "$kc/output"; }
    expect "... neither the password nor the certificate is in what it prints or hands on" secrets_not_shown
    restored='list-keychains -d user -s /made/login.keychain-db /made/two words.keychain-db'
    expect "delete removes it" keychain refs/tags/mac-v1.2.3 "" "" delete
    expect "... restores the search list" grep -q -x -F -- "$restored" "$kc/log"
    expect "... deletes the keychain" grep -q '^delete-keychain ' "$kc/log"
    expect "... and the folder" nothing_left
    expect "delete with nothing there succeeds" keychain refs/heads/main "" "" delete
    expect "... without a call" test ! -s "$kc/log"
    import_fails() { FAKE_IMPORT=fail keychain_refused "security import did not take" refs/tags/mac-v1.2.3 "$blob" "$password"; }
    expect "a failed import leaves nothing behind" import_fails
    expect "... the keychain it had made is deleted" grep -q '^delete-keychain ' "$kc/log"
    no_identity() { FAKE_IDENTITY=NONE keychain_refused "no code signing identity" refs/tags/mac-v1.2.3 "$blob" "$password"; }
    expect "no identity in the keychain fails and leaves nothing" no_identity
    expect "... the search list is restored" grep -q -x -F -- "$restored" "$kc/log"
    printf 'CHANNEL=dev\nrelease.SIGNING_CERT_SHA256=%s\n' "$other_sha" >"$kc/mac/package/product.env"
    expect "another certificate than product.env names is refused" keychain_refused "is not release.SIGNING_CERT_SHA256" refs/tags/mac-v1.2.3 "$blob" "$password"
    expect "... before any keychain is made" test ! -s "$kc/log"
    printf 'CHANNEL=dev\nrelease.SIGNING_CERT_SHA256=%s\n' "$signing_sha" >"$kc/mac/package/product.env"
    expect "the certificate product.env names is taken" keychain refs/tags/mac-v1.2.3 "$blob" "$password" create
    expect "... and removed" keychain refs/tags/mac-v1.2.3 "" "" delete
fi

# ---- the workflows -------------------------------------------------------------------------------
# A top-level permissions block that grants no write, and write-all nowhere.
no_write_at_top() { # workflow
    awk '
        /^[[:space:]]*#/ { next }
        { sub(/[[:space:]]#.*/, "") }
        /write-all/ { bad = 1 }
        top && /^[^ ]/ { top = 0 }
        top && NF && !/^  [a-z-]+: (read|none)[[:space:]]*$/ { bad = 1 }
        /^permissions:/ {
            seen++
            if ($0 ~ /^permissions:[[:space:]]*$/) top = 1
            else if ($0 !~ /^permissions:[[:space:]]*[{][}][[:space:]]*$/) bad = 1
        }
        END { exit bad || seen != 1 }' "$1"
}
permission_mutants_caught() { # workflow: each changed copy must be refused
    local kind copy="$scratch/permissions.yml"
    for kind in write-all one-write none job; do
        awk -v kind="$kind" '
            kind != "job" && skipping && /^ / { next }
            { skipping = 0 }
            kind != "job" && /^permissions:/ {
                if (kind == "write-all") print "permissions: write-all"
                if (kind == "one-write") print "permissions:\n  contents: write"
                skipping = 1
                next
            }
            kind == "job" && /^    runs-on:/ { print; print "    permissions: write-all"; next }
            { print }' "$1" >"$copy"
        ! cmp -s "$1" "$copy" || return 1
        ! no_write_at_top "$copy" || return 1
    done
}
for workflow in "$root"/.github/workflows/macos-*.yml; do
    short=${workflow##*/}
    expect "$short is there" test -f "$workflow"
    expect "$short: every action is a full commit id with its tag in a comment" bash -c '
        lines=$(grep -E "^[[:space:]]*(- )?uses:" "$1")
        [ -n "$lines" ] && ! printf "%s\n" "$lines" | grep -v -E "uses: [A-Za-z0-9._/-]+@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$"' _ "$workflow"
    expect "$short: no write permission at the top, and write-all nowhere" no_write_at_top "$workflow"
    expect "$short: ... and a copy that grants one is caught" permission_mutants_caught "$workflow"
    # The release workflow alone signs; what it may read, and where, is checked below.
    if [ "$short" != macos-release.yml ]; then
        expect "$short: no secret is read" bash -c '! grep -q "secrets\." "$1"' _ "$workflow"
    fi
    expect "$short: no pull_request_target" bash -c '! grep -v "^[[:space:]]*#" "$1" | grep -q pull_request_target' _ "$workflow"
    # An expression inside a run: block would put text from outside into the shell.
    expect "$short: no expression inside a run block" awk '
        { match($0, /^ */); depth = RLENGTH }
        inside && NF && depth <= start { inside = 0 }
        inside && /\$\{\{/ { bad = 1 }
        /^ *(- )?run:/ { if (/\$\{\{/) bad = 1; if (/run: *[|>]/) { inside = 1; start = depth + (/^ *- / ? 2 : 0) } }
        END { exit bad }' "$workflow"
done

release_yml="$root/.github/workflows/macos-release.yml"
# The secrets, each given once. The two of the signing certificate: to the one step that imports it,
# in the job that is behind the environment "release" and runs only for a macOS tag or by hand on the
# default branch. The two of the update key: to the one step that signs the manifest, in the job that
# is behind the environment "update-signing", runs only for a pushed tag of this repository that is
# not a pre-release, after the draft, and may write nothing. Nothing starts the workflow for a pull
# request; the keychain is removed also when the build failed, before anything is uploaded.
cat >"$scratch/signing-rules.py" <<'PY'
import re
import sys

lines = [line.rstrip() for line in open(sys.argv[1], encoding="utf-8")]
lines = [line for line in lines if line.strip() and not line.lstrip().startswith("#")]


def block(start, indent):
    "The lines under the line `start` that are indented more than `indent`."
    at = lines.index(start)
    out = []
    for line in lines[at + 1:]:
        if len(line) - len(line.lstrip()) <= indent:
            break
        out.append(line)
    return out


assert block("on:", 0) == ["  push:", "    tags:", '      - "mac-v*"', "  workflow_dispatch:"], "triggers"
build = block("  build:", 2)
assert build.count("    environment: release") == 1, "the environment of the signing job"
assert [l for l in lines if re.match(r"\s*environment:", l)] == [
    "    environment: release", "    environment: update-signing"], "the two environments"
at = build.index("    if: >-")
assert build[at + 1:at + 3] == [
    "      (github.event_name == 'push' && startsWith(github.ref, 'refs/tags/mac-v')) ||",
    "      (github.event_name == 'workflow_dispatch' && github.ref == format('refs/heads/{0}', github.event.repository.default_branch))",
], "when the signing job runs"
assert not build[at + 3].startswith("      "), "more in the condition"

def steps_of(job):
    steps, name = {}, None
    for line in job[job.index("    steps:") + 1:]:
        if line.startswith("      - "):
            name = line[len("      - "):]
            steps[name] = [line]
        else:
            steps[name].append(line)
    return steps


steps = steps_of(build)
names = list(steps)
signing = steps["name: Prepare the signing certificate"]
secret_lines = [line for line in lines if re.search(r"\bsecrets\s*[.\[:)]|\(\s*secrets\s*\)", line)]
assert secret_lines == [
    "          MACOS_SIGNING_P12_BASE64: ${{ secrets.MACOS_SIGNING_P12_BASE64 }}",
    "          MACOS_SIGNING_P12_PASSWORD: ${{ secrets.MACOS_SIGNING_P12_PASSWORD }}",
    "          MACOS_UPDATE_KEY_PEM: ${{ secrets.MACOS_UPDATE_KEY_PEM }}",
    "          MACOS_UPDATE_KEY_PASSPHRASE: ${{ secrets.MACOS_UPDATE_KEY_PASSPHRASE }}",
], "the secrets that are read"
assert all(line in signing for line in secret_lines[:2]), "the step that gets the secrets"
assert signing[-1] == "        run: mac/release/ci_keychain.sh create", "what the step with the secrets runs"
assert not any("uses:" in line for line in signing), "an action gets the secrets"
remove = steps["name: Remove the signing keychain"]
assert remove[1:] == ["        if: always()", "        run: mac/release/ci_keychain.sh delete"], "the removal"
assert names.index("name: Remove the signing keychain") == names.index("name: Build the release") + 1, "removed after the build"
uploads = [i for i, n in enumerate(names) if any("actions/upload-artifact@" in l for l in steps[n])]
assert uploads and min(uploads) > names.index("name: Remove the signing keychain"), "removed before the uploads"
assert not any("zhiyi-signing" in line or "RUNNER_TEMP" in line or "runner.temp" in line for line in lines), "the keychain's folder"
assert "        run: mac/release/build_release.sh --channel release" in steps["name: Build the release"], "the release identity"
# The job that signs the update manifest, and the one that uploads it.
sign = block("  sign-manifest:", 2)
assert "    environment: update-signing" in sign, "the environment of the update key"
at = sign.index("    needs:")
assert sign[at + 1:at + 3] == ["      - build", "      - draft-release"], "signed after the draft"
at = sign.index("    if: >-")
assert sign[at + 1:at + 3] == [
    "      github.event_name == 'push' && startsWith(github.ref, 'refs/tags/mac-v') &&",
    "      github.repository == 'dd1000001000/zhiyi_ime_mac' && needs.build.outputs.stable == 'true'",
], "when the manifest is signed"
assert not sign[at + 3].startswith("      "), "more in the condition"
at = sign.index("    permissions:")
assert sign[at + 1] == "      contents: read" and not sign[at + 2].startswith("      "), "the signing job writes nothing"
sign_steps = steps_of(sign)
key_step = sign_steps["name: Sign latest-mac.json and check it with the app's public key"]
assert all(line in key_step for line in secret_lines[2:]), "the step that gets the update key"
assert key_step[-1] == "        run: mac/release/ci_sign_manifest.sh dist manifest", "what the step with the key runs"
assert not any("uses:" in line for line in key_step), "an action gets the update key"
publish = block("  publish-manifest:", 2)
assert "    needs: sign-manifest" in publish, "only what was signed is uploaded"
assert not any("upload-artifact@" in line for line in sign + publish), "the manifest as an artifact"
at = publish.index("    concurrency:")
assert publish[at + 1:at + 3] == [
    "      group: macos-update-manifest", "      cancel-in-progress: false"], "one upload at a time, of any tag"
PY
signing_rules() { /usr/bin/python3 -I "$scratch/signing-rules.py" "$1"; }
expect "macos-release.yml: secrets only in the signing steps of the two protected jobs" signing_rules "$release_yml"
rules_catch() { # sed expression: the changed copy is refused
    sed "$1" "$release_yml" >"$scratch/signing.yml"
    ! cmp -s "$release_yml" "$scratch/signing.yml" && ! signing_rules "$scratch/signing.yml"
}
expect "... a copy without the environment is caught" rules_catch '/^    environment: release$/d'
expect "... one that also runs for pull requests" rules_catch 's/^  workflow_dispatch:$/  workflow_dispatch:\
  pull_request:/'
expect "... one that runs by hand on any branch" rules_catch "s/ && github\.ref == format('refs\/heads\/{0}', github\.event\.repository\.default_branch)//"
expect "... one that gives the build a secret" rules_catch 's/^\( *\)SIGN_IDENTITY: .*$/&\
\1P: ${{ secrets.MACOS_SIGNING_P12_PASSWORD }}/'
expect "... one that keeps the keychain after a failure" rules_catch '/^        if: always()$/d'
expect "... one that builds the developer identity" rules_catch 's/ --channel release$//'
expect "... one that signs the manifest without its environment" rules_catch '/^    environment: update-signing$/d'
expect "... one that signs it in the build's environment" rules_catch 's/^    environment: update-signing$/    environment: release/'
expect "... one that gives the build the update key" rules_catch 's/^\( *\)SIGN_IDENTITY: .*$/&\
\1K: ${{ secrets.MACOS_UPDATE_KEY_PEM }}/'
expect "... one that signs in a fork" rules_catch "s/github\.repository == 'dd1000001000\/zhiyi_ime_mac' && //"
expect "... one that signs for a pre-release" rules_catch "s/ && needs\.build\.outputs\.stable == 'true'//"
expect "... one that signs before the draft" rules_catch '/^      - draft-release$/d'
expect "... one that lets two tags upload at once" rules_catch '/^      group: macos-update-manifest$/d'
expect "the repository that may sign is the one the application asks" test \
    "$(ZHIYI_CHANNEL=release "$root/mac/package/product_env.sh" get UPDATE_BASE_URL)" = https://github.com/dd1000001000/zhiyi_ime_mac/releases/download/
# The step that refuses to release an app that is not signed with the certificate.
step_script() { # step name
    awk -v want="      - name: $1" '
        $0 == want { found = 1; next }
        found && /^        run: \|/ { inside = 1; next }
        inside && NF && !/^          / { exit }
        inside { print substr($0, 11) }' "$release_yml"
}
stable_tag() { # tag: what the build job's tag step says for it, VERSION being 1.2.3
    rm -rf -- "${scratch:?}/tag" && mkdir -p "$scratch/tag" && echo 1.2.3 >"$scratch/tag/VERSION" && : >"$scratch/tag/output" &&
        (cd "$scratch/tag" && TAG="$1" GITHUB_OUTPUT="$scratch/tag/output" bash -e "$scratch/tag.sh")
}
step_script "Check the tag against VERSION" >"$scratch/tag.sh"
said_stable() { stable_tag mac-v1.2.3 && grep -q -x 'stable=true' "$scratch/tag/output"; }
expect "a release tag is marked for a manifest" said_stable
said_prerelease() { stable_tag mac-v1.2.3-beta.1 && [ ! -s "$scratch/tag/output" ]; }
expect "... a pre-release tag is not" said_prerelease
step_script "Refuse a package that is not signed with the certificate" >"$scratch/refuse.sh"
mkdir -p "$scratch/refuse/dist"
release_step() { # signing line of build-info.txt
    printf '%s\n' "$1" >"$scratch/refuse/dist/build-info.txt"
    [ -s "$scratch/refuse.sh" ] && (cd "$scratch/refuse" && bash -eo pipefail "$scratch/refuse.sh")
}
expect "a draft release is made of an app signed with a certificate" release_step "signing: certificate SHA-256 $cert_sha; the .pkg is not signed"
adhoc_not_released() { ! release_step "signing: ad-hoc; the .pkg is not signed"; }
expect "... and of no ad-hoc one" adhoc_not_released
expect "the debug symbols are an artifact of their own" bash -c '
    grep -q -x "          name: zhiyi-macos-symbols" "$1" && grep -q -x "          path: build-mac/release/symbols-dist/" "$1"' _ "$release_yml"
expect "... which no other job downloads" awk '
    /uses: actions\/download-artifact@/ { download = 1; n++; next }
    download && /^ +name:/ { if ($2 != "zhiyi-macos-release") bad = 1; download = 0 }
    END { exit bad || download || n != 3 }' "$release_yml"
# The step that makes the draft release, run here with a function in place of gh.
awk '
    /- name: Create the draft release/ { found = 1 }
    found && /^        run: \|/ { inside = 1; next }
    inside && NF && !/^          / { inside = 0; found = 0 }
    inside { print substr($0, 11) }' "$release_yml" >"$scratch/draft.sh"
mkdir -p "$scratch/draft/dist"
echo made >"$scratch/draft/dist/build-info.txt"
echo made >"$scratch/draft/dist/SHA256SUMS"
draft() {
    (cd "$scratch/draft" && env -u GH_TOKEN TAG=mac-v1.2.3 GITHUB_REPOSITORY=made/up \
        bash -c 'set -eo pipefail; gh() { printf "%s\n" "$@" >gh.args; }; . "$1"' _ "$scratch/draft.sh")
}
expect "the step that makes the draft release runs" draft
expect "... as a draft, with the files of dist" grep -q -x -- '--draft' "$scratch/draft/gh.args"
expect "the notes' verification names the workflow that must have signed" grep -q -F -- 'gh attestation verify <file> --repo made/up --signer-workflow made/up/.github/workflows/macos-release.yml ' "$scratch/draft/notes.md"
expect "... and the tag it must have been built from" grep -q -F -- ' --source-ref refs/tags/mac-v1.2.3`' "$scratch/draft/notes.md"

# The steps after the signing, run here with a function in place of gh and files in place of releases.
step_script "Hand it on only for the published release" >"$scratch/hand.sh"
mkdir -p "$scratch/hand/dist" "$scratch/hand/manifest"
echo 'a made-up package' >"$scratch/hand/dist/Made-v1.2.3.pkg"
cp "$sign/good/dist/build-info.txt" "$scratch/hand/dist/"
made_digest="sha256:$(shasum -a 256 "$scratch/hand/dist/Made-v1.2.3.pkg" | cut -d' ' -f1)"
printf '{"version": "1.2.3", "file": "Made-v1.2.3.pkg", "sha256": "%s"}\n' "${made_digest#sha256:}" >"$scratch/hand/manifest/latest-mac.json"
echo made-signature >"$scratch/hand/manifest/latest-mac.json.sig"
release_json() { # isDraft, isPrerelease, digest
    printf '{"isDraft": %s, "isPrerelease": %s, "assets": [{"name": "Made-v1.2.3.pkg", "digest": "%s"}]}\n' "$@" >"$scratch/hand/release.json"
}
hand() {
    : >"$scratch/hand/output"
    (cd "$scratch/hand" && env -u GH_TOKEN TAG=mac-v1.2.3 GITHUB_REPOSITORY=made/up GITHUB_OUTPUT="$scratch/hand/output" \
        bash -c 'set -e; gh() { while [ "$1" != --jq ]; do shift; done; /usr/bin/jq -r "$2" release.json; }; . "$1"' _ "$scratch/hand.sh") >"$scratch/hand.log" 2>&1
}
held_back() { ! hand && grep -q -F 'nothing is uploaded' "$scratch/hand.log" && [ ! -s "$scratch/hand/output" ]; }
release_json true false "$made_digest"
expect "a draft release gets no manifest" held_back
release_json false true "$made_digest"
expect "... nor a pre-release" held_back
release_json false false sha256:0000
expect "... nor a release with another package" held_back
rm "$scratch/hand/release.json"
expect "... nor one that cannot be read" held_back
release_json false false "$made_digest"
expect "the published release with this package gets it" hand
expect "... as four outputs" test "$(cut -d= -f1 <"$scratch/hand/output" | tr '\n' ' ')" = "manifest signature manifest_sha256 signature_sha256 "
step_script "The signed manifest" >"$scratch/decode.sh"
said_output() { sed -n "s/^$1=//p" "$scratch/hand/output"; }
decode() { # work folder, the manifest's SHA-256
    rm -rf -- "${scratch:?}/$1" && mkdir -p "$scratch/$1" &&
        (cd "$scratch/$1" && MANIFEST="$(said_output manifest)" SIGNATURE="$(said_output signature)" MANIFEST_SHA256="$2" \
            SIGNATURE_SHA256="$(said_output signature_sha256)" bash -e "$scratch/decode.sh")
}
expect "the uploading job gets the same bytes" decode publish "$(said_output manifest_sha256)"
expect "... both files" bash -c 'cmp "$1/hand/manifest/latest-mac.json" "$1/publish/manifest/latest-mac.json" && cmp "$1/hand/manifest/latest-mac.json.sig" "$1/publish/manifest/latest-mac.json.sig"' _ "$scratch"
other_bytes_refused() { ! decode publish-other 0000000000000000000000000000000000000000000000000000000000000000; }
expect "... and refuses others" other_bytes_refused
step_script "Upload it to the release mac" >"$scratch/upload.sh"
upload() { # the version the release mac announces ("" for no release, "none" for no manifest), "draft" when it is one
    rm -rf -- "${scratch:?}/up" && mkdir -p "$scratch/up/manifest" && cp "$scratch/hand/manifest/"* "$scratch/up/manifest/" || return 1
    case $1 in
        "") ;;
        none) mkdir "$scratch/up/mac" ;;
        *) mkdir "$scratch/up/mac" && printf '{"version": "%s"}\n' "$1" >"$scratch/up/mac/latest-mac.json" ;;
    esac
    cp "$scratch/hand/release.json" "$scratch/up/" && : >"$scratch/up/gh.log" || return 1
    [ "${2:-}" != draft ] || : >"$scratch/up/mac-draft"
    (cd "$scratch/up" && env -u GH_TOKEN TAG=mac-v1.2.3 GITHUB_REPOSITORY=made/up bash -c '
        set -e
        gh() {
            echo "$*" >>gh.log
            case $2 in
                view)
                    case "$3 $*" in
                        "mac "*isDraft*) if [ -e mac-draft ]; then echo true; else echo false; fi ;;
                        "mac "*) [ -d mac ] && ls mac ;;
                        *)
                            while [ "$1" != --jq ]; do shift; done
                            /usr/bin/jq -r "$2" release.json ;;
                    esac ;;
                download)
                    while [ "$1" != --pattern ]; do shift; done
                    mkdir -p "$4" && cp mac/$2 "$4/" ;;
                upload) cp manifest/latest-mac.json manifest/latest-mac.json.sig mac/ ;;
                create) mkdir mac && cp manifest/latest-mac.json manifest/latest-mac.json.sig mac/ ;;
            esac
        }
        . "$1"' _ "$scratch/upload.sh") >"$scratch/upload.log" 2>&1
}
uploaded() { cmp "$scratch/up/manifest/latest-mac.json" "$scratch/up/mac/latest-mac.json" && cmp "$scratch/up/manifest/latest-mac.json.sig" "$scratch/up/mac/latest-mac.json.sig"; }
first_upload() { upload "" && uploaded && grep -q '^release create mac .*--latest=false' "$scratch/up/gh.log"; }
expect "the first manifest makes the release mac, not marked latest" first_upload
replaces() { upload "$1" && uploaded && grep -q '^release upload mac .*--clobber' "$scratch/up/gh.log"; }
expect "an older manifest is replaced" replaces 1.2.2
expect "... one of the same version too" replaces 1.2.3
expect "... and an empty release mac is filled" replaces none
newer_stays() {
    ! upload 1.10.0 && grep -q -F 'it is not replaced' "$scratch/upload.log" &&
        grep -q -F 1.10.0 "$scratch/up/mac/latest-mac.json" && ! grep -q -E '^release (upload|create)' "$scratch/up/gh.log"
}
expect "a newer version's manifest stays" newer_stays
draft_mac_reported() { ! upload 1.2.2 draft && grep -q -F 'the release mac is a draft' "$scratch/upload.log"; }
expect "a release mac the app cannot read is not called done" draft_mac_reported
withdrawn() { ! upload 1.2.2 && grep -q -F 'nothing is uploaded' "$scratch/upload.log" && ! grep -q -E '^release (upload|create)' "$scratch/up/gh.log"; }
release_json true false "$made_digest"
expect "a release made a draft again after the signing gets no manifest" withdrawn
release_json false false sha256:0000
expect "... nor one whose package was changed" withdrawn
echo '{"isDraft": false, "isPrerelease": false, "assets": []}' >"$scratch/hand/release.json"
expect "... nor one whose package was removed" withdrawn
release_json false false "$made_digest"

echo
if [ "$failures" -eq 0 ]; then
    echo "test_release: all $checks checks passed"
else
    echo "test_release: $failures of $checks checks FAILED"
    exit 1
fi
