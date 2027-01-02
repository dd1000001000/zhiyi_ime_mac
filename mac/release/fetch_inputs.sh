#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Fetches every third-party file a macOS package is built from, from public places, and checks each
# one against its pinned SHA-256 (and size). A download that does not match is removed and the script
# fails; nothing unchecked is left under a name the build reads.
#
#   mac/release/fetch_inputs.sh [--only PART]... [CACHE_DIR]
#
#   CACHE_DIR   default: build-mac/release/cache under the repository
#   --only      onnxruntime, llama, glossary, hant or model (repeatable; default: all five)
#
# Result:
#   CACHE_DIR/downloads/<name>       the files of inputs.pins, as downloaded
#   CACHE_DIR/onnxruntime/           ONNX Runtime unpacked: LAYA_ORT_DIR of build_app.sh
#   CACHE_DIR/glossary/              glossary.json and the two packs: ZHIYI_GLOSSARY_DIR
#   CACHE_DIR/tables/<repository>/   the sources of the built-in Traditional shape tables (Cangjie 5,
#                                    Cangjie 3, Quick 3, Array 30), laid out as
#                                    data/tools/build_builtin_tables.py names them: ZHIYI_TABLE_SOURCES
#   <repository>/models/laya, ngram  the recommendation model and the n-grams (zh.ngram, the
#                                    Traditional zh-Hant-free.ngram and the Cantonese
#                                    zh-yue.ngram), put there by
#                                    scripts/fetch_model.py, which pins and checks them
# The llama.cpp source stays an archive: build_release.sh unpacks a fresh copy to patch.
#
# In CACHE_DIR only the folders downloads/, onnxruntime/, glossary/ and tables/ (with its three
# folders) are written, and only such a folder that this script made (it leaves the file .zhiyi-fetch-inputs in each) or found empty is
# ever changed or removed. Anything else under one of those names stops the script.
#
# scripts/fetch_model.py writes a file before it checks it, so here it writes into new folders
# beside models/laya and models/ngram; only files that match their pins are moved into those two.
# When it fails, a file there that is under a pinned name and does not match (left by an earlier run
# by hand) is renamed to <name>.unverified, which no build reads.
#
# Not fetched: the translation model and the voice models. Users download them in the settings
# program; no package holds them.
#
# Environment: PYTHON (default python3), ZHIYI_CURL (the downloader, default /usr/bin/curl; the
# checks of this script do not depend on which one it is), ZHIYI_PINS (default inputs.pins beside
# this script; for test_release.sh).
set -euo pipefail
umask 022

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
die() { echo "fetch_inputs: $*" >&2; exit 1; }

curl=${ZHIYI_CURL:-/usr/bin/curl}
python=${PYTHON:-python3}
pins=${ZHIYI_PINS:-$here/inputs.pins}

parts=()
cache=
while [ $# -gt 0 ]; do
    case $1 in
        --only)
            [ $# -ge 2 ] || die "--only needs a part"
            case $2 in onnxruntime | llama | glossary | hant | model) parts+=("$2") ;; *) die "unknown part: $2" ;; esac
            shift 2
            ;;
        -*) die "unknown option: $1" ;;
        *)
            [ -z "$cache" ] || die "one cache folder, not two"
            cache=$1
            shift
            ;;
    esac
