// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// include/zy_voice_overlay.h: the functions the shared C++ voice service calls, from any thread.
// None of them waits for the main thread.

import AppKit
import Foundation
import ZhiyiVoiceOverlayC
import os

/// What a `zy_voice_overlay*` points at.
final class VoiceOverlayHandle: Sendable {
    private struct Callback {
        var function: zy_voice_overlay_stop_fn?
        var context: UnsafeMutableRawPointer?
        var stopped = false
    }

    let store = VoiceOverlayStore()
    private let callback: OSAllocatedUnfairLock<Callback>
    /// Made with the window, the first time something is to be shown.
    @MainActor private(set) var controller: VoiceOverlayController?

    /// What the window and the system are; the tests replace them. Without a presenter no window is
    /// ever made: only the running input method gives the real one
    /// (`zy_voice_overlay_enable_window`), so that no test, self-test or headless run can show a
    /// bar even when it links these sources.
    @MainActor static var makePresenter: (() -> any VoiceOverlayPresenting)?
    @MainActor static var makeEnvironment: () -> VoiceOverlayEnvironment = { .system }

    init(function: zy_voice_overlay_stop_fn?, context: UnsafeMutableRawPointer?) {
        callback = OSAllocatedUnfairLock(uncheckedState: Callback(function: function, context: context))
    }

    func change(_ body: @Sendable (inout VoiceOverlayState) -> Bool) {
        guard store.update(body) else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.updateWindow() }
        }
    }

    func stop() {
        callback.withLockUnchecked { $0 = Callback(function: nil, context: nil, stopped: true) }
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.tearDown() }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.tearDown() }
            }
        }
    }

    @MainActor
    private func tearDown() {
        controller?.teardown()
        controller = nil
    }

    @MainActor
    private func updateWindow() {
        if callback.withLockUnchecked({ $0.stopped }) { return }
        if controller == nil {
            // Nothing to show yet: no window is made for it (update_config, hide).
            // One locked step: reading the state and clearing the queued mark separately would
            // lose a show that arrives between them.
            guard store.takeForUpdate().mode != .hidden, let makePresenter = Self.makePresenter else { return }
            let presenter = makePresenter()
            presenter.view.onStopClicked = { [weak self] in self?.stopClicked() }
            controller = VoiceOverlayController(store: store, presenter: presenter,
                                                environment: Self.makeEnvironment())
        }
        controller?.apply()
    }

    @MainActor
    private func stopClicked() {
        // A click on a bar that the service has already moved on from (its update is queued) is
        // dropped: the button is only there while listening.
        guard store.state.mode == .listening else { return }
        let target = callback.withLockUnchecked { $0 }
        target.function?(target.context)
    }
}

private func handle(_ overlay: OpaquePointer?) -> VoiceOverlayHandle? {
    guard let overlay else { return nil }
    return Unmanaged<VoiceOverlayHandle>.fromOpaque(UnsafeRawPointer(overlay)).takeUnretainedValue()
}

@_cdecl("zy_voice_overlay_enable_window")
public func zyVoiceOverlayEnableWindow() {
    @Sendable func enable() {
        MainActor.assumeIsolated { VoiceOverlayHandle.makePresenter = { VoiceOverlayPanel() } }
    }
    if Thread.isMainThread {
        enable()
    } else {
        DispatchQueue.main.async(execute: enable)
    }
}

@_cdecl("zy_voice_overlay_start")
public func zyVoiceOverlayStart(_ stopClicked: zy_voice_overlay_stop_fn?,
                                _ context: UnsafeMutableRawPointer?) -> OpaquePointer? {
    let object = VoiceOverlayHandle(function: stopClicked, context: context)
    return OpaquePointer(Unmanaged.passRetained(object).toOpaque())
}

@_cdecl("zy_voice_overlay_stop")
public func zyVoiceOverlayStop(_ overlay: OpaquePointer?) {
    guard let overlay else { return }
    let object = Unmanaged<VoiceOverlayHandle>.fromOpaque(UnsafeRawPointer(overlay)).takeRetainedValue()
    object.stop()
}

