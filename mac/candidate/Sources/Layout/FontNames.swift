// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Windows font names to macOS font families. The configuration still carries the Windows names
// ("Microsoft YaHei UI" is the default of default.json), and a user may type any other Windows
// face ("SimSun", "Segoe UI Emoji", "Consolas"). This file is pure: it knows the table and the
// order of preference, and asks the caller whether a family is installed (the AppKit side asks
// the font manager, the tests pass a set).
//
// The result is a *family*: AppKit's `NSFont(name:)` wants a face name (PostScript or full name,
// "PingFangSC-Regular"), which a family name like "PingFang SC" is not. The AppKit side builds the
// font from a font descriptor with the family and a weight (AppKitText.swift).

import Foundation

struct FontNameMapper {
    /// What to draw with.
    enum Choice: Equatable {
        /// An installed font family, spelled as the font manager spells it ("PingFang SC").
        case family(String)
        /// The system UI font (San Francisco), which falls back to PingFang for Chinese.
        case systemUI
    }

    enum Weight: Equatable {
        case light
        case regular
        case semibold
        case bold
    }

    /// Why this choice was made.
    enum Source: Equatable {
        /// A font of the requested name is installed: used as it is.
        case installedAsRequested
        /// The name is a known Windows face and one of its macOS counterparts is installed.
        case mapped
        /// An unknown name (or a known one without any installed counterpart): the default.
        case fallback
    }

    struct Resolution: Equatable {
        var choice: Choice
        var weight = Weight.regular
        var source: Source
    }

    /// One macOS counterpart of a Windows face.
    private enum Candidate {
        case family(String)
        case systemUI
    }

    private struct Entry {
        var candidates: [Candidate]
        var weight = Weight.regular
    }

    /// For a name that is not known, or known but not installed here: PingFang SC (macOS 10.11 and
    /// later), then Hiragino Sans GB, then the system font, which also carries the emoji and
    /// symbol fallback.
    private static let defaultCandidates: [Candidate] = [
        .family("PingFang SC"), .family("Hiragino Sans GB"), .systemUI,
    ]

    // MARK: Table

    private static func entry(_ names: [String], _ candidates: [Candidate], weight: Weight = .regular,
                              into table: inout [String: Entry]) {
        for name in names { table[normalized(name)] = Entry(candidates: candidates, weight: weight) }
    }

    private static let table: [String: Entry] = {
        var t: [String: Entry] = [:]
        let pingFang: [Candidate] = [
            .family("PingFang SC"), .family("Hiragino Sans GB"), .family("Heiti SC"), .systemUI,
        ]
        // Simplified Chinese: the UI faces of Windows.
        entry(["Microsoft YaHei UI", "Microsoft YaHei", "微软雅黑", "YaHei"], pingFang, into: &t)
        entry(["Microsoft YaHei UI Light", "Microsoft YaHei Light"], pingFang, weight: .light, into: &t)
        entry(["DengXian", "等线"], pingFang, into: &t)
        entry(["DengXian Light", "等线 Light"], pingFang, weight: .light, into: &t)
        entry(["SimHei", "黑体", "STHeiti", "华文黑体", "STXihei", "华文细黑"],
              [.family("Heiti SC"), .family("PingFang SC"), .family("Hiragino Sans GB"), .systemUI], into: &t)
        entry(["SimSun", "NSimSun", "宋体", "新宋体", "SimSun-ExtB", "STSong", "华文宋体"],
              [.family("Songti SC"), .family("STSong"), .family("PingFang SC"), .systemUI], into: &t)
        entry(["KaiTi", "KaiTi_GB2312", "楷体", "楷体_GB2312", "STKaiti", "华文楷体"],
              [.family("Kaiti SC"), .family("STKaiti"), .family("Songti SC"), .family("PingFang SC"),
               .systemUI], into: &t)
        entry(["FangSong", "FangSong_GB2312", "仿宋", "仿宋_GB2312", "STFangsong", "华文仿宋"],
              [.family("STFangsong"), .family("Songti SC"), .family("Kaiti SC"), .family("PingFang SC"),
               .systemUI], into: &t)
        entry(["YouYuan", "幼圆"], [.family("Yuanti SC"), .family("PingFang SC"), .systemUI], into: &t)
        entry(["LiSu", "隶书"], [.family("Libian SC"), .family("Songti SC"), .family("PingFang SC"),
                               .systemUI], into: &t)
        // Traditional Chinese, Japanese, Korean.
        entry(["Microsoft JhengHei", "Microsoft JhengHei UI", "微軟正黑體"],
              [.family("PingFang TC"), .family("Heiti TC"), .family("PingFang SC"), .systemUI], into: &t)
        entry(["MingLiU", "PMingLiU", "細明體", "新細明體"],
              [.family("Songti TC"), .family("PingFang TC"), .family("Songti SC"), .systemUI], into: &t)
        entry(["DFKai-SB", "標楷體"], [.family("Kaiti TC"), .family("Songti TC"), .family("PingFang TC"),
                                     .systemUI], into: &t)
        entry(["Yu Gothic", "Yu Gothic UI", "Meiryo", "Meiryo UI", "MS Gothic", "MS PGothic", "MS UI Gothic"],
              [.family("Hiragino Sans"), .family("Hiragino Kaku Gothic ProN"), .family("PingFang SC"),
               .systemUI], into: &t)
        entry(["Yu Mincho", "MS Mincho", "MS PMincho"],
              [.family("Hiragino Mincho ProN"), .family("Hiragino Sans"), .family("PingFang SC"),
               .systemUI], into: &t)
        entry(["Malgun Gothic", "Gulim", "Dotum", "Batang"],
              [.family("Apple SD Gothic Neo"), .family("PingFang SC"), .systemUI], into: &t)
        // Latin UI faces: the system font.
        entry(["Segoe UI", "Segoe UI Variable", "Segoe UI Variable Text", "Segoe UI Variable Display",
               "Tahoma", "Calibri", "Microsoft Sans Serif", "MS Sans Serif", "MS Shell Dlg", "MS Shell Dlg 2",
               "System", "Segoe Fluent Icons", "Segoe MDL2 Assets"],
              [.systemUI], into: &t)
        entry(["Segoe UI Light", "Segoe UI Semilight", "Calibri Light"], [.systemUI], weight: .light, into: &t)
        entry(["Segoe UI Semibold"], [.systemUI], weight: .semibold, into: &t)
        entry(["Segoe UI Bold"], [.systemUI], weight: .bold, into: &t)
        entry(["Arial", "Arial Unicode MS", "Helvetica"],
              [.family("Arial"), .family("Helvetica Neue"), .family("Helvetica"), .systemUI], into: &t)
        entry(["Times New Roman", "Cambria", "Book Antiqua", "Palatino Linotype", "Garamond"],
              [.family("Times New Roman"), .family("Times"), .family("Palatino"), .systemUI], into: &t)
        // Monospace.
        entry(["Consolas", "Lucida Console", "Cascadia Code", "Cascadia Mono", "Lucida Sans Typewriter",
               "Courier"],
              [.family("Menlo"), .family("Monaco"), .family("Courier New"), .systemUI], into: &t)
        // Emoji and symbols.
        entry(["Segoe UI Emoji", "Segoe UI Emoji Color"], [.family("Apple Color Emoji"), .systemUI], into: &t)
        entry(["Segoe UI Symbol", "Segoe UI Historic", "Symbol", "Cambria Math"],
              [.family("Apple Symbols"), .systemUI], into: &t)
        return t
    }()

