#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Installs the development build of the input method on THIS machine, for the developer:
#
#   sudo mac/package/dev_install.sh [--app PATH] [--build] [--dry-run]
#
# It is written to be run by a person, with sudo, and is never run by the build.
# Test it with --dry-run or with DESTDIR=<scratch folder> (see below); only those are safe
# without the user's password.
#
# What it does, in this order (the order matters):
#   1. checks that the app is the one product.env (CHANNEL) names and that its signature verifies;
#   2. ends the settings program nested in the installed app, then REPLACES the installed app: copy
#      next to the target, then rename into place (the old app is moved aside first and put back if
#      the rename fails);
#   3. registers as root, then looks at the system input source cache to see whether it worked;
#   4. ONLY THEN ends every process still running from the installed app: the input method (SIGTERM,
#      so that it flushes; never SIGKILL), llama-server, zhiyi-asr-worker, a settings program. Only
#      processes of that app's path, never by name (app_processes.sh);
#   5. registers as the user who ran sudo; looks at the cache again.
# It never enables the input method: the user adds it under "+" in System Settings.
#
# Options:
#   --app PATH   the built, signed app (default: where build_app.sh puts it, see the README)
#   --build      run build_app.sh first, as the user (not as root), then install what it built
#   --dry-run    print every step and change nothing (read-only checks still run)
#   -h, --help
# Environment:
#   DESTDIR=DIR  a staging root. The app goes to DIR/Library/Input Methods, scratch files to
#                DIR/private/var/tmp, the user's home is DIR/Users/<user>; every command that acts
#                on the running system (ending processes, TIS register, launchctl, chown) is only
#                printed.
#   SIGN_IDENTITY  passed on to build_app.sh with --build (default there: ad-hoc). Under sudo it
#                is handed over as an environment entry of the build command: the printed plan
#                hides the name, but `ps` shows it to other users while the build runs.
#
# Exit status: 0 done; 1 refused or failed before changing anything; 2 failed while installing;
# 3 installed, but the system cache does not mention the app (see the README, "不在 “+” 里怎么办").
#
# Idempotent: running it again replaces the app again and registers again, with the same result.
# Refuses to run as root unless sudo set SUDO_USER.

set -euo pipefail

# shellcheck source=package_common.sh
. "$(dirname "${BASH_SOURCE[0]}")/package_common.sh"
install_error_trap

APP=
APP_GIVEN=0
BUILD=0

usage() {
    /usr/bin/sed -n '4,40p' "${BASH_SOURCE[0]}" | /usr/bin/sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case $1 in
        --app)
            [ $# -ge 2 ] || die "--app needs a path"
            APP=$2
            APP_GIVEN=1
            shift 2
            ;;
        --build)
            BUILD=1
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

check_destdir
load_identity
resolve_target_user
resolve_user_home
resolve_install_paths

if [ -z "$APP" ]; then
    APP="${ZHIYI_APP_DIR:-$REPO_ROOT/build-mac/package/stage}/$APP_NAME"
