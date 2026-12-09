# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Shared by make_signing_cert.sh and make_update_key.sh. It is sourced, never run.
# Written for the bash that ships with macOS (3.2).
# shellcheck shell=bash

# The system's openssl (LibreSSL): its PKCS#12 files are the kind macOS `security import` reads;
# those OpenSSL 3 writes by default are not.
openssl=/usr/bin/openssl

die() {
    echo "$(basename "$0"): $*" >&2
    exit 1
}

# outside_repository DIR REPOSITORY: prints DIR as an absolute path, made (mode 700) when missing.
# What goes there is secret: a folder in the repository is refused before anything is made, whatever
# way it is spelled (compared by file identity, so a link or another case does not get past).
outside_repository() {
    local dir=$1 repository=$2 probe
    case $dir in /*) ;; *) dir="$PWD/$dir" ;; esac
    case $dir in */../* | */.. | */./*) die "give the output folder without . and .. parts: $dir" ;; esac
    probe=$dir
    while [ ! -d "$probe" ]; do probe=$(dirname "$probe"); done
    probe=$(cd "$probe" && pwd -P)
    while :; do
        [ ! "$probe" -ef "$repository" ] || die "the output folder must be outside the repository: $dir"
        [ "$probe" != / ] || break
        probe=$(dirname "$probe")
    done
    (umask 077 && mkdir -p "$dir") || die "cannot make the folder: $dir"
    (cd "$dir" && pwd -P)
}

# none_of FOLDER NAME...: nothing is overwritten. A key or certificate that is replaced is lost.
none_of() {
    local folder=$1 name
    shift
    for name in "$@"; do
        [ ! -e "$folder/$name" ] && [ ! -L "$folder/$name" ] ||
            die "$folder/$name exists: nothing is overwritten (move the old files away yourself)"
    done
}

# new_password WHAT: asks twice (nothing is shown) and sets the variable password. It is never an
# argument of a program and never printed.
new_password() {
    local again
    printf 'Password for %s (at least 12 characters, not shown): ' "$1" >&2
    IFS= read -r -s password || die "no password was typed"
    printf '\nThe same again: ' >&2
    IFS= read -r -s again || die "no password was typed"
    printf '\n' >&2
    [ "$password" = "$again" ] || die "the two passwords differ"
    [ "${#password}" -ge 12 ] || die "the password is shorter than 12 characters"
    printf '%s\n' "$password" | LC_ALL=C grep '[^ -~]' >/dev/null && die "use printable ASCII characters only"
    return 0
}
