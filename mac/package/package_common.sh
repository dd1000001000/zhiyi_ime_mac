# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Code shared by dev_install.sh, uninstall.sh and make_pkg.sh. It is sourced, never run.
#
# What lives here: the identity (read from product.env through product_env.sh, never spelled out),
# the safety checks every script applies before it touches a path, the --dry-run / DESTDIR
# switches, and the small helpers (run, step, register, stop the processes of an app, read the
# system cache).
#
# Written for the bash that ships with macOS (3.2): no associative arrays, no ${x,,}, no mapfile.
# shellcheck shell=bash

PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
unset BASH_ENV ENV CDPATH

PKG_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd "$PKG_DIR/../.." && pwd)

# Finding and ending the processes of an app (also part of the installer's scripts).
# shellcheck source=app_processes.sh
. "$PKG_DIR/app_processes.sh"

# The cache System Settings reads for the "+" list. Only root can rewrite it; everybody can read it.
SYSTEM_INPUT_CACHE=/System/Library/Caches/com.apple.IntlDataCache.le.kbdx

DRY_RUN=0
DESTDIR=${DESTDIR:-}
STEP_NO=0

die() {
    echo "error: $*" >&2
    exit "${DIE_STATUS:-1}"
}

warn() {
    echo "warning: $*" >&2
}

step() {
    STEP_NO=$((STEP_NO + 1))
    echo
    echo "[$STEP_NO] $*"
}

# A command that fails under `set -e` (ditto, mv, ...) would end the script with that tool's own
# status and only its own message. With this trap the script says which step it was in and ends
# with DIE_STATUS, like die does. Call it right after `set -euo pipefail`.
install_error_trap() {
    set -E
    # shellcheck disable=SC2154
    trap '_status=$?; [ "${BASH_SUBSHELL:-0}" -gt 0 ] || echo "error: the last command above failed (status $_status; line $LINENO of $(basename "$0"))" >&2; exit "${DIE_STATUS:-1}"' ERR
}

# ---------------------------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------------------------

# A name that is safe to put in a path, a shell word and an XML attribute, and that can never be
# "." or "..": letters, digits, ".", "_", "-", starting with a letter or digit.
safe_name() {
    local value=$1
    local pattern='^[A-Za-z0-9][A-Za-z0-9._-]*$'
    [[ $value =~ $pattern ]] || return 1
    [[ $value != *..* ]] || return 1
    return 0
}

identity_get() {
    local value
    [ -x "$PKG_DIR/product_env.sh" ] || die "missing or not executable: $PKG_DIR/product_env.sh"
    value=$("$PKG_DIR/product_env.sh" get "$1") || die "product.env has no value for $1"
    [ -n "$value" ] || die "product.env has an empty value for $1"
    printf '%s' "$value"
}