@_cdecl("zy_voice_overlay_update_config")
public func zyVoiceOverlayUpdateConfig(_ overlay: OpaquePointer?, _ uiLanguage: UnsafePointer<CChar>?,
                                       _ theme: UnsafePointer<zy_voice_overlay_theme>?,
                                       _ fontFamily: UnsafePointer<CChar>?) {
    var config = VoiceOverlayConfig()
    if let uiLanguage { config.uiLanguage = String(cString: uiLanguage) }
    if let theme {
        let t = theme.pointee
        config.theme = VoiceOverlayPalette(
            background: t.background & 0xffffff, border: t.border & 0xffffff, text: t.text & 0xffffff,
            commentText: t.comment_text & 0xffffff, accent: t.accent & 0xffffff,
            accentText: t.accent_text & 0xffffff)
    }
    if let fontFamily { config.fontFamily = String(cString: fontFamily) }
    let copied = config
    handle(overlay)?.change { state in
        guard state.config != copied else { return false }
        state.config = copied
        return state.mode != .hidden
    }
}

@_cdecl("zy_voice_overlay_show_listening")
public func zyVoiceOverlayShowListening(_ overlay: OpaquePointer?) {
    handle(overlay)?.change { $0.showListening() }
}

@_cdecl("zy_voice_overlay_add_level")
public func zyVoiceOverlayAddLevel(_ overlay: OpaquePointer?, _ level: Float, _ speaking: Bool) {
    // The animation reads it; no update is queued.
    handle(overlay)?.change { state in
        state.addLevel(level, speaking: speaking)
        return false
    }
}

@_cdecl("zy_voice_overlay_show_partial")
public func zyVoiceOverlayShowPartial(_ overlay: OpaquePointer?, _ utf8: UnsafePointer<CChar>?, _ length: Int) {
    var text = ""
    if let utf8, length > 0 {
        text = utf8.withMemoryRebound(to: UInt8.self, capacity: length) {
            // Bytes that are not UTF-8 become U+FFFD.
            String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self)
        }
    }
    let copied = text
    handle(overlay)?.change { $0.showPartial(copied) }
}

@_cdecl("zy_voice_overlay_show_time_left")
public func zyVoiceOverlayShowTimeLeft(_ overlay: OpaquePointer?, _ seconds: Int32) {
    handle(overlay)?.change { $0.showTimeLeft(seconds >= 0 ? Int(seconds) : nil) }
}

@_cdecl("zy_voice_overlay_show_recognizing")
public func zyVoiceOverlayShowRecognizing(_ overlay: OpaquePointer?) {
    handle(overlay)?.change { $0.showRecognizing() }
}

@_cdecl("zy_voice_overlay_show_recognizing_plugin")
public func zyVoiceOverlayShowRecognizingPlugin(_ overlay: OpaquePointer?, _ name: UnsafePointer<CChar>?,
                                                _ length: Int, _ seconds: Int32, _ keepText: Bool) {
    var text = ""
    if let name, length > 0 {
        text = name.withMemoryRebound(to: UInt8.self, capacity: length) {
            String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self)
        }
    }
    let wait = VoiceOverlayWait(name: text, seconds: max(Int(seconds), 0))
    handle(overlay)?.change { $0.showRecognizing(plugin: wait, keepText: keepText) }
}

@_cdecl("zy_voice_overlay_show_message")
public func zyVoiceOverlayShowMessage(_ overlay: OpaquePointer?, _ message: Int32) {
    guard let shown = VoiceOverlayMessage(rawValue: message) else { return }
    handle(overlay)?.change { $0.showMessage(shown) }
}

@_cdecl("zy_voice_overlay_show_trouble")
public func zyVoiceOverlayShowTrouble(_ overlay: OpaquePointer?, _ message: Int32, _ utf8: UnsafePointer<CChar>?,
                                      _ length: Int) {
    guard let shown = VoiceOverlayMessage(rawValue: message) else { return }
    var text = ""
    if let utf8, length > 0 {
        text = utf8.withMemoryRebound(to: UInt8.self, capacity: length) {
            String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self)
        }
    }
    let trouble = text
    handle(overlay)?.change { $0.showMessage(shown, trouble: trouble) }
}

@_cdecl("zy_voice_overlay_hide")
public func zyVoiceOverlayHide(_ overlay: OpaquePointer?) {
    handle(overlay)?.change { $0.hide() }
}

@_cdecl("zy_voice_overlay_set_anchor")
public func zyVoiceOverlaySetAnchor(_ overlay: OpaquePointer?, _ x: Double, _ y: Double, _ width: Double,
                                    _ height: Double, _ clientWindowLevel: Int32) {
    let anchor = VoiceOverlayAnchor(x: x, y: y, width: width, height: height,
                                    clientWindowLevel: Int(clientWindowLevel))
    handle(overlay)?.change { state in
        guard state.anchor != anchor else { return false }
        state.anchor = anchor
        return state.mode != .hidden
    }
}
