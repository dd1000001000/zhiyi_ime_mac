// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Golden hashes of the snapshots. Glyph rasterisation belongs to the operating system, so a hash
// is only comparable on the same macOS build, CPU architecture and font: the file has one section
// per such "platform", and a scene is compared only when the file has a section for this machine
// and the scene in it. The pixel assertions run everywhere; the hashes are a regression net on top.
//
// File format: "[platform]" lines start a section; below it "scene-name hash" lines.

import CryptoKit
import Foundation

struct GoldenFile {
    var sections: [String: [String: String]] = [:]
    var order: [String] = []

    init() {}

    init(contentsOf url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var current: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                current = String(line.dropFirst().dropLast())
                if sections[current!] == nil { sections[current!] = [:]; order.append(current!) }
            } else if let current, let space = line.firstIndex(of: " ") {
                sections[current]![String(line[line.startIndex..<space])] = String(line[line.index(after: space)...])
            }
        }
    }

    func serialized() -> String {
        var text = "# Golden hashes of the candidate window snapshots (mac/candidate/Snapshot).\n"
        text += "# One section per platform: macOS build, architecture, font of the default name, digest of the font set.\n"
        text += "# Regenerate: mac/candidate/Snapshot/build_and_test.sh --update-golden\n"
        for platform in order {
            text += "\n[\(platform)]\n"
            for name in sections[platform]!.keys.sorted() { text += "\(name) \(sections[platform]![name]!)\n" }
        }
        return text
    }

    mutating func set(platform: String, hashes: [String: String]) {
        if sections[platform] == nil { order.append(platform) }
        sections[platform] = hashes
    }
}

enum Platform {
    /// The Windows face names whose macOS family decides what the snapshots are drawn with.
    static let faceNames = ["Microsoft YaHei UI", "SimSun", "SimHei", "KaiTi", "FangSong", "DengXian",
                            "Segoe UI", "Segoe UI Emoji", "Arial", "Consolas"]

    /// A short digest of the family each face name resolves to on this machine (`resolve` gives the
    /// family, or "system"). Two machines of one macOS build that have different fonts installed (a
    /// hosted CI image without Kaiti SC, say) draw differently and must not share a section.
    static func fontSet(_ resolve: (String) -> String) -> String {
        let text = faceNames.map { "\($0)=\(resolve($0))" }.joined(separator: ";")
        return SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// "macOS <build> <arch> <font> fonts-<digest>": the OS build, the CPU, the font the default name
    /// maps to and the digest of the font set.
    static func key(font: String, fontSet: String) -> String {
        var size = 0
        sysctlbyname("kern.osversion", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("kern.osversion", &buffer, &size, nil, 0)
        let build = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "macOS \(build) \(arch) \(font) fonts-\(fontSet)"
    }
}
