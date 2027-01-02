#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the installer package of the input method from a BUILT app:
#
#   mac/package/make_pkg.sh [--app PATH] [--version V] [--out-dir DIR] [--resign]
#                           [--installer-identity NAME]
#
# It builds a file; it installs nothing and touches nothing outside the folders it is given. The
# flow: pkgbuild with a component plist that upgrades in place, a postinstall that registers as root and then as the user and never
# enables, productbuild with a distribution file. The names (bundle identifier, product name,
# package identifier, display names, install folder) all come from mac/package/product.env.
#
# Options:
#   --app PATH        the built, signed app (default: where build_app.sh puts it, see the README)
#   --version V       the package version (default: CFBundleShortVersionString of the app)
#   --out-dir DIR     where the .pkg goes (default: build-mac/package/pkg under the repository,
#                     which is git-ignored)
#   --resign          sign the copy that goes into the package again, inside-out, with
#                     $SIGN_IDENTITY (default: ad-hoc "-") and the bundle identifier as the code
#                     identifier, with the hardened runtime and the entitlements of signing.sh.
#                     The nested code first, with the identifiers build_app.sh gives it:
#                     llama-server as <bundle id>.llama-server, zhiyi-asr-worker as
#                     <bundle id>.asr-worker, zhiyi-plugin-guard as <bundle id>.plugin-guard,
#                     zhiyi-skin as <bundle id>.skin-tool, zhiyi-scheme as
#                     <bundle id>.scheme-tool, zhiyi-table as <bundle id>.table-tool,
#                     zhiyi-mcp as <bundle id>.mcp, ONNX Runtime as <bundle id>.onnxruntime (with or without --resign each must carry
#                     its identifier). build_app.sh already did that; this is for packaging an app
#                     with another identity. Without it the app is packaged as it is.
#   --installer-identity NAME
#                     sign the .pkg itself with this "Developer ID Installer"-style identity
#                     (productbuild --sign). Not needed for the unsigned, user-installed
#                     distribution the project publishes, and not tried.
# Environment:
#   SIGN_IDENTITY     the code-signing identity for --resign (a keychain identity name or "-")
#   LAYA_ORT_DIR, ZHIYI_LLAMA_DIR
#                     as for build_app.sh, optional here: when set, the licences of ONNX Runtime and
#                     of llama.cpp in the app are compared with theirs (PYTHON: for the latter)
#   PYTHON            the python3 of the checks (default /usr/bin/python3)
#   TMPDIR            where the work folder is made (it is removed at the end)
#
# The package: payload = the app, installed to INSTALL_DIR of product.env, not relocatable,
# BundleOverwriteAction upgrade (replace, whatever the version); scripts = preinstall (sets the old
# app's files aside, so that running processes keep them while the new ones are written) and
# postinstall (ends the old processes once the new files are in place, registers, opens the setup
# guide after a first installation); a page before the licence with the privacy notes and what model
# plugins receive; the GPL as the licence page; a conclusion page with the "add it
# under +" instructions and, when product.env has SOURCE_URL, where the matching source is.
#
# Refused: a settings program whose ZhiyiUpdateBaseURL or ZhiyiUpdatePublicKey is not UPDATE_BASE_URL
# or UPDATE_PUBLIC_KEY of product.env (an app built from another product.env), an app without the
# licence files (license_files.sh) or without
# those of what it embeds, an embedded part's licence that is not its source's (the notices of the
# translator, of the voice models and of the Traditional n-gram always; ONNX Runtime's and llama.cpp's when LAYA_ORT_DIR and
# ZHIYI_LLAMA_DIR say where theirs are, otherwise they are only required not to be empty),
# a voice app that lacks a part of voice input, an executable that links an audio framework without
# them, an executable that runs model plugins without Contents/Helpers/zhiyi-plugin-guard, one that runs
# llama-server (the advanced model) without Contents/Helpers/llama-server unless build_app.sh marked the
# app as a test build (ZhiyiTestBuild in Info.plist; in the release channel its package is named
# <PRODUCT_NAME>-v<version>-test.pkg), an app with
# zhiyi-mcp whose data folder lacks what the input method answers it from or has other files than these
# sources (mcp_checks.sh) or lacks the word lists of mixed typing (data_checks.sh), a program made for the tests, code
# without the hardened runtime or with other entitlements than signing.sh gives it, debug symbols
# that are not those of the binaries, and in the release channel no SOURCE_URL, no debug symbols or an
# app without all of the Traditional Chinese data (data_checks.sh zy_app_hant_missing), or with the
# recommendation model but not zh-Hant.ngram and zh-yue.ngram (a developer package without them is
# made, with a warning).
#
# Debug symbols: when <folder of the app>/dSYMs is there (build_app.sh makes it), every native
# binary of the app must have its dSYM in it; they are copied to
# <out dir>/<PRODUCT_NAME>-v<version>.dSYMs/.

