#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the voice bar and its tests with the Xcode toolchain and runs them. Needs only `xcrun` and
# the macOS SDK. No window is ordered on the screen and no microphone is touched.
#
#   mac/voice/overlay/build_and_test.sh [build-dir] [arguments of the runner]
#     --png-dir DIR     also write every scene as PNG
#     --update-golden   rewrite the golden hashes of this platform (golden/hashes.txt)
# Environment: OVERLAY_SWIFT_FLAGS replaces the default "-O" (for example "-O -sanitize=thread").
#
# build-dir defaults to build-mac/voice-overlay under the repository root (git-ignored); the
# compilers' module cache and temporary files go there too.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
out="$root/build-mac/voice-overlay"
if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then out="$1"; shift; fi
mkdir -p "$out/tmp" "$out/modules"
out="$(cd "$out" && pwd)"
export TMPDIR="$out/tmp"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
target=arm64-apple-macosx14.0
c_flags="-isysroot $sdk -target $target -Wall -Wextra -Werror -I $here/include -I $here/Tests/include"

# 1. The header is plain C, and the C++ side of the tests.
# shellcheck disable=SC2086
xcrun --sdk macosx clang $c_flags -std=c11 -fsyntax-only "$here/Tests/header_check.c"
# shellcheck disable=SC2086
xcrun --sdk macosx clang++ $c_flags -std=c++17 -c "$here/Tests/overlay_check.cc" -o "$out/overlay_check.o"

# 2. The sources and the tests, then run (the argument is the repository root: tests read
#    server/src/voice_{ui.h,bar_text.cc} and data/themes.json).
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc -sdk "$sdk" -swift-version 6 -target "$target" -warnings-as-errors \
    ${OVERLAY_SWIFT_FLAGS:--O} -module-cache-path "$out/modules" -module-name VoiceOverlayTests \
    -I "$here/include" -I "$here/Tests/include" \
    "$here"/Sources/*.swift "$here"/Tests/*.swift "$out/overlay_check.o" -Xlinker -lc++ \
    -o "$out/voice-overlay-tests"

"$out/voice-overlay-tests" "$root" "$@"
