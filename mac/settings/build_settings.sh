#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the settings program ZhiyiSettings (the app's executable, staged as a bundle) and its
# tests with the Xcode toolchain, runs the tests, runs the app once with --selftest and runs the
# alert tests (Tests/alerts/). Needs only
# `xcrun` and the macOS SDK: no Xcode project, no XCTest, no SwiftPM. Nothing is installed, no
# file outside the build directory is written.
#
#   mac/settings/build_settings.sh [options] [build-dir]
#
#   build-dir          default: a new directory under $TMPDIR (printed). Kept after the run.
#   --repeat N         run the tests N times (default 1)
#   --tsan             build the tests with ThreadSanitizer
#   --filter TEXT      only the tests whose name contains TEXT
#   --no-selftest      do not launch the app nor run the alert tests (both need a window server: a
#                      logged-in session)
#   --no-app           do not build the app bundle (the tests still build and run)
#   --typecheck-only   type-check the sources and stop
#   --no-interop       do not build the C++ interop server, the phrase, pack, switch key,
#                      punctuation and input oracles, zhiyi-table and the stand-ins of the trial runs
#                      (their tests are then skipped)
#
# ZHIYI_PACK_DOWNLOADS=<folder> in the environment also verifies and imports the published language
# packs and models found there (Tests/PackOracleTests.swift).
#
# Build-only mode (mac/package/build_app.sh uses it, so that the release command line of the settings
# program is written in this file only):
#
#   mac/settings/build_settings.sh --build-only EXE [--target TRIPLE] [--sdk PATH]
#                                  [--module-cache DIR] [--no-werror] [--print-command]
#
#   --build-only EXE   compile the app's executable for release (Core/ + App/, Swift 6, -O,
#                      -parse-as-library, warnings as errors, SwiftUI + AppKit) to EXE, and stop: no
#                      bundle, no strings, no tests, no selftest, no build directory. Its folder must
#                      exist. swiftc's temporary files go to TMPDIR as the caller set it.
#   --target TRIPLE    default arm64-apple-macosx<MIN_MACOS of product.env>
#   --sdk PATH         default: xcrun --sdk macosx --show-sdk-path
#   --module-cache DIR the Swift module cache (-module-cache-path); default: swiftc's own
#   --no-werror        without -warnings-as-errors
#   --print-command    print the command --build-only would run, one word per line, and stop
#                      (build_app.sh puts it into the stamp of its cache: the flags and the SDK)
#
# The tests are plain Swift: Core/, Tests/ and App/Bindings.swift (SwiftUI's Binding, no view).
# The app is Core/ + App/. The alert tests are Core/, App/ (without the app's entry and the selftest)
# and Tests/alerts/.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"

repeat=1
tsan=0
filter=""
selftest=1
build_app=1
typecheck_only=0
interop=1
out=""
build_only=""
target=""
sdk=""
module_cache=""
werror="-warnings-as-errors"
print_command=0
while [ $# -gt 0 ]; do
    case "$1" in
        --repeat) repeat="$2"; shift 2 ;;
        --tsan) tsan=1; shift ;;
        --filter) filter="$2"; shift 2 ;;
        --no-selftest) selftest=0; shift ;;
        --no-app) build_app=0; selftest=0; shift ;;
        --typecheck-only) typecheck_only=1; shift ;;
        --no-interop) interop=0; shift ;;
        --build-only) build_only="${2:?--build-only needs the path of the executable}"; shift 2 ;;
        --target) target="${2:?--target needs a triple}"; shift 2 ;;
        --sdk) sdk="${2:?--sdk needs a path}"; shift 2 ;;
        --module-cache) module_cache="${2:?--module-cache needs a folder}"; shift 2 ;;
        --no-werror) werror=""; shift ;;
        --print-command) print_command=1; shift ;;
        -*) echo "build_settings.sh: unknown option $1" >&2; exit 2 ;;
        *) out="$1"; shift ;;
    esac
