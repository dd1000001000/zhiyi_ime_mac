// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Models page's keys (settings/web_api_models.cc; docs/model-plugins.md): the plugin of each
// row and how much text before the caret each model gets. The built-in translator's keys are the
// Learning page's (SchemaLearning.swift), the voice models' the Voice input page's
// (SchemaVoice.swift); the rows write them too (ModelRules). plugins.generation is the input
// method's own (it bumps it to have the plugins read again) and is never written here. See
// ConfigSchema.swift; the rules are ModelRules.swift.

import Foundation

extension ConfigSchema {
    /// What an older file may have; the menus write ModelRules.contextSteps.
    static let contextRange = 0...1024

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
        // The functions of 高级模型 served by a plugin (their rows are on its page).
        .init("plugins.convert", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "convert")),
        .init("plugins.correct", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "correct")),
        .init("plugins.remember", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "remember")),
        .init("plugins.advanced_rank", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "advanced_rank")),
        .init("plugins.advanced_next", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "advanced_next")),
        // The plugin kept while translation or voice input is off: the engine never reads it, the
        // switch puts it back (ModelRules.setFeatureEnabled, settings/models_util.h).
        .init("plugins.translate_paused", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "translate_paused")),
        .init("plugins.voice_paused", .pluginID, default: .string(""),
              from: .engineCode(structName: "PluginsConfig", member: "voice_paused")),
    ]

    static let modelsSpecs: [ConfigKeySpec] = contextSpecs + pluginSpecs
}
