// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page's keys. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    /// The keys after the pinyin that start an aux code, and which character of a word it is of
    /// (settings/aux_code_data.h kKeyValues, kMatchValues).
    static let auxCodeKeys = ["`", "/"]
    static let auxCodeMatches = ["last", "any"]

    static let advancedSpecs: [ConfigKeySpec] = [
        .init("advanced.u_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "u_mode")),
        .init("advanced.v_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "v_mode")),
        .init("advanced.aux_code_key", .choice(auxCodeKeys), default: .string("`"), from: .defaultsFile),
        .init("advanced.aux_code_match", .choice(auxCodeMatches), default: .string("last"), from: .defaultsFile),
        .init("advanced.aux_code_show", .bool, default: .bool(false), from: .defaultsFile),
        // Paired symbols typed together (issue #63, settings/basic_view_model.cc paths).
        .init("punctuation.auto_pair", .bool, default: .bool(false),
              from: .engineCode(structName: nil, member: "punctuation_auto_pair")),
    ]
}
