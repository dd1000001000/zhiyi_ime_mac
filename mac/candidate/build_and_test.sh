#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the candidate window sources and the tests with the Xcode toolchain and runs the tests.
# Needs only `xcrun` and the macOS SDK: no Xcode project, no XCTest.
#
#   mac/candidate/build_and_test.sh [build-dir]
#
# build-dir defaults to build-mac/candidate under the repository root (git-ignored).
# Tests in test/mac/candidate/*.swift (git-ignored, local) are compiled in when they exist.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="${1:-$root/build-mac/candidate}"
mkdir -p "$out"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
common="-sdk $sdk -swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors"

extra_tests=""
extra_flags=""
if [ -d "$root/test/mac/candidate" ]; then
    extra_tests="$(ls "$root"/test/mac/candidate/*.swift 2>/dev/null || true)"
    if [ -n "$extra_tests" ]; then extra_flags="-D HAS_LOCAL_TESTS"; fi
fi

# 1. The AppKit part must compile (nobody runs it here).
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common -typecheck \
    "$here"/Sources/Layout/*.swift "$here"/Sources/AppKit/*.swift

# 2. The layout and its tests: no AppKit.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common $extra_flags -Onone -o "$out/candidate-tests" \
    "$here"/Sources/Layout/*.swift "$here"/Tests/*.swift $extra_tests

"$out/candidate-tests" "$root"
