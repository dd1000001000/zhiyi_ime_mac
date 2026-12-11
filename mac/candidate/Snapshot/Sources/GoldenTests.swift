// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import Foundation

@MainActor
enum SnapshotRun {
    static var pngDirectory: String?
    static var updateGolden = false
}

@MainActor
func registerGoldenTests() {
    typealias T = TestKit

    T.test("snapshot: golden hashes of this platform") {
        let url = URL(fileURLWithPath: TestKit.repositoryRoot).appendingPathComponent("mac/candidate/Snapshot/golden/hashes.txt")
        var file = GoldenFile(contentsOf: url)
        let family: String
        switch CandidateFontCache.shared.resolution(for: "Microsoft YaHei UI").choice {
        case .family(let name): family = name
        case .systemUI: family = "system"
        }
        let fontSet = Platform.fontSet { name in
            switch CandidateFontCache.shared.resolution(for: name).choice {
            case .family(let family): return family
            case .systemUI: return "system"
            }
        }
        let platform = Platform.key(font: family, fontSet: fontSet)
        var current: [String: String] = [:]
        for scene in SceneCache.goldenScenes() {
            let r = SceneCache.scene(scene)
            current[scene.name] = r.image.sha256
            if let dir = SnapshotRun.pngDirectory {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                try? r.image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(scene.name + ".png"))
            }
        }
        for scene in SkinScenes.all() {
            let image = RenderedSkin(scene).canvas
            current[scene.name] = image.sha256
            if let dir = SnapshotRun.pngDirectory {
                try? image.pngData()?.write(to: URL(fileURLWithPath: dir).appendingPathComponent(scene.name + ".png"))
            }
        }
        if SnapshotRun.updateGolden {
            file.set(platform: platform, hashes: current)
            try? file.serialized().write(to: url, atomically: true, encoding: .utf8)
            print("golden: wrote \(current.count) hashes for [\(platform)]")
            return
        }
        guard let golden = file.sections[platform] else {
            print("golden: no section for [\(platform)] in \(url.lastPathComponent): \(current.count) scenes NOT compared (pixel assertions still ran)")
            return
        }
        var mismatched: [String] = []
        for (name, hash) in current.sorted(by: { $0.key < $1.key }) {
            guard let expected = golden[name] else { mismatched.append("\(name): no golden hash (run --update-golden)"); continue }
            if expected != hash { mismatched.append("\(name): hash \(hash.prefix(12)) expected \(expected.prefix(12))") }
        }
        for name in golden.keys where current[name] == nil { mismatched.append("\(name): golden hash of a scene that no longer exists") }
        T.expect(mismatched.isEmpty, "golden hashes differ: " + mismatched.joined(separator: "; "))
        print("golden: compared \(current.count - mismatched.count)/\(current.count) scenes for [\(platform)]")
    }

    T.test("snapshot: the platform key tells font sets apart") {
        let full = Platform.fontSet { $0 == "KaiTi" ? "Kaiti SC" : "Songti SC" }
        let again = Platform.fontSet { $0 == "KaiTi" ? "Kaiti SC" : "Songti SC" }
        let withoutKaiti = Platform.fontSet { _ in "Songti SC" }
        T.expectEqual(full, again)
        T.expect(full != withoutKaiti, "a machine without Kaiti SC has the same font set as one with it")
        T.expectEqual(full.count, 8)
        T.expect(Platform.key(font: "PingFang SC", fontSet: full) != Platform.key(font: "PingFang SC", fontSet: withoutKaiti),
                 "the platform key ignores the font set")
        T.expect(Platform.key(font: "PingFang SC", fontSet: full).hasSuffix(" fonts-" + full), Platform.key(font: "PingFang SC", fontSet: full))
    }
}
