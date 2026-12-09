// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
//   voice-overlay-tests <repository root> [--png-dir DIR] [--update-golden]

import AppKit
import Foundation

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    guard args.count > 1 else {
        print("usage: voice-overlay-tests <repository root> [--png-dir DIR] [--update-golden]")
        exit(2)
    }
    TestKit.repositoryRoot = args[1]
    if let i = args.firstIndex(of: "--png-dir"), i + 1 < args.count { SnapshotRun.pngDirectory = args[i + 1] }
    SnapshotRun.updateGolden = args.contains("--update-golden")
    // A test that waits for the main thread when it must not would hang: end it instead.
    DispatchQueue.global().asyncAfter(deadline: .now() + 120) {
        FileHandle.standardError.write(Data("voice-overlay-tests: timed out (deadlock?)\n".utf8))
        _exit(3)
    }
    // No Dock icon, no menu bar, and never activated.
    NSApplication.shared.setActivationPolicy(.prohibited)

    registerTextTests()
    registerStateTests()
    registerLayoutTests()
    registerWindowTests()
    registerSnapshotTests()
    registerGoldenTests()
    exit(TestKit.run())
}
