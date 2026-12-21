// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The shuangpin keyboard of the General page (Windows 1.8.2: settings/lists_view_model.cc
// scheme_keyboard_json, web/pages/general.js KEY_ROWS). The legends come from the key map
// `zhiyi-scheme view shuangpin <ref>` prints (SchemeLogic.swift reads the same answer as text):
// what each letter key types as an initial and as a final, and the key that starts a syllable
// without an initial. App/ShuangpinKeyboardView.swift draws it.

import Foundation

struct SchemeKeyboard: Equatable, Sendable {
    /// What a key types besides its own letter.
    struct Legend: Equatable, Sendable {
        var initials: [String] = []
        var finals: [String] = []
        /// A Zhuyin layout's tone marks (ZhuyinKeyboard); none for a shuangpin scheme.
        var tones: [String] = []
    }

    /// By the key's character ("q", ";"); a key with nothing to show is not here.
    var keys: [String: Legend] = [:]
    /// The key every zero-initial syllable starting with a, e or o is typed with ("" when none).
    var zeroKey = ""

    /// The keyboard of a key map, as scheme_keyboard_json makes it: an initial or final that is the
    /// key's own letter is left out; a final with v is written with ü, and left out when the same
    /// key has its u form too. Nil when the map is not one (ok false).
    init?(keyMap map: JSONValue) {
        guard map.value(at: ["ok"]) == .bool(true) else { return nil }
        func texts(_ value: JSONValue?) -> [String] { (value?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty } }
        var cells: [(key: Character, initials: [String], finals: [String])] = []
        for cell in map.value(at: ["keys"])?.arrayValue ?? [] {
            guard let key = cell.value(at: ["key"])?.stringValue, key.count == 1, let character = key.first else { continue }
            cells.append((character, texts(cell.value(at: ["initials"])), texts(cell.value(at: ["finals"]))))
        }
        for cell in cells {
            let own = String(cell.key)
            let initials = cell.initials.filter { $0 != own }
            let finals = cell.finals.filter { final in
                let uFormHere = final.hasPrefix("v") && cell.finals.contains("u" + final.dropFirst())
                return final != own && !uFormHere
            }.map { $0.hasPrefix("v") ? "ü" + $0.dropFirst() : $0 }
            if !initials.isEmpty || !finals.isEmpty { keys[own] = Legend(initials: initials, finals: finals) }
        }
        // [syllable, [codes]] pairs; i, u and v are letters typed alone, not zero initials.
        let zero: [(syllable: String, codes: [String])] = (map.value(at: ["zero_initials"])?.arrayValue ?? []).compactMap { pair in
            guard let items = pair.arrayValue, items.count == 2, let syllable = items[0].stringValue, !syllable.isEmpty else { return nil }
            return (syllable, texts(items[1]))
        }
        for cell in cells {
            var every = !zero.isEmpty, another = false
            for (syllable, codes) in zero where "aeo".contains(syllable.first!) {
                every = every && codes.contains { $0.first == cell.key }
                another = another || syllable.first != cell.key
            }
            if every && another {
                zeroKey = String(cell.key)
                break
            }
        }
    }

    /// The keyboard with no legends (before the map came, or when none could be read).
    init() {}

    /// A key of the drawing: one that types a character, or one that does not, with its keycap's
    /// legend and its width in keys.
    enum Key: Equatable, Sendable {
        case character(String)
        case other(String, width: Double)
    }

    /// A MacBook's main block without the function row and the arrows (general.js KEY_ROWS; the
    /// legends are the keycaps' as printed on Chinese Macs too). Each row is 14.5 keys wide.
    static let rows: [[Key]] = [
        characters("`1234567890-=") + [.other("delete", width: 1.5)],
        [.other("tab", width: 1.5)] + characters("qwertyuiop[]\\"),
        [.other("caps lock", width: 1.75)] + characters("asdfghjkl;'") + [.other("return", width: 1.75)],
        [.other("shift", width: 2.25)] + characters("zxcvbnm,./") + [.other("shift", width: 2.25)],
        [.other("fn", width: 1), .other("control", width: 1.25), .other("option", width: 1.25), .other("command", width: 1.5),
         .other("", width: 5.5), .other("command", width: 1.5), .other("option", width: 1.25), .other("control", width: 1.25)],
    ]

    private static func characters(_ text: String) -> [Key] { text.map { .character(String($0)) } }
}
