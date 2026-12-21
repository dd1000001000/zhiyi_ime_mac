# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The licence files every build of the app holds in Contents/Resources/licenses/, whatever else it
# embeds: where each comes from, and how an app is checked against them. Sourced by build_app.sh
# (writes and checks them) and make_pkg.sh (checks them, and refuses an app without them), so that
# the list is written here only.
#
#   * LICENSE, NOTICE and THIRD_PARTY_NOTICES.txt of the repository root;
#   * every file of data/licenses/, among them the texts for code compiled into llama-server that
#     translation_files.py does not take from llama.cpp's sources (ZY_NAMED_TEXTS: in every app, and
#     a missing one stops the build whatever the notices say);
#   * the licences of the code compiled into the app from third_party/ (cmake/ZhiyiMacos.cmake), in
#     their authors' own words: darts-clone's LICENSE, SQLite's public domain notice, nlohmann/json's
#     LICENSE with the copyright lines json.hpp itself carries (it holds code of several authors,
#     and the notices name only some of them), and miniz's, which is data/licenses/miniz-MIT.txt.
# What is embedded only sometimes (ONNX Runtime, llama.cpp, the notices of the models and the packs)
# is not listed here: the step that embeds it puts its licences in and checks them.
# shellcheck shell=bash

# "<name in licenses/>:<file of the repository>", copied as they are.
ZY_LICENSE_COPIES="LICENSE:LICENSE
NOTICE:NOTICE
THIRD_PARTY_NOTICES.txt:THIRD_PARTY_NOTICES.txt
darts-clone-LICENSE.txt:third_party/darts-clone/LICENSE
sqlite-PUBLIC-DOMAIN.txt:third_party/sqlite3/PUBLIC-DOMAIN.md"
ZY_JSON_LICENSE=nlohmann-json-LICENSE.txt
# Files of data/licenses/ that must be there (THIRD_PARTY_NOTICES.txt says what each one covers).
ZY_NAMED_TEXTS="Pillow-MIT-CMU.txt arm-optimized-routines-LICENSE.txt FP16-MIT.txt
whisper.cpp-MIT.txt ggllm.cpp-MIT.txt yarn-MIT.txt DeepSeek-MIT.txt
HuggingFace-jinja-MIT.txt"
# The folders of third_party/ the macOS build compiles. Another one in cmake/ZhiyiMacos.cmake stops
# the build until its licence is listed above.
ZY_THIRD_PARTY="darts-clone miniz nlohmann sqlite3"
# Files the notices name that are only there when their part is in the app (verified by that part).
ZY_PART_LICENSES="onnxruntime-LICENSE.txt onnxruntime-ThirdPartyNotices.txt llama.cpp-LICENSE.txt
llama-server-ThirdPartyNotices.txt glossary-NOTICE.txt ngram-hant-NOTICE.txt"

# The copyright lines of json.hpp.
zy_json_copyrights() { # root
    LC_ALL=C /usr/bin/sed -n 's#^// SPDX-FileCopyrightText: ##p' "$1/third_party/nlohmann/json.hpp" |
        LC_ALL=C /usr/bin/sort -u
}

zy_json_license() { # root: the text of nlohmann-json-LICENSE.txt
    printf 'JSON for Modern C++ (nlohmann/json), third_party/nlohmann/json.hpp, MIT License.\n\n'
    /bin/cat "$1/third_party/nlohmann/LICENSE"
    printf '\nCopyright lines of json.hpp (the code of each is under the MIT terms above):\n'
    zy_json_copyrights "$1" | /usr/bin/sed 's/^/Copyright (c) /'
}

