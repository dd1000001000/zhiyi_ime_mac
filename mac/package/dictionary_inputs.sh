# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What the dictionary preparation (scripts/prepare_dictionary_bundle.py) reads, and the stamp of a
# prepared bundle made from it. build_app.sh keeps its prepared dictionaries while the stamp is the
# same; the list is written only here, so that a new input is added once for every user of it.
# shellcheck shell=bash

# The input files under ROOT, one path per line, sorted: the scripts the preparation runs and
# imports, the data files it names, the tools, schemas and scheme packs of data/, the OpenCC tables
# (the Traditional data's Taiwan forms read them), and the two engine sources zhiyi-scheme compiles
# the shuangpin tables with. A file that does not exist is left out (data/*.dict.db.zip may be
# unpacked to .dict.db by hand; the preparation finds either). With SOURCES (the folder of the
# Traditional shape tables' sources, --table-sources), every file under it too, but not the marker
# fetch_inputs.sh leaves in its folders.
zy_dictionary_inputs() { # root [sources]
    local root=$1 sources=${2:-} file
    {
        for file in "$root"/data/*.dict.db.zip "$root"/data/*.dict.db \
                    "$root/data/pinyin_additions.tsv" "$root/data/pinyin_letter_words.tsv" \
                    "$root/data/symbol_catalog.json" "$root/data/symbols.json" \
                    "$root/data/wubi_ranking_overrides.json" \
                    "$root/data/pinyin-hant.regions.tsv" "$root/data/jyutping.schema.json" \
                    "$root/data/yue_colloquial.txt" "$root/data/zhuyin-tones.bin" \
                    "$root/scripts/prepare_dictionary_bundle.py" "$root/scripts/build_pinyin_topn.py" \
                    "$root/scripts/dictionary_bundle_layout.py" "$root/scripts/source_date.py" \
                    "$root/engine/src/shuangpin_compiler.cc" "$root/engine/src/scheme_package.cc"; do
            if [ -f "$file" ]; then printf '%s\n' "$file"; fi
        done
        /usr/bin/find "$root/data/tools" "$root/data/schemas" "$root/data/schemes" "$root/data/opencc" -type f \
            -not -path '*/__pycache__/*' -not -name '.DS_Store' 2>/dev/null
        if [ -n "$sources" ]; then
            /usr/bin/find "$sources" -type f -not -name '.DS_Store' -not -name '.zhiyi-fetch-inputs' 2>/dev/null
        fi
    } | LC_ALL=C /usr/bin/sort
}

# The stamp (a SHA-256) of the inputs under ROOT and SOURCES ("" for a bundle without the Traditional
# data) and of the PROGRAMs the preparation runs (topn_builder, zhiyi-scheme): the name, size and
# modification time of each input file, and the size of each program that exists. Any change of an
# input therefore gives another stamp, and so does a bundle with the Traditional data instead of
# one without it.
zy_dictionary_stamp() { # root sources [program...]
    local root=$1 sources=$2 program file
    shift 2
    {
        if [ -n "$sources" ]; then echo "with the Traditional data"; fi
        zy_dictionary_inputs "$root" "$sources" | while IFS= read -r file; do
            /usr/bin/stat -f '%N %z %m' "$file"
        done
        for program in "$@"; do
            if [ -f "$program" ]; then /usr/bin/stat -f '%z' "$program"; fi
        done
    } | /usr/bin/shasum -a 256 | /usr/bin/cut -d' ' -f1
}
