#!/bin/bash
# Zhiyi IME: builds llama-server with our patch (apply_patch.py) for Apple silicon: one arm64 file for macOS 14.0 and later, Metal with its shader library inside, linked statically
# so that it needs only the system's libraries and frameworks; no curl, no OpenSSL, no web UI.
# Nothing is downloaded: the options that would fetch something are off and CMake and the compiler
# run in a sandbox without a network, so an attempt fails the build.
#
#     build_macos.sh <llama.cpp folder> [<output file>]
#
# <llama.cpp folder>: b11480, patched. The result is <build folder>/bin/llama-server, stripped,
# ad-hoc signed and checked; with <output file> it is also copied there.
#
# Needs Xcode (clang, the macOS SDK) and CMake. Environment: CMAKE (the cmake to use), BUILD_DIR
# (default <llama.cpp folder>/build-zhiyi-macos), JOBS, DEVELOPER_DIR.
set -euo pipefail

MIN_MACOS=14.0

if [ $# -lt 1 ] || [ $# -gt 2 ]; then
    echo "usage: build_macos.sh <llama.cpp folder> [<output file>]" >&2
    exit 1
fi
HERE="$(cd "$(dirname "$0")" && pwd -P)"
ROOT="$(cd "$1" && pwd -P)"
OUTPUT="${2:-}"
for file in server-pos.cpp server-score.cpp server-parent.h; do
    if [ ! -f "$ROOT/tools/server/$file" ]; then
        echo "build_macos.sh: $ROOT has no tools/server/$file; run apply_patch.py on a clean b11480 first" >&2
        exit 1
    fi
done
# A source patched before 1.9.5 has the files above, but its server does not load the 1.7B model.
if ! grep -q 'output_b .*// Zhiyi' "$ROOT/src/models/qwen3.cpp" 2>/dev/null; then
    echo "build_macos.sh: $ROOT/src/models/qwen3.cpp does not read output.bias; run apply_patch.py on a clean b11480 first" >&2
    exit 1
fi

CMAKE="${CMAKE:-$(command -v cmake || true)}"
if [ -z "$CMAKE" ]; then
    echo "build_macos.sh: cmake not found (set CMAKE)" >&2
    exit 1
fi
CC_PATH="$(xcrun --sdk macosx --find clang)"
CXX_PATH="$(xcrun --sdk macosx --find clang++)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

BUILD_DIR="${BUILD_DIR:-$ROOT/build-zhiyi-macos}"
mkdir -p "$BUILD_DIR/home"
BUILD_DIR="$(cd "$BUILD_DIR" && pwd -P)"

# A clean environment: no compiler or linker flags of the shell (Homebrew's llvm, say), no proxy,
# no git history of a folder above (GIT_DIR). ZERO_AR_DATE: no times in the static libraries.
CLEAN_ENV=(/usr/bin/env -i
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    HOME="$BUILD_DIR/home"
    TMPDIR="${TMPDIR:-/tmp}"
    LC_ALL=C
    GIT_DIR=/dev/null
    ZERO_AR_DATE=1)
if [ -n "${DEVELOPER_DIR:-}" ]; then
    CLEAN_ENV+=(DEVELOPER_DIR="$DEVELOPER_DIR")
fi
NO_NETWORK=(/usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network*)')

"${CLEAN_ENV[@]}" "${NO_NETWORK[@]}" "$CMAKE" -S "$ROOT" -B "$BUILD_DIR" -G "Unix Makefiles" \
    -DCMAKE_MAKE_PROGRAM=/usr/bin/make \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$CC_PATH" \
    -DCMAKE_CXX_COMPILER="$CXX_PATH" \
    -DCMAKE_ASM_COMPILER="$CC_PATH" \
    -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
    -DCMAKE_PROJECT_INCLUDE="$HERE/macos_prefix_map.cmake" \
    -DCMAKE_SKIP_RPATH=ON \
    -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local;/opt/local" \
    -DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF \
    -DFETCHCONTENT_FULLY_DISCONNECTED=ON \
    -DBUILD_SHARED_LIBS=OFF \
    -DGGML_NATIVE=OFF \
    -DGGML_CCACHE=OFF \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_ACCELERATE=ON \
    -DGGML_BLAS=ON \
    -DGGML_BLAS_VENDOR=Apple \
    -DGGML_OPENMP=OFF \
    -DGGML_OPENMP_FETCH=OFF \
    -DGGML_CPU_KLEIDIAI=OFF \
    -DLLAMA_OPENSSL=OFF \
    -DLLAMA_BUILD_BORINGSSL=OFF \
    -DLLAMA_BUILD_LIBRESSL=OFF \
    -DLLAMA_LLGUIDANCE=OFF \
    -DLLAMA_BUILD_UI=OFF \
    -DLLAMA_USE_PREBUILT_UI=OFF \
    -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF \
    -DLLAMA_BUILD_APP=OFF \
    -DLLAMA_BUILD_NUMBER=11480 \
    -DLLAMA_BUILD_COMMIT=zhiyi

"${CLEAN_ENV[@]}" "${NO_NETWORK[@]}" "$CMAKE" --build "$BUILD_DIR" --target llama-server --parallel "$JOBS"

BIN="$BUILD_DIR/bin/llama-server"
# Debug entries name the object files of this build; the signature has to be made again after.
strip -S -x "$BIN"
codesign --force --sign - --identifier llama-server --timestamp=none "$BIN"

# Checks: what the input method ships must run on any Apple silicon Mac with macOS 14.
fail() {
    echo "build_macos.sh: $1" >&2
    exit 1
}
[ "$(lipo -archs "$BIN")" = arm64 ] || fail "not an arm64 binary"
[ "$(vtool -show-build "$BIN" | awk '$1 == "minos" {print $2}')" = "$MIN_MACOS" ] || fail "minos is not $MIN_MACOS"
FOREIGN="$(otool -L "$BIN" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/usr/lib/|/System/Library/)' || true)"
[ -z "$FOREIGN" ] || fail "libraries outside the system: $FOREIGN"
[ "$(otool -l "$BIN" | grep -c LC_RPATH || true)" = 0 ] || fail "has an rpath"
for path in "$ROOT" "$BUILD_DIR"; do
    [ "$(grep -c -a -F "$path" "$BIN" || true)" = 0 ] || fail "the binary names the build folder $path"
done
codesign --verify --strict "$BIN" || fail "the signature does not verify"

if [ -n "$OUTPUT" ]; then
    mkdir -p "$(dirname "$OUTPUT")"
    # A new file, not an overwrite: macOS keeps the old signature of a file written in place.
    rm -f "$OUTPUT"
    cp "$BIN" "$OUTPUT"
    echo "built $OUTPUT"
else
    echo "built $BIN"
fi
shasum -a 256 "${OUTPUT:-$BIN}"
