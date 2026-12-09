// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page's keys. See ConfigSchema.swift.

import Foundation

extension ConfigSchema {
    static let advancedSpecs: [ConfigKeySpec] = [
        .init("advanced.u_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "u_mode")),
        .init("advanced.v_mode", .bool, default: .bool(true), from: .engineCode(structName: "AdvancedConfig", member: "v_mode")),
    ]
}
