// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Tests of the font name mapping (pure, with an injected list of installed families), of the font
// cache on the real font manager, and of the row height for glyphs of fallback fonts.

import AppKit
import CoreText
import Foundation

/// A Mac with the families the table of FontNameMapper names.
private let macFamilies: Set<String> = [
    "pingfang sc", "hiragino sans gb", "heiti sc", "songti sc", "stsong", "kaiti sc", "stkaiti",
    "stfangsong", "yuanti sc", "libian sc", "pingfang tc", "heiti tc", "songti tc", "kaiti tc",
    "hiragino sans", "hiragino mincho pron", "apple sd gothic neo", "menlo", "monaco", "courier new",
    "arial", "helvetica neue", "helvetica", "times new roman", "times", "palatino", "apple color emoji",
    "apple symbols",
]

private func resolve(_ name: String, installed: Set<String> = macFamilies) -> FontNameMapper.Resolution {
    FontNameMapper.resolve(name) { installed.contains($0.lowercased()) }
}

/// A measurer that knows how far glyphs reach: any text with an "X" reaches 40 points down.
private struct ReachMeasurer: TextExtentMeasuring {
    var base = FixedWidthMeasurer()
    func width(of text: String, font: FontSpec) -> CGFloat { base.width(of: text, font: font) }
    func lineHeight(of font: FontSpec) -> CGFloat { base.lineHeight(of: font) }
    func drawnHeight(of text: String, font: FontSpec) -> CGFloat {
        text.contains("X") ? 40 : (text.contains("y") ? 10 : base.lineHeight(of: font))
    }
}

