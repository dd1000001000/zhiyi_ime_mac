// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Dictionaries page's keys. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let dictionarySpecs: [ConfigKeySpec] = [
        .init("engine.candidate_learning", .bool, default: .bool(true), from: .defaultsFile),
    ]
}
