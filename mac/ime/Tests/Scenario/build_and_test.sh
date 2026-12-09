#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the adapter sources (mac/ime/Adapter) with the fakes and the scenario tests into one command
# line program and runs it. No AppKit, no InputMethodKit, no bridge, no engine: only the adapter,
# the layout types of mac/candidate and `xcrun`. No Xcode project, no XCTest.
#
#   mac/ime/Tests/Scenario/build_and_test.sh [build-dir] [--filter text] [--list]
#
# build-dir defaults to build-mac/ime-scenario-tests under the repository root (git-ignored). `--filter`
# runs the tests whose name contains the text; `--list` prints the names. The exit status is 1 when
# a test fails.
# Tests in test/mac/ime/scenario/*.swift (git-ignored, local) are compiled in when they exist; they define
# `registerLocalTests()`.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../../.." && pwd)"

out="$root/build-mac/ime-scenario-tests"
if [ $# -gt 0 ]; then
    case "$1" in
        --*) ;;
        *) out="$1"; shift ;;
    esac
fi
mkdir -p "$out"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
common="-sdk $sdk -swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors"

extra_tests=""
extra_flags=""
if [ -d "$root/test/mac/ime/scenario" ]; then
    extra_tests="$(ls "$root"/test/mac/ime/scenario/*.swift 2>/dev/null || true)"
    if [ -n "$extra_tests" ]; then extra_flags="-D HAS_LOCAL_TESTS"; fi
fi

# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common $extra_flags -Onone -module-name ZhiyiIMETests \
    -o "$out/ime-tests" \
    "$here"/../../Adapter/*.swift "$root"/mac/candidate/Sources/Layout/*.swift \
    "$here"/*.swift $extra_tests

# The tests make their own fakes and touch no file; ZHIYI_HOME, HOME and TMPDIR are still pointed
# at the build directory so that nothing of the real user data can be reached by mistake.
home="$out/home"
mkdir -p "$home" "$out/tmp"
ZHIYI_HOME="$home" HOME="$home" TMPDIR="$out/tmp" "$out/ime-tests" "$root" "$@"