@MainActor
func registerFontNameTests() {
    typealias T = TestKit

    T.test("font names: the Windows UI faces map to the first installed counterpart") {
        let expected: [(String, String)] = [
            ("Microsoft YaHei UI", "PingFang SC"), ("Microsoft YaHei", "PingFang SC"), ("微软雅黑", "PingFang SC"),
            ("DengXian", "PingFang SC"), ("等线", "PingFang SC"), ("SimHei", "Heiti SC"), ("黑体", "Heiti SC"),
            ("SimSun", "Songti SC"), ("NSimSun", "Songti SC"), ("宋体", "Songti SC"), ("新宋体", "Songti SC"),
            ("KaiTi", "Kaiti SC"), ("楷体", "Kaiti SC"), ("KaiTi_GB2312", "Kaiti SC"),
            ("FangSong", "STFangsong"), ("仿宋", "STFangsong"), ("Segoe UI Emoji", "Apple Color Emoji"),
            ("Segoe UI Symbol", "Apple Symbols"), ("Consolas", "Menlo"), ("Lucida Console", "Menlo"),
            ("Microsoft JhengHei", "PingFang TC"), ("MingLiU", "Songti TC"), ("Yu Gothic", "Hiragino Sans"),
            ("MS Mincho", "Hiragino Mincho ProN"), ("Malgun Gothic", "Apple SD Gothic Neo"),
        ]
        for (windows, mac) in expected {
            let r = resolve(windows)
            T.expectEqual(r.choice, .family(mac), windows)
            T.expectEqual(r.source, .mapped, windows)
        }
        // The Latin UI faces are the system font; Arial is Arial where it is installed.
        for name in ["Segoe UI", "Tahoma", "Calibri", "Segoe Fluent Icons"] {
            T.expectEqual(resolve(name).choice, .systemUI, name)
        }
        T.expectEqual(resolve("Arial").choice, .family("Arial"))
        T.expectEqual(resolve("Arial").source, .installedAsRequested)
    }

    T.test("font names: case, white space and spelling around the name do not matter") {
        for name in ["microsoft yahei ui", "MICROSOFT YAHEI UI", "  Microsoft   YaHei\tUI  ", "Microsoft YaHei UI\n"] {
            T.expectEqual(resolve(name).choice, .family("PingFang SC"), name)
        }
        T.expectEqual(FontNameMapper.normalized("  Segoe   UI "), "segoe ui")
        T.expect(FontNameMapper.isKnownWindowsFace("simsun") && FontNameMapper.isKnownWindowsFace(" SimSun "))
        T.expect(!FontNameMapper.isKnownWindowsFace("Helvetica Neue"))
    }

    T.test("font names: weights of the light and semibold faces") {
        T.expectEqual(resolve("Segoe UI Light").weight, .light)
        T.expectEqual(resolve("Segoe UI Light").choice, .systemUI)
        T.expectEqual(resolve("Segoe UI Semibold").weight, .semibold)
        T.expectEqual(resolve("DengXian Light").weight, .light)
        T.expectEqual(resolve("DengXian Light").choice, .family("PingFang SC"))
        T.expectEqual(resolve("Microsoft YaHei UI").weight, .regular)
    }

    T.test("font names: the order of the table decides, and a missing family is skipped") {
        var installed = macFamilies
        installed.remove("songti sc")
        T.expectEqual(resolve("SimSun", installed: installed).choice, .family("STSong"))
        installed.remove("stsong")
        T.expectEqual(resolve("SimSun", installed: installed).choice, .family("PingFang SC"))
        installed.remove("pingfang sc")
        T.expectEqual(resolve("SimSun", installed: installed).choice, .systemUI)
        var mono = macFamilies
        mono.remove("menlo")
        T.expectEqual(resolve("Consolas", installed: mono).choice, .family("Monaco"))
        mono.remove("monaco")
        T.expectEqual(resolve("Consolas", installed: mono).choice, .family("Courier New"))
        mono.remove("courier new")
        T.expectEqual(resolve("Consolas", installed: mono).choice, .systemUI)
        // Without the emoji family the emoji face is the system font, which has the fallback.
        var noEmoji = macFamilies
        noEmoji.remove("apple color emoji")
        T.expectEqual(resolve("Segoe UI Emoji", installed: noEmoji).choice, .systemUI)
    }

    T.test("font names: a font of the requested name that is installed wins over the table") {
        var installed = macFamilies
        installed.insert("microsoft yahei")
        let r = resolve("Microsoft YaHei", installed: installed)
        T.expectEqual(r.choice, .family("Microsoft YaHei"))
        T.expectEqual(r.source, .installedAsRequested)
        // The neighbour that is not installed is still mapped.
        T.expectEqual(resolve("Microsoft YaHei UI", installed: installed).choice, .family("PingFang SC"))
        T.expectEqual(resolve("Menlo").choice, .family("Menlo"))
        T.expectEqual(resolve("menlo").source, .installedAsRequested)
    }

    T.test("font names: an unknown name falls back to PingFang SC, then Hiragino Sans GB, then the system font") {
        let r = resolve("No Such Font")
        T.expectEqual(r.choice, .family("PingFang SC"))
        T.expectEqual(r.source, .fallback)
        var installed = macFamilies
        installed.remove("pingfang sc")
        T.expectEqual(resolve("No Such Font", installed: installed).choice, .family("Hiragino Sans GB"))
        installed.remove("hiragino sans gb")
        T.expectEqual(resolve("No Such Font", installed: installed).choice, .systemUI)
        T.expectEqual(resolve("", installed: macFamilies).choice, .family("PingFang SC"))
        T.expectEqual(resolve("   ", installed: macFamilies).source, .fallback)
        T.expectEqual(resolve("Microsoft YaHei UI", installed: []).choice, .systemUI, "nothing installed")
        T.expectEqual(resolve("Microsoft YaHei UI", installed: []).source, .mapped)
        T.expectEqual(resolve("No Such Font", installed: []).source, .fallback)
    }

    T.test("font names: the only questions asked of the machine are family names") {
        // Only the requested name itself, and the families of the table: nothing else is asked.
        var asked = Set<String>()
        let names = FontNameMapper.knownNames + ["Unknown", ""]
        for name in names {
            _ = FontNameMapper.resolve(name) { asked.insert($0); return false }
        }
        let allowed = Set(FontNameMapper.referencedFamilies.map { $0.lowercased() }).union(names.map { $0.lowercased() })
        for question in asked {
            T.expect(allowed.contains(question.lowercased()), "asked about \"\(question)\"")
        }
        T.expect(FontNameMapper.referencedFamilies.contains("PingFang SC"))
    }

    T.test("font names: every table entry resolves on a full Mac without the default") {
        for name in FontNameMapper.knownNames {
            let r = resolve(name)
            T.expect(r.source != .fallback, "\(name) fell back")
        }
        T.expect(FontNameMapper.knownNames.count > 80, "\(FontNameMapper.knownNames.count) names")
    }
}

