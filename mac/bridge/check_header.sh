#!/bin/sh
# Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
#
# Checks that ZhiyiBridge.h is pure Objective-C and importable: a trivial .m is compiled with
# warnings as errors (ARC, nullability complete), and a trivial Swift file imports the module
# through module.modulemap in Swift 6 mode. Nothing is linked or run.
#
#   mac/bridge/check_header.sh
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/zhiyi-bridge-check.XXXXXX")"
trap 'rm -rf "$work"' EXIT

sdk="$(xcrun --sdk macosx --show-sdk-path)"
target="arm64-apple-macos14.0"

cat >"$work/check.m" <<'M'
#import "ZhiyiBridge.h"

static void use(ZYBSession *session, ZYBService *service) {
    ZYBKeyResult *result = [session processKeyCode:0x41
                                         modifiers:ZYBKeyModifierShift
                                           isKeyUp:NO
                            candidateWindowVisible:NO
                             visibleCandidateCount:0
                                      wasComposing:NO];
    if (result.eaten && result.status == ZYBStatusOK) {
        (void)result.displayPreedit.text;
    }
    (void)[service runtimeConfigJSON];
}

int main(void) {
    (void)use;
    return 0;
}
M

cat >"$work/check.swift" <<'S'
import Foundation
import ZhiyiBridge

@MainActor
func check(session: ZYBSession, service: ZYBService) -> Bool {
    let result = session.processKey(code: 0x41, modifiers: [.shift], isKeyUp: false,
                                    candidateWindowVisible: false, visibleCandidateCount: 0,
                                    wasComposing: false)
    let configuration = ZYBServiceConfiguration()
    configuration.dataDirectory = "/nonexistent"
    configuration.controlChannel = "dev"
    do { try service.start(configuration: configuration) } catch { return false }
    _ = service.createSession(capabilities: [.segmentedSelection, .segmentedPreeditPresentation])
    return result.eaten && result.status == .OK
}
S

xcrun --sdk macosx clang -fobjc-arc -fsyntax-only -Wall -Wextra -Werror -Wnullability-completeness \
    -target "$target" -isysroot "$sdk" -I "$here" "$work/check.m"

xcrun --sdk macosx swiftc -typecheck -swift-version 6 -warnings-as-errors \
    -target "$target" -sdk "$sdk" -I "$here" "$work/check.swift"

echo "ZhiyiBridge.h: ok"