# Sets PRODUCT_NAME BUNDLE_ID APP_SUPPORT_DIR PKG_IDENTIFIER PREFERENCES_DOMAIN INSTALL_DIR
# MIN_MACOS and the two display names, after checking that none of them can break out of a path, a
# shell word or XML.
load_identity() {
    PRODUCT_NAME=$(identity_get PRODUCT_NAME)
    BUNDLE_ID=$(identity_get BUNDLE_ID)
    APP_SUPPORT_DIR=$(identity_get APP_SUPPORT_DIR)
    PKG_IDENTIFIER=$(identity_get PKG_IDENTIFIER)
    PREFERENCES_DOMAIN=$(identity_get PREFERENCES_DOMAIN)
    INSTALL_DIR=$(identity_get INSTALL_DIR)
    MIN_MACOS=$(identity_get MIN_MACOS)
    DISPLAY_NAME_ZH=$(identity_get DISPLAY_NAME_ZH)
    DISPLAY_NAME_EN=$(identity_get DISPLAY_NAME_EN)

    local name
    for name in PRODUCT_NAME BUNDLE_ID APP_SUPPORT_DIR PKG_IDENTIFIER PREFERENCES_DOMAIN; do
        safe_name "${!name}" || die "$name='${!name}' in product.env is not a plain name"
    done
    local dir_pattern='^/[A-Za-z0-9 ._/-]*[A-Za-z0-9._-]$'
    [[ $INSTALL_DIR =~ $dir_pattern ]] && [[ $INSTALL_DIR != *..* ]] ||
        die "INSTALL_DIR='$INSTALL_DIR' in product.env is not an absolute plain path"
    local version_pattern='^[0-9]+(\.[0-9]+){0,2}$'
    [[ $MIN_MACOS =~ $version_pattern ]] || die "MIN_MACOS='$MIN_MACOS' in product.env is not a version"
    for name in DISPLAY_NAME_ZH DISPLAY_NAME_EN; do
        case ${!name} in
            *[\"\\\$\`]* | *$'\n'*) die "$name in product.env has a quote, backslash, dollar or backtick" ;;
        esac
    done
    # The Chinese name in Traditional characters, for the zh-Hant pages (build_app.sh does the same).
    DISPLAY_NAME_ZH_HANT=${DISPLAY_NAME_ZH//开发/開發}
    APP_NAME="$PRODUCT_NAME.app"
}

# ---------------------------------------------------------------------------------------------
# Switches: --dry-run and DESTDIR
# ---------------------------------------------------------------------------------------------

# DESTDIR, when set, is a staging root: the install folder, the user's home and every temporary
# folder are placed under it, and every command that acts on the running system (process, TIS
# registration, launchctl, tccutil, pkgutil, chown) is only printed. Nothing outside it changes.
check_destdir() {
    [ -n "$DESTDIR" ] || return 0
    case $DESTDIR in
        /*) ;;
        *) die "DESTDIR must be an absolute path" ;;
    esac
    [ -d "$DESTDIR" ] || die "DESTDIR is not an existing directory: $DESTDIR"
    DESTDIR=$(cd "$DESTDIR" && pwd -P)
    [ "$DESTDIR" != "/" ] || die "DESTDIR must not be /"
    case $DESTDIR in
        /Library | /Library/* | /System | /System/* | /Users | /usr | /usr/* | /bin | /sbin | /private | /var | /etc | /Applications | /Applications/* | /opt | /opt/* | /Volumes | /private/var/db | /private/var/db/* | /private/etc | /private/etc/*)
            die "DESTDIR must be a scratch folder, not a system folder: $DESTDIR" ;;
        /Users/*/*) ;;
        /Users/*)
            # DESTDIR=/Users/<name> would place the install folder at <name>/Library/Input Methods.
            die "DESTDIR must not be a home folder: $DESTDIR" ;;
    esac
    # Nor the real home folder of this user or of the one sudo came from, nor a folder that holds
    # it: $DESTDIR/Library/Input Methods would then be the real ~/Library/Input Methods. The
    # account database is asked, not $HOME (the tests point HOME into their scratch folder).
    local account home physical
    for account in "$(id -un)" "${SUDO_USER:-}"; do
        [ -n "$account" ] || continue
        home=$(account_home "$account") || continue
        [ -d "$home" ] || continue
        physical=$(cd "$home" && pwd -P)
        case $physical/ in
            "$DESTDIR"/*) die "DESTDIR must not be or contain the home folder of $account: $DESTDIR" ;;
        esac
    done
}

# The value of KEY in the text `dscl . -read` printed for it. dscl puts a value that has a space in
# it (a home folder such as /Users/John Smith) on the next line, indented by one space, and a plain
# value on the same line after "KEY: ".
parse_dscl_value() { # KEY output
    local text=$2
    text=${text#"$1:"}
    text=${text#$'\n'}
    text=${text# }
    printf '%s' "${text%%$'\n'*}"
}

# The home folder of an account, from the local directory node ("" and status 1 when not there).
account_home() { # user
    local output value
    output=$(/usr/bin/dscl . -read "/Users/$1" NFSHomeDirectory 2>/dev/null) || return 1
    value=$(parse_dscl_value NFSHomeDirectory "$output")
    [ -n "$value" ] || return 1
    printf '%s' "$value"
}

# Prints a command line with the arguments quoted where a shell would need it.
show_command() {
    local word plain='^[A-Za-z0-9_@%+=:,./-]+$'
    printf '    $'
    for word in "$@"; do
        # The name of a signing identity is not for the terminal or a log.
        case $word in SIGN_IDENTITY=*) word="SIGN_IDENTITY=hidden" ;; esac
        if [[ $word =~ $plain ]]; then
            printf ' %s' "$word"
        else
            printf ' %q' "$word"
        fi
    done
    echo
}

# Prints the command, then runs it unless this is a dry run. A failing command stops the script
# (set -e); add "|| true" at the call site when a failure is allowed.
run() {
    show_command "$@"
    [ "$DRY_RUN" = 1 ] && return 0
    "$@"
}

# Like run, for commands that act on the running system: skipped (only printed) under DESTDIR.
run_system() {
    if [ -n "$DESTDIR" ]; then
        echo "    # not run, DESTDIR is set:"
        show_command "$@"
        return 0
    fi
    run "$@"
}

# Who the install is for. Root must have come through sudo: a bare root login has no user whose
# input method this is.
resolve_target_user() {
    if [ "$(id -u)" = 0 ]; then
        if [ -z "${SUDO_USER:-}" ] || [ "$SUDO_USER" = root ]; then
            die "refusing to run as root without SUDO_USER: run it as your own user with sudo (sudo $0 ...)"
        fi
        TARGET_USER=$SUDO_USER
    else
        if [ "$DRY_RUN" != 1 ] && [ -z "$DESTDIR" ]; then
            die "this needs root: run it with sudo (or use --dry-run, or DESTDIR=<scratch folder>)"
        fi
        TARGET_USER=$(id -un)
    fi
    TARGET_UID=$(id -u "$TARGET_USER") || die "no such user: $TARGET_USER"
    safe_name "$TARGET_USER" || die "unexpected user name: $TARGET_USER"
}

# The home folder of TARGET_USER; under DESTDIR a folder inside it. Only under DESTDIR can it be
# chosen: ZHIYI_INSTALL_USER_HOME (for tests) must then lie inside DESTDIR. Without DESTDIR the
# account database decides, and no environment variable (a generic USER_HOME included) is read:
# --purge would delete under whatever it named.
resolve_user_home() {
    USER_HOME=
    if [ -n "$DESTDIR" ]; then
        USER_HOME="$DESTDIR/Users/$TARGET_USER"
        if [ -n "${ZHIYI_INSTALL_USER_HOME:-}" ]; then
            case $ZHIYI_INSTALL_USER_HOME in
                *..*) die "ZHIYI_INSTALL_USER_HOME must not contain .." ;;
                "$DESTDIR"/?*) USER_HOME=$ZHIYI_INSTALL_USER_HOME ;;
                *) die "ZHIYI_INSTALL_USER_HOME must be inside DESTDIR ($DESTDIR)" ;;
            esac
        fi
    else
        USER_HOME=$(account_home "$TARGET_USER") || USER_HOME=
    fi
    case $USER_HOME in
        /?*) ;;
        *) die "cannot find the home folder of $TARGET_USER" ;;
    esac
    USER_HOME=${USER_HOME%/}
    [ "$USER_HOME" != "/" ] || die "the home folder of $TARGET_USER is /"
}

# The folder the app is installed into, and the app itself, as paths on the machine acted upon.
resolve_install_paths() {
    INSTALL_ROOT="$DESTDIR$INSTALL_DIR"
    INSTALLED_APP="$INSTALL_ROOT/$APP_NAME"
    INSTALLED_EXE="$INSTALLED_APP/Contents/MacOS/$PRODUCT_NAME"
    # Same volume as INSTALL_ROOT, so that moving the new app into place is a rename.
    SCRATCH_PARENT="$DESTDIR/private/var/tmp"
}

# ---------------------------------------------------------------------------------------------
# Reading and checking an app bundle (read-only)
# ---------------------------------------------------------------------------------------------

plist_get() { # file key
    /usr/bin/plutil -extract "$2" raw -o - "$1" 2>/dev/null
}

# The app must be the product of the channel in product.env, and signed (unless the second
# argument is "unsigned-ok": make_pkg.sh --resign signs it itself).
check_app_bundle() {
    local app=$1 plist value
    [ -d "$app" ] || die "not an app bundle: $app"
    plist="$app/Contents/Info.plist"
    [ -f "$plist" ] || die "no Info.plist in $app"
    /usr/bin/plutil -lint "$plist" >/dev/null || die "Info.plist of $app is not valid"

    value=$(plist_get "$plist" CFBundleIdentifier) || value=
    [ "$value" = "$BUNDLE_ID" ] ||
        die "$app has bundle identifier '$value' but product.env (CHANNEL) says '$BUNDLE_ID': the app was built for another channel"
    value=$(plist_get "$plist" CFBundleExecutable) || value=
    [ "$value" = "$PRODUCT_NAME" ] || die "$app has executable '$value', expected '$PRODUCT_NAME'"
    [ -x "$app/Contents/MacOS/$PRODUCT_NAME" ] || die "no executable Contents/MacOS/$PRODUCT_NAME in $app"
    case $BUNDLE_ID in
        *.inputmethod.*) ;;
        *) die "the bundle identifier needs an 'inputmethod' segment: $BUNDLE_ID" ;;
    esac
    value=$(plist_get "$plist" InputMethodConnectionName) || value=
    [ "$value" = "${BUNDLE_ID}_Connection" ] ||
        die "InputMethodConnectionName is '$value', expected '${BUNDLE_ID}_Connection'"
    value=$(plist_get "$plist" TISInputSourceID) || value=
    [ "$value" = "$BUNDLE_ID" ] || die "TISInputSourceID is '$value', expected '$BUNDLE_ID'"

    [ "${2:-}" = unsigned-ok ] && return 0
    /usr/bin/codesign --verify --deep --strict "$app" 2>&1 ||
        die "the signature of $app does not verify (build_app.sh signs it)"
}

# ---------------------------------------------------------------------------------------------
# System-cache check, registration, stopping the processes of the app
# ---------------------------------------------------------------------------------------------

# How many lines of the system input source cache mention the app. The register call returns 0
# even when nothing changed, so success is judged by this and by nothing else.
cache_mentions() {
    local count
    count=$(/usr/bin/grep -a -c "$APP_NAME" "$SYSTEM_INPUT_CACHE" 2>/dev/null || true)
    printf '%s' "${count:-unreadable}"
}

# Registers as root: the only way into the system-wide cache. The environment is cleared so that
# a HOME inherited from sudo cannot make the app write anything into the user's folder as root.
register_as_root() { # exe
    run_system /usr/bin/env -i PATH="$PATH" HOME=/var/root "$1" --register ||
        warn "the root registration returned an error (look at the cache count below)"
}

register_as_user() { # exe
    run_system /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H "$1" --register ||
        warn "the user registration returned an error (look at the cache count below)"
}

# The volume that holds PATH, as the device number of stat -L (a symbolic link is followed, as a rename is): prints
# it, or fails when PATH cannot be read. A pure pair with same_volume_id, so that the guard of
# dev_install.sh (a rename is only a rename on one volume) is checked without a second volume.
volume_id() { # path
    local id
    id=$(/usr/bin/stat -L -f %d "$1" 2>/dev/null) || return 1
    case $id in '' | *[!0-9]*) return 1 ;; esac
    printf '%s' "$id"
}

# True when both are the same, non-empty device number.
same_volume_id() { # id id
    case $1$2 in '' | *[!0-9]*) return 1 ;; esac
    [ -n "$1" ] && [ -n "$2" ] && [ "$1" = "$2" ]
}

# Ends every process of the app at APP and of no other app (app_processes.sh: the input method, the
# settings program, llama-server, zhiyi-asr-worker, zhiyi-mcp), before or after that app is replaced or removed.
# APP may also be the settings program nested in it. SIGTERM and up to 10 s of waiting, never
# SIGKILL. Only printed under --dry-run and DESTDIR.
stop_app_processes() { # app
    if [ "$DRY_RUN" = 1 ] || [ -n "$DESTDIR" ]; then
        echo "    # not run (dry run or DESTDIR): end the processes of $1"
        echo "    #   (found by that path, never by name; SIGTERM, then up to 10 s of waiting)"
        return 0
    fi
    zy_stop_app "$1" "    " ||
        warn "a process of $1 is still running; quit it yourself (Activity Monitor) or log out and in"
}

# ---------------------------------------------------------------------------------------------
# Preference domains (uninstall.sh --purge)
# ---------------------------------------------------------------------------------------------

# Like run, for a command whose status is looked at and whose output is not wanted: the command is
# printed, then run (nothing under --dry-run; the status is then 0).
run_status() {
    show_command "$@"
    [ "$DRY_RUN" = 1 ] && return 0
    "$@" >/dev/null 2>&1
}

# True when the input method process is running (any user).
product_running() {
    /usr/bin/pgrep -x "$PRODUCT_NAME" >/dev/null 2>&1
}

# True while the domain can still be read: as the user, through cfprefsd (what a running process
# sees), or from its plist file.
preference_domain_present() { # domain
    [ -e "$USER_HOME/Library/Preferences/$1.plist" ] && return 0
    run_status /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H \
        /usr/bin/defaults read "$1"
}

# Deletes one preference domain of TARGET_USER and reports what is left.
#   * DESTDIR: only the plist file of exactly this domain is removed (no cfprefsd is asked).
#   * Real system: `defaults delete` as the user (through cfprefsd, so that the cache is changed
#     and nothing writes the old values back), then the plist file itself (`defaults delete` leaves
#     an empty "{ }" file behind, and returns 1 when there was no such domain, which is fine).
#     Then the domain is read again as the user. Only when it can STILL be read (cfprefsd kept a
#     stale cache) and no input method process is running (nothing else would lose unflushed
#     settings from its own writes), cfprefsd of THAT USER ONLY is ended once (launchd starts it
#     again on demand), the plist is removed again and the domain is read once more.
# The preferences in /Library/Preferences and the ByHost ones are never touched: the engine writes
# the any-host domain of the current user (platform/macos/paths.cc, write_preference).
# A domain that cannot be cleared is a warning, never an error: the rest of the purge went on.
purge_preference_domain() { # domain
    local domain=$1 plist
    safe_name "$domain" || die "internal error: refusing the preference domain '$domain'"
    plist="$USER_HOME/Library/Preferences/$domain.plist"
    if [ -n "$DESTDIR" ]; then
        run /bin/rm -f -- "$plist"
        return 0
    fi
    run_status /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H \
        /usr/bin/defaults delete "$domain" || echo "    (no such domain: nothing to delete there)"
    run /bin/rm -f -- "$plist"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    (then reads $domain again as $TARGET_USER; only if it is still there and $PRODUCT_NAME is not running,"
        echo "     ends cfprefsd of uid $TARGET_UID only, removes the plist again and reads once more)"
        return 0
    fi
    if ! preference_domain_present "$domain"; then
        echo "    $domain is gone"
        return 0
    fi
    echo "    $domain can still be read: cfprefsd holds a stale cache"
    if product_running; then
        warn "$PRODUCT_NAME is running, so cfprefsd is not ended; log out and in to clear $domain"
        return 0
    fi
    run /usr/bin/pkill -u "$TARGET_UID" -x cfprefsd || true
    run /bin/sleep 1
    run /bin/rm -f -- "$plist"
    if preference_domain_present "$domain"; then
        warn "$domain can still be read; log out and in to clear it"
    else
        echo "    $domain is gone"
    fi
    return 0
}

# ---------------------------------------------------------------------------------------------
# Templates
# ---------------------------------------------------------------------------------------------

xml_escape() {
    local text=$1
    text=${text//&/&amp;}
    text=${text//</&lt;}
    text=${text//>/&gt;}
    printf '%s' "$text"
}

# Replaces every occurrence of marker in text by value, with string operations only (no sed, no
# ${//}, so that "&" and "\" in a value stay what they are in every bash version).
replace_all() { # text marker value
    local text=$1 marker=$2 value=$3 out=
    while [[ $text == *"$marker"* ]]; do
        out="$out${text%%"$marker"*}$value"
        text=${text#*"$marker"}
    done
    printf '%s' "$out$text"
}

# render_template SOURCE DEST NAME=VALUE...   replaces @NAME@ by VALUE; fails when a marker is left.
render_template() {
    local source=$1 dest=$2 text pair
    shift 2
    text=$(/bin/cat "$source"; printf x)
    text=${text%x}
    for pair in "$@"; do
        text=$(replace_all "$text" "@${pair%%=*}@" "${pair#*=}"; printf x)
        text=${text%x}
    done
    printf '%s' "$text" >"$dest"
    if /usr/bin/grep -E -q '@[A-Z][A-Z0-9_]*@' "$dest"; then
        die "a marker is left in $(basename "$source"): $(/usr/bin/grep -E -o '@[A-Z][A-Z0-9_]*@' "$dest" | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')"
    fi
}
