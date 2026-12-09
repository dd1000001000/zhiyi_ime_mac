// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The recording of a switch key box: while it records, a local event monitor of this app sees the
// keys before the window, its menus or an input method would act on them, and gives them to
// KeyRecording (Core), which decides. Only events on their way to this app are seen; a shortcut
// macOS takes first (Control+Space for the input sources, by default) never arrives, and the
// release of its modifier must not be taken as a tap of it: the session's count of seconds since
// the last key down says that a key was pressed. It needs no permission (neither Input Monitoring
// nor Accessibility) and tells nothing about which key. A key with Command goes on to the app, so
// that Command+Q and Command+W still work. A click, or leaving the window or the app, ends the
// recording and keeps the key.

import AppKit
import CoreGraphics
import SwiftUI

extension KeyboardActivity {
    /// This login session's.
    static let system = KeyboardActivity(
        secondsSinceKeyDown: { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) },
        uptime: { ProcessInfo.processInfo.systemUptime })
}

@MainActor
final class KeyRecorder: ObservableObject {
    /// The box that records now.
    @Published private(set) var slot: SwitchSlot?
    /// Why the last key was not taken.
    @Published private(set) var rejection: KeyRecording.Rejection?
    private var recording = KeyRecording()
    private var taken: (@MainActor (SwitchSlot, KeyChoice) -> Void)?
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []
    private let activity: KeyboardActivity

    init(activity: KeyboardActivity = .system) {
        self.activity = activity
    }

    /// What a click on a box does: records its key and gives it to `editor`.
    func record(_ slot: SwitchSlot, into editor: SwitchKeysEditor, in model: ConfigModel) {
        editor.dismissRefusal()
        start(slot) { slot, pressed in editor.choose(slot, pressed, in: model) }
    }

    /// Records the key of `newSlot`; `taken` gets the key when one is pressed.
    func start(_ newSlot: SwitchSlot, flags: UInt = NSEvent.modifierFlags.rawValue,
               taken: @escaping @MainActor (SwitchSlot, KeyChoice) -> Void) {
        stop()
        slot = newSlot
        recording = KeyRecording(flags: flags)
        self.taken = taken
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let type = event.type
            let isKey = type == .keyDown || type == .flagsChanged
            let keyCode: UInt16 = isKey ? event.keyCode : 0
            let flags = event.modifierFlags.rawValue
            let isRepeat = type == .keyDown && event.isARepeat
            let time = event.timestamp
            let swallowed = MainActor.assumeIsolated {
                self?.handle(type, keyCode: keyCode, flags: flags, isRepeat: isRepeat, time: time) ?? false
            }
            return swallowed ? nil : event
        }
        for name in [NSApplication.didResignActiveNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            })
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        taken = nil
        slot = nil
        rejection = nil
    }

    /// One event while recording; true when it goes no further.
    private func handle(_ type: NSEvent.EventType, keyCode: UInt16, flags: UInt, isRepeat: Bool,
                        time: TimeInterval) -> Bool {
        guard let recordingSlot = slot else { return false }
        let step: KeyRecording.Step
        let swallowed: Bool
        switch type {
        case .keyDown:
            step = recording.keyDown(keyCode: keyCode, flags: flags, isRepeat: isRepeat)
            swallowed = flags & KeyRecording.Flag.command == 0
        case .flagsChanged:
            step = recording.flagsChanged(keyCode: keyCode, flags: flags, time: time,
                                          keyPressedSince: activity.keyPressed(since:))
            swallowed = false
        default:
            stop()
            return false
        }
        switch step {
        case .ignore:
            break
        case let .choose(choice):
            let done = taken
            stop()
            done?(recordingSlot, choice)
        case .cancel:
            stop()
        case let .reject(reason):
            rejection = reason
        }
        return swallowed
    }
}
