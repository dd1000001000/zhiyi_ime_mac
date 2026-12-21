// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Zhuyin panel's keyboard (Windows 1.9.0 input_panels.js zhuyinKeyboard, the keys of
// input.zhuyinKeys, input_view_model.cc zhuyin_keyboard): for a layout of data/zhuyin_layouts.json,
// each key's initials (ㄅ … ㄙ), finals and tone marks. A 26-key layout's key also shows what its
// initial becomes by the layout's rules (许氏 j: ㄓ and ㄐ). Drawn with the shuangpin keyboard
// (App/ShuangpinKeyboardView.swift). Tests/InputOracleTests.swift compares it with the C++.

import Foundation

enum ZhuyinKeyboard {
    /// {"keys": {"<key>": {"initials": [...], "finals": [...], "tones": [...]}}} as zhuyin_keyboard
    /// answers; no keys for a layout that is not in `layouts` (the file's JSON).
    static func json(layouts: JSONValue?, layout: String) -> JSONValue {
        struct Cell { var initials: [String] = [], finals: [String] = [], tones: [String] = [] }
        var keys: [String: Cell] = [:]
        guard let found = layouts?.value(at: ["layouts"])?.arrayValue?.first(where: { $0.value(at: ["id"])?.stringValue == layout }) else {
            return .object(["keys": .object([:])])
        }
        // A symbol into the key's initials (ㄅ … ㄙ) or finals, once.
        func add(_ key: String, _ symbol: String) {
            let initial = symbol >= "\u{3105}" && symbol <= "\u{3119}"
            var cell = keys[key] ?? Cell()
            if initial {
                if !cell.initials.contains(symbol) { cell.initials.append(symbol) }
            } else if !cell.finals.contains(symbol) {
                cell.finals.append(symbol)
            }
            keys[key] = cell
        }
        // The file's objects in the order the C++ reads them (by key, byte order).
        func members(_ name: String) -> [(String, JSONValue)] {
            (found.value(at: [name])?.objectValue ?? [:]).sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
        }
        let changes = ["before_u_or_rime", "before_i_yu", "after_i_yu", "alone_at_tone"].map(members)
        for (key, value) in members("keys") {
            let symbols: [String]
            if let one = value.stringValue {
                symbols = [one]
            } else if let pair = value.arrayValue, pair.count == 2, let first = pair[0].stringValue, let second = pair[1].stringValue {
                symbols = [first, second]
            } else {
                continue
            }
            for symbol in symbols where !symbol.isEmpty { add(key, symbol) }
            for list in changes {
                for (from, to) in list where from == symbols[0] {
                    if let to = to.stringValue { add(key, to) }
                }
            }
        }
        for (key, tone) in members("tones") {
            var cell = keys[key] ?? Cell()
            cell.tones.append(mark(tone.intValue ?? 0))
            keys[key] = cell
        }
        func strings(_ items: [String]) -> JSONValue { .array(items.map(JSONValue.string)) }
        return .object(["keys": .object(keys.mapValues {
            .object(["initials": strings($0.initials), "finals": strings($0.finals), "tones": strings($0.tones)])
        })])
    }

    /// zhuyin_tone_mark, with "ˉ" for the first tone.
    static func mark(_ tone: Int) -> String {
        switch tone {
        case 2: return "\u{02CA}"
        case 3: return "\u{02C7}"
        case 4: return "\u{02CB}"
        case 5: return "\u{02D9}"
        default: return "\u{02C9}"
        }
    }

    /// The keyboard drawing's legends.
    static func keyboard(layouts: JSONValue?, layout: String) -> SchemeKeyboard {
        var keyboard = SchemeKeyboard()
        for (key, cell) in json(layouts: layouts, layout: layout).value(at: ["keys"])?.objectValue ?? [:] {
            func texts(_ name: String) -> [String] { (cell.value(at: [name])?.arrayValue ?? []).compactMap(\.stringValue) }
            keyboard.keys[key] = SchemeKeyboard.Legend(initials: texts("initials"), finals: texts("finals"), tones: texts("tones"))
        }
        return keyboard
    }
}