fi
case $APP in
    /*) ;;
    *) APP="$PWD/$APP" ;;
esac
APP=${APP%/}
case $APP in
    *"$INSTALL_ROOT"/*) die "--app must not be inside the install folder" ;;
esac

STAGE=
# 1 while the old app lies in $STAGE/old and the install folder may hold nothing (or a new app that
# has not been checked): the cleanup puts the old one back before it deletes the scratch folder,
# whatever ended the script (an error, Ctrl-C, SIGTERM).
OLD_ASIDE=0
restore_old_app() {
    [ "$OLD_ASIDE" = 1 ] || return 0
    [ -d "$STAGE/old/$APP_NAME" ] || return 0
    if [ -e "$INSTALLED_APP" ]; then
        /bin/mv "$INSTALLED_APP" "$STAGE/broken-$APP_NAME" 2>/dev/null || /bin/rm -rf -- "$INSTALLED_APP"
    fi
    if /bin/mv "$STAGE/old/$APP_NAME" "$INSTALLED_APP"; then
        OLD_ASIDE=0
        echo "the old app is back in place: $INSTALLED_APP" >&2
    else
        echo "WARNING: the old app could NOT be put back. It is in $STAGE/old (kept)." >&2
        STAGE=
    fi
}
cleanup() {
    local status=$?
    trap - EXIT
    if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
        restore_old_app
    fi
    if [ -n "$STAGE" ] && [ -d "$STAGE" ]; then
        case $STAGE in
            "$SCRATCH_PARENT"/zhiyi-install.*) /bin/rm -rf -- "$STAGE" ;;
        esac
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT HUP TERM

echo "Zhiyi install of a built app (channel: $PRODUCT_NAME)"
echo "  product      $PRODUCT_NAME ($BUNDLE_ID)"
echo "  app          $APP$([ "$BUILD" = 1 ] && echo '  (built first)')"
echo "  install to   $INSTALLED_APP"
echo "  for user     $TARGET_USER (uid $TARGET_UID), home $USER_HOME"
[ -n "$DESTDIR" ] && echo "  DESTDIR      $DESTDIR  (system commands are printed, not run)"
[ "$DRY_RUN" = 1 ] && echo "  DRY RUN      nothing is changed"

# ---- 0. build -----------------------------------------------------------------------------
if [ "$BUILD" = 1 ]; then
    step "build the app (as $TARGET_USER, never as root)"
    [ -x "$PKG_DIR/build_app.sh" ] || die "missing or not executable: $PKG_DIR/build_app.sh"
    # build_app.sh puts the app at <stage dir>/<PRODUCT_NAME>.app; with --app the stage dir is its folder.
    build_args=()
    if [ "$APP_GIVEN" = 1 ]; then
        [ "$(basename "$APP")" = "$APP_NAME" ] || die "with --build, --app must end in /$APP_NAME"
        build_args=("$(dirname "$APP")")
    fi
    if [ "$(id -u)" = 0 ]; then
        # sudo drops the environment: pass on the variables build_app.sh reads (all optional).
        env_args=()
        for name in ZHIYI_CHANNEL DEVELOPER_DIR SIGN_IDENTITY ZHIYI_APP_DIR ZHIYI_BUILD_DIR ZHIYI_VERSION ZHIYI_BUILD_NUMBER \
            ZHIYI_JOBS REBUILD_DATA SKIP_SELFTEST PYTHON ZHIYI_VOICE LAYA_ORT_DIR ZHIYI_LAYA_MODEL_DIR \
            ZHIYI_NGRAM_PATH ZHIYI_NGRAM_HANT_PATH ZHIYI_NGRAM_YUE_PATH ZHIYI_TABLE_SOURCES ZHIYI_REQUIRE_HANT ZHIYI_TEST_BUILD ZHIYI_LLAMA_SERVER ZHIYI_LLAMA_DIR ZHIYI_GLOSSARY_DIR ZHIYI_GLOSSARY_MANIFEST; do
            if [ -n "${!name:-}" ]; then env_args+=("$name=${!name}"); fi
        done
        run /bin/launchctl asuser "$TARGET_UID" /usr/bin/sudo -u "$TARGET_USER" -H \
            /usr/bin/env ${env_args[@]+"${env_args[@]}"} "$PKG_DIR/build_app.sh" ${build_args[@]+"${build_args[@]}"}
    else
        run "$PKG_DIR/build_app.sh" ${build_args[@]+"${build_args[@]}"}
    fi
fi

# ---- 1. checks (read-only) ----------------------------------------------------------------
step "check the app"
if [ "$BUILD" = 1 ] && [ "$DRY_RUN" = 1 ]; then
    echo "    (dry run: the app does not exist yet, checks are skipped)"
else
    check_app_bundle "$APP"
    echo "    ok: $(plist_get "$APP/Contents/Info.plist" CFBundleIdentifier) $(plist_get "$APP/Contents/Info.plist" CFBundleShortVersionString), signature verifies"
fi
if [ -e "$INSTALLED_APP" ]; then
    echo "    installed now: $(plist_get "$INSTALLED_APP/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo '?'), it will be replaced"
else
    echo "    not installed now: a fresh install"
fi
if [ -z "$DESTDIR" ] && [ ! -d "$INSTALL_ROOT" ]; then
    die "$INSTALL_ROOT does not exist"
fi
if [ "$DRY_RUN" != 1 ]; then
    # From here on the machine is changed: a failure ends with status 2.
    DIE_STATUS=2
fi

# ---- 2. replace the installed app first -----------------------------------------------------
step "end the settings program of the installed app (it runs from the files about to be replaced)"
# The nested settings program is opened by LaunchServices, which would bring the old instance back
# to the front instead of starting the new one; it has nothing unsaved. Found by the path it runs
# from, never by name.
stop_app_processes "$INSTALLED_APP/Contents/Helpers/ZhiyiSettings.app"

step "replace the installed app (the old process is still running; it is ended after the root registration)"
if [ -n "$DESTDIR" ]; then
    run /bin/mkdir -p "$INSTALL_ROOT" "$SCRATCH_PARENT"
fi
if [ "$DRY_RUN" = 1 ]; then
    STAGE="$SCRATCH_PARENT/zhiyi-install.XXXXXX"
    echo "    (a scratch folder $STAGE would be made)"
else
    STAGE=$(/usr/bin/mktemp -d "$SCRATCH_PARENT/zhiyi-install.XXXXXX")
fi
# The running input method maps the dictionaries inside the installed app (MAP_SHARED, read only).
# A mapped file whose inode is truncated or shortened kills it with SIGBUS; one that is renamed or
# unlinked is harmless. So nothing below ever opens a file of the installed app for writing: the
# new app is built next to it (ditto into $STAGE/new, new inodes), the old one is renamed away, the
# new one is renamed into place, and the old tree is unlinked. Every one of those is a rename, which
# only works as one (and not as a copy and delete) on one volume: so that is checked here.
if [ "$DRY_RUN" != 1 ]; then
    root_dev=$(volume_id "$INSTALL_ROOT") || die "cannot read $INSTALL_ROOT"
    stage_dev=$(volume_id "$STAGE") || die "cannot read $STAGE"
    same_volume_id "$root_dev" "$stage_dev" ||
        die "$INSTALL_ROOT and $SCRATCH_PARENT are not on one volume: the swap would copy over files that the running input method has mapped"
fi
run /bin/mkdir -p "$STAGE/new" "$STAGE/old"
run /usr/bin/ditto "$APP" "$STAGE/new/$APP_NAME"
# A copy that came through a browser or a share could carry quarantine; a built one does not.
run /usr/bin/xattr -cr "$STAGE/new/$APP_NAME"
run_system /usr/sbin/chown -R root:wheel "$STAGE/new/$APP_NAME"
run /bin/chmod -R u+rwX,go+rX,go-w "$STAGE/new/$APP_NAME"
if [ -e "$INSTALLED_APP" ]; then
    # The old app goes aside only for the length of the swap; from here on the cleanup puts it
    # back unless the new one is in place and verified.
    [ "$DRY_RUN" = 1 ] || OLD_ASIDE=1
    run /bin/mv "$INSTALLED_APP" "$STAGE/old/$APP_NAME"
    if ! run /bin/mv "$STAGE/new/$APP_NAME" "$INSTALLED_APP"; then
        warn "could not move the new app into place; putting the old one back"
        restore_old_app
        die "the install failed; the old app is back"
    fi
else
    run /bin/mv "$STAGE/new/$APP_NAME" "$INSTALLED_APP"
fi
if [ "$DRY_RUN" != 1 ]; then
    codesign_cmd=/usr/bin/codesign
    # A test hook, honoured only for a staging root (never for a real install, which runs as root).
    [ -z "$DESTDIR" ] || codesign_cmd=${ZHIYI_CODESIGN:-$codesign_cmd}
    if ! "$codesign_cmd" --verify --deep --strict "$INSTALLED_APP"; then
        warn "the installed app does not verify"
        if [ "$OLD_ASIDE" = 1 ]; then
            restore_old_app
            die "the install failed; the old app is back"
        fi
        /bin/rm -rf -- "$INSTALLED_APP"
        die "the install failed; the broken copy was removed, nothing is installed"
    fi
    echo "    installed; the signature of the installed app verifies"
fi
# The old app and the scratch folder go now: a second copy with the same identifier elsewhere can be
# picked up instead of the installed one.
OLD_ASIDE=0
run /bin/rm -rf -- "$STAGE"
[ "$DRY_RUN" = 1 ] || STAGE=

# ---- 3. register as root ----------------------------------------------------------------------
step "register as root (the only way into the system-wide cache behind the \"+\" list)"
register_as_root "$INSTALLED_EXE"
if [ -z "$DESTDIR" ] && [ "$DRY_RUN" != 1 ]; then
    echo "    system cache lines that mention $APP_NAME: $(cache_mentions)"
else
    echo "    (then reads $SYSTEM_INPUT_CACHE and counts the lines that mention $APP_NAME)"
fi

# ---- 4. end the old processes, only now ----------------------------------------------------------
# A process of the old app still carries the installed path as what it was started as, although its
# files are gone: it is found by that.
step "end every process of the old $PRODUCT_NAME app (the new files are in place already)"
stop_app_processes "$INSTALLED_APP"

# ---- 5. register as the user -----------------------------------------------------------------------
step "register as $TARGET_USER"
register_as_user "$INSTALLED_EXE"
count=n/a
if [ -z "$DESTDIR" ] && [ "$DRY_RUN" != 1 ]; then
    count=$(cache_mentions)
    echo "    system cache lines that mention $APP_NAME: $count"
fi

echo
if [ "$DRY_RUN" = 1 ] || [ -n "$DESTDIR" ]; then
    echo "Done (dry run or DESTDIR: the running system was not touched)."
    exit 0
fi
echo "Done. $DISPLAY_NAME_ZH is installed in $INSTALL_DIR."
echo "Next: System Settings > Keyboard > Text Input > Edit... > + > Simplified Chinese > $DISPLAY_NAME_ZH"
echo "(the first time only; after an upgrade it stays enabled. An already-focused text field may need"
echo "a new window before it connects to the new process.)"
case $count in
    0 | unreadable)
        echo
        echo "WARNING: the system input source cache does not mention $APP_NAME. It will probably not"
        echo "appear under \"+\". Quit System Settings completely and open it again; if it is still missing,"
        echo "log out and in; if it still is, read mac/package/README.md (\"不在 “+” 里怎么办\")."
        exit 3
        ;;
esac
exit 0
