# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Debug symbols of the native binaries of an app. build_app.sh keeps one <name>.dSYM per binary in
# <folder of the app>/dSYMs/, outside the app; make_pkg.sh checks them against the binaries it
# packages and copies them next to the package. Sourced by both.
#
# A dSYM belongs to a binary when their UUIDs are the same (signing and `strip -S` leave the UUID).
# The binaries are named by their file names, which are different from each other in this app.
# shellcheck shell=bash

# Every Mach-O file under APP, one per line.
zy_native_binaries() { # app
    /usr/bin/find "$1" -type f -print | while IFS= read -r file; do
        if /usr/bin/lipo -archs "$file" >/dev/null 2>&1; then printf '%s\n' "$file"; fi
    done
}

# "<uuid> <arch>" lines of a binary or a .dSYM.
zy_uuids() { # file
    /usr/bin/dwarfdump --uuid "$1" 2>/dev/null | /usr/bin/awk '$1 == "UUID:" { print $2, $3 }' | LC_ALL=C /usr/bin/sort
}

# Says what is wrong and returns 1 unless every native binary of APP has its dSYM in DIR.
zy_check_dsyms() { # app, dir
    local app=$1 dir=$2 file name want problem=0
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        name=${file##*/}
        want=$(zy_uuids "$file")
        if [ ! -d "$dir/$name.dSYM" ]; then
            echo "no $name.dSYM for ${file#"$app"/}"
            problem=1
        elif [ -z "$want" ] || [ "$(zy_uuids "$dir/$name.dSYM")" != "$want" ]; then
            echo "$name.dSYM has another UUID than ${file#"$app"/}: not the symbols of this build"
            problem=1
        fi
    done <<EOT
$(zy_native_binaries "$app")
EOT
    return "$problem"
}