done
case "$repeat" in ''|*[!0-9]*) echo "build_settings.sh: --repeat needs a number" >&2; exit 2 ;; esac
if [ -z "$build_only" ]; then
    for option in "$target" "$sdk" "$module_cache"; do
        if [ -n "$option" ]; then
            echo "build_settings.sh: --target, --sdk and --module-cache go with --build-only" >&2
            exit 2
        fi
    done
    if [ "$print_command" -eq 1 ] || [ -z "$werror" ]; then
        echo "build_settings.sh: --no-werror and --print-command go with --build-only" >&2
        exit 2
    fi
fi

# The build-only mode: the release executable and nothing else.
if [ -n "$build_only" ]; then
    case "$build_only" in /*) ;; *) build_only="$PWD/$build_only" ;; esac
    [ -n "$sdk" ] || sdk="$(xcrun --sdk macosx --show-sdk-path)"
    if [ -z "$target" ]; then
        target="arm64-apple-macosx$(sh "$root/mac/package/product_env.sh" get MIN_MACOS)"
    fi
    set -- xcrun --sdk macosx swiftc -sdk "$sdk" -swift-version 6 -target "$target"
    [ -z "$werror" ] || set -- "$@" "$werror"
    set -- "$@" -O -parse-as-library -module-name ZhiyiSettings
    [ -z "$module_cache" ] || set -- "$@" -module-cache-path "$module_cache"
    for file in "$here"/Sources/Core/*.swift "$here"/Sources/App/*.swift; do
        [ -f "$file" ] || { echo "build_settings.sh: no sources under $here/Sources" >&2; exit 1; }
        set -- "$@" "$file"
    done
    set -- "$@" -framework SwiftUI -framework AppKit -o "$build_only"
    if [ "$print_command" -eq 1 ]; then
        printf '%s\n' "$@"
        exit 0
    fi
    [ -d "$(dirname "$build_only")" ] || { echo "build_settings.sh: no folder for $build_only" >&2; exit 1; }
    exec "$@"
fi

# Where the releases are and the key of their manifest, when product.env says (README.md "Updates"):
# what packaging would refuse is refused here too (product_env.sh check), before anything is built.
update_url=""
update_key=""
if [ "$build_app" -eq 1 ] && [ "$typecheck_only" -eq 0 ]; then
    update_url="$(sh "$root/mac/package/product_env.sh" get UPDATE_BASE_URL 2>/dev/null || true)"
    update_key="$(sh "$root/mac/package/product_env.sh" get UPDATE_PUBLIC_KEY 2>/dev/null || true)"
    sh "$root/mac/package/product_env.sh" check UPDATE_BASE_URL "$update_url" || exit 1
    sh "$root/mac/package/product_env.sh" check UPDATE_PUBLIC_KEY "$update_key" || exit 1
fi

if [ -z "$out" ]; then
    out="$(mktemp -d "${TMPDIR:-/tmp}/zhiyi-settings.XXXXXX")"
fi
mkdir -p "$out"
out="$(cd "$out" && pwd)"
echo "build directory: $out"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
min_macos="$(sh "$root/mac/package/product_env.sh" get MIN_MACOS)"
common="-sdk $sdk -swift-version 6 -target arm64-apple-macosx$min_macos -warnings-as-errors"
core="$here/Sources/Core/*.swift"
app="$here/Sources/App/*.swift"

# 1. The strings as the app bundle has them: the Windows files of data/ and the overlays together,
# with the punctuation table of data/ (the defaults of the Custom punctuation table) and the Zhuyin
# layouts.
ui="$out/ui"
rm -rf "$ui"
mkdir -p "$ui"
cp "$root"/data/ui.*.json "$ui/"
cp "$here"/Resources/ui.mac.*.json "$ui/"
cp "$root"/data/punctuation.json "$ui/"
# And the Zhuyin layouts, for the Zhuyin panel's keyboard where no input method is around the app.
cp "$root"/data/zhuyin_layouts.json "$ui/"

# 2. Everything must type-check: the app (SwiftUI) as well as the core.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common -typecheck -parse-as-library $core $app
echo "type-check: ok"
[ "$typecheck_only" -eq 0 ] || exit 0

# 3. The app's executable, staged as a bundle (Info.plist from product.env, strings in Resources/ui).
bundle="$out/ZhiyiSettings.app"
if [ "$build_app" -eq 1 ]; then
    rm -rf "$bundle"
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    product="$(sh "$root/mac/package/product_env.sh" get PRODUCT_NAME)"
    bundle_id="$(sh "$root/mac/package/product_env.sh" get BUNDLE_ID).settings"
    version="$(tr -d ' \n' < "$root/VERSION")"
    channel="$(sh "$root/mac/package/product_env.sh" channel)"
    # The rule of control_socket_path (ipc/src/control_socket_posix.cc; ControlSocketPath here):
    # product_env.sh also takes upper case and '_', which would give an app without a socket.
    if ! printf '%s\n' "$channel" | grep -Eqx '[a-z0-9-]{1,32}'; then
        echo "build_settings.sh: the channel '$channel' is not a control socket channel ([a-z0-9-]{1,32})" >&2
        exit 1
    fi
    sed -e "s|@EXECUTABLE@|ZhiyiSettings|" -e "s|@BUNDLE_ID@|$bundle_id|" \
        -e "s|@NAME@|${product}Settings|" -e "s|@VERSION@|$version|" -e "s|@MIN_MACOS@|$min_macos|" \
        -e "s|@CHANNEL@|$channel|" "$here/Info.plist.template" > "$bundle/Contents/Info.plist"
    if grep -q '@[A-Z_]*@' "$bundle/Contents/Info.plist"; then
        echo "build_settings.sh: a placeholder of Info.plist.template was not filled" >&2
        exit 1
    fi
    # Checked above. Empty (as in the template): the app asks for no update.
    if [ -n "$update_url" ]; then
        plutil -replace ZhiyiUpdateBaseURL -string "$update_url" "$bundle/Contents/Info.plist"
    fi
    if [ -n "$update_key" ]; then
        plutil -replace ZhiyiUpdatePublicKey -string "$update_key" "$bundle/Contents/Info.plist"
    fi
    cp -R "$ui" "$bundle/Contents/Resources/ui"
    # shellcheck disable=SC2086
    xcrun --sdk macosx swiftc $common -parse-as-library -Onone -o "$bundle/Contents/MacOS/ZhiyiSettings" \
        $core $app -framework SwiftUI -framework AppKit
    plutil -lint "$bundle/Contents/Info.plist" >/dev/null
    # The key the app reads its channel from (ControlChannelConfig.infoKey) must carry the channel.
    written="$(plutil -extract ZhiyiControlChannel raw -o - "$bundle/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$written" != "$channel" ]; then
        echo "build_settings.sh: Info.plist ZhiyiControlChannel is '$written', not the channel '$channel'" >&2
        exit 1
    fi
    echo "app: $bundle"
fi

# 4. The tests (no view: of App/ only the bindings, which need SwiftUI's Binding type).
sanitizer=""
[ "$tsan" -eq 0 ] || sanitizer="-sanitize=thread"
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common $sanitizer -D ZHIYI_PACK_TEST_TRUST -Onone -o "$out/settings-tests" $core "$here/Sources/App/Bindings.swift" \
    "$here"/Tests/*.swift -framework SwiftUI
# The engine's own lookup of installed language packs and models, as it is (Tests/PackOracleTests.swift).
# Optional, as the interop server.
pack_oracle=""
if [ "$interop" -eq 1 ]; then
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra \
        -I"$root/engine/include" -I"$root/engine/src" -I"$root/shared/include" -I"$root/platform/include" -I"$root/third_party/nlohmann" \
        "$here/Tests/interop/pack_oracle.cc" "$root/engine/src/glossary.cc" "$root/engine/src/mapped_file.cc" \
        "$root/engine/src/voice_files.cc" "$root/engine/src/machine_translation.cc" "$root/engine/src/machine_translation_posix.cc" \
        "$root/shared/src/data_path.cc" "$root/platform/macos/file.cc" "$root/platform/macos/paths.cc" \
        "$root/platform/macos/system.cc" "$root/platform/macos/unicode.cc" "$root/platform/macos/log.cc" \
        -framework CoreFoundation -o "$out/pack-oracle" > "$out/pack-oracle-build.log" 2>&1; then
        pack_oracle="$out/pack-oracle"
        echo "pack oracle: $pack_oracle"
    else
        echo "pack oracle: SKIPPED (the engine's lookup did not build; see $out/pack-oracle-build.log)"
    fi
fi
# The two oracles below compile the engine's configuration code, which needs the schemes, the skins
# (with miniz, which is C and whose export header CMake normally generates) and the platform layer.
config_oracle() {
    /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror -Wno-missing-field-initializers \
        -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES -I"$root/engine/include" -I"$root/engine/src" \
        -I"$root/shared/include" -I"$root/platform/include" -isystem "$root/third_party/nlohmann" \
        -I"$root/third_party/nlohmann" -I"$root/third_party/miniz" -I"$out/miniz" "$@" \
        "$root/engine/src/config.cc" "$root/engine/src/config_skin.cc" "$root/engine/src/context_budget.cc" \
        "$root/engine/src/input_methods.cc" "$root/engine/src/zhuyin_layout.cc" \
        "$root/shared/src/dictionary_manifest.cc" "$root/platform/macos/sha256.cc" \
        "$root/engine/src/model_provider.cc" "$root/engine/src/output_composer.cc" \
        "$root/engine/src/pinyin_scheme.cc" "$root/engine/src/punctuation.cc" \
        "$root/engine/src/scheme_package.cc" "$root/shared/src/data_path.cc" \
        "$root/shared/src/diagnostics_config.cc" "$root/shared/src/keyboard_shortcut.cc" \
        "$root/shared/src/skin_image_check.cc" "$root/shared/src/skin_package.cc" "$root/shared/src/utf8_path.cc" \
        "$root/platform/macos/file.cc" "$root/platform/macos/log.cc" "$root/platform/macos/paths.cc" \
        "$root/platform/macos/plugin.cc" "$root/platform/macos/system.cc" "$root/platform/macos/unicode.cc" \
        "$out"/miniz/*.o \
        -framework CoreFoundation
}
# The oracles below (zhiyi-table, the phrases, the switch key, punctuation and input oracles) check the Swift port
# against the C++ it ports: when their sources are in this tree and they do not build, the run FAILS
# (a skipped comparison must not pass for a good one). Only sources that are not here are a skip,
# said loudly.
oracle_failed() {
    echo "$1: FAILED to build, though its sources are here (see $2):" >&2
    tail -n 40 "$2" >&2
    echo "build_settings.sh: FAILED ($1 did not build)" >&2
    exit 1
}
oracle_absent() {
    echo "************************************************************************" >&2
    echo "** $1: SKIPPED: $2" >&2
    echo "** its comparison with the C++ does NOT run" >&2
    echo "************************************************************************" >&2
}
if [ "$interop" -eq 1 ]; then
    mkdir -p "$out/miniz"
    printf '#define MINIZ_EXPORT\n' > "$out/miniz/miniz_export.h"
    : > "$out/miniz-build.log"
    for name in miniz miniz_tdef miniz_tinfl miniz_zip; do
        # A failure shows as the oracles not linking.
        /usr/bin/cc -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES \
            -I"$out/miniz" -I"$root/third_party/miniz" -c "$root/third_party/miniz/$name.c" \
            -o "$out/miniz/$name.o" >> "$out/miniz-build.log" 2>&1 || true
    done
fi
# zhiyi-table (tools/zhiyi_table), the shape-code tables' helper the app runs from the input
# method's Contents/Helpers, for Tests/TableToolTests.swift: the engine, the shared code and the
# platform layer compiled into an archive here (the linker takes what the tool uses; a source that
# does not build alone, such as one that needs the generated version header, is left out and only
# matters when the link needs it). It is the engine without the word model (ZHIYI_LAYA off in
# engine/CMakeLists.txt): the no-op LayaRerank and the units of src/laya that need no ONNX Runtime.
# When tools/zhiyi_table is here it must build.
table_tool=""
if [ "$interop" -eq 1 ] && [ ! -f "$root/tools/zhiyi_table/table_tool.cc" ]; then
    oracle_absent "table tool" "tools/zhiyi_table is not in this tree"
elif [ "$interop" -eq 1 ]; then
    lib="$out/table-tool"
    rm -rf "$lib"
    mkdir -p "$lib/obj"
    {
        for name in $(grep -oE 'src/[a-z_0-9/]+\.(cc|cpp|mm)' "$root/engine/CMakeLists.txt" | sort -u \
            | grep -vxE 'src/(laya_rerank\.cc|laya/(reranker|reranker_compose|decoder_composer)\.cpp)'); do echo "engine/$name"; done
        for name in $(grep -oE '[a-z_]+\.cpp' "$root/cmake/ZhiyiLayaCore.cmake" | sort -u); do echo "engine/src/laya/$name"; done
        for name in $(grep -oE 'src/[a-z_0-9]+\.(cc|mm)' "$root/shared/CMakeLists.txt" | sort -u); do echo "shared/$name"; done
        for name in $(grep -oE 'macos/[a-z_0-9]+\.(cc|mm)' "$root/platform/CMakeLists.txt" | sort -u); do echo "platform/$name"; done
    } > "$lib/sources"
    ZHIYI_CXX_FLAGS="-std=c++17 -isysroot $sdk -mmacosx-version-min=$min_macos -O1 -w -ffp-contract=off -DMINIZ_NO_ZLIB_COMPATIBLE_NAMES -DZHIYI_LAYA_MARKS_ONLY -I$root/engine/include -I$root/engine/src -I$root/shared/include -I$root/shared/src -I$root/platform/include -isystem $root/third_party/nlohmann -I$root/third_party/darts-clone/include -I$root/third_party/darts-clone -I$root/third_party/miniz -I$out/miniz -I$root/third_party/sqlite3" \
        xargs -P "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)" -n 1 sh -c '
            object="$2/$(echo "$3" | tr / _).o"
            case "$3" in *.mm) objc=-fobjc-arc ;; *) objc="" ;; esac
            # shellcheck disable=SC2086
            /usr/bin/c++ $ZHIYI_CXX_FLAGS $objc -c "$1/$3" -o "$object" > "$object.log" 2>&1 || rm -f "$object"
        ' sh "$root" "$lib/obj" < "$lib/sources"
    ar rcs "$lib/libtable-engine.a" "$lib"/obj/*.o "$out"/miniz/*.o 2> /dev/null || true
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        -Wno-unused-lambda-capture -I"$root/engine/include" -I"$root/shared/include" -I"$root/shared/src" \
        -I"$root/platform/include" -isystem "$root/third_party/nlohmann" \
        "$root/tools/zhiyi_table/main.cc" "$root/tools/zhiyi_table/table_tool.cc" "$lib/libtable-engine.a" \
        -framework CoreFoundation -framework Foundation -o "$out/zhiyi-table" > "$out/table-tool-build.log" 2>&1; then
        table_tool="$out/zhiyi-table"
        echo "table tool: $table_tool"
    else
        oracle_failed "table tool" "$out/table-tool-build.log"
    fi
fi

# The C++ side of the control channel for the interop tests (Tests/interop/): the ipc sources and the
# file writer of the input method's export (platform/macos/file.cc) as they are, with /usr/bin/c++
# and the SDK of xcrun. Optional: when it does not build, the interop
# tests are skipped and the run says so.
# With zhiyi-table's archive also the input method's list tools (mac/core/list_tools.cc) as they are.
interop_server=""
if [ "$interop" -eq 1 ]; then
    tools="-DZHIYI_INTEROP_TOOLS=0"
    [ -z "$table_tool" ] || tools="-DZHIYI_INTEROP_TOOLS=1 -I$root/engine/include -I$root/engine/src -I$root/mac/core $root/mac/core/list_tools.cc $out/table-tool/libtable-engine.a -framework CoreFoundation -framework Foundation"
    # shellcheck disable=SC2086
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        -I"$root/ipc/include" -I"$root/ipc/src" -isystem "$root/third_party/nlohmann" -I"$root/shared/include" -I"$root/platform/include" \
        "$root/platform/macos/file.cc" \
        "$root/ipc/src/control_protocol.cc" "$root/ipc/src/control_socket_posix.cc" \
        "$root/ipc/src/control_server_posix.cc" "$here/Tests/interop/control_interop_server.cc" $tools \
        -o "$out/control-interop-server" > "$out/interop-build.log" 2>&1; then
        interop_server="$out/control-interop-server"
        echo "interop server: $interop_server"
    else
        echo "interop: SKIPPED (the C++ test server did not build; see $out/interop-build.log)"
    fi
else
    echo "interop: SKIPPED (--no-interop)"
fi
# The engine's phrase parser and its reader of other programs' text files as they are, for the
# differential tests of the Swift port (Tests/PhraseOracleTests.swift), linked from the archive made
# for zhiyi-table (import_text.cc and table_source.cc need much of the engine). When its sources are
# here it must build.
phrase_oracle=""
if [ "$interop" -eq 1 ] && { [ ! -f "$root/engine/src/custom_phrases.cc" ] || [ -z "$table_tool" ]; }; then
    oracle_absent "phrase oracle" "engine/src/custom_phrases.cc or tools/zhiyi_table is not in this tree"
elif [ "$interop" -eq 1 ]; then
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        -I"$root/engine/include" -I"$root/engine/src" -I"$root/shared/include" -I"$root/platform/include" \
        -I"$root/third_party/nlohmann" "$here/Tests/interop/phrase_oracle.cc" "$root/engine/src/custom_phrases.cc" "$root/engine/src/import_text.cc" \
        "$root/engine/src/table_source.cc" "$out/table-tool/libtable-engine.a" \
        -framework CoreFoundation -framework Foundation -o "$out/phrase-oracle" > "$out/oracle-build.log" 2>&1; then
        phrase_oracle="$out/phrase-oracle"
        echo "phrase oracle: $phrase_oracle"
    else
        oracle_failed "phrase oracle" "$out/oracle-build.log"
    fi
fi

# The engine's lookup of the advanced model, for Tests/UniOracleTests.swift, linked from the same
# archive. When its source is here it must build.
uni_oracle=""
if [ "$interop" -eq 1 ] && { [ ! -f "$root/engine/src/uni_model.cc" ] || [ -z "$table_tool" ]; }; then
    oracle_absent "advanced model oracle" "engine/src/uni_model.cc or tools/zhiyi_table is not in this tree"
elif [ "$interop" -eq 1 ]; then
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        -I"$root/engine/include" -I"$root/shared/include" -I"$root/platform/include" -isystem "$root/third_party/nlohmann" \
        "$here/Tests/interop/uni_oracle.cc" "$root/engine/src/laya/text_util.cpp" "$out/table-tool/libtable-engine.a" \
        -framework CoreFoundation -framework Foundation -o "$out/uni-oracle" > "$out/uni-oracle-build.log" 2>&1; then
        uni_oracle="$out/uni-oracle"
        echo "advanced model oracle: $uni_oracle"
    else
        oracle_failed "advanced model oracle" "$out/uni-oracle-build.log"
    fi
fi

# The engine's switch key rules and the Windows program's boxes as they are, for the differential
# tests of the Swift port (Tests/SwitchKeyOracleTests.swift): settings/switch_keys.cc is the
# file of the Windows release this tree is synced to. When it is here it must build.
switch_oracle=""
if [ "$interop" -eq 1 ] && [ ! -f "$root/settings/switch_keys.cc" ]; then
    oracle_absent "switch key oracle" "settings/switch_keys.cc is not in this tree"
elif [ "$interop" -eq 1 ]; then
    if config_oracle -I"$here/Tests/interop/windows_shim" -I"$root/settings" "$root/settings/switch_keys.cc" \
        "$here/Tests/interop/switch_key_oracle.cc" -o "$out/switch-key-oracle" > "$out/switch-oracle-build.log" 2>&1; then
        switch_oracle="$out/switch-key-oracle"
        echo "switch key oracle: $switch_oracle"
    else
        oracle_failed "switch key oracle" "$out/switch-oracle-build.log"
    fi
fi
# The engine's custom punctuation and the input method's settings store as they are, for
# Tests/PunctuationOracleTests.swift. When its sources are here it must build.
punctuation_oracle=""
if [ "$interop" -eq 1 ] && [ ! -f "$root/server/src/config_store.cc" ]; then
    oracle_absent "punctuation oracle" "server/src/config_store.cc is not in this tree"
elif [ "$interop" -eq 1 ]; then
    if config_oracle -I"$root/ipc/include" -I"$root/server/src" "$root/server/src/config_store.cc" \
        "$root/server/src/skin_loader.cc" "$here/Tests/interop/punctuation_oracle.cc" \
        -o "$out/punctuation-oracle" > "$out/punctuation-oracle-build.log" 2>&1; then
        punctuation_oracle="$out/punctuation-oracle"
        echo "punctuation oracle: $punctuation_oracle"
    else
        oracle_failed "punctuation oracle" "$out/punctuation-oracle-build.log"
    fi
fi
# The Windows program's Languages & input rules over the engine's configuration, for
# Tests/InputOracleTests.swift: settings/input_view_model.{h,cc}, aux_code_data.h and
# settings_view_model.h are the files of the Windows release this tree is synced to (input_oracle.cc
# has the four functions of settings_view_model.cc it calls). When they are here it must build.
input_oracle=""
if [ "$interop" -eq 1 ] && [ ! -f "$root/settings/input_view_model.cc" ]; then
    oracle_absent "input oracle" "settings/input_view_model.cc is not in this tree"
elif [ "$interop" -eq 1 ]; then
    if config_oracle -I"$root/settings" "$root/settings/input_view_model.cc" "$here/Tests/interop/input_oracle.cc" \
        -o "$out/input-oracle" > "$out/input-oracle-build.log" 2>&1; then
        input_oracle="$out/input-oracle"
        echo "input oracle: $input_oracle"
    else
        oracle_failed "input oracle" "$out/input-oracle-build.log"
    fi
fi
# Stand-ins for llama-server and zhiyi-asr-worker, for the tests of the trial runs
# (Tests/TrialTests.swift): no model and no ONNX Runtime. The worker's loop is the product's own, and
# the sound it expects is cut out of the engine's source. Optional, as the interop server.
trial_llama=""
trial_worker=""
if [ "$interop" -eq 1 ]; then
    sed -n '/std::vector<float> sound(static_cast<std::size_t>(kTimedSeconds)/,/^    }$/p' \
        "$root/engine/src/voice_recognizer.cc" > "$out/trial_sound.inc"
    if /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        "$here/Tests/interop/trial_llama_server.cc" -o "$out/trial-llama-server" > "$out/trial-build.log" 2>&1 &&
        /usr/bin/c++ -std=c++17 -isysroot "$sdk" -mmacosx-version-min="$min_macos" -O1 -Wall -Wextra -Werror \
        -I"$root/engine/include" -I"$root/mac/voice/worker" -I"$out" "$root/mac/voice/worker/worker_loop.cc" \
        "$here/Tests/interop/trial_asr_worker.cc" -o "$out/trial-asr-worker" >> "$out/trial-build.log" 2>&1; then
        trial_llama="$out/trial-llama-server"
        trial_worker="$out/trial-asr-worker"
        echo "trial stand-ins: $trial_llama $trial_worker"
    else
        echo "trial stand-ins: SKIPPED (they did not build; see $out/trial-build.log)"
    fi
fi
# A test that hangs must fail the run, not wait for ever: the tests get ZHIYI_TEST_TIMEOUT seconds.
# 900 by default: the input oracle's comparison of more than a thousand edits with the C++ alone takes
# about two and a half minutes in this -Onone build.
limit="${ZHIYI_TEST_TIMEOUT:-900}"
run_tests() {
    rm -f "$out/tests.timeout"
    if [ -n "$filter" ]; then
        ZHIYI_INTEROP_SERVER="$interop_server" ZHIYI_PHRASE_ORACLE="$phrase_oracle" ZHIYI_PACK_ORACLE="$pack_oracle" ZHIYI_SWITCH_KEY_ORACLE="$switch_oracle" ZHIYI_PUNCTUATION_ORACLE="$punctuation_oracle" ZHIYI_INPUT_ORACLE="$input_oracle" ZHIYI_UNI_ORACLE="$uni_oracle" ZHIYI_TABLE_TOOL="$table_tool" ZHIYI_TRIAL_LLAMA="$trial_llama" ZHIYI_TRIAL_WORKER="$trial_worker" "$out/settings-tests" "$root" "$ui" --filter "$filter" > "$out/tests.log" 2>&1 &
    else
        ZHIYI_INTEROP_SERVER="$interop_server" ZHIYI_PHRASE_ORACLE="$phrase_oracle" ZHIYI_PACK_ORACLE="$pack_oracle" ZHIYI_SWITCH_KEY_ORACLE="$switch_oracle" ZHIYI_PUNCTUATION_ORACLE="$punctuation_oracle" ZHIYI_INPUT_ORACLE="$input_oracle" ZHIYI_UNI_ORACLE="$uni_oracle" ZHIYI_TABLE_TOOL="$table_tool" ZHIYI_TRIAL_LLAMA="$trial_llama" ZHIYI_TRIAL_WORKER="$trial_worker" "$out/settings-tests" "$root" "$ui" > "$out/tests.log" 2>&1 &
    fi
    test_pid=$!
    ( sleep "$limit"; if kill -9 "$test_pid" 2>/dev/null; then : > "$out/tests.timeout"; fi ) >/dev/null 2>&1 &
    watchdog=$!
    status=0
    wait "$test_pid" || status=$?
    kill "$watchdog" 2>/dev/null || true
    { wait "$watchdog"; } 2>/dev/null || true
    if [ -e "$out/tests.timeout" ]; then
        echo "tests: TIMED OUT after ${limit}s (a test is stuck)" >> "$out/tests.log"
        return 1
    fi
    return "$status"
}
i=1
while [ "$i" -le "$repeat" ]; do
    if ! run_tests; then
        cat "$out/tests.log" >&2
        echo "tests: FAILED (run $i of $repeat)" >&2
        exit 1
    fi
    tail -n 1 "$out/tests.log"
    i=$((i + 1))
done
[ "$repeat" -le 1 ] || echo "tests: $repeat runs passed"

# 5. A smoke run of the app: every page is built and drawn once, in a window that is never shown.
# HOME and TMPDIR point into the build directory, so nothing of the user's is read or written.
if [ "$selftest" -eq 1 ]; then
    mkdir -p "$out/home" "$out/tmp"
    HOME="$out/home" TMPDIR="$out/tmp" "$bundle/Contents/MacOS/ZhiyiSettings" --selftest &
    pid=$!
    ( sleep 90; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    watchdog=$!
    status=0
    wait "$pid" || status=$?
    kill "$watchdog" 2>/dev/null || true
    { wait "$watchdog"; } 2>/dev/null || true
    if [ "$status" -ne 0 ]; then
        echo "selftest: the app exited with status $status" >&2
        exit 1
    fi

    # 6. The alerts of the pages, clicked in a window that is never shown (Tests/alerts/main.swift).
    set --
    for file in "$here"/Sources/Core/*.swift "$here"/Sources/App/*.swift "$here"/Tests/alerts/*.swift; do
        case "$file" in */App/SettingsApp.swift|*/App/SelfTest.swift) continue ;; esac
        set -- "$@" "$file"
    done
    # shellcheck disable=SC2086
    xcrun --sdk macosx swiftc $common -Onone -o "$out/alert-tests" "$@" -framework SwiftUI -framework AppKit
    HOME="$out/home" TMPDIR="$out/tmp" "$out/alert-tests" "$ui" > "$out/alert-tests.log" 2>&1 &
    pid=$!
    # They click through every question under three ways of closing a sheet, with real pauses: about
    # ten minutes.
    ( sleep "${ZHIYI_TEST_TIMEOUT:-1200}"; kill "$pid" 2>/dev/null ) >/dev/null 2>&1 &
    watchdog=$!
    status=0
    wait "$pid" || status=$?
    kill "$watchdog" 2>/dev/null || true
    { wait "$watchdog"; } 2>/dev/null || true
    if [ "$status" -ne 0 ]; then
        cat "$out/alert-tests.log" >&2
        echo "alert tests: FAILED (status $status)" >&2
        exit 1
    fi
    tail -n 1 "$out/alert-tests.log"
fi
echo "build_settings.sh: ok"
