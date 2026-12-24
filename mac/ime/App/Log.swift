// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method's log (os_log, the unified log). Nothing the user types may reach it: the
// message is a StaticString, so a typed text cannot be interpolated into it by mistake. `detail`
// is for error descriptions of the system or the engine's start-up (a file kind, an errno); it is
// logged private, which the unified log redacts unless the machine is set up to show it.

import Carbon.HIToolbox
import Foundation
import os

enum Log {
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "zhiyi.ime",
                                       category: "ime")

    static func info(_ message: StaticString, detail: String? = nil) {
        if let detail {
            logger.info("\(message, privacy: .public): \(detail, privacy: .private)")
        } else {
            logger.info("\(message, privacy: .public)")
        }
    }

    static func error(_ message: StaticString, detail: String? = nil) {
        if let detail {
            logger.error("\(message, privacy: .public): \(detail, privacy: .private)")
        } else {
            logger.error("\(message, privacy: .public)")
        }
    }

    /// Geometry only (character indexes and screen rectangles, never text): where the application
    /// said the caret is and where the candidate window went. Logged public, at debug level.
    /// Nothing in secure input: how far the caret moves tells how much was typed.
    static func geometry(_ message: @autoclosure () -> String,
                         isPrivate: () -> Bool = { IsSecureEventInputEnabled() }) {
        guard !isPrivate() else { return }
        let message = message()
        logger.debug("\(message, privacy: .public)")
    }
}