set -euo pipefail

# shellcheck source=package_common.sh
. "$(dirname "${BASH_SOURCE[0]}")/package_common.sh"
# shellcheck source=license_files.sh
. "$PKG_DIR/license_files.sh"
# shellcheck source=dsyms.sh
. "$PKG_DIR/dsyms.sh"
# shellcheck source=signing.sh
. "$PKG_DIR/signing.sh"
# shellcheck source=data_checks.sh
. "$PKG_DIR/data_checks.sh"
# shellcheck source=mcp_checks.sh
. "$PKG_DIR/mcp_checks.sh"
zy_codesign=/usr/bin/codesign

APP=
VERSION=
OUT_DIR=
RESIGN=0
INSTALLER_IDENTITY=

usage() {
    /usr/bin/sed -n '4,/^$/p' "${BASH_SOURCE[0]}" | /usr/bin/sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case $1 in
        --app)
            [ $# -ge 2 ] || die "--app needs a path"
            APP=$2
            shift 2
            ;;
        --version)
            [ $# -ge 2 ] || die "--version needs a value"
            VERSION=$2
            shift 2
            ;;
        --out-dir)
            [ $# -ge 2 ] || die "--out-dir needs a folder"
            OUT_DIR=$2
            shift 2
            ;;
        --resign)
            RESIGN=1
            shift
            ;;
        --installer-identity)
            [ $# -ge 2 ] || die "--installer-identity needs a name"
            INSTALLER_IDENTITY=$2
            shift 2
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

load_identity
CHANNEL=$("$PKG_DIR/product_env.sh" channel) || die "cannot read the channel from product.env"
# Where the source of this version is published (GPL-3.0). Optional, except for the release channel.
if SOURCE_URL=$("$PKG_DIR/product_env.sh" get SOURCE_URL 2>/dev/null); then
    :
else
    [ $? -eq 1 ] || die "product.env cannot be read"
    SOURCE_URL=
fi
url_pattern='^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~%+/-]*)?$'
[ -z "$SOURCE_URL" ] || [[ $SOURCE_URL =~ $url_pattern ]] ||
    die "SOURCE_URL in product.env is not a plain https:// address: $SOURCE_URL"
[ "$CHANNEL" != release ] || [ -n "$SOURCE_URL" ] ||
    die "the release channel needs SOURCE_URL in product.env (where the matching source is published, GPL-3.0): no package is made without it"

if [ -z "$APP" ]; then
    APP="${ZHIYI_APP_DIR:-$REPO_ROOT/build-mac/package/stage}/$APP_NAME"
fi
case $APP in
    /*) ;;
    *) APP="$PWD/$APP" ;;
esac
APP=${APP%/}
[ -n "$OUT_DIR" ] || OUT_DIR="$REPO_ROOT/build-mac/package/pkg"
case $OUT_DIR in
    /*) ;;
    *) OUT_DIR="$PWD/$OUT_DIR" ;;
esac

if [ "$RESIGN" = 1 ]; then check_app_bundle "$APP" unsigned-ok; else check_app_bundle "$APP"; fi
[ -n "$VERSION" ] || VERSION=$(plist_get "$APP/Contents/Info.plist" CFBundleShortVersionString) ||
    die "no --version and the app has no CFBundleShortVersionString"
version_pattern='^[0-9A-Za-z][0-9A-Za-z._+-]*$'
[[ $VERSION =~ $version_pattern ]] || die "the version '$VERSION' has characters other than letters, digits . _ + -"

# The Traditional Chinese data: every package carries all of it (Traditional Chinese, a language
# of the input method, needs it). The release channel refuses an app without it; a developer
# package is made, and says so.
DATA_SUBDIR=$("$PKG_DIR/product_env.sh" get DATA_SUBDIR) || die "product.env has no DATA_SUBDIR"
safe_name "$DATA_SUBDIR" || die "DATA_SUBDIR='$DATA_SUBDIR' in product.env is not a plain name"
hant_missing=$(zy_app_hant_missing "${PYTHON:-/usr/bin/python3}" "$REPO_ROOT" "$APP/Contents/Resources/$DATA_SUBDIR") ||
    die "whether the app has the Traditional Chinese data could not be checked (scripts/dictionary_bundle_layout.py)"
if [ -n "$hant_missing" ]; then
    hant_list=$(printf '%s\n' "$hant_missing" | /usr/bin/awk 'NR <= 4' | /usr/bin/tr '\n' ' ')
    [ "$(printf '%s\n' "$hant_missing" | /usr/bin/wc -l)" -le 4 ] || hant_list="${hant_list}and more"
    [ "$CHANNEL" != release ] ||
        die "the app lacks the Traditional Chinese data, which every release package carries: no package is made. Missing in Contents/Resources/$DATA_SUBDIR: $hant_list (mac/release/fetch_inputs.sh --only hant, then build_app.sh)"
    warn "this developer package has NO Traditional Chinese data (or only a part of it): missing in Contents/Resources/$DATA_SUBDIR: $hant_list"
else
    echo "  Traditional Chinese data: all there"
fi
# With the recommendation model, the word n-grams of Traditional Chinese and Cantonese (jyutping) go
# with it. Without one the input method only falls back to a worse order and says nothing.
if [ -e "$APP/Contents/Resources/laya" ]; then
    ngram_missing=
    for ngram in zh-Hant.ngram zh-yue.ngram; do
        [ -s "$APP/Contents/Resources/ngram/$ngram" ] || ngram_missing="$ngram_missing $ngram"
    done
    if [ -n "$ngram_missing" ]; then
        [ "$CHANNEL" != release ] ||
            die "the app has the recommendation model but lacks in Contents/Resources/ngram:$ngram_missing: no package is made (scripts/fetch_model.py, then build_app.sh with ZHIYI_NGRAM_HANT_PATH and ZHIYI_NGRAM_YUE_PATH)"
        warn "this developer package lacks word n-grams in Contents/Resources/ngram:$ngram_missing"
    else
        echo "  Traditional and Cantonese n-grams: there"
    fi
fi

# Work outside the repository, and delete the staged copy at the end: a second copy of the app with
# the same identifier lying around can be picked up instead of the installed one.
WORK=$(/usr/bin/mktemp -d "${TMPDIR:-/private/tmp}/zhiyi-pkg.XXXXXX")
cleanup() {
    local status=$?
    case $WORK in
        */zhiyi-pkg.*) /bin/rm -rf -- "$WORK" ;;
    esac
    exit "$status"
}
trap cleanup EXIT

