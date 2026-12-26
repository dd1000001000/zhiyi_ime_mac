#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# The builds and the public tests of the macOS port, as .github/workflows/macos-ci.yml runs them
# (one part per runner, side by side); a person runs the same commands the same way:
#
#   mac/release/ci_tests.sh PART...      PART: core, swift, app, release-app, scripts, or all
#
#   core     the C++ libraries with recommendation model, translation and voice input compiled in
#            (ONNX Runtime fetched and checked), ctest, the voice key checklist, the bridge header
#   swift    the adapter, scenario, candidate window, snapshot and settings tests
#   app      the app without the optional parts (build_app.sh), its key checklists, a package;
#            without the sources of the Traditional shape tables, so without the Traditional data
#   release-app
#            the same for the release identity of product.env (what is published), and that the app
#            and the package carry it; signed ad-hoc (no certificate here). With the Traditional data:
#            its table sources are fetched (pinned, about 5 MB) and the build checks all of it
#            (verify_dictionary_bundle.py --require-hant), as a release must. A test build
#            (ZHIYI_TEST_BUILD=1): llama-server is not built here, and the package is named -test
#   scripts  the checks of the scripts (packaging, release, headless runner, zhiyi-try,
#            zhiyi-livekeys, llama-server build)
#
# No model is downloaded (the tests that need one skip themselves and say so), no window is shown,
# no microphone is opened and nothing is installed. Not covered: the tests of private folders,
# the settings program's window self-test and alert tests, sanitizers.
#
# Everything is written under build-mac/ci (ZHIYI_CI_WORK overrides), with HOME and ZHIYI_HOME
# inside it, and a temporary folder made under /private/tmp (ZHIYI_CI_TMP_ROOT overrides; it is
# short because Unix socket paths are) that is removed at the end.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
die() { echo "ci_tests: $*" >&2; exit 1; }
step() { echo; echo "==== $*"; }

[ $# -gt 0 ] || die "usage: ci_tests.sh core|swift|app|release-app|scripts|all..."
parts=()
for part in "$@"; do
    case $part in
        core | swift | app | release-app | scripts) parts+=("$part") ;;
        all) parts+=(core swift app release-app scripts) ;;
        *) die "unknown part: $part" ;;
    esac
done

work=${ZHIYI_CI_WORK:-$root/build-mac/ci}
case $work in /*) ;; *) work="$PWD/$work" ;; esac
jobs=${ZHIYI_JOBS:-$(sysctl -n hw.ncpu)}
mkdir -p "$work/home"
tmp=$(mktemp -d "${ZHIYI_CI_TMP_ROOT:-/private/tmp}/zy-ci.XXXXXX")
trap 'case $tmp in */zy-ci.*) rm -rf -- "$tmp" ;; esac' EXIT
export HOME="$work/home" ZHIYI_HOME="$work/home" TMPDIR="$tmp" PYTHONDONTWRITEBYTECODE=1

part_core() {
    local build="$work/cmake"
    step "ONNX Runtime (pinned)"
    "$here/fetch_inputs.sh" --only onnxruntime "$work/cache"
    step "CMake build with tests"
    cmake -S "$root" -B "$build" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER=/usr/bin/cc -DCMAKE_CXX_COMPILER=/usr/bin/c++ \
        -DCMAKE_OSX_SYSROOT=macosx -DCMAKE_OSX_ARCHITECTURES=arm64 -DCXXIME_BUILD_TESTS=ON \
        -DZHIYI_LAYA=ON "-DLAYA_ORT_DIR=$work/cache/onnxruntime" \
        -DZHIYI_TRANSLATION=ON -DZHIYI_VOICE=ON
    cmake --build "$build" -j "$jobs"
    step "ctest"
    ctest --test-dir "$build" --output-on-failure -j "${ZHIYI_CTEST_JOBS:-1}"
    step "voice key checklist"
    "$root/mac/ime/Tests/voice/build_and_check.sh" "$build" "$work/voice-typing"
    step "bridge header"
    "$root/mac/bridge/check_header.sh"
}

part_swift() {
    step "adapter tests"
    "$root/mac/ime/Tests/build_and_test.sh" "$work/ime-tests"
    step "scenario tests"
    "$root/mac/ime/Tests/Scenario/build_and_test.sh" "$work/ime-scenario-tests"
    step "candidate window layout tests"
    "$root/mac/candidate/build_and_test.sh" "$work/candidate"
    step "candidate window snapshot tests"
    "$root/mac/candidate/Snapshot/build_and_test.sh" "$work/candidate-snapshot"
    step "settings tests"
    ZHIYI_TEST_TIMEOUT="${ZHIYI_TEST_TIMEOUT:-900}" \
        "$root/mac/settings/build_settings.sh" --no-selftest "$work/settings"
}

