// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page's keys (settings/web_api_models.cc; docs/model-plugins.md): the plugin of each
// row, how much text before the caret each model gets, and the built-in translator's and voice
// models' settings (SchemaLearning.swift, SchemaVoice.swift). plugins.generation is the input
// method's own (it bumps it to have the plugins read again) and is never written here. See
// ConfigSchema.swift; the rules are ModelRules.swift.

import Foundation

extension ConfigSchema {
    static let contextRange = 0...ModelRules.mostContext

    static let contextSpecs: [ConfigKeySpec] = [
        .init("context.rank", .int(contextRange), default: .int(128), from: .engineCode(structName: "ContextConfig", member: "rank")),
        .init("context.compose", .int(contextRange), default: .int(128),
              from: .engineCode(structName: "ContextConfig", member: "compose")),
        .init("context.next", .int(contextRange), default: .int(256), from: .engineCode(structName: "ContextConfig", member: "next")),
        .init("context.translate", .int(contextRange), default: .int(32),
              from: .engineCode(structName: "ContextConfig", member: "translate")),
    ]

    static let pluginSpecs: [ConfigKeySpec] = [
        .init("plugins.enable", .bool, default: .bool(false), from: .engineCode(structName: "PluginsConfig", member: "enable")),
        .init("plugins.rank", .pluginID, default: .string(""), from: .engineCode(structName: "PluginsConfig", member: "rank")),
        .init("plugins.compose", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "compose")),
        .init("plugins.next", .pluginID, default: .string(""), from: .engineCode(structName: "PluginsConfig", member: "next")),
        .init("plugins.translate", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "translate")),
        .init("plugins.voice", .pluginID, default: .string(""), from: .engineCode(structName: "PluginsConfig", member: "voice")),
    ]

    static let modelsSpecs: [ConfigKeySpec] = contextSpecs + pluginSpecs + translatorSpecs + voiceSpecs
}
