#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Removes the input method of the channel in product.env (the development build by default) from
# THIS machine:
#
#   sudo mac/package/uninstall.sh [--purge [--purge-shared]] [--yes] [--dry-run]
#
# Written to be run by a person, with sudo; never run by the build. Test it with
# --dry-run or with DESTDIR=<scratch folder>.
#
# Remove the input source under "-" in System Settings > Keyboard > Text Input > Edit... first
# (nothing here edits the user's list of enabled input sources).
#
# In this order:
#   1. reset this product's privacy permissions (tccutil, BEFORE the app is deleted: it needs the
#      bundle identifier, and the next install should ask again);
#   2. end every process of the installed app, and of no other: the input method (SIGTERM, so that it
#      flushes), llama-server, zhiyi-asr-worker, the settings program, and each zhiyi-mcp an AI app
#      started from it (app_processes.sh);
#   3. delete the app: only <install folder>/<PRODUCT_NAME>.app (then end what started meanwhile),
#      and what an upgrade by the installer package may have left beside the install folder:
#      <its parent>/.zhiyi-<PRODUCT_NAME>.old.XXXXXX (only real folders, owned by who runs this);
#   4. refresh the input source cache as root, and as the user (a deleted app is not removed from
#      the "+" list until the cache is rebuilt); then look at the cache;
#   5. forget the installer receipt;
#   6. with --purge only: delete the user's data of THIS product (what is Zhiyi's in Application
#      Support/<dir>, the matching Caches and Logs folders, and the preference domain of the bundle
#      identifier). The engine's own preference domain (PREFERENCES_DOMAIN in product.env) is ONE
#      domain that the dev and the release build share: the release channel's --purge deletes it too,
#      the dev channel's does not (it would reset the installed release), unless --purge-shared is
#      given. Asks first.
#      In the Application Support folder, and in the folder the user had moved the data to (settings
#      program), only what is Zhiyi's is deleted: settings, learned words, skins, plugins, downloads,
#      by the list of shared/include/cxxime/data_files.h, also one level down in local/. Anything
#      else there is the user's own: it stays, and is named at the end. Each folder goes only when
#      nothing is left in it. Symbolic links are not followed.
#      Also what the settings program keeps for itself: Application Support/<BUNDLE_ID>.settings,
#      Caches/<BUNDLE_ID>.settings (downloaded updates) and the preference domain
#      <BUNDLE_ID>.settings; and Logs/ZhiyiIME, where the engine logs before it knows its data folder
#      (both channels write there: on the dev channel this removes such logs of a release build too).
# Without --purge the user's data (settings, learned words) is kept.
#
# Options:
#   --purge          also delete the user data (asks for confirmation)
#   --purge-shared   with --purge: delete the shared preference domain on the dev channel as well
#   --yes            the confirmation for --purge, for use without a terminal
#   --dry-run        print every step and change nothing
# Environment:
#   DESTDIR=DIR a staging root (see dev_install.sh): files are removed under DIR, commands that act
#               on the running system are only printed. The user's home is DIR/Users/<user>.
#
# Idempotent: nothing installed, nothing to remove, no error. Refuses to run as root unless sudo
# set SUDO_USER.

set -euo pipefail

# shellcheck source=package_common.sh
. "$(dirname "${BASH_SOURCE[0]}")/package_common.sh"
install_error_trap

PURGE=0
PURGE_SHARED=0
YES=0

usage() {
    /usr/bin/sed -n '4,54p' "${BASH_SOURCE[0]}" | /usr/bin/sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case $1 in
        --purge)
            PURGE=1
            shift
            ;;
        --purge-shared)
            PURGE_SHARED=1
            shift
            ;;
        --yes)
            YES=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            die "unknown argument: $1 (see --help)"
            ;;
    esac
done

[ "$PURGE_SHARED" != 1 ] || [ "$PURGE" = 1 ] || die "--purge-shared only goes with --purge"

