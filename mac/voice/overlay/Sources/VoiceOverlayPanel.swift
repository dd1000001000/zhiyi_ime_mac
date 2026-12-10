// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window of the voice bar: a non-activating NSPanel that never becomes key or main, so the
// application being typed in keeps the focus, and that joins every space, full-screen ones too.

import AppKit
import Foundation

/// What the controller needs of the window (the tests give one that shows nothing).
@MainActor
protocol VoiceOverlayPresenting: AnyObject {
    var view: VoiceOverlayView { get }
    /// Puts the window at `frame` and orders it front.
    func present(frame: CGRect, level: Int)
    /// Moves a presented window (an animation frame).
    func move(frame: CGRect)
    func dismiss()
}

@MainActor
final class VoiceOverlayPanel: NSPanel, VoiceOverlayPresenting {
    let view = VoiceOverlayView(frame: CGRect(x: 0, y: 0, width: VoiceOverlayMetrics.barWidth,
                                              height: VoiceOverlayMetrics.barHeight))

    /// Above floating windows and the Dock; a client window that is higher raises it further.
    static let minimumLevel = NSWindow.Level.statusBar.rawValue

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: VoiceOverlayMetrics.barWidth,
                                       height: VoiceOverlayMetrics.barHeight),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        worksWhenModal = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        // `.transient`, not `.stationary`: see CandidatePanel.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = NSWindow.Level(rawValue: Self.minimumLevel)
        setAccessibilityLabel("Zhiyi IME Voice")
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func present(frame: CGRect, level: Int) {
        self.level = NSWindow.Level(rawValue: level)
        move(frame: frame)
        orderFrontRegardless()
    }

    func move(frame newFrame: CGRect) {
        guard newFrame != frame else { return }
        let resized = newFrame.size != frame.size
        setFrame(newFrame, display: true)
        if resized { invalidateShadow() }
    }

    func dismiss() {
        orderOut(nil)
    }
}
