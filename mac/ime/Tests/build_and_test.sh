#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Type-checks and runs the fake-client tests of the macOS input method adapter with the Xcode
# toolchain. Needs only `xcrun` and the macOS SDK: no Xcode project, no XCTest, no AppKit, no
# bridge, no library. Nothing is installed or run as an input method.
#
#   mac/ime/Tests/build_and_test.sh [--typecheck-only] [build-dir] [-- test arguments]
#
# build-dir defaults to build-mac/ime-tests under the repository root (git-ignored). Test
# arguments are passed to the test program (--filter text, --list, --seed N, --fuzz-seeds N,
# --fuzz-steps N). Tests in test/mac/ime/*.swift (git-ignored, local) are compiled in when they
# exist; they must define `registerLocalImeTests()`.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"

typecheck_only=0
if [ "${1:-}" = "--typecheck-only" ]; then
    typecheck_only=1
    shift
fi
out="$root/build-mac/ime-tests"
if [ $# -gt 0 ] && [ "$1" != "--" ]; then
    out="$1"
    shift
fi
if [ "${1:-}" = "--" ]; then shift; fi
mkdir -p "$out"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
# Swift 6 language mode, warnings are errors, deployment target 14.0 like the app.
common="-sdk $sdk -swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors"

extra_tests=""
extra_flags=""
if [ -d "$root/test/mac/ime" ]; then
    extra_tests="$(ls "$root"/test/mac/ime/*.swift 2>/dev/null || true)"
    if [ -n "$extra_tests" ]; then extra_flags="-D HAS_LOCAL_TESTS"; fi
fi

# The sources under test: the adapter (pure Swift) and the layout types it uses
# (CandidatePageInput, PreeditInput, CandidatePageDirection), and the App's settings parser
# (Settings.swift: the runtime JSON -> AdapterSettings, CandidateStyle) with the log it uses. They
# import Foundation and os only (no AppKit, no bridge). And the App's plugin confirmation window
# (PluginConfirmation.swift: AppKit; the tests put no window on screen).
adapter="$root/mac/ime/Adapter"
layout="$root/mac/candidate/Sources/Layout"
app_settings="$root/mac/ime/App/Settings.swift"
app_log="$root/mac/ime/App/Log.swift"
app_confirm="$root/mac/ime/App/PluginConfirmation.swift"

# 1. Everything must type-check against the contract.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common $extra_flags -typecheck \
    "$adapter"/*.swift "$layout"/*.swift "$app_settings" "$app_log" "$app_confirm" "$here"/*.swift "$here"/Fakes/*.swift $extra_tests

if [ "$typecheck_only" -eq 1 ]; then
    echo "typecheck ok"
    exit 0
fi

# 2. Build one command line executable and run it. The ZHIYI_HOME, HOME and TMPDIR of the run are
# a temporary directory: these tests touch no file, but nothing of the user's is in reach either.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common $extra_flags -Onone -o "$out/ime-adapter-tests" \
    "$adapter"/*.swift "$layout"/*.swift "$app_settings" "$app_log" "$app_confirm" "$here"/*.swift "$here"/Fakes/*.swift $extra_tests

scratch="$(mktemp -d "${TMPDIR:-/tmp}/zhiyi-ime-tests.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
ZHIYI_HOME="$scratch" HOME="$scratch" TMPDIR="$scratch" "$out/ime-adapter-tests" "$root" "$@"