PAYLOAD="$WORK/root"
SCRIPTS="$WORK/scripts"
RESOURCES="$WORK/resources"
/bin/mkdir -p "$PAYLOAD" "$SCRIPTS" "$RESOURCES/en.lproj" "$RESOURCES/zh-Hans.lproj" "$RESOURCES/zh-Hant.lproj" "$OUT_DIR"

echo "Package of $PRODUCT_NAME ($BUNDLE_ID) version $VERSION"
echo "  from   $APP"
echo "  to     $INSTALL_DIR (on the target machine)"

# ---- the payload: a copy of the app --------------------------------------------------------------------
/usr/bin/ditto "$APP" "$PAYLOAD/$APP_NAME"
/usr/bin/xattr -cr "$PAYLOAD/$APP_NAME"
# Nested code that the search for bundles and dylibs below does not find, or would sign without its
# identifier: the programs in Contents/Helpers (the offline translator's llama-server, the model
# plugins' zhiyi-plugin-guard, voice input's zhiyi-asr-worker, user skins' zhiyi-skin, input
# schemes' zhiyi-scheme, the shape-code tables' zhiyi-table and the AI apps' zhiyi-mcp: plain
# executables) and ONNX Runtime.
# "<path>:<identifier>:<mode>".
APP_COPY="$PAYLOAD/$APP_NAME"
named_code=("Contents/Frameworks/libonnxruntime.dylib:$BUNDLE_ID.onnxruntime:644"
    "Contents/Helpers/llama-server:$BUNDLE_ID.llama-server:755"
    "Contents/Helpers/zhiyi-plugin-guard:$BUNDLE_ID.plugin-guard:755"
    "Contents/Helpers/zhiyi-skin:$BUNDLE_ID.skin-tool:755"
    "Contents/Helpers/zhiyi-scheme:$BUNDLE_ID.scheme-tool:755"
    "Contents/Helpers/zhiyi-table:$BUNDLE_ID.table-tool:755"
    "Contents/Helpers/zhiyi-mcp:$BUNDLE_ID.mcp:755"
    "Contents/Helpers/zhiyi-asr-worker:$BUNDLE_ID.asr-worker:755")
