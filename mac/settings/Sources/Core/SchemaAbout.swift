// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The About page has no configuration key; its addresses.

import Foundation

enum AboutLinks {
    /// Shown beside the version, as Windows does (not a text of a language).
    static let licence = "GPL-3.0"

    // The repository of the macOS port (the Windows About page links to the Windows repository).
    static let project = "https://github.com/dd1000001000/zhiyi_ime_mac"
    // settings/editor_about_panel.cc
    static let upstream = "https://github.com/deanxyuan/cxx-ime"
    static let glossary = "https://github.com/dd1000001000/zhiyi-glossary"
}
