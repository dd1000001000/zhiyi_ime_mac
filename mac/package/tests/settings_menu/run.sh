#!/bin/bash
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds and runs the tests of the Settings menu item and of the settings launcher
# (mac/ime/App/Menu.swift), with every file of mac/ime/App except main.swift: the code under test
# is the app's. build_app.sh runs it after the bundle is built; it can also be run alone:
#
#   mac/package/tests/settings_menu/run.sh BRIDGE_ARCHIVE OUT_DIR [--app APP] [--repeat N] [--tsan]
#
#   BRIDGE_ARCHIVE  libzhiyi-bridge-bundle.a of a build directory (build_app.sh makes it)
#   OUT_DIR         where the test executable goes (made if needed)
#   --app APP       the built input method: also check the nested app it holds and the menu made
#                   from the engine's own list (the engine starts from APP's data, user folder
#                   under $TMPDIR)
#   --repeat N      run N times (default 1); --tsan  build with ThreadSanitizer
#
# Writes only in OUT_DIR and $TMPDIR (the tests' folders, removed at the end). Launches nothing.
# The engine of the --app checks writes its user folder under $TMPDIR as well.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
[ $# -ge 2 ] || { echo "usage: run.sh BRIDGE_ARCHIVE OUT_DIR [--app APP] [--repeat N] [--tsan]" >&2; exit 2; }
archive=$1 out=$2
shift 2
app="" repeat=1 sanitizer=""
while [ $# -gt 0 ]; do
    case $1 in
        --app) app=$2; shift 2 ;;
        --repeat) repeat=$2; shift 2 ;;
        --tsan) sanitizer=-sanitize=thread; shift ;;
        *) echo "run.sh: unknown option $1" >&2; exit 2 ;;
    esac
done
[[ $repeat =~ ^[0-9]+$ ]] || { echo "run.sh: --repeat needs a number" >&2; exit 2; }
[ -f "$archive" ] || { echo "run.sh: no bridge archive at $archive" >&2; exit 2; }
mkdir -p "$out"

min_macos=$("$root/mac/package/product_env.sh" get MIN_MACOS)
sdk=$(xcrun --sdk macosx --show-sdk-path)
sources=()
for file in "$root"/mac/ime/App/*.swift; do
    [ "$(basename "$file")" = main.swift ] || sources+=("$file")
done
exe="$out/settings-menu-tests"
mkdir -p "$out/tmp"  # swiftc leaves TemporaryDirectory.* folders in TMPDIR: keep them here
# shellcheck disable=SC2086
TMPDIR="$out/tmp" xcrun --sdk macosx swiftc -swift-version 6 -warnings-as-errors -Onone $sanitizer \
    -target "arm64-apple-macos$min_macos" -sdk "$sdk" -module-cache-path "$out/ModuleCache" \
    -module-name ZhiyiIME -I "$root/mac/bridge" \
    "$root"/mac/ime/Adapter/*.swift "${sources[@]}" \
    "$root"/mac/candidate/Sources/Layout/*.swift "$root"/mac/candidate/Sources/AppKit/*.swift \
    "$here/main.swift" "$archive" -Xlinker -lc++ \
    -framework Cocoa -framework InputMethodKit -framework Carbon -framework Foundation -framework Security \
    -o "$exe"

i=1
while [ "$i" -le "$repeat" ]; do
    if [ -n "$app" ]; then
        "$exe" --app "$app" >"$out/tests.log" 2>&1 || { cat "$out/tests.log" >&2; echo "settings menu tests: FAILED (run $i)" >&2; exit 1; }
    else
        "$exe" >"$out/tests.log" 2>&1 || { cat "$out/tests.log" >&2; echo "settings menu tests: FAILED (run $i)" >&2; exit 1; }
    fi
    i=$((i + 1))
done
tail -n 1 "$out/tests.log"
echo "settings menu tests: $repeat run(s) passed"
