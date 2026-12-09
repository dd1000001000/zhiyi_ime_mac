#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Type-checks the contract of the macOS shell in Swift 6 with warnings as errors, and checks that
# ZhiyiBridge.h imports from Objective-C and from Swift:
#   mac/ime/check_contract.sh
# Needs only `xcrun` and the macOS SDK. Nothing is built into the repository.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
common="-sdk $sdk -swift-version 6 -target arm64-apple-macos14.0 -warnings-as-errors"

# 1. Adapter/ is pure Swift: it needs the layout types of mac/candidate and nothing else.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common -typecheck \
    "$here"/Adapter/*.swift "$root"/mac/candidate/Sources/Layout/*.swift

# 2. The header.
"$root/mac/bridge/check_header.sh"

# 3. The reference conversion ZYBSession -> BridgeSession compiles against the header.
# shellcheck disable=SC2086
xcrun --sdk macosx swiftc $common -typecheck -I "$root/mac/bridge" \
    "$here"/Adapter/*.swift "$root"/mac/candidate/Sources/Layout/*.swift \
    "$here"/App/BridgeBackedSession.swift

# 4. Adapter/ must not import the platform frameworks or the bridge.
if grep -n '^import \(AppKit\|Cocoa\|InputMethodKit\|Carbon\|ZhiyiBridge\|SwiftUI\)' \
        "$here"/Adapter/*.swift; then
    echo "check_contract: Adapter/ imports a platform framework or the bridge" >&2
    exit 1
fi
echo "contract ok"