if [ "$RESIGN" = 1 ]; then
    identity=${SIGN_IDENTITY:--}
    # The name of a keychain identity is not printed.
    echo "  signing the copy again with identity: $([ "$identity" = - ] && echo ad-hoc || echo 'from SIGN_IDENTITY')"
    # Inside out: every nested code (dylibs, frameworks, helpers) first, the app last.
    for entry in "${named_code[@]}"; do
        rest=${entry#*:}
        part=other
        [ "${entry%%:*}" != Contents/Helpers/zhiyi-asr-worker ] || part=worker
        if [ -e "$APP_COPY/${entry%%:*}" ]; then
            zy_sign "$identity" "${rest%:*}" "$APP_COPY/${entry%%:*}" "$APP_COPY" "$part"
        fi
    done
    nested=$(/usr/bin/find "$APP_COPY/Contents" \( -name '*.dylib' -o -name '*.framework' -o -name '*.app' -o -name '*.xpc' \) -print | /usr/bin/awk '{ print length($0), $0 }' | /usr/bin/sort -rn | /usr/bin/cut -d' ' -f2-)
    while IFS= read -r item; do
        [ -n "$item" ] || continue
        [ "$item" = "$APP_COPY/Contents/Frameworks/libonnxruntime.dylib" ] && continue # signed above
        zy_sign "$identity" "" "$item"
    done <<<"$nested"
    zy_sign "$identity" "$BUNDLE_ID" "$APP_COPY" "$APP_COPY" app
fi
/usr/bin/codesign --verify --deep --strict "$APP_COPY" || die "the app to package does not verify"
for entry in "${named_code[@]}"; do
    rel=${entry%%:*}
    rest=${entry#*:}
    id=${rest%:*}
    file="$APP_COPY/$rel"
    if [ -e "$file" ] || [ -L "$file" ]; then
        [ -f "$file" ] && [ ! -L "$file" ] && [ "$(/usr/bin/stat -f %Lp "$file")" = "${rest##*:}" ] ||
            die "$rel of the app is not a plain file of mode ${rest##*:}"
        /usr/bin/codesign --verify --strict "$file" || die "the signature of ${rel##*/} does not verify"
        [ "$(/usr/bin/codesign -dv "$file" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')" = "$id" ] ||
            die "${rel##*/} is not signed with the identifier $id (build_app.sh signs it, --resign too)"
        echo "  ${rel##*/}: signed as $id"
    fi
done
# Model plugins run behind the guard: an executable that looks for it (build_app.sh GUARD_MARKER)
# is not shipped without it. (no grep -q: it would end the pipe early)
if /usr/bin/strings -a "$APP_COPY/Contents/MacOS/$PRODUCT_NAME" 2>/dev/null |
    /usr/bin/grep -F -- "../Helpers/zhiyi-plugin-guard" >/dev/null; then
    [ -e "$APP_COPY/Contents/Helpers/zhiyi-plugin-guard" ] ||
        die "the app has no Contents/Helpers/zhiyi-plugin-guard: model plugins could not run"
fi
# The advanced model runs llama-server: an app without it is a test build, and says so (build_app.sh
# SERVER_MARKER, TEST_BUILD_KEY). (no grep -q: it would end the pipe early)
test_build=$(/usr/bin/plutil -extract ZhiyiTestBuild raw "$APP_COPY/Contents/Info.plist" 2>/dev/null) || test_build=
test_suffix=
if [ -e "$APP_COPY/Contents/Helpers/llama-server" ]; then
    [ -z "$test_build" ] || die "the app has Contents/Helpers/llama-server but is marked as a test build (ZhiyiTestBuild): build it again"
elif [ "$test_build" = true ]; then
    [ "$CHANNEL" != release ] || test_suffix=-test
    warn "a TEST BUILD: the app has no Contents/Helpers/llama-server, so the advanced model cannot run"
elif /usr/bin/strings -a "$APP_COPY/Contents/MacOS/$PRODUCT_NAME" 2>/dev/null |
    /usr/bin/grep -F -- "/Contents/Helpers/llama-server" >/dev/null; then
    die "the app has no Contents/Helpers/llama-server: the advanced model could not run"
fi
# zhiyi-mcp only passes questions on: without these files the input method answers none of them. An app
# with it is a full build, so the word lists of mixed typing are looked for there too.
said=$(zy_find_test_programs "$APP_COPY") ||
    die "the app holds a program that must not ship: $(printf '%s' "$said" | /usr/bin/tr '\n' ';')"
if [ -e "$APP_COPY/Contents/Helpers/zhiyi-mcp" ]; then
    said=$(zy_mcp_data_wrong "$REPO_ROOT" "$APP_COPY/Contents/Resources/$DATA_SUBDIR") ||
        die "the data folder of the app: $(printf '%s' "$said" | /usr/bin/tr '\n' ';') (settings by AI apps need it; build the app again)"
    said=$(zy_word_counts_wrong "${PYTHON:-/usr/bin/python3}" "$REPO_ROOT" "$APP_COPY/Contents/Resources/$DATA_SUBDIR") ||
        die "the data folder of the app: $(printf '%s' "$said" | /usr/bin/tr '\n' ';') (mixed typing needs it; build the app again)"
fi
said=$(zy_check_signing "$APP_COPY") || die "signature: $said (build_app.sh signs it, --resign too)"
echo "  hardened runtime: the app and every program in it"
# A voice input app without its worker could ask for the microphone and then not work, and the other
# way round; without ONNX Runtime the worker cannot run, and without the text in a language macOS has
# nothing to show when it asks.
mic_text() { # a plist or strings file: its NSMicrophoneUsageDescription, "" when it has none
    local text
    # (only what a plutil that succeeded printed: an error message is not a text)
    text=$(/usr/bin/plutil -extract NSMicrophoneUsageDescription raw "$1" 2>/dev/null) || return 0
    printf '%s' "$text"
}
if /usr/bin/plutil -extract NSMicrophoneUsageDescription raw "$APP_COPY/Contents/Info.plist" >/dev/null 2>&1; then
    [ -f "$APP_COPY/Contents/Helpers/zhiyi-asr-worker" ] ||
        die "the app has NSMicrophoneUsageDescription but no Contents/Helpers/zhiyi-asr-worker"
else
    [ ! -e "$APP_COPY/Contents/Helpers/zhiyi-asr-worker" ] ||
        die "the app has Contents/Helpers/zhiyi-asr-worker but no NSMicrophoneUsageDescription"
fi
if [ -e "$APP_COPY/Contents/Helpers/zhiyi-asr-worker" ]; then
    [ -f "$APP_COPY/Contents/Frameworks/libonnxruntime.dylib" ] ||
        die "a voice app without Contents/Frameworks/libonnxruntime.dylib: voice input needs ONNX Runtime"
    [ -n "$(mic_text "$APP_COPY/Contents/Info.plist")" ] || die "the microphone text of Info.plist is empty"
    for lang in en zh-Hans zh-Hant; do
        [ -n "$(mic_text "$APP_COPY/Contents/Resources/$lang.lproj/InfoPlist.strings")" ] ||
            die "a voice app without the microphone text in $lang.lproj/InfoPlist.strings"
    done
else
    # (no grep -q: it would end the pipe early)
    if /usr/bin/otool -L "$APP_COPY/Contents/MacOS/$PRODUCT_NAME" 2>/dev/null |
        /usr/bin/grep -E '/(AVFAudio|AVFoundation)\.framework/' >/dev/null; then
        die "the executable links an audio framework, but the app has no voice input (no Contents/Helpers/zhiyi-asr-worker, runtime and microphone text)"
    fi
fi

# The update address and key the settings program was built with are those of product.env now.
settings_app="$APP_COPY/Contents/Helpers/ZhiyiSettings.app"
if [ -d "$settings_app" ]; then
    if UPDATE_BASE_URL=$("$PKG_DIR/product_env.sh" get UPDATE_BASE_URL 2>/dev/null); then
        :
    else
        [ $? -eq 1 ] || die "product.env cannot be read"
        UPDATE_BASE_URL=
    fi
    # (no key reads as empty; only what a plutil that succeeded printed is a value)
    app_url=$(/usr/bin/plutil -extract ZhiyiUpdateBaseURL raw -o - "$settings_app/Contents/Info.plist" 2>/dev/null) || app_url=
    [ "$app_url" = "$UPDATE_BASE_URL" ] ||
        die "the app's ZhiyiUpdateBaseURL is '$app_url' but UPDATE_BASE_URL of product.env ($CHANNEL channel) is '$UPDATE_BASE_URL': build the app again (build_app.sh)"
    if UPDATE_PUBLIC_KEY=$("$PKG_DIR/product_env.sh" get UPDATE_PUBLIC_KEY 2>/dev/null); then
        :
    else
        [ $? -eq 1 ] || die "product.env cannot be read"
        UPDATE_PUBLIC_KEY=
    fi
    app_key=$(/usr/bin/plutil -extract ZhiyiUpdatePublicKey raw -o - "$settings_app/Contents/Info.plist" 2>/dev/null) || app_key=
    [ "$app_key" = "$UPDATE_PUBLIC_KEY" ] ||
        die "the app's ZhiyiUpdatePublicKey is '$app_key' but UPDATE_PUBLIC_KEY of product.env ($CHANNEL channel) is '$UPDATE_PUBLIC_KEY': build the app again (build_app.sh)"
fi

# The licences: those every app holds, byte for byte, and those of what this one embeds.
licenses="$APP_COPY/Contents/Resources/licenses"
said=$(zy_check_license_sources "$REPO_ROOT") || die "licences: $said"
said=$(zy_check_licenses "$REPO_ROOT" "$licenses") || die "the app lacks a licence: $said (build_app.sh puts them in)"
need_licences() { # embedded file, the licence files it needs...
    local part=$1 file
    shift
    [ -e "$APP_COPY/$part" ] || return 0
    for file in "$@"; do
        [ -s "$licenses/$file" ] || die "the app has $part but not licenses/$file"
    done
}
need_licences Contents/Frameworks/libonnxruntime.dylib onnxruntime-LICENSE.txt onnxruntime-ThirdPartyNotices.txt
need_licences Contents/Helpers/llama-server llama.cpp-LICENSE.txt llama-server-ThirdPartyNotices.txt \
    zhiyi-mt-NOTICE.txt glossary-NOTICE.txt
need_licences Contents/Helpers/zhiyi-asr-worker voice-models-NOTICE.txt
need_licences Contents/Resources/ngram/zh-Hant.ngram ngram-hant-NOTICE.txt
# And what they say, where the text they were copied from is here.
same_licence() { # file in licenses/, its source
    /usr/bin/cmp -s "$2" "$licenses/$1" || die "licenses/$1 of the app is not $2 (build the app again)"
}
if [ -e "$APP_COPY/Contents/Frameworks/libonnxruntime.dylib" ]; then
    if [ -n "${LAYA_ORT_DIR:-}" ]; then
        same_licence onnxruntime-LICENSE.txt "$LAYA_ORT_DIR/LICENSE"
        same_licence onnxruntime-ThirdPartyNotices.txt "$LAYA_ORT_DIR/ThirdPartyNotices.txt"
    else
        echo "  licences of ONNX Runtime: not compared with their source (LAYA_ORT_DIR is not set)"
    fi
fi
if [ -e "$APP_COPY/Contents/Helpers/llama-server" ]; then
    same_licence zhiyi-mt-NOTICE.txt "$PKG_DIR/translation/zhiyi-mt-NOTICE.txt"
    same_licence glossary-NOTICE.txt "$PKG_DIR/translation/glossary-NOTICE.txt"
    if [ -n "${ZHIYI_LLAMA_DIR:-}" ]; then
        same_licence llama.cpp-LICENSE.txt "$ZHIYI_LLAMA_DIR/LICENSE"
        "${PYTHON:-/usr/bin/python3}" -I "$PKG_DIR/translation_files.py" notices "$ZHIYI_LLAMA_DIR" "$WORK/llama-notices.txt" >/dev/null ||
            die "the third-party notices of llama-server cannot be made from ZHIYI_LLAMA_DIR to compare them"
        /usr/bin/cmp -s "$WORK/llama-notices.txt" "$licenses/llama-server-ThirdPartyNotices.txt" ||
            die "licenses/llama-server-ThirdPartyNotices.txt of the app is not what ZHIYI_LLAMA_DIR gives (build the app again)"
    else
        echo "  licences of llama.cpp: not compared with their source (ZHIYI_LLAMA_DIR is not set)"
    fi
fi
if [ -e "$APP_COPY/Contents/Helpers/zhiyi-asr-worker" ]; then
    same_licence voice-models-NOTICE.txt "$PKG_DIR/voice/voice-models-NOTICE.txt"
fi
if [ -e "$APP_COPY/Contents/Resources/ngram/zh-Hant.ngram" ]; then
    same_licence ngram-hant-NOTICE.txt "$PKG_DIR/ngram/ngram-hant-NOTICE.txt"
fi
echo "  licences: in Contents/Resources/licenses"

# The debug symbols of exactly these binaries.
DSYMS="$(dirname "$APP")/dSYMs"
if [ -d "$DSYMS" ]; then
    said=$(zy_check_dsyms "$APP_COPY" "$DSYMS") || die "debug symbols ($DSYMS): $said"
else
    [ "$CHANNEL" != release ] || die "no debug symbols next to the app ($DSYMS): the release channel needs them"
    warn "no debug symbols next to the app ($DSYMS): none are kept with this package"
fi
signature=$(/usr/bin/codesign -dv "$PAYLOAD/$APP_NAME" 2>&1 | /usr/bin/grep -E '^(Identifier|Signature|TeamIdentifier)=' | /usr/bin/tr '\n' ' ' || true)
echo "  signature: $signature"

# ---- templates ---------------------------------------------------------------------------------------------
render_template "$PKG_DIR/pkg/component.plist.in" "$WORK/component.plist" \
    "APP_NAME=$(xml_escape "$APP_NAME")"
# Both end the processes of the installed app: they carry the code for that (app_processes.sh), which
# goes in last, so that nothing in it is taken for a marker.
app_processes=$(/bin/cat "$PKG_DIR/app_processes.sh")
render_template "$PKG_DIR/pkg/postinstall" "$SCRIPTS/postinstall" \
    "PRODUCT_NAME=$PRODUCT_NAME" "INSTALL_DIR=$INSTALL_DIR" "BUNDLE_ID=$BUNDLE_ID" \
    "APP_SUPPORT_DIR=$APP_SUPPORT_DIR" "APP_PROCESSES=$app_processes"
/bin/chmod 755 "$SCRIPTS/postinstall"
render_template "$PKG_DIR/pkg/preinstall" "$SCRIPTS/preinstall" \
    "PRODUCT_NAME=$PRODUCT_NAME" "INSTALL_DIR=$INSTALL_DIR" "APP_PROCESSES=$app_processes"
/bin/chmod 755 "$SCRIPTS/preinstall"
render_template "$PKG_DIR/pkg/distribution.xml.in" "$WORK/distribution.xml" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_ZH")" \
    "VERSION=$(xml_escape "$VERSION")" \
    "MIN_MACOS=$(xml_escape "$MIN_MACOS")" \
    "PRODUCT_NAME=$(xml_escape "$PRODUCT_NAME")" \
    "PKG_IDENTIFIER=$(xml_escape "$PKG_IDENTIFIER")"
# Where the source is: a paragraph of the conclusion page, none while SOURCE_URL is not set. (The
# address was checked above: it has nothing that HTML would read otherwise.)
source_zh= source_en= source_hant=
if [ -n "$SOURCE_URL" ]; then
    source_zh="<p>本软件按 GNU GPL 第 3 版发布。这个版本对应的源代码发布在：<a href=\"$SOURCE_URL\">$SOURCE_URL</a></p>"
    source_hant="<p>本軟體按 GNU GPL 第 3 版發布。這個版本對應的原始碼發布在：<a href=\"$SOURCE_URL\">$SOURCE_URL</a></p>"
    source_en="<p>This software is released under the GNU GPL version 3. The source code that matches this version is published at <a href=\"$SOURCE_URL\">$SOURCE_URL</a>.</p>"
fi
# The page before the licence: privacy and model plugins; its link is to this repository's notes.
privacy_url=https://github.com/dd1000001000/zhiyi_ime_mac/blob/main/docs/privacy
render_template "$PKG_DIR/pkg/resources/readme.zh-Hans.html.in" "$RESOURCES/zh-Hans.lproj/readme.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_ZH")" "PRIVACY_URL=$privacy_url.md"
render_template "$PKG_DIR/pkg/resources/readme.en.html.in" "$RESOURCES/en.lproj/readme.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_EN")" "PRIVACY_URL=$privacy_url.en.md"
render_template "$PKG_DIR/pkg/resources/readme.zh-Hant.html.in" "$RESOURCES/zh-Hant.lproj/readme.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_ZH_HANT")" "PRIVACY_URL=$privacy_url.md"
render_template "$PKG_DIR/pkg/resources/conclusion.zh-Hans.html.in" "$RESOURCES/zh-Hans.lproj/conclusion.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_ZH")" "APP_SUPPORT_DIR=$APP_SUPPORT_DIR" "SOURCE=$source_zh"
render_template "$PKG_DIR/pkg/resources/conclusion.en.html.in" "$RESOURCES/en.lproj/conclusion.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_EN")" "APP_SUPPORT_DIR=$APP_SUPPORT_DIR" "SOURCE=$source_en"
render_template "$PKG_DIR/pkg/resources/conclusion.zh-Hant.html.in" "$RESOURCES/zh-Hant.lproj/conclusion.html" \
    "DISPLAY_NAME=$(xml_escape "$DISPLAY_NAME_ZH_HANT")" "APP_SUPPORT_DIR=$APP_SUPPORT_DIR" "SOURCE=$source_hant"
