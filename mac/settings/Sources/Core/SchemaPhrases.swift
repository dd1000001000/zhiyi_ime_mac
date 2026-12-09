// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Quick phrases page's keys (the phrases themselves: CustomPhrases.swift). See
// ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let phrasesSpecs: [ConfigKeySpec] = [
        .init("phrases.enable", .bool, default: .bool(true), from: .engineCode(structName: "PhrasesConfig", member: "enable")),
        .init("phrases.builtin_date", .bool, default: .bool(true), from: .engineCode(structName: "PhrasesConfig", member: "builtin_date")),
        .init("phrases.builtin_time", .bool, default: .bool(true), from: .engineCode(structName: "PhrasesConfig", member: "builtin_time")),
        .init("phrases.builtin_week", .bool, default: .bool(true), from: .engineCode(structName: "PhrasesConfig", member: "builtin_week")),
    ]
}
