# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks of the data folder of an app that the shared verifier (scripts/verify_dictionary_bundle.py)
# does not make, and what the Traditional Chinese data needs. Sourced by build_app.sh; check_scripts.sh
# runs each one on small trees, with mutants. Each function takes the Python to run as its first
# argument and runs it with -I.
# shellcheck shell=bash

# The files of data/ every app copies as they are, next to the prepared dictionaries: OpenCC's six
# tables (Simplified <-> Traditional, the Taiwan and Hong Kong forms; engine script_convert.cc) and
# Zhuyin's keyboard layouts (engine zhuyin_layout.cc). As Windows' scripts/package.py copy_config.
ZY_OPENCC_TABLES="STPhrases.txt STCharacters.txt TSPhrases.txt TSCharacters.txt TWVariants.txt HKVariants.txt"
ZY_HANT_COPIED="zhuyin_layouts.json ui.zh-TW.json"

# What mixed typing reads (engine mixed_keys.cc, word_counts.cc): how often an English word is written
# inside Chinese text, and the Chinese words a sentence is cut into. In every app.
ZY_WORD_COUNTS="mixed_english.tsv words.zh-Hans.tsv words.zh-Hant.tsv"

# Prints what is wrong with ZY_WORD_COUNTS in DATA (the data folder of an app built from ROOT), one a
# line, and returns 1; silent and 0 when each is there, is the one of ROOT/data and can be read. The
# engine drops a list it cannot read without a word: every line is "word<TAB>count", and words.*.tsv
# have "#total<TAB>number" and their words in the order of their bytes, each once.
zy_word_counts_wrong() { # python root data
    # shellcheck disable=SC2086 # (names without spaces)
    "$1" -I - "$2" "$3" $ZY_WORD_COUNTS <<'PY'
import os, sys
root, data = sys.argv[1:3]

def wrong(name):
    path = os.path.join(data, name)
    if not os.path.isfile(path) or os.path.islink(path):
        return "is missing"
    with open(path, "rb") as f:
        content = f.read()
    with open(os.path.join(root, "data", name), "rb") as f:
        if f.read() != content:
            return "is not the one of the sources"
    total, before, words = 0, b"", 0
    chinese = name.startswith("words.")
    for number, line in enumerate(content.split(b"\n"), 1):
        if line.startswith(b"#total\t"):
            total = int(line[7:]) if line[7:].isdigit() else 0
        if not line or line.startswith(b"#"):
            continue
        word, tab, count = line.partition(b"\t")
        if not word or not tab or not count.isdigit():
            return f"line {number} is not a word and a count"
        if chinese and word <= before:
            return f"line {number} is out of order"
        before = word
        words += 1
    if not words:
        return "has no words"
    if chinese and total < 1:
        return "has no #total"
    return None

problems = [f"{name} {said}" for name in sys.argv[3:] if (said := wrong(name))]
for line in problems:
    print(line)
sys.exit(1 if problems else 0)
PY
}

# Prints what the Traditional data needs and SOURCES (the shape tables' sources, --table-sources)
# or ROOT/data lacks, one path a line; nothing when all is there. Fails when it cannot tell.
zy_hant_missing() { # python root sources
    "$1" -B -I - "$2" "$3" <<'PY'
import os, sys
root, sources = sys.argv[1:3]
sys.path.insert(0, os.path.join(root, "scripts"))
from prepare_dictionary_bundle import missing_hant_sources
for path in missing_hant_sources(os.path.join(root, "data"), sources):
    print(path)
PY
}

# Says why FILE (the default.json of the app) may not ship and returns 1; silent and 0 when it may.
# It must not have "languages", "methods" or "shape_tables" at the top: a layer with them stops the
# move of the older flat settings into them (engine input_methods.cc). As Windows' preflight
# check_default_config.
zy_check_default_config() { # python file
    "$1" -I - "$2" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        config = json.load(f)
except (OSError, ValueError) as error:
    sys.exit(f"default.json cannot be read: {error}")
if not isinstance(config, dict):
    sys.exit("default.json is not an object")
found = [key for key in ("languages", "methods", "shape_tables") if key in config]
if found:
    sys.exit("default.json has " + ", ".join(found) + ": only the user's file may have them")
PY
}

# Prints each file under DIR that is or names rime-cantonese's place-name files, which are under
# the ODbL and never shipped (the Jyutping dictionary is made without them), and returns 1; silent
# and 0 when there is none. A file whose name has "maps" as a part (jyut6ping3.maps.dict.yaml) or
# "odbl", and a text file (.yaml .json .txt .tsv, under 64 MB) with "jyut6ping3.maps" in it. As
# Windows' scripts/package_checks/no_maps.py.
zy_find_odbl_maps() { # python dir
    "$1" -I - "$2" <<'PY'
import os, re, sys
top = sys.argv[1]
name_pattern = re.compile(r"(^|\.)maps(\.|$)|odbl", re.IGNORECASE)
found = []
for folder, subfolders, names in os.walk(top):
    subfolders.sort()
    for name in sorted(names):
        path = os.path.join(folder, name)
        rel = os.path.relpath(path, top)
        if name_pattern.search(name):
            found.append(rel + " (a maps or ODbL file)")
        elif (name.lower().endswith((".yaml", ".json", ".txt", ".tsv")) and not os.path.islink(path)
              and os.path.getsize(path) < (64 << 20)):
            with open(path, "rb") as f:
                if b"jyut6ping3.maps" in f.read():
                    found.append(rel + " (names jyut6ping3.maps)")
for line in found:
    print(line)
sys.exit(1 if found else 0)
PY
}

# Prints each file of the Traditional Chinese data that DATA (the data folder of a built app) lacks,
# one path relative to DATA a line; nothing when all is there. Fails when it cannot tell. The files
# are those verify_dictionary_bundle.py --require-hant asks for (OPTIONAL_MANIFEST_FILES of
# scripts/dictionary_bundle_layout.py), OpenCC's tables in opencc/ and ZY_HANT_COPIED. Only that
# they are there: build_app.sh verified what they hold. make_pkg.sh refuses a release without them.
zy_app_hant_missing() { # python root data
    local name files=()
    for name in $ZY_OPENCC_TABLES; do files+=("opencc/$name"); done
    for name in $ZY_HANT_COPIED; do files+=("$name"); done
    "$1" -B -I - "$2" "$3" "${files[@]}" <<'PY'
import os, sys
root, data = sys.argv[1:3]
sys.path.insert(0, os.path.join(root, "scripts"))
from dictionary_bundle_layout import OPTIONAL_MANIFEST_FILES
names = [name for _, name in OPTIONAL_MANIFEST_FILES] + sys.argv[3:]
for name in names:
    path = os.path.join(data, name)
    if not os.path.isfile(path) or os.path.islink(path):
        print(name)
PY
}