# The licence page of the installer: the GPL.
/bin/cp "$REPO_ROOT/LICENSE" "$RESOURCES/LICENSE.txt"

/usr/bin/plutil -lint "$WORK/component.plist" >/dev/null
/usr/bin/xmllint --noout "$WORK/distribution.xml"
/bin/bash -n "$SCRIPTS/postinstall"
/bin/bash -n "$SCRIPTS/preinstall"
# Drop what can be dropped (quarantine and the like). The kernel-set com.apple.provenance cannot be
# removed; pkgbuild then stores a harmless "._postinstall" next to the script.
/usr/bin/xattr -cr "$SCRIPTS" "$RESOURCES" "$WORK/component.plist" "$WORK/distribution.xml"

# ---- build ------------------------------------------------------------------------------------------------------
/usr/bin/pkgbuild --quiet --root "$PAYLOAD" --component-plist "$WORK/component.plist" \
    --identifier "$PKG_IDENTIFIER" --version "$VERSION" \
    --install-location "$INSTALL_DIR" --scripts "$SCRIPTS" "$WORK/component.pkg"

OUT_PKG="$OUT_DIR/$PRODUCT_NAME-v$VERSION$test_suffix.pkg"
product_args=(--quiet --distribution "$WORK/distribution.xml" --resources "$RESOURCES" --package-path "$WORK")
[ -z "$INSTALLER_IDENTITY" ] || product_args+=(--sign "$INSTALLER_IDENTITY")
/usr/bin/productbuild "${product_args[@]}" "$OUT_PKG"

# The debug symbols next to the package (an older folder of this name goes either way).
dsym_out="$OUT_DIR/$PRODUCT_NAME-v$VERSION$test_suffix.dSYMs"
/bin/rm -rf -- "${dsym_out:?}"
if [ -d "$DSYMS" ]; then
    /bin/mkdir -p "$dsym_out"
    while IFS= read -r binary; do
        [ -n "$binary" ] || continue
        /usr/bin/ditto "$DSYMS/${binary##*/}.dSYM" "$dsym_out/${binary##*/}.dSYM"
    done <<<"$(zy_native_binaries "$APP_COPY")"
    said=$(zy_check_dsyms "$APP_COPY" "$dsym_out") || die "the copied debug symbols: $said"
    echo "debug symbols: $dsym_out"
fi

echo "built $OUT_PKG"
echo "  (not installed, not signed as a package unless --installer-identity was given)"
