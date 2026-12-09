#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Builds the candidate window snapshot harness and its tests and runs them. Needs only `xcrun` and
# the macOS SDK. No window is shown and no application is started: the view is drawn into a bitmap.
#
#   mac/candidate/Snapshot/build_and_test.sh [build-dir] [extra args of the runner]
#     --png-dir DIR     also write every scene as PNG
#     --update-golden   rewrite the golden hashes of this platform (golden/hashes.txt)
#     --hashes          print "scene hash" for every golden scene and exit (determinism checks)
#     --fonts-only      only the font name, font cache and row height tests (fast)
# Environment: SNAPSHOT_SWIFT_FLAGS replaces the default "-O" (for example "-O -sanitize=thread").
#
# build-dir defaults to build-mac/candidate-snapshot under the repository root (git-ignored).
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../../.." && pwd)"
out="$root/build-mac/candidate-snapshot"
if [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; then out="$1"; shift; fi
mkdir -p "$out"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags="-sdk $sdk -swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors"

# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $flags ${SNAPSHOT_SWIFT_FLAGS:--O} -o "$out/candidate-snapshot-tests" \
    "$here"/../Sources/Layout/*.swift "$here"/../Sources/AppKit/*.swift \
    "$here"/../Tests/TestKit.swift "$here"/Sources/*.swift

"$out/candidate-snapshot-tests" "$root" "$@"
