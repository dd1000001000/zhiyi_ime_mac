// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The keys of 高级模型 on the Playground page (settings/web_api_uni.cc): its switch, where it runs, and
// the switch of each function. Like zhiyi-mcp's, they are in no table of the shared settings catalog:
// an AI app cannot change them (which of the two models too, since Windows 1.9.5). The other numbers of playground.uni have no control, as on Windows.
// 混输 has no key of its own here: it is "mixed" in languages.cycle (Core/InputRules.swift).

import Foundation

enum AdvancedKeys {
    static let enable = ConfigKey("playground.uni.enable")
    /// The 0.5B or the 1.7B, for all functions (UniModelKind).
    static let model = ConfigKey("playground.uni.model")
    static let device = ConfigKey("playground.uni.device")
    /// macOS only as controls: Windows has the two numbers in the file only.
    static let threads = ConfigKey("playground.uni.cpu_threads")
    static let idleSeconds = ConfigKey("playground.uni.idle_seconds")
    static let correct = ConfigKey("playground.uni.correct.enable")
    static let memory = ConfigKey("playground.uni.memory.enable")
    static let modelAccess = ConfigKey("playground.uni.memory.model_access")
    static let choice = ConfigKey("playground.uni.choice.enable")
    static let predict = ConfigKey("playground.uni.predict.enable")
    /// How much text before the caret a plugin gets for 混输, 高级选词 and 高级联想 (ModelRole.contextKey).
    static let convertChars = ConfigKey("playground.uni.own_model.convert_chars")
    static let rankChars = ConfigKey("playground.uni.own_model.rank_chars")
    static let nextChars = ConfigKey("playground.uni.own_model.next_chars")
    /// Read only: what the 1.7B is loaded with; a test needs it.
    static let contextTokens = ConfigKey("playground.uni.large.context_tokens")
    /// Read only: slower than this on the speed line, the page advises against the function.
    static let correctSlow = ConfigKey("playground.uni.correct.slow_ms")
    static let choiceSlow = ConfigKey("playground.uni.choice.slow_ms")
}

extension ConfigSchema {
    /// mt::kMetalDevice and kCpuDevice; "" is only the default (none chosen yet).
    static let uniDevices = ["metal", "cpu"]
    /// What the input method may do with the notes by itself (自动记忆).
    static let uniModelAccess = ["read", "add", "edit"]

    static let uniSpecs: [ConfigKeySpec] = [
        .init(AdvancedKeys.enable.description, .bool, default: .bool(false), from: .defaultsFile),
        // config.h large_model(): any other value is the 0.5B.
        .init(AdvancedKeys.model.description, .choice(UniModelKind.allCases.map(\.rawValue)),
              default: .string(UniModelKind.small.rawValue), from: .defaultsFile),
        .init(AdvancedKeys.device.description, .choice([""] + uniDevices), default: .string(""), from: .defaultsFile),
        // config.cc keeps it within half the processors of the computer.
        .init(AdvancedKeys.threads.description, .int(1...64), default: .int(4), from: .defaultsFile),
        .init(AdvancedKeys.idleSeconds.description, .int(10...86400), default: .int(300), from: .defaultsFile),
        .init(AdvancedKeys.correct.description, .bool, default: .bool(false), from: .defaultsFile),
        .init(AdvancedKeys.memory.description, .bool, default: .bool(false), from: .defaultsFile),
        .init(AdvancedKeys.modelAccess.description, .choice(uniModelAccess), default: .string("read"), from: .defaultsFile),
        .init(AdvancedKeys.choice.description, .bool, default: .bool(false), from: .defaultsFile),
        .init(AdvancedKeys.predict.description, .bool, default: .bool(false), from: .defaultsFile),
        .init(AdvancedKeys.convertChars.description, .int(contextRange), default: .int(512), from: .defaultsFile),
        .init(AdvancedKeys.rankChars.description, .int(contextRange), default: .int(256), from: .defaultsFile),
        .init(AdvancedKeys.nextChars.description, .int(contextRange), default: .int(512), from: .defaultsFile),
    ]
}