    // MARK: Lookup

    /// The key of a name: trimmed, inner white space collapsed, case folded.
    static func normalized(_ name: String) -> String {
        name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }

    /// True for a Windows face name this table knows (not for a name that is merely installed).
    static func isKnownWindowsFace(_ name: String) -> Bool {
        table[normalized(name)] != nil
    }

    /// The names the table knows, normalized: for tests.
    static var knownNames: [String] { table.keys.sorted() }

    /// Every macOS family the table may answer with, for tests.
    static var referencedFamilies: Set<String> {
        var families = Set<String>()
        for candidate in defaultCandidates + table.values.flatMap(\.candidates) {
            if case .family(let name) = candidate { families.insert(name) }
        }
        return families
    }

    /// The font to draw `requested` with.
    ///
    /// 1. A family of exactly that name (case and white space aside) that is installed wins: a user
    ///    who has "Microsoft YaHei" installed on the Mac, or typed "Menlo", gets it.
    /// 2. A known Windows face gets its first installed counterpart, in the order of the table.
    /// 3. Anything else gets PingFang SC, then Hiragino Sans GB, then the system font.
    ///
    /// `isFamilyInstalled` is the only thing that asks the machine; it must answer for a family
    /// name as the font manager lists it, ignoring case.
    static func resolve(_ requested: String, isFamilyInstalled: (String) -> Bool) -> Resolution {
        let name = requested.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if !name.isEmpty, isFamilyInstalled(name) {
            return Resolution(choice: .family(name), weight: .regular, source: .installedAsRequested)
        }
        if let known = table[normalized(requested)] {
            for candidate in known.candidates {
                switch candidate {
                case .systemUI:
                    return Resolution(choice: .systemUI, weight: known.weight, source: .mapped)
                case .family(let family):
                    if isFamilyInstalled(family) {
                        return Resolution(choice: .family(family), weight: known.weight, source: .mapped)
                    }
                }
            }
        }
        for candidate in defaultCandidates {
            switch candidate {
            case .systemUI: return Resolution(choice: .systemUI, weight: .regular, source: .fallback)
            case .family(let family):
                if isFamilyInstalled(family) {
                    return Resolution(choice: .family(family), weight: .regular, source: .fallback)
                }
            }
        }
        return Resolution(choice: .systemUI, weight: .regular, source: .fallback)
    }
}
