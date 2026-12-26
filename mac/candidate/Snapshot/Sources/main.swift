// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Runner of the snapshot suite:
//   candidate-snapshot-tests <repository root> [--png-dir DIR] [--update-golden]
//   candidate-snapshot-tests <repository root> --hashes      (print "scene hash" lines and exit)
//   candidate-snapshot-tests <repository root> --fonts-only  (only the font name, font cache and row height tests)

import AppKit
import Foundation

MainActor.assumeIsolated {
    let args = CommandLine.arguments
    guard args.count > 1 else {
        print("usage: candidate-snapshot-tests <repository root> [--png-dir DIR] [--update-golden] [--hashes]")
        exit(2)
    }
    TestKit.repositoryRoot = args[1]
    if args.contains("--liquid-glass-check") {
        // Run by a glass test in a child process: the NSGlassEffectView makes the NSApplication.
        let problems = liquidGlassProblems()
        problems.forEach { print("liquid glass: \($0)") }
        print(problems.isEmpty ? "liquid glass: ok" : "liquid glass: FAILED")
        exit(problems.isEmpty ? 0 : 1)
    }
    if args.contains("--skin-window-check") {
        // Run by a skin test in a child process: windows make the NSApplication. None is shown.
        let problems = skinWindowProblems()
        problems.forEach { print("skin windows: \($0)") }
        print(problems.isEmpty ? "skin windows: ok" : "skin windows: FAILED")
        removeSkinFixtures()
        exit(problems.isEmpty ? 0 : 1)
    }
    if args.contains("--mixed-window-check") {
        // Run by a test of 混输 in a child process, as above.
        let problems = mixedWindowProblems()
        problems.forEach { print("mixed window: \($0)") }
        print(problems.isEmpty ? "mixed window: ok" : "mixed window: FAILED")
        exit(problems.isEmpty ? 0 : 1)
    }
    var pngDir: String?
    if let i = args.firstIndex(of: "--png-dir"), i + 1 < args.count { pngDir = args[i + 1] }
    SnapshotRun.pngDirectory = pngDir
    SnapshotRun.updateGolden = args.contains("--update-golden")

    if args.contains("--hashes") {
        for scene in SceneCache.goldenScenes() {
            print("\(scene.name) \(SceneCache.scene(scene).image.sha256)")
        }
        for scene in SkinScenes.all() {
            print("\(scene.name) \(RenderedSkin(scene).canvas.sha256)")
        }
        exit(0)
    }
    registerFontNameTests()
    registerFontCacheTests()
    registerExtentLayoutTests()
    if !args.contains("--fonts-only") {
        // Before the test that says no application and no window exists: the glass container tests make views only.
        registerGlassSnapshotTests()
        registerSnapshotTests()
        registerMixedSnapshotTests()
        registerSkinSnapshotTests()
        registerSkinWindowTests()
        registerGoldenTests()
    }
    let status = TestKit.run()
    removeSkinFixtures()
    exit(status)
}
