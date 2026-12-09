// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The box of a failed start (Adapter/StartFailure.swift has its text), the counterpart of the
// Windows server's MessageBoxW. A system notice (CFUserNotification) and not a window of this
// process: it returns at once, so keys go on passing through to the applications while it is up,
// and it needs no activation of the input method.

import CoreFoundation
import Foundation

@MainActor
enum StartFailureAlert {
    static func show(title: String, message: String) {
        let status = CFUserNotificationDisplayNotice(
            0, kCFUserNotificationStopAlertLevel, nil, nil, nil, title as CFString, message as CFString,
            nil)
        if status != 0 { Log.error("the notice of the failed start was not shown") }
    }
}
