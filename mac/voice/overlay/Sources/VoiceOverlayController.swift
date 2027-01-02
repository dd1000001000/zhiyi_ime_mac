// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Brings the window up to date with the store, on the main thread: apply_state(), the animation
// timer and the message timer of server/src/voice_overlay.cc (Windows 1.9.4).

import AppKit
import Foundation

/// What the controller asks the system.
@MainActor
struct VoiceOverlayEnvironment {
    var screens: () -> [VoiceOverlayScreen]
    /// The index in `screens` of the screen with the keyboard focus.
    var focusedScreen: () -> Int?
    /// The system's first preferred language ("zh-Hant-TW", "en-US").
    var systemLocale: () -> String
    var messageDuration = VoiceOverlayMetrics.messageDuration

    static var system: VoiceOverlayEnvironment {
        VoiceOverlayEnvironment(
            screens: { NSScreen.screens.map { VoiceOverlayScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) } },
            focusedScreen: { NSScreen.main.flatMap { NSScreen.screens.firstIndex(of: $0) } },
            systemLocale: { Locale.preferredLanguages.first ?? "" })
    }
}

@MainActor
final class VoiceOverlayController {
    private let store: VoiceOverlayStore
    private let environment: VoiceOverlayEnvironment
    let presenter: any VoiceOverlayPresenting

    private var appliedSerial: UInt64 = 0
    private(set) var shownLevels = [Float](repeating: 0, count: voiceOverlayLevelCount)
    private(set) var phase: Double = 0
    private(set) var animationTimer: Timer?
    private(set) var messageTimer: Timer?

    init(store: VoiceOverlayStore, presenter: any VoiceOverlayPresenting, environment: VoiceOverlayEnvironment) {
        self.store = store
        self.presenter = presenter
        self.environment = environment
    }

    /// The state changed.
    func apply() {
        let state = store.takeForUpdate()
        guard state.mode != .hidden else {
            hideWindow()
            return
        }
        if state.serial != appliedSerial {
            appliedSerial = state.serial
            shownLevels = [Float](repeating: 0, count: voiceOverlayLevelCount)
            presenter.view.resetPointer()
            restartTimers(for: state)
        }
        guard let placed = render(state) else { return }
        presenter.present(frame: placed.frame, level: placed.level)
    }

    /// One animation frame.
    func tick() {
        let state = store.state
        // A change that is still queued is applied by its own update.
        guard state.mode != .hidden, state.serial == appliedSerial else { return }
        phase += VoiceOverlayMetrics.frameInterval
        if let placed = render(state) { presenter.move(frame: placed.frame) }
    }

    func teardown() {
        hideWindow()
    }

    private func hideWindow() {
        stopTimers()
        presenter.view.resetPointer()
        presenter.dismiss()
    }

    /// Gives the view its content and returns where the window goes (nil without a screen).
    private func render(_ state: VoiceOverlayState) -> (frame: CGRect, level: Int)? {
        shownLevels = voiceOverlaySmoothedLevels(wanted: state.levels, shown: shownLevels)
        var content = VoiceOverlayContent()
        content.mode = state.mode
        content.message = state.message
        content.trouble = state.mode == .message ? voiceOverlaySingleLine(state.trouble) : ""
        content.levels = shownLevels
        let showsText = state.mode == .listening || (state.mode == .recognizing && state.keepsText)
        content.partial = showsText ? voiceOverlaySingleLine(state.partial) : ""
        content.timeLeft = state.mode == .listening ? state.timeLeft : nil
        content.wait = state.mode == .recognizing ? state.wait : nil
        content.phase = phase
        content.theme = state.config.theme
        content.language = voiceOverlayLanguage(uiLanguage: state.config.uiLanguage,
                                                systemLocale: environment.systemLocale())
        content.fontFamily = state.config.fontFamily
        let width = presenter.view.apply(content)

        let screens = environment.screens()
        guard let index = voiceOverlayScreenIndex(caret: state.anchor?.caret, screens: screens,
                                                  focused: environment.focusedScreen()) else { return nil }
        let above = state.anchor.map { $0.clientWindowLevel + 1 } ?? VoiceOverlayPanel.minimumLevel
        return (voiceOverlayFrame(width: width, visibleFrame: screens[index].visibleFrame),
                max(above, VoiceOverlayPanel.minimumLevel))
    }

    private func stopTimers() {
        animationTimer?.invalidate()
        animationTimer = nil
        messageTimer?.invalidate()
        messageTimer = nil
    }

    private func restartTimers(for state: VoiceOverlayState) {
        stopTimers()
        // The common modes: the timers also run while a menu is open or something is dragged.
        if state.mode == .message {
            let serial = state.serial
            let timer = Timer(timeInterval: environment.messageDuration, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.messageExpired(serial: serial) }
            }
            RunLoop.main.add(timer, forMode: .common)
            messageTimer = timer
        } else {
            let timer = Timer(timeInterval: VoiceOverlayMetrics.frameInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            animationTimer = timer
        }
    }

    private func messageExpired(serial: UInt64) {
        if store.expireMessage(serial: serial) { hideWindow() }
    }
}