@MainActor
func registerFontCacheTests() {
    typealias T = TestKit

    func familyName(_ font: NSFont) -> String { font.familyName ?? "" }

    T.test("font cache: the Windows default becomes an installed family through a descriptor") {
        let cache = CandidateFontCache(installedFamilies: { ["pingfang sc"] })
        let font = cache.font(for: FontSpec(name: "Microsoft YaHei UI", size: 19))
        T.expectEqual(familyName(font), "PingFang SC")
        T.expectEqual(font.pointSize, 19)
        T.expectEqual(cache.resolution(for: "Microsoft YaHei UI").source, .mapped)
    }

    T.test("font cache: the real font manager finds the families the table is made of") {
        let installed = InstalledFontFamilies.current()
        T.expect(installed.count > 50, "\(installed.count) families")
        let cache = CandidateFontCache()
        let windowsNames = ["Microsoft YaHei UI", "Microsoft YaHei", "SimSun", "SimHei", "KaiTi", "FangSong",
                            "DengXian", "Segoe UI", "Segoe UI Emoji", "Arial", "Consolas"]
        for name in windowsNames {
            let font = cache.font(for: FontSpec(name: name, size: 19))
            let r = cache.resolution(for: name)
            switch r.choice {
            case .family(let family):
                T.expect(installed.contains(family.lowercased()), "\(name) -> \(family) is not installed")
                T.expectEqual(familyName(font).lowercased(), family.lowercased(), "\(name)")
            case .systemUI:
                T.expect(font.fontName.hasPrefix("."), "\(name) -> system font, got \(font.fontName)")
            }
            T.expectEqual(font.pointSize, 19, name)
        }
        // The Chinese faces must not end at the system font on a Mac that has the Chinese fonts.
        for name in ["Microsoft YaHei UI", "SimSun", "SimHei", "KaiTi", "FangSong", "DengXian"] {
            if case .systemUI = cache.resolution(for: name).choice { T.expect(false, "\(name) -> system font") }
        }
        // Songti SC and Kaiti SC are fonts macOS may fetch on demand (a hosted CI image has no Kaiti SC):
        // where the family is installed the name must map to it; where it is not, the name must have
        // gone to another installed family (checked above) and not to the system font.
        for (name, family) in [("SimSun", "Songti SC"), ("KaiTi", "Kaiti SC")] where installed.contains(family.lowercased()) {
            T.expectEqual(familyName(cache.font(for: FontSpec(name: name, size: 19))), family, name)
        }
        T.expectEqual(familyName(cache.font(for: FontSpec(name: "Segoe UI Emoji", size: 19))), "Apple Color Emoji")
        T.expectEqual(familyName(cache.font(for: FontSpec(name: "Consolas", size: 19))), "Menlo")
    }

    T.test("font cache: a Mac face name that is not a Windows name is used as typed") {
        let cache = CandidateFontCache()
        let font = cache.font(for: FontSpec(name: "PingFangSC-Semibold", size: 19))
        T.expectEqual(font.fontName, "PingFangSC-Semibold")
        // A name that is nothing at all falls back to the default family.
        T.expectEqual(familyName(cache.font(for: FontSpec(name: "No Such Font 123", size: 19))), "PingFang SC")
    }

    T.test("font cache: weights come from the light and semibold faces") {
        let cache = CandidateFontCache()
        T.expectEqual(cache.font(for: FontSpec(name: "DengXian Light", size: 19)).fontName, "PingFangSC-Light")
        T.expectEqual(cache.font(for: FontSpec(name: "Microsoft YaHei UI", size: 19)).fontName, "PingFangSC-Regular")
        func weight(_ font: NSFont) -> CGFloat {
            let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            return (traits?[.weight] as? CGFloat) ?? 0
        }
        let light = weight(cache.font(for: FontSpec(name: "Segoe UI Light", size: 19)))
        let regular = weight(cache.font(for: FontSpec(name: "Segoe UI", size: 19)))
        let semibold = weight(cache.font(for: FontSpec(name: "Segoe UI Semibold", size: 19)))
        T.expect(light < regular && regular < semibold, "weights \(light) \(regular) \(semibold)")
    }

    T.test("font cache: the list of families is read once, and again after invalidate") {
        final class Counter: @unchecked Sendable { var n = 0 }
        let counter = Counter()
        let cache = CandidateFontCache(installedFamilies: { counter.n += 1; return ["pingfang sc", "songti sc"] })
        _ = cache.font(for: FontSpec(name: "SimSun", size: 19))
        _ = cache.font(for: FontSpec(name: "SimSun", size: 20))
        _ = cache.font(for: FontSpec(name: "Microsoft YaHei UI", size: 19))
        T.expectEqual(counter.n, 1)
        cache.invalidate()
        _ = cache.font(for: FontSpec(name: "SimSun", size: 19))
        T.expectEqual(counter.n, 2)
    }

    T.test("font cache: concurrent lookups agree") {
        let cache = CandidateFontCache()
        let names = ["Microsoft YaHei UI", "SimSun", "Segoe UI", "Consolas", "KaiTi", "PingFangSC-Light"]
        let group = DispatchGroup()
        nonisolated(unsafe) var results = [[String]](repeating: [], count: 8)
        let lock = NSLock()
        for worker in 0..<8 {
            group.enter()
            DispatchQueue.global().async {
                var local: [String] = []
                for round in 0..<150 {
                    let name = names[(worker + round) % names.count]
                    local.append(name + "=" + cache.font(for: FontSpec(name: name, size: CGFloat(12 + round % 5))).fontName)
                    if round % 50 == 49 { cache.invalidate() }
                }
                lock.lock(); results[worker] = local; lock.unlock()
                group.leave()
            }
        }
        group.wait()
        var seen: [String: String] = [:]
        var conflicts = 0
        for line in results.joined() {
            let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
            if let known = seen[parts[0] + parts[1].prefix(0)], known != parts[1] { conflicts += 1 }
            seen[parts[0]] = parts[1]
        }
        T.expectEqual(conflicts, 0)
        T.expectEqual(results.map(\.count), [Int](repeating: 150, count: 8))
    }

    T.test("measurer: the drawn height covers the ink of emoji, symbols and tall marks (reference rendering)") {
        let measurer = AppKitTextMeasurer(fonts: CandidateFontCache())
        let samples = ["好", "1.", "😀", "🎉 party", "👨‍👩‍👧", "∑√≈①", "✓", "မြန်မာ", "ខ្មែរ", "ไทย", "windows", "gjpqy"]
        for name in ["Microsoft YaHei UI", "SimSun", "Segoe UI", "Consolas", "Arial"] {
            for size in [11, 19, 32] as [CGFloat] {
                let spec = FontSpec(name: name, size: size)
                let font = CandidateFontCache().font(for: spec)
                for text in samples {
                    guard let ink = SnapshotRenderer.inkBounds(of: text, font: font) else { continue }
                    let reach = measurer.drawnHeight(of: text, font: spec)
                    T.expect(reach + 0.5 >= ink.maxY, "\(name) \(size) \"\(text)\": ink reaches \(ink.maxY), drawnHeight \(reach)")
                    T.expect(reach >= measurer.lineHeight(of: spec), "\(name) \(size) \"\(text)\": below the line height")
                }
            }
        }
    }

    T.test("measurer: plain text is one line high, fallback glyphs and tall marks are higher") {
        let m = AppKitTextMeasurer(fonts: CandidateFontCache())
        let spec = FontSpec(name: "Microsoft YaHei UI", size: 19)
        T.expectEqual(m.drawnHeight(of: "你好", font: spec), m.lineHeight(of: spec))
        T.expectEqual(m.drawnHeight(of: "", font: spec), m.lineHeight(of: spec))
        T.expect(m.drawnHeight(of: "မြန်မာ", font: spec) > m.lineHeight(of: spec) + 1, "Myanmar")
        let mono = FontSpec(name: "Consolas", size: 19)
        T.expect(m.drawnHeight(of: "မြန်မာ", font: mono) > m.lineHeight(of: mono) + 1, "Myanmar in Menlo")
    }
}

