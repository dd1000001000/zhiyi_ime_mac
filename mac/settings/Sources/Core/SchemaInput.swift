// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The keys of the Languages & input page as they were before Windows 1.9.0: Simplified full
// pinyin's settings, Simplified shuangpin's scheme, the method in use and English words' options
// (the "flat" keys of input_methods.h). The page writes them through its rules (InputRules,
// ConfigModel.writeInput), with "languages" and "methods" once the user's file has them. See
// ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let inputSpecs: [ConfigKeySpec] = [
        .init("engine.input_style", .choice(inputStyles), default: .string("full"), from: .defaultsFile),
        .init("engine.shuangpin_scheme", .scheme(shuangpinSchemes), default: .string("xiaohe_shuangpin"),
              from: .engineCode(structName: nil, member: "shuangpin_scheme")),
        .init("advanced.aux_code", .bool, default: .bool(false), from: .defaultsFile),
        .init("advanced.aux_code_scheme", .scheme(auxSchemes), default: .string("components"), from: .defaultsFile),
        .init("advanced.aux_code_key", .choice(auxCodeKeys), default: .string("`"), from: .defaultsFile),
        .init("advanced.aux_code_match", .choice(auxCodeMatches), default: .string("last"), from: .defaultsFile),
        .init("advanced.aux_code_show", .bool, default: .bool(false), from: .defaultsFile),
        // Issue #93 (Windows 1.9.1): the old keys of shuangpin's direct aux codes (input_methods.cc apply_pinyin).
        .init("advanced.aux_direct", .bool, default: .bool(false), from: .defaultsFile),
        .init("advanced.aux_gather_key", .choice(auxGatherKeys), default: .string("/"), from: .defaultsFile),
        // Issue #96 (Windows 1.9.3): the same inside a sentence.
        .init("advanced.aux_direct_sentence", .bool, default: .bool(false), from: .defaultsFile),
        // Issue #116 (Windows 1.9.4): the word it gives before the usual first candidate.
        .init("advanced.aux_direct_first", .bool, default: .bool(false), from: .defaultsFile),
        .init("english.word_mode", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "word_mode")),
        .init("english.correction", .bool, default: .bool(true), from: .engineCode(structName: "EnglishConfig", member: "correction")),
        .init("english.mixed_in_sentence", .bool, default: .bool(false),
              from: .engineCode(structName: "EnglishConfig", member: "mixed_in_sentence")),
        .init("engine.auto_space", .bool, default: .bool(true), from: .defaultsFile),
    ]

    /// The keys the Languages & input page writes (the fuzzy pinyin keys and the saved presets with
    /// them).
    static var inputPageKeys: [ConfigKey] { (inputSpecs + fuzzySpecs).map(\.key) }
}