# app_and_package CHANNEL FOLDER: the app of that channel of product.env under FOLDER, its key
# checklists and its package. The CMake build folder is shared: the C++ is the same for both.
app_and_package() {
    local channel=$1 folder=$2 name
    name=$(ZHIYI_CHANNEL="$channel" "$root/mac/package/product_env.sh" get PRODUCT_NAME)
    step "the $channel app without the optional parts"
    # The stage and build folders are fixed: inside the repository they must be under build-mac/.
    # The Traditional data is built when $work/cache/tables has its sources (part_release_app).
    # Without llama-server: a test build, which the release channel makes only when asked for.
    ZHIYI_TEST_BUILD=1 ZHIYI_CHANNEL="$channel" ZHIYI_APP_DIR="$folder/stage" ZHIYI_BUILD_DIR="$work/app/build" \
        ZHIYI_TABLE_SOURCES="$work/cache/tables" "$root/mac/package/build_app.sh"
    step "key checklists ($channel)"
    # A shell that cannot parse check.sh can end with status 0 without running a case, so the run
    # must also say how many cases matched.
    mkdir -p "$folder"
    "$root/mac/ime/Tests/headless/check.sh" "$folder/stage/$name.app" 2>&1 | tee "$folder/key-checklists.log"
    grep -Eq '^check\.sh: [0-9]+ base key cases match$' "$folder/key-checklists.log" ||
        die "the key checklists did not report their cases (check.sh did not run to the end)"
    step "package ($channel)"
    ZHIYI_CHANNEL="$channel" "$root/mac/package/make_pkg.sh" --app "$folder/stage/$name.app" --out-dir "$folder/pkg"
}

part_app() { app_and_package "$("$root/mac/package/product_env.sh" channel)" "$work"; }

part_release_app() {
    local out="$work/release-identity" name id app version data
    step "the sources of the Traditional shape tables (pinned)"
    "$here/fetch_inputs.sh" --only hant "$work/cache"
    app_and_package release "$out"
    step "the release identity is in the app and in the package"
    release_value() { ZHIYI_CHANNEL=release "$root/mac/package/product_env.sh" get "$1"; }
    name=$(release_value PRODUCT_NAME)
    id=$(release_value BUNDLE_ID)
    app="$out/stage/$name.app"
    [ "$id" != "$(ZHIYI_CHANNEL=dev "$root/mac/package/product_env.sh" get BUNDLE_ID)" ] ||
        die "the release has the developer build's identifier"
    plist() { plutil -extract "$2" raw -o - "$1/Contents/Info.plist"; }
    [ "$(plist "$app" CFBundleIdentifier)" = "$id" ] || die "the app is not $id"
    [ "$(plist "$app" ZhiyiControlChannel)" = release ] || die "the app's channel is not release"
    [ "$(plist "$app/Contents/Helpers/ZhiyiSettings.app" CFBundleIdentifier)" = "$id.settings" ] ||
        die "the settings program is not $id.settings"
    [ "$(plist "$app/Contents/Helpers/ZhiyiSettings.app" ZhiyiUpdateBaseURL)" = "$(release_value UPDATE_BASE_URL)" ] ||
        die "the settings program has another update address"
    [ "$(plist "$app/Contents/Helpers/ZhiyiSettings.app" ZhiyiUpdatePublicKey)" = "$(release_value UPDATE_PUBLIC_KEY)" ] ||
        die "the settings program has another update key"
    data="$app/Contents/Resources/$(release_value DATA_SUBDIR)"
    for file in pinyin-hant.dict.bin tables/array30.dict.bin jyutping.dict.bin zhuyin-tones.bin opencc/TWVariants.txt; do
        [ -s "$data/$file" ] || die "the release app lacks the Traditional data's $file"
    done
    [ "$(plist "$app" ZhiyiTestBuild)" = true ] || die "the app without llama-server is not marked as a test build"
    version=$(plist "$app" CFBundleShortVersionString)
    [ ! -e "$out/pkg/$name-v$version.pkg" ] || die "the package of a test build has the name of a release"
    rm -rf -- "${out:?}/expanded"
    pkgutil --expand "$out/pkg/$name-v$version-test.pkg" "$out/expanded"
    grep -q -F "id=\"$(release_value PKG_IDENTIFIER)\"" "$out/expanded/Distribution" ||
        die "the package has another identifier"
    grep -q -F "$(release_value SOURCE_URL)" "$out/expanded/Resources/en.lproj/conclusion.html" ||
        die "the installer's last page does not name the source"
    echo "release identity: $name ($id), version $version"
}

part_scripts() {
    step "headless runner self-test"
    "$root/mac/ime/Tests/headless/check_selftest.sh"
    step "zhiyi-try self-test"
    "$root/mac/tools/zhiyi-try-selftest.sh"
    step "livekeys self-test"
    "$root/mac/tools/livekeys/selftest.sh"
    step "llama-server build script"
    "$root/scripts/llama_server_pos/test_build_macos.sh"
    step "release scripts"
    "$here/test_release.sh"
    step "packaging scripts"
    "$root/mac/package/check_scripts.sh"
}

for part in "${parts[@]}"; do "part_${part//-/_}"; done
echo
echo "ci_tests: ${parts[*]} passed"
