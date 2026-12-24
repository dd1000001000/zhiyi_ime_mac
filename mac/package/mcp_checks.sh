# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# What an app needs so that an AI app can change its settings (docs/settings-mcp.md), next to the
# program Contents/Helpers/zhiyi-mcp: the files McpService (server/src/mcp_service.cc) reads from the
# data folder. And that nothing made for the tests is in an app. Sourced by build_app.sh and
# make_pkg.sh; check_scripts.sh runs each function on small trees, with mutants.
# shellcheck shell=bash

# The languages of the interface. Each has the shared texts (data/ui.<language>.json) and the Mac's
# own over them (mac/settings/Resources/ui.mac.<language>.json); McpService offers as the interface's
# languages those whose files are there.
ZY_UI_LANGUAGES="zh-CN zh-TW en-US"
# The files of data/ it reads besides; default.json too, which build_app.sh makes (the overlay).
ZY_MCP_DATA="settings_catalog.json themes.json punctuation.json"

# Prints what is wrong with those files in DATA (the data folder of an app built from ROOT), one a
# line, and returns 1; silent and 0 when each is there, is the one of ROOT, and there is no text file
# of a language ROOT does not have.
zy_mcp_data_wrong() { # root data
    local root=$1 data=$2 name source file problem=0 texts=
    for name in $ZY_UI_LANGUAGES; do texts="$texts ui.$name.json ui.mac.$name.json"; done
    for name in "$root"/data/ui.*.json "$root"/mac/settings/Resources/ui.mac.*.json; do
        if [ ! -e "$name" ]; then continue; fi
        case " $texts " in *" ${name##*/} "*) ;; *) texts="$texts ${name##*/}" ;; esac
    done
    for name in $ZY_MCP_DATA $texts; do
        source="$root/data/$name"
        case $name in ui.mac.*) source="$root/mac/settings/Resources/$name" ;; esac
        if [ ! -s "$data/$name" ] || [ -L "$data/$name" ]; then
            echo "$name is missing"
            problem=1
        elif ! /usr/bin/cmp -s "$source" "$data/$name"; then
            echo "$name is not the one of the sources"
            problem=1
        fi
    done
    if [ ! -s "$data/default.json" ] || [ -L "$data/default.json" ]; then
        echo "default.json is missing"
        problem=1
    fi
    for file in "$data"/ui.*.json; do
        if [ ! -e "$file" ]; then continue; fi
        case " $texts " in
            *" ${file##*/} "*) ;;
            *)
                echo "${file##*/} is not a text file of the sources"
                problem=1
                ;;
        esac
    done
    return "$problem"
}

# Prints each program of APP that is made for the tests and returns 1; silent and 0 when there is none.
# By name (zhiyi-mcp-for-tests, cmake/ZhiyiMcp.cmake), and a zhiyi-mcp with the tests' option --socket,
# which would let whoever starts it choose what it talks to.
zy_find_test_programs() { # app
    local found problem=0
    found=$(/usr/bin/find "$1" -name '*-for-tests*' -print) || return 1
    if [ -n "$found" ]; then
        printf '%s\n' "$found" | while IFS= read -r file; do echo "${file#"$1"/} (made for the tests)"; done
        problem=1
    fi
    # (no grep -q: it would end the pipe early)
    if [ -f "$1/Contents/Helpers/zhiyi-mcp" ] &&
        /usr/bin/strings -a "$1/Contents/Helpers/zhiyi-mcp" | /usr/bin/grep -x -F -e --socket >/dev/null; then
        echo "Contents/Helpers/zhiyi-mcp (has the tests' option --socket)"
        problem=1
    fi
    return "$problem"
}