check_destdir
load_identity
resolve_target_user
resolve_user_home
resolve_install_paths

# What --purge would delete: folders named after THIS product only (APP_SUPPORT_DIR and BUNDLE_ID
# were checked to be plain names), directly under the user's Library, and the engine's early log
# folder, whose name is fixed in platform/macos/paths.cc (kAppDirectory) and the same in both
# channels.
SETTINGS_ID="$BUNDLE_ID.settings"
ENGINE_LOG_DIR=ZhiyiIME
PURGE_PATHS=(
    "$USER_HOME/Library/Application Support/$APP_SUPPORT_DIR"
    "$USER_HOME/Library/Caches/$APP_SUPPORT_DIR"
    "$USER_HOME/Library/Logs/$APP_SUPPORT_DIR"
    "$USER_HOME/Library/Application Support/$SETTINGS_ID"
    "$USER_HOME/Library/Caches/$SETTINGS_ID"
)
if [ "$ENGINE_LOG_DIR" != "$APP_SUPPORT_DIR" ]; then
    PURGE_PATHS+=("$USER_HOME/Library/Logs/$ENGINE_LOG_DIR")
fi

# The data folder the user moved the data to, if any. The input method keeps its path in the
# preference "UserDataFolder.<APP_SUPPORT_DIR>" of its own domain (mac/bridge/ZYBDataMove.mm), so it
# is read now, before anything is deleted. Under DESTDIR from the plist file there; on the running
# system as the user, through cfprefsd; in a dry run of the running system not at all.
# MOVED_DIR: that folder, when it is one whose data may be deleted. MOVED_REFUSED: a recorded folder
# that is not touched, with the reason in MOVED_WHY.
MOVED_DIR=
MOVED_REFUSED=
MOVED_WHY=
DATA_DIR="$USER_HOME/Library/Application Support/$APP_SUPPORT_DIR"

# ---- what is Zhiyi's in a data folder ----
# The names are read from the header the input method itself is built with, so that there is one list.
DATA_FILES_H="$PKG_DIR/../../shared/include/cxxime/data_files.h"
OWN_FOLDERS=()  # with everything in them
OWN_FILES=()    # and <name>.tmp, .tmp<pid>, .tmp.<pid>.<number>: an interrupted write
OWN_EXACT=()    # files without such copies
OWN_NUMBERED=() # files: the name, then a process id

# names_of LIST: the names of one array of data_files.h, one a line.
names_of() {
    /usr/bin/sed -n "/^constexpr const wchar_t\* $1\[\] = {\$/,/^};/p" "$DATA_FILES_H" |
        /usr/bin/sed -e 's#//.*##' | /usr/bin/grep -o 'L"[^"]*"' | /usr/bin/sed -e 's/^L"//' -e 's/"$//'
}

read_data_names() {
    local name
    [ -f "$DATA_FILES_H" ] || die "--purge needs the list of Zhiyi's files, which is not there: $DATA_FILES_H"
    while IFS= read -r name; do OWN_FOLDERS+=("$name"); done < <(names_of kDataFolders)
    while IFS= read -r name; do OWN_FILES+=("$name"); done < <(names_of kDataFiles)
    while IFS= read -r name; do OWN_EXACT+=("$name"); done < <(names_of kMacDataFiles)
    while IFS= read -r name; do OWN_NUMBERED+=("$name"); done < <(names_of kMacNumberedDataFiles)
    [ "${#OWN_FOLDERS[@]}" -ge 10 ] && [ "${#OWN_FILES[@]}" -ge 30 ] && [ "${#OWN_EXACT[@]}" -ge 1 ] &&
        [ "${#OWN_NUMBERED[@]}" -ge 1 ] || die "the list of Zhiyi's files could not be read: $DATA_FILES_H"
}