# Says what is wrong with the sources of the licences and returns 1; silent and 0 when all is there.
zy_check_license_sources() { # root
    local root=$1 entry name used problem=0
    local IFS=$' \t\n'
    for entry in $ZY_LICENSE_COPIES; do
        [ -s "$root/${entry#*:}" ] || { echo "no licence file ${entry#*:} (or it is empty)"; return 1; }
    done
    for name in $ZY_NAMED_TEXTS; do
        [ -s "$root/data/licenses/$name" ] || { echo "no licence file data/licenses/$name (or it is empty)"; return 1; }
    done
    [ -s "$root/third_party/nlohmann/LICENSE" ] || { echo "no licence file third_party/nlohmann/LICENSE"; return 1; }
    [ -s "$root/third_party/nlohmann/json.hpp" ] && [ -n "$(zy_json_copyrights "$root")" ] ||
        { echo "third_party/nlohmann/json.hpp has no copyright lines to put into the licences"; return 1; }
    [ -s "$root/data/licenses/miniz-MIT.txt" ] &&
        /usr/bin/cmp -s "$root/data/licenses/miniz-MIT.txt" "$root/third_party/miniz/LICENSE" ||
        { echo "data/licenses/miniz-MIT.txt is not third_party/miniz/LICENSE"; return 1; }
    [ -f "$root/cmake/ZhiyiMacos.cmake" ] || { echo "no cmake/ZhiyiMacos.cmake: what is compiled in is not known"; return 1; }
    used=$(/usr/bin/grep -o 'third_party/[A-Za-z0-9._-]*' "$root/cmake/ZhiyiMacos.cmake" |
        /usr/bin/sed 's#^third_party/##' | LC_ALL=C /usr/bin/sort -u | /usr/bin/tr '\n' ' ')
    [ "$used" = "$ZY_THIRD_PARTY " ] ||
        { echo "cmake/ZhiyiMacos.cmake uses third_party: $used, the licences cover: $ZY_THIRD_PARTY (mac/package/license_files.sh)"; return 1; }
    # Every licences/<file> the notices name is either one of data/licenses or one of a part.
    for name in $(/usr/bin/grep -h -o 'licenses/[A-Za-z0-9._-]*\.txt' "$root/NOTICE" "$root/THIRD_PARTY_NOTICES.txt" |
        /usr/bin/sed 's#^licenses/##' | LC_ALL=C /usr/bin/sort -u); do
        case " $(printf '%s' "$ZY_PART_LICENSES" | /usr/bin/tr '\n' ' ') " in
            *" $name "*) ;;
            *) [ -s "$root/data/licenses/$name" ] ||
                { echo "the notices name licenses/$name, which data/licenses does not have"; problem=1; } ;;
        esac
    done
    return "$problem"
}

# Writes them all into DIR (made when it is not there).
zy_write_licenses() { # root, dir
    local root=$1 dir=$2 entry
    local IFS=$' \t\n'
    /bin/mkdir -p "$dir"
    /bin/cp "$root"/data/licenses/* "$dir/"
    for entry in $ZY_LICENSE_COPIES; do
        /bin/cp "$root/${entry#*:}" "$dir/${entry%%:*}"
    done
    zy_json_license "$root" >"$dir/$ZY_JSON_LICENSE"
    /bin/chmod 644 "$dir"/*
}

# Says which licence file DIR lacks (or has other bytes of) and returns 1; silent and 0 when none.
zy_check_licenses() { # root, dir
    local root=$1 dir=$2 entry file
    local IFS=$' \t\n'
    for entry in $ZY_LICENSE_COPIES; do
        [ -s "$dir/${entry%%:*}" ] && /usr/bin/cmp -s "$root/${entry#*:}" "$dir/${entry%%:*}" ||
            { echo "licenses/${entry%%:*} is missing or is not ${entry#*:}"; return 1; }
    done
    for file in "$root"/data/licenses/*; do
        [ -f "$file" ] || { echo "data/licenses has no files"; return 1; }
        [ -s "$dir/${file##*/}" ] && /usr/bin/cmp -s "$file" "$dir/${file##*/}" ||
            { echo "licenses/${file##*/} is missing or is not data/licenses/${file##*/}"; return 1; }
    done
    [ -s "$dir/$ZY_JSON_LICENSE" ] && zy_json_license "$root" | /usr/bin/cmp -s - "$dir/$ZY_JSON_LICENSE" ||
        { echo "licenses/$ZY_JSON_LICENSE is missing or is not nlohmann/json's licence and copyright lines"; return 1; }
    return 0
}