done
[ ${#parts[@]} -gt 0 ] || parts=(onnxruntime llama glossary hant model)
cache=${cache:-$root/build-mac/release/cache}
case $cache in /*) ;; *) cache="$PWD/$cache" ;; esac
[ -f "$pins" ] || die "no pins file: $pins"
mkdir -p "$cache"

# ---- the folders of the cache that this script owns ----------------------------------------------
marker=.zhiyi-fetch-inputs
made=()  # the folders this run made
staging= # the folder ONNX Runtime is being unpacked into

cleanup() {
    local status=$? dir
    case $staging in "$cache"/.onnxruntime.??????) rm -rf -- "$staging" ;; esac
    # A folder made by this run that nothing went into goes again.
    for dir in ${made[@]+"${made[@]}"}; do
        if [ "$(ls -A "$dir" 2>/dev/null)" = "$marker" ]; then
            rm -f -- "${dir:?}/$marker"
            rmdir -- "$dir"
        fi
    done
    exit "$status"
}
trap cleanup EXIT

# not_foreign DIR: nothing is there, or a folder of this script's, or an empty one.
not_foreign() {
    if [ ! -e "$1" ] && [ ! -L "$1" ]; then return 0; fi
    [ -d "$1" ] && [ ! -L "$1" ] && { [ -f "$1/$marker" ] || [ -z "$(ls -A "$1")" ]; } ||
        die "$1 is not a folder this script made: nothing in it was changed. Move it away, or give another cache folder."
}
# own DIR: DIR is a folder of this script's from here on.
own() {
    not_foreign "$1"
    if [ ! -d "$1" ]; then
        mkdir -- "$1"
        made+=("$1")
    fi
    : >"$1/$marker"
}

wants() {
    local part
    for part in "${parts[@]}"; do [ "$part" = "$1" ] && return 0; done
    return 1
}

# matches FILE SHA256 SIZE
matches() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$(stat -f %z "$1")" = "$3" ] &&
        [ "$(shasum -a 256 <"$1" | cut -d' ' -f1)" = "$2" ]
}

# fetch NAME: CACHE_DIR/downloads/NAME, as inputs.pins says.
fetch() {
    local name=$1 line sha size url dest
    line=$(awk -v name="$name" '$1 == name' "$pins")
    [ -n "$line" ] || die "inputs.pins has no $name"
    [ "$(printf '%s\n' "$line" | wc -l | tr -d ' ')" = 1 ] || die "inputs.pins names $name twice"
    read -r _ sha size url <<<"$line"
    [[ $sha =~ ^[0-9a-f]{64}$ ]] || die "the pin of $name has no SHA-256"
    [[ $size =~ ^[1-9][0-9]*$ ]] || die "the pin of $name has no size"
    [[ $url =~ ^https://[^[:space:]]+$ ]] || die "the pin of $name has no https address"
    own "$cache/downloads"
    dest="$cache/downloads/$name"
    if matches "$dest" "$sha" "$size"; then
        echo "cached     $name"
        return 0
    fi
    rm -f -- "${dest:?}" "${dest:?}.part"
    echo "download   $url"
    # -q first: no ~/.curlrc. https only, redirects included.
    "$curl" -q --fail --location --silent --show-error --proto '=https' --proto-redir '=https' \
        --retry 3 --connect-timeout 30 --max-time 1800 --max-filesize "$size" -o "$dest.part" "$url" || {
        rm -f -- "${dest:?}.part"
        die "could not download $name"
    }
    if ! matches "$dest.part" "$sha" "$size"; then
        local got_size got_sha
        got_size=$(stat -f %z "$dest.part" 2>/dev/null || echo 0)
        got_sha=$(shasum -a 256 <"$dest.part" | cut -d' ' -f1)
        rm -f -- "${dest:?}.part"
        die "$name does not match its pin: got $got_size bytes, SHA-256 $got_sha; pinned $size bytes, $sha"
    fi
    mv -f -- "$dest.part" "$dest"
    echo "verified   $name  $sha"
}

if wants onnxruntime; then
    fetch onnxruntime.nupkg
    # Unpacked again from the checked package every time: what was unpacked before is not trusted.
    not_foreign "$cache/onnxruntime"
    rm -rf -- "${cache:?}/onnxruntime"
    staging=$(mktemp -d "$cache/.onnxruntime.XXXXXX")
    "$python" -I - "$cache/downloads/onnxruntime.nupkg" "$staging" <<'PY'
import os
import sys
import zipfile

package, out = sys.argv[1:3]
folders = ("runtimes/osx-arm64/", "build/native/include/")
files = ("LICENSE", "ThirdPartyNotices.txt")
required = files + ("runtimes/osx-arm64/native/libonnxruntime.dylib",
                    "build/native/include/onnxruntime_cxx_api.h")
done = set()
with zipfile.ZipFile(package) as z:
    for info in z.infolist():
        name = info.filename
        if info.is_dir() or not (name.startswith(folders) or name in files):
            continue
        if any(part in ("", ".", "..") for part in name.split("/")) or "\\" in name:
            sys.exit("fetch_inputs: a name in the ONNX Runtime package is not a plain path")
        path = os.path.join(out, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "xb") as target:
            target.write(z.read(info))
        done.add(name)
missing = [name for name in required if name not in done]
if missing:
    sys.exit("fetch_inputs: the ONNX Runtime package lacks " + ", ".join(missing))
PY
    : >"$staging/$marker"
    chmod 755 "$staging"
    mv -- "$staging" "$cache/onnxruntime"
    staging=
    echo "unpacked   ONNX Runtime"
fi

if wants llama; then
    fetch llama.cpp-b11480.tar.gz
fi

if wants glossary; then
    for name in glossary.json zh-en.v2.gloss en-zh.v2.gloss; do fetch "$name"; done
    not_foreign "$cache/glossary"
    rm -rf -- "${cache:?}/glossary"
    own "$cache/glossary"
    for name in glossary.json zh-en.v2.gloss en-zh.v2.gloss; do
        cp -- "$cache/downloads/$name" "$cache/glossary/$name"
    done
fi

if wants hant; then
    # The sources of the four built-in Traditional shape tables, each file pinned in inputs.pins with
    # the SHA-256 of Windows' scripts/deps.lock.json (group hant). "<repository> <file>...": the
    # folders and names data/tools/build_builtin_tables.py (TABLES) reads under ZHIYI_TABLE_SOURCES.
    hant_tables="rime-cangjie cangjie5.dict.yaml cangjie5.base.dict.yaml cangjie5.stem.dict.yaml cangjie5.extended.dict.yaml
ibus-table-chinese cangjie3.txt quick3.txt
rime-array array30_main.dict.yaml array30_phrases.dict.yaml"
    while read -r repository names; do
        for name in $names; do fetch "$name"; done
    done <<<"$hant_tables"
    # Copied again from the checked downloads every time, as the glossary is, with their times (the
    # stamp of the prepared dictionaries, mac/package/dictionary_inputs.sh, reads them).
    not_foreign "$cache/tables"
    while read -r repository _; do not_foreign "$cache/tables/$repository"; done <<<"$hant_tables"
    # tables/ holds this script's marker and the three folders, nothing else: anything else in it
    # (someone's own folder or file) stops the script before tables/ is removed.
    if [ -d "$cache/tables" ]; then
        hant_repositories=" $marker $(while read -r repository _; do printf '%s ' "$repository"; done <<<"$hant_tables")"
        while IFS= read -r entry; do
            [ -n "$entry" ] || continue
            case $hant_repositories in
                *" $entry "*) ;;
                *) die "$cache/tables/$entry is not something this script made: nothing in $cache/tables was changed. Move it away, or give another cache folder." ;;
            esac
        done <<<"$(ls -A "$cache/tables")"
    fi
    rm -rf -- "${cache:?}/tables"
    own "$cache/tables"
    while read -r repository names; do
        own "$cache/tables/$repository"
        for name in $names; do cp -p -- "$cache/downloads/$name" "$cache/tables/$repository/$name"; done
    done <<<"$hant_tables"
    echo "copied     the sources of the Traditional shape tables to $cache/tables"
fi

if wants model; then
    # scripts/fetch_model.py as it is (its pins, its checks), with its two destinations pointed at
    # new folders: see the top of this file.
    "$python" -I - "$root/scripts/fetch_model.py" <<'PY' || die "scripts/fetch_model.py failed (above)"
import importlib.util
import os
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("fetch_model", sys.argv[1])
model = importlib.util.module_from_spec(spec)
spec.loader.exec_module(model)

real = {"DEST": model.DEST, "NGRAM_DEST": model.NGRAM_DEST}
pinned = [("DEST", name, sha) for name, sha in model.FILES.items()]
pinned.append(("NGRAM_DEST", model.NGRAM_FILE, model.NGRAM_SHA256))
pinned.append(("NGRAM_DEST", model.HANT_NGRAM_FILE, model.HANT_NGRAM_SHA256))
pinned.append(("NGRAM_DEST", model.YUE_NGRAM_FILE, model.YUE_NGRAM_SHA256))


def matches(path, sha):
    return os.path.isfile(path) and model.sha256(path) == sha


staged = {}
done = False
try:
    for key, folder in real.items():
        os.makedirs(folder, exist_ok=True)
        # Beside the folder, on its volume (a move is then a rename), and not inside it.
        staged[key] = tempfile.mkdtemp(prefix=".fetch-", dir=os.path.dirname(os.path.realpath(folder)))
        setattr(model, key, staged[key])
    # As fetch_model.py does in its own folder: models of earlier versions go.
    for name in model.OLD_FILES:
        if os.path.exists(os.path.join(real["DEST"], name)):
            os.remove(os.path.join(real["DEST"], name))
    # What is there and right is not downloaded again.
    for key, name, sha in pinned:
        if matches(os.path.join(real[key], name), sha):
            shutil.copyfile(os.path.join(real[key], name), os.path.join(staged[key], name))
    if model.fetch() != 0:
        sys.exit(1)
    for key, name, sha in pinned:
        if not matches(os.path.join(staged[key], name), sha):
            sys.exit("fetch_inputs: scripts/fetch_model.py did not leave %s as pinned" % name)
    for key, name, sha in pinned:
        if not matches(os.path.join(real[key], name), sha):
            os.replace(os.path.join(staged[key], name), os.path.join(real[key], name))
    done = True
    print("checked    the model in %s, the n-grams in %s" % (real["DEST"], real["NGRAM_DEST"]))
finally:
    for folder in staged.values():
        shutil.rmtree(folder)
    if not done:
        for key, name, sha in pinned:
            path = os.path.join(real[key], name)
            if os.path.lexists(path) and not matches(path, sha):
                os.replace(path, path + ".unverified")
                print("fetch_inputs: %s did not match its pin: renamed to %s.unverified" % (path, name), file=sys.stderr)
PY
fi

echo "inputs ready in $cache"
