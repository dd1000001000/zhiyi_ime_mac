// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Playground page's keys (Windows 1.9.3, settings/web_api_playground.cc): the switch of zhiyi-mcp,
// through which an AI app may see and change settings, and one switch per method. An AI app must not
// reach them, so they are in no table of the shared settings catalog. 高级模型's keys, on the same
// page, are SchemaUni.swift. See ConfigSchema.swift.

import Foundation

/// One method an AI app may call (settings/mcp_methods.cc, in its order).
struct McpMethod: Equatable, Sendable {
    let name: String
    /// It changes something.
    let write: Bool
    /// data/default.json has it on.
    let onByDefault: Bool

    var titleKey: String { "playground.mcp." + name }
    var descKey: String { titleKey + "_desc" }
    var key: ConfigKey { ConfigKey(McpKeys.methods + "." + name) }
}

enum McpKeys {
    private static let prefix = "playground.mcp."
    static let enable = ConfigKey(prefix + "enable")
    static let methods = prefix + "methods"
    /// Read only, without a control: how many changes the page shows first, and how many "more" adds.
    static let historyShown = ConfigKey(prefix + "history_shown")
    static let changesPerReply = ConfigKey(prefix + "changes_per_reply")

    /// How long the page waits for the changes (CONTROL_TIMEOUT_MS of web_api_playground.cc).
    static let historyTimeout: TimeInterval = 1.5

    /// The key of a method's switch.
    static func isMethod(_ key: ConfigKey) -> Bool { key.description.hasPrefix(methods + ".") }
}

extension ConfigSchema {
    static let mcpMethods: [McpMethod] = [
        McpMethod(name: "list_settings", write: false, onByDefault: true),
        McpMethod(name: "list_skins", write: false, onByDefault: true),
        McpMethod(name: "list_changes", write: false, onByDefault: true),
        McpMethod(name: "change_appearance", write: true, onByDefault: true),
        McpMethod(name: "use_skin", write: true, onByDefault: true),
        McpMethod(name: "change_typing", write: true, onByDefault: true),
        McpMethod(name: "change_keys", write: true, onByDefault: false),
        McpMethod(name: "change_languages", write: true, onByDefault: false),
        McpMethod(name: "change_voice", write: true, onByDefault: false),
        McpMethod(name: "change_translation", write: true, onByDefault: false),
        McpMethod(name: "change_models", write: true, onByDefault: false),
        McpMethod(name: "change_privacy", write: true, onByDefault: false),
        McpMethod(name: "change_system", write: true, onByDefault: false),
    ]

    static let playgroundSpecs: [ConfigKeySpec] =
        [.init(McpKeys.enable.description, .bool, default: .bool(false), from: .defaultsFile)]
        + mcpMethods.map { .init($0.key.description, .bool, default: .bool($0.onByDefault), from: .defaultsFile) }
        + uniSpecs
}
