// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The About page has no configuration key; its addresses.

import Foundation

enum AboutLinks {
    /// The official website (web_api_basic.cc link_url "website"). Shown in full: the Windows page
    /// shows a shorter address than the one it opens.
    static let website = "https://dd1000001000.github.io/zhiyi_ime/"

    /// Shown beside the version, as Windows does (not a text of a language).
    static let licence = "GPL-3.0"

    // The repository of the macOS port (the Windows About page links to the Windows repository).
    static let project = "https://github.com/dd1000001000/zhiyi_ime_mac"
    // settings/editor_about_panel.cc
    static let upstream = "https://github.com/deanxyuan/cxx-ime"
    static let glossary = "https://github.com/dd1000001000/zhiyi-glossary"

    /// The users' QQ group. It is found by its number only: there is no address to open.
    static let group = "477643111"

    /// Traditional's data sources (about.js DATA_LINKS, web_api_basic.cc link_url): the row's title,
    /// what it says of the source, the address and how it is shown, and the licence's link.
    struct DataSource: Equatable, Sendable {
        var title: String
        var detail: String
        var address: String
        var shown: String
        var licence: (address: String, shown: String)?

        static func == (a: DataSource, b: DataSource) -> Bool {
            a.title == b.title && a.address == b.address && a.licence?.address == b.licence?.address
        }
    }

    static let dataSources: [DataSource] = [
        DataSource(title: "about.data_zhuyin", detail: "about.data_zhuyin_by",
                   address: "https://github.com/chewing/libchewing-data/", shown: "github.com/chewing/libchewing-data",
                   licence: ("https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html", "LGPL-2.1+")),
        DataSource(title: "about.data_jyutping", detail: "about.data_jyutping_by",
                   address: "https://github.com/rime/rime-cantonese/", shown: "github.com/rime/rime-cantonese",
                   licence: ("https://creativecommons.org/licenses/by/4.0/", "CC BY 4.0")),
        // Public domain: no licence link. (Split: the strings check reads "a.b" as a text key.)
        DataSource(title: "about.data_wordshk", detail: "about.data_wordshk_by",
                   address: "https://" + "words" + ".hk/faiman/analysis/", shown: "words" + ".hk", licence: nil),
    ]

    /// The names the Zhuyin and Jyutping panels give the sources (input_panels.js DATA_NAMES), in
    /// the order of `dataSources`. (Split: the strings check reads "a.b" as a text key.)
    static let dataNames = ["libchewing-data", "rime-cantonese", "words" + ".hk"]

    /// A panel's data line (zhuyin.data_line, jyutping.data_line): the text with {0}, {1}… as the
    /// links of `sources` (indices of `dataSources`), as input_panels.js dataNote makes it.
    static func dataLine(_ template: String, sources: [Int]) -> [(text: String, link: URL?)] {
        var parts: [(text: String, link: URL?)] = []
        var rest = Substring(template)
        while let open = rest.range(of: "{") {
            let afterOpen = rest[open.upperBound...]
            guard let digit = afterOpen.first, digit.isASCII, let index = digit.wholeNumberValue,
                  afterOpen.dropFirst().first == "}" else {
                parts.append((String(rest[..<open.upperBound]), nil))
                rest = afterOpen
                continue
            }
            if open.lowerBound > rest.startIndex { parts.append((String(rest[..<open.lowerBound]), nil)) }
            if sources.indices.contains(index), dataSources.indices.contains(sources[index]) {
                let source = sources[index]
                parts.append((dataNames[source], URL(string: dataSources[source].address)))
            }
            rest = afterOpen.dropFirst(2)
        }
        if !rest.isEmpty { parts.append((String(rest), nil)) }
        // Neighbouring plain parts together.
        var joined: [(text: String, link: URL?)] = []
        for part in parts {
            if part.link == nil, let last = joined.last, last.link == nil {
                joined[joined.count - 1].text += part.text
            } else {
                joined.append(part)
            }
        }
        return joined
    }

    /// The same as one text whose sources are links.
    static func dataLineText(_ template: String, sources: [Int]) -> AttributedString {
        var out = AttributedString()
        for part in dataLine(template, sources: sources) {
            var piece = AttributedString(part.text)
            if let link = part.link { piece.link = link }
            out += piece
        }
        return out
    }
}
