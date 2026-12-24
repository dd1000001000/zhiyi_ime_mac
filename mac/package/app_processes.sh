# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Finding and ending the processes of ONE app bundle: the input method, the settings program nested
# in it and the programs in Contents/Helpers (llama-server, zhiyi-asr-worker, and zhiyi-mcp, which AI
# apps start from there and may start again by themselves). Only processes of the
# app at the given path, never by name: a copy of the app elsewhere (a build, the other channel)
# is left alone.
#
# Sourced by package_common.sh. make_pkg.sh also puts the text of this file into the installer's
# preinstall and postinstall, which have no other file of the repository next to them. So it is
# written for bash 3.2, safe under `set -euo pipefail`, uses nothing of package_common.sh and
# changes no file.
#
# A process belongs to the app at APP when either holds:
#   1. it was started by a path inside APP/Contents/ (`ps -o comm=`: what it was started as). This
#      still names it after the app was renamed away, replaced or deleted, when the second way no
#      longer can;
#   2. its program is one of the executables that are in APP now (`lsof`), however it was started.
#      lsof on a file also lists a process that only has the file mapped, so the program of each
#      such pid is read back (its first text mapping) and must be inside APP.
# Not found: a program of an app that has been replaced or deleted since, started by a relative path
# or through another name of the folder (no part of this product starts one that way).
# shellcheck shell=bash

zy_app_path_ok() { # app: absolute, ends in .app, no ".."
    case $1 in
        *..*) return 1 ;;
        /?*.app) return 0 ;;
    esac
    return 1
}

# Of the "pid command" lines on stdin, the pids whose command is a path inside APP/Contents/.
zy_started_under() { # app
    ZY_PREFIX="$1/Contents/" LC_ALL=C /usr/bin/awk '
        $1 ~ /^[0-9]+$/ && $1 + 0 > 1 {
            command = $0
            sub(/^[ \t]*[0-9]+[ \t]+/, "", command)
            # the input method starts its voice worker as Contents/MacOS/../Helpers/<name>
            while (sub(/\/MacOS\/\.\.\//, "/", command)) { }
            if (index(command, ENVIRON["ZY_PREFIX"]) == 1 && command !~ /\/\.\.(\/|$)/) print $1
        }'
}

# The pids whose program is a file that is in APP now.
zy_running_from() { # app
    local physical dir exe pid program
    physical=$(cd "$1" 2>/dev/null && pwd -P) || return 0
    for dir in "$1/Contents/MacOS" "$1/Contents/Helpers"; do
        [ -d "$dir" ] || continue
        /usr/bin/find "$dir" -type f -perm -u+x -print 2>/dev/null | while IFS= read -r exe; do
            for pid in $(/usr/sbin/lsof -a -d txt -t -- "$exe" 2>/dev/null || true); do
                program=$(/usr/sbin/lsof -a -p "$pid" -d txt -Fn 2>/dev/null |
                    /usr/bin/awk '/^n/ && !found { print substr($0, 2); found = 1 }') || program=
                case $program in
                    "$physical/Contents/"*) echo "$pid" ;;
                esac
            done
        done || true
    done
}

# Every process of the app at APP, one pid per line. Sends nothing.
zy_app_pids() { # app
    zy_app_path_ok "$1" || return 0
    {
        /bin/ps -axww -o pid=,comm= 2>/dev/null | zy_started_under "$1" || true
        zy_running_from "$1" || true
    } | /usr/bin/sort -un
}

# Ends every process of the app at APP with SIGTERM and waits up to 10 s until none is left; one
# that appears while waiting gets SIGTERM too. Never SIGKILL: the input method writes what it
# learned when it gets SIGTERM, and its helper programs also end by themselves when it is gone.
# Returns 1 when something is still running.
zy_stop_app() { # app, prefix of the messages
    local left pid pids told=" " waited=0
    while :; do
        left=$(zy_app_pids "$1")
        if [ -z "$left" ]; then
            if [ "$told" = " " ]; then
                echo "$2no process of $1 is running"
            else
                echo "$2every process of $1 has ended"
            fi
            return 0
        fi
        pids=
        for pid in $left; do
            case $told in
                *" $pid "*) ;;
                *)
                    told="$told$pid "
                    pids="$pids $pid"
                    echo "$2ending pid $pid: $(/bin/ps -ww -o comm= -p "$pid" 2>/dev/null || true)"
                    ;;
            esac
        done
        if [ -n "$pids" ]; then
            # shellcheck disable=SC2086
            /bin/kill -TERM $pids 2>/dev/null || true
        fi
        if [ "$waited" -ge 20 ]; then
            echo "$2still running after 10 s: pid" $left
            return 1
        fi
        /bin/sleep 0.5
        waited=$((waited + 1))
    done
}
