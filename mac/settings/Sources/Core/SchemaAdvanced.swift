// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page's keys (U mode and V mode only since Windows 1.9.0: the aux-code options are each
// pinyin method's, SchemaInput.swift). See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The keys after the pinyin that start an aux code, and which character of a word it is of
    /// (settings/aux_code_data.h kKeyValues, kMatchValues).
    static let auxCodeKeys = ["`", "/"]
    static let auxCodeMatches = ["last", "any"]

    static let advancedSpecs: [ConfigKeySpec] = [
        .init("advanced.u_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "u_mode")),
        .init("advanced.v_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "v_mode")),
    ]
}