@MainActor
func registerExtentLayoutTests() {
    typealias T = TestKit
    let reach = ReachMeasurer()

    func vertical(_ texts: [(String, String, String)], measurer: TextMeasuring) -> CandidateLayoutResult {
        calculateVerticalLayout(
            items: texts.map { CandidateItem(text: $0.0, comment: $0.1, gloss: $0.2) }, fontName: "Test",
            fontSize: 14, config: LayoutConfig(), measurer: measurer)
    }
    func horizontal(_ texts: [(String, String)], measurer: TextMeasuring) -> CandidateLayoutResult {
        calculateHorizontalLayout(items: texts.map { CandidateItem(text: $0.0, comment: $0.1) }, fontName: "Test",
                                  fontSize: 14, config: LayoutConfig(), measurer: measurer)
    }

    T.test("row height: rows are as tall as the lowest glyph of any candidate, all alike") {
        let v = vertical([("ab", "", ""), ("Xb", "", ""), ("cd", "", "")], measurer: reach)
        T.expectEqual(v.rowHeight, 40)
        for row in v.rows {
            T.expectEqual(row.labelRect.height, 40)
            T.expectEqual(row.textRect.height, 40)
            T.expectEqual(row.highlightRect.height, 40 + 4)
        }
        T.expectEqual(v.height, 3 * 40 + 2 * 4 + 24)
        let h = horizontal([("ab", ""), ("Xb", "")], measurer: reach)
        T.expectEqual(h.rowHeight, 40)
        T.expectEqual(h.height, 40 + 24)
        for row in h.rows { T.expectEqual(row.textRect.height, 40) }
    }

    T.test("row height: a comment and a translation count too, plain text keeps one line") {
        T.expectEqual(vertical([("ab", "X", "")], measurer: reach).rowHeight, 40)
        T.expectEqual(horizontal([("ab", "X")], measurer: reach).rowHeight, 40)
        T.expectEqual(vertical([("ab", "", "n.\u{1F}X")], measurer: reach).rowHeight, 40)
        // The translation column is only in the vertical layout.
        T.expectEqual(horizontal([("ab", "")], measurer: reach).rowHeight, 23)
        let plain = vertical([("ab", "", ""), ("cd", "", "")], measurer: reach)
        T.expectEqual(plain.rowHeight, 23)
        // Glyphs that reach less than the line leave the row at one line.
        T.expectEqual(vertical([("yy", "", "")], measurer: reach).rowHeight, 23)
    }

    T.test("row height: a measurer that does not know the glyphs gives the font line, as before") {
        let plain = FixedWidthMeasurer()
        T.expectEqual(vertical([("Xb", "", "")], measurer: plain).rowHeight, 23)
        T.expectEqual(horizontal([("Xb", "")], measurer: plain).rowHeight, 23)
        T.expectEqual(vertical([], measurer: reach).rowHeight, 23)
        T.expectEqual(horizontal([], measurer: reach).rowHeight, 23)
    }

    T.test("row height: whole points, never less than the measured reach") {
        struct Fractional: TextExtentMeasuring {
            func width(of text: String, font: FontSpec) -> CGFloat { 10 }
            func lineHeight(of font: FontSpec) -> CGFloat { 20.2 }
            func drawnHeight(of text: String, font: FontSpec) -> CGFloat { 30.1 }
        }
        T.expectEqual(vertical([("a", "", "")], measurer: Fractional()).rowHeight, 31)
        T.expectEqual(horizontal([("a", "")], measurer: Fractional()).rowHeight, 31)
    }
}
