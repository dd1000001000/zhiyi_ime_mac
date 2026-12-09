// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the system says about the user having gone elsewhere, without any key and without any
// permission: NSWorkspace's notifications, which App/SystemEvents.swift turns into these values
// for `InputAdapter.systemDidChange`. Pure: Foundation only.

import Foundation

enum SystemChange: Equatable, Sendable {
    /// Another application, or the same one again, became the active one.
    case applicationActivated(bundleIdentifier: String?)
    /// An application was hidden or ended.
    case applicationGone(bundleIdentifier: String?)
    /// The user is on another Space (another desktop, a full-screen one included).
    case spaceChanged
    /// The displays went to sleep, or the login session was switched away from.
    case screenAway
}
