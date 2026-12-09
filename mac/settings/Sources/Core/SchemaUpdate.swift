// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Updates page's key. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let updateSpecs: [ConfigKeySpec] = [
        // Whether the settings window looks for a new version when it opens (Config::update_notify).
        .init("update.notify", .bool, default: .bool(true), from: .defaultsFile),
    ]
}