# is_own_folder NAME, is_own_file NAME: is_data_entry of data_files.h. Only called in the subshell of
# list_data, where letters are compared without their case, and only ASCII ones (LC_ALL=C).
is_own_folder() {
    local known
    for known in "${OWN_FOLDERS[@]}"; do [[ $1 == "$known" ]] && return 0; done
    return 1
}
is_own_file() {
    local known rest
    for known in "${OWN_FILES[@]}"; do
        [[ ${1:0:${#known}} == "$known" ]] || continue
        rest=${1:${#known}}
        [ -n "$rest" ] || return 0
        [[ ${rest:0:4} == .tmp ]] || continue
        rest=${rest:4}
        [ -n "${rest//[.0-9]/}" ] || return 0
    done
    for known in "${OWN_EXACT[@]}"; do [[ $1 == "$known" ]] && return 0; done
    for known in "${OWN_NUMBERED[@]}"; do
        [[ ${1:0:${#known}} == "$known" ]] || continue
        rest=${1:${#known}}
        [ -z "$rest" ] || [ -n "${rest//[0-9]/}" ] || return 0
    done
    return 1
}

# list_entries FOLDER LEVEL (1: the data folder, 2: its local/): writes a word and a path, each ended
# by a NUL: "own" (delete it), "other" (the user's: it stays), and when nothing of the user's is there
# "finder" (Finder's own files) and "folder" (the folder itself, by then empty). Fails when something
# stays.
list_entries() {
    local dir=$1 level=$2 path name stays=0
    local finder=()
    if ! [ -r "$dir" ] || ! [ -x "$dir" ]; then
        printf 'other\0%s\0' "$dir"
        return 1
    fi
    for path in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
        [ -e "$path" ] || [ -L "$path" ] || continue # a pattern that matched nothing
        name=${path##*/}
        if [ -L "$path" ]; then
            if is_own_folder "$name" || is_own_file "$name"; then
                printf 'own\0%s\0' "$path"
                continue
            fi
        elif [ -d "$path" ]; then
            if is_own_folder "$name"; then
                printf 'own\0%s\0' "$path"
                continue
            elif [ "$level" = 1 ] && [[ $name == local ]]; then
                list_entries "$path" 2 || stays=1
                continue
            fi
        elif [ -f "$path" ]; then
            if [ "$name" = .DS_Store ] || [ "${name:0:2}" = ._ ]; then
                finder+=("$path")
                continue
            elif is_own_file "$name"; then
                printf 'own\0%s\0' "$path"
                continue
            fi
        fi
        printf 'other\0%s\0' "$path"
        stays=1
    done
    [ "$stays" = 0 ] || return 1
    for path in ${finder[@]+"${finder[@]}"}; do printf 'finder\0%s\0' "$path"; done
    printf 'folder\0%s\0' "$dir"
}

# list_data FOLDER: list_entries of a data folder; nothing when it is not there. A folder that is a
# link, or no folder, stays as it is.
list_data() (
    set +e
    trap - ERR
    LC_ALL=C
    shopt -s nocasematch
    shopt -u failglob nullglob
    if [ -L "$1" ] || { [ -e "$1" ] && [ ! -d "$1" ]; }; then
        printf 'other\0%s\0' "$1"
    elif [ -d "$1" ]; then
        list_entries "$1" 1
    fi
    exit 0
)

# print_kept FOLDER: what stays there, for the summary before anything is changed.
print_kept() {
    local kind path
    while IFS= read -r -d '' kind && IFS= read -r -d '' path; do
        [ "$kind" != other ] || echo "                 (kept, not Zhiyi's or not to be opened: $path)"
    done < <(list_data "$1")
}

KEPT=() # what stayed in the data folders
# purge_data FOLDER RUNNER...: deletes what is Zhiyi's there, each command run by RUNNER.
purge_data() {
    local dir=$1 kind path
    shift
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
        echo "    $dir is not there"
        return 0
    fi
    # The list is complete before the first deletion.
    local kinds=() paths=() i=0
    while IFS= read -r -d '' kind && IFS= read -r -d '' path; do
        kinds+=("$kind")
        paths+=("$path")
    done < <(list_data "$dir")
    while [ "$i" -lt "${#kinds[@]}" ]; do
        kind=${kinds[$i]} path=${paths[$i]}
        i=$((i + 1))
        case $path in
            "$dir" | "$dir"/*) ;;
            *) die "internal error: refusing to delete $path" ;;
        esac
        case $kind in
            own) "$@" /bin/rm -rf -- "$path" || { warn "could not delete $path"; KEPT+=("$path"); } ;;
            finder) "$@" /bin/rm -f -- "$path" || warn "could not delete $path" ;;
            folder) "$@" /bin/rmdir -- "$path" || { warn "$path is not empty"; KEPT+=("$path"); } ;;
            *) KEPT+=("$path") ;;
        esac
    done
}
# As the user, never as root, in a folder the user chose: it and everything above it are the user's
# to change.
run_as_user() {
    if [ -n "$DESTDIR" ]; then
        run "$@"
    else
        run /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H "$@"
    fi
}

read_data_pointer() {
    local key="UserDataFolder.$APP_SUPPORT_DIR" plist value= scratch
    if [ -n "$DESTDIR" ]; then
        plist="$USER_HOME/Library/Preferences/$BUNDLE_ID.plist"
        [ -f "$plist" ] || return 0
        value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist" 2>/dev/null) || value=
    else
        scratch=$(/usr/bin/mktemp "${TMPDIR:-/private/tmp}/zhiyi-pointer.XXXXXX") || return 0
        if /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H \
            /usr/bin/defaults export "$BUNDLE_ID" - >"$scratch" 2>/dev/null; then
            value=$(/usr/libexec/PlistBuddy -c "Print :$key" "$scratch" 2>/dev/null) || value=
        fi
        /bin/rm -f -- "$scratch"
    fi
    printf '%s' "$value"
}

# check_moved_dir VALUE: sets MOVED_DIR, or MOVED_REFUSED and MOVED_WHY. The input method writes
# "<chosen folder>/<APP_SUPPORT_DIR>/": nothing that is shaped otherwise is touched.
check_moved_dir() {
    local dir=$1 physical
    [ -n "$dir" ] || return 0
    while [ "$dir" != / ] && [ "${dir%/}" != "$dir" ]; do dir=${dir%/}; done
    [ "$dir" != "$DATA_DIR" ] || return 0
    MOVED_REFUSED=$dir
    case $dir in
        /*) ;;
        *) MOVED_WHY="not an absolute path"; return 0 ;;
    esac
    case $dir/ in
        */../* | */./* | *//*) MOVED_WHY="not a plain path"; return 0 ;;
    esac
    case $dir in
        *$'\n'*) MOVED_WHY="not a plain path"; return 0 ;;
        */"$APP_SUPPORT_DIR") ;;
        *) MOVED_WHY="its name is not $APP_SUPPORT_DIR"; return 0 ;;
    esac
    # Under DESTDIR nothing outside the staging root is removed, whatever a plist there says.
    if [ -n "$DESTDIR" ]; then
        case $dir in
            "$DESTDIR"/*) ;;
            *) MOVED_WHY="it is outside DESTDIR"; return 0 ;;
        esac
    fi
    if [ ! -d "$dir" ]; then
        MOVED_WHY="it is not there (a disk that is not connected?)"
        return 0
    fi
    physical=$(cd "$dir" 2>/dev/null && pwd -P) || physical=
    if [ "$physical" != "$dir" ]; then
        MOVED_WHY="it is reached through a symbolic link"
        return 0
    fi
    MOVED_DIR=$dir
    MOVED_REFUSED=
}

[ "$PURGE" != 1 ] || read_data_names
if [ "$PURGE" = 1 ] && { [ -n "$DESTDIR" ] || [ "$DRY_RUN" != 1 ]; }; then
    check_moved_dir "$(read_data_pointer)"
fi

# The shared preference domain is deleted by the release channel's --purge, and by the dev channel's
# only when it is asked for.
CHANNEL_NAME=$("$PKG_DIR/product_env.sh" channel) || die "cannot read the channel from product.env"
PURGE_SHARED_DOMAIN=$PURGE_SHARED
[ "$CHANNEL_NAME" != release ] || PURGE_SHARED_DOMAIN=1

echo "Zhiyi uninstall"
echo "  product      $PRODUCT_NAME ($BUNDLE_ID)"
echo "  remove       $INSTALLED_APP"
echo "  for user     $TARGET_USER (uid $TARGET_UID), home $USER_HOME"
if [ "$PURGE" = 1 ]; then
    echo "  PURGE        the user data below is deleted too, and cannot be recovered:"
    for path in "${PURGE_PATHS[@]}"; do
        if [ "$path" = "$DATA_DIR" ]; then
            echo "                 $path (only what is Zhiyi's in it)"
            print_kept "$path"
        else
            echo "                 $path"
        fi
    done
    if [ -n "$MOVED_DIR" ]; then
        echo "                 $MOVED_DIR (the data was moved there; only what is Zhiyi's in it)"
        print_kept "$MOVED_DIR"
    elif [ -n "$MOVED_REFUSED" ]; then
        echo "                 (NOT deleted: the data was moved to $MOVED_REFUSED but $MOVED_WHY)"
    elif [ -z "$DESTDIR" ] && [ "$DRY_RUN" = 1 ]; then
        echo "                 (a dry run does not read whether the data was moved to another folder)"
    fi
    echo "                 preferences domain $BUNDLE_ID"
    echo "                 preferences domain $SETTINGS_ID (the settings program)"
    if [ "$ENGINE_LOG_DIR" != "$APP_SUPPORT_DIR" ]; then
        echo "                 (Logs/$ENGINE_LOG_DIR is written by both channels: a release build's early logs go with it)"
    fi
    if [ "$PURGE_SHARED_DOMAIN" = 1 ]; then
        echo "                 preferences domain $PREFERENCES_DOMAIN (the engine's own, shared by the dev and the release build)"
    else
        echo "                 (kept: preferences domain $PREFERENCES_DOMAIN, shared with the release build; --purge-shared deletes it)"
    fi
else
    echo "  user data    kept ($USER_HOME/Library/Application Support/$APP_SUPPORT_DIR); --purge deletes it"
fi
[ -n "$DESTDIR" ] && echo "  DESTDIR      $DESTDIR  (system commands are printed, not run)"
[ "$DRY_RUN" = 1 ] && echo "  DRY RUN      nothing is changed"

# Ask before anything is changed.
if [ "$PURGE" = 1 ] && [ "$DRY_RUN" != 1 ] && [ "$YES" != 1 ]; then
    if [ -t 0 ]; then
        printf 'Type the word purge to delete the user data above: '
        read -r answer
        [ "$answer" = purge ] || die "not confirmed; nothing was changed"
    else
        die "--purge needs --yes when there is no terminal to ask on; nothing was changed"
    fi
fi

STAGE=
cleanup() {
    local status=$?
    if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
        case $STAGE in
            "$SCRATCH_PARENT"/zhiyi-uninstall.*) /bin/rm -rf -- "$STAGE" ;;
        esac
    fi
    exit "$status"
}
trap cleanup EXIT

# ---- 1. privacy permissions, before the app is gone -----------------------------------------------
step "reset the privacy permissions of $BUNDLE_ID (before the app is deleted)"
run_system /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H \
    /usr/bin/tccutil reset All "$BUNDLE_ID" || warn "tccutil failed (nothing granted yet is fine)"

# ---- 2. end the processes --------------------------------------------------------------------------------
step "end every process of the installed $PRODUCT_NAME app"
stop_app_processes "$INSTALLED_APP"

# ---- 3. delete the app ------------------------------------------------------------------------------------
step "delete the app"
case $INSTALLED_APP in
    */"$APP_NAME") ;;
    *) die "internal error: refusing to delete $INSTALLED_APP" ;;
esac
if [ -e "$INSTALLED_APP" ] || [ -L "$INSTALLED_APP" ]; then
    run /bin/rm -rf -- "$INSTALLED_APP"
else
    echo "    $INSTALLED_APP is not there; nothing to delete"
fi
# The system can have started the input method again before its files were gone.
stop_app_processes "$INSTALLED_APP"
# The folders the installer's preinstall sets the old app aside in, when an installation did not
# finish. The same care as there: this product's name, a folder and no link, and our own.
LEFTOVERS="${INSTALL_ROOT%/*}/.zhiyi-$PRODUCT_NAME.old."
for dir in "$LEFTOVERS"??????; do
    [ -e "$dir" ] || [ -L "$dir" ] || continue
    # (a dry run is often not run with sudo: then root's folders are listed as the real run's)
    if [ ! -d "$dir" ] || [ -L "$dir" ] ||
        { [ ! -O "$dir" ] && ! { [ "$DRY_RUN" = 1 ] && [ "$(/usr/bin/stat -f %u "$dir")" = 0 ]; }; }; then
        warn "$dir is not a folder the installer made here (a link, a file, or another owner's): left"
        continue
    fi
    if [ -d "$dir/previous.app" ]; then
        stop_app_processes "$(cd "$dir" && pwd -P)/previous.app"
    fi
    run /bin/rm -rf -- "$dir"
done

# ---- 4. refresh the input source cache ----------------------------------------------------------------
# After the app is gone, so no app's --register can do this: a tiny tool (refresh_input_sources.c)
# is compiled into a scratch folder and run: as root first (the system-wide cache), then as the user.
step "refresh the input source cache as root and as $TARGET_USER"
if [ "$DRY_RUN" = 1 ]; then
    STAGE="$SCRATCH_PARENT/zhiyi-uninstall.XXXXXX"
    echo "    (a scratch folder $STAGE would be made)"
elif [ -n "$DESTDIR" ]; then
    run /bin/mkdir -p "$SCRATCH_PARENT"
    STAGE=$(/usr/bin/mktemp -d "$SCRATCH_PARENT/zhiyi-uninstall.XXXXXX")
else
    STAGE=$(/usr/bin/mktemp -d "$SCRATCH_PARENT/zhiyi-uninstall.XXXXXX")
fi
REFRESH="$STAGE/refresh_input_sources"
if [ -n "$DESTDIR" ] || [ "$DRY_RUN" = 1 ]; then
    run /usr/bin/xcrun --sdk macosx cc -O1 -mmacosx-version-min=14.0 -o "$REFRESH" \
        "$PKG_DIR/refresh_input_sources.c" -framework Carbon -framework CoreFoundation
elif /usr/bin/xcode-select -p >/dev/null 2>&1 &&
    run /usr/bin/xcrun --sdk macosx cc -O1 -mmacosx-version-min=14.0 -o "$REFRESH" \
        "$PKG_DIR/refresh_input_sources.c" -framework Carbon -framework CoreFoundation; then
    # The user's refresh runs as the user, so the scratch folder must be searchable by them.
    /bin/chmod 755 "$STAGE"
else
    REFRESH=
    warn "no compiler (xcode-select -p fails): the cache is not refreshed here"
fi
if [ -n "$REFRESH" ]; then
    run_system "$REFRESH" || warn "the root refresh returned an error (look at the cache count below)"
    run_system /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H "$REFRESH" ||
        warn "the user refresh returned an error"
fi
CACHE_LEFT=n/a
if [ -z "$DESTDIR" ] && [ "$DRY_RUN" != 1 ]; then
    CACHE_LEFT=$(cache_mentions)
    echo "    system cache lines that mention $APP_NAME: $CACHE_LEFT (0 is what is wanted)"
else
    echo "    (then reads $SYSTEM_INPUT_CACHE and counts the lines that mention $APP_NAME)"
fi
run /bin/rm -rf -- "$STAGE"
[ "$DRY_RUN" = 1 ] || STAGE=

# ---- 5. installer receipt -----------------------------------------------------------------------------------
step "forget the installer receipt $PKG_IDENTIFIER (if there is one)"
run_system /usr/sbin/pkgutil --forget "$PKG_IDENTIFIER" || echo "    (no receipt)"

# ---- 6. user data --------------------------------------------------------------------------------------------
if [ "$PURGE" = 1 ]; then
    step "delete the user data of $PRODUCT_NAME (--purge)"
    for path in "${PURGE_PATHS[@]}"; do
        case $path in
            "$USER_HOME/Library/"*"/$APP_SUPPORT_DIR") ;;
            "$USER_HOME/Library/Application Support/$SETTINGS_ID" | "$USER_HOME/Library/Caches/$SETTINGS_ID") ;;
            "$USER_HOME/Library/Logs/$ENGINE_LOG_DIR") ;;
            *) die "internal error: refusing to delete $path" ;;
        esac
        if [ "$path" = "$DATA_DIR" ]; then
            purge_data "$path" run
        elif [ -e "$path" ] || [ -L "$path" ]; then
            run /bin/rm -rf -- "$path"
        else
            echo "    $path is not there"
        fi
    done
    if [ -n "$MOVED_DIR" ]; then
        purge_data "$MOVED_DIR" run_as_user
    elif [ -n "$MOVED_REFUSED" ]; then
        warn "the data was moved to $MOVED_REFUSED, which is not touched because $MOVED_WHY"
    fi
    if [ "${#KEPT[@]}" -gt 0 ]; then
        echo "    These stay: they are not Zhiyi's, or could not be deleted. Delete them yourself if you want them gone:"
        for path in "${KEPT[@]}"; do echo "      $path"; done
    fi
    # The preference domains: through cfprefsd, as the user (a plist deleted behind its back would
    # come back); see purge_preference_domain in package_common.sh. Under DESTDIR cfprefsd is not
    # asked: only the plist of exactly each domain goes.
    purge_preference_domain "$BUNDLE_ID"
    purge_preference_domain "$SETTINGS_ID"
    if [ "$PURGE_SHARED_DOMAIN" = 1 ] && [ "$PREFERENCES_DOMAIN" != "$BUNDLE_ID" ]; then
        purge_preference_domain "$PREFERENCES_DOMAIN"
    else
        echo "    preferences domain $PREFERENCES_DOMAIN is kept (shared with the other channel; --purge-shared deletes it)"
    fi
fi

echo
if [ "$DRY_RUN" = 1 ] || [ -n "$DESTDIR" ]; then
    echo "Done (dry run or DESTDIR: the running system was not touched)."
    exit 0
fi
echo "Done. $PRODUCT_NAME is removed from $INSTALL_DIR."
if [ "${#KEPT[@]}" -gt 0 ]; then
    echo "${#KEPT[@]} item(s) stay in the data folder(s); they are listed above."
fi
if [ "$PURGE" != 1 ]; then
    echo "The user data was kept: $USER_HOME/Library/Application Support/$APP_SUPPORT_DIR"
fi
case $CACHE_LEFT in
    0) echo "If $DISPLAY_NAME_ZH is still listed in the Text Input list, remove it with \"-\"; if it is still offered under \"+\" after quitting System Settings, log out and in." ;;
    *) echo "The system cache still mentions the app (or could not be read): log out and in; if that does not clear it, read mac/package/README.md." ;;
esac
exit 0
