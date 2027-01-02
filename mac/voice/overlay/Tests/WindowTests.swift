// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The C interface from C++ threads, the controller's timers, the clicks on the stop button and the
// window's properties. Nothing is ordered on the screen: the interface is given a presenter that
// only records, and the one real VoiceOverlayPanel made here is never presented.

import AppKit
import Foundation
import ZhiyiVoiceOverlayC
import ZhiyiVoiceOverlayCheckC

@MainActor
final class RecordingPresenter: VoiceOverlayPresenting {
    let view = VoiceOverlayView(frame: .zero)
    var visible = false
    var frame = CGRect.zero
    var level = 0
    var presents = 0
    var moves = 0

    func present(frame: CGRect, level: Int) {
        visible = true
        presents += 1
        self.level = level
        place(frame)
    }

    func move(frame: CGRect) {
        moves += 1
        place(frame)
    }

    func dismiss() { visible = false }

    private func place(_ frame: CGRect) {
        self.frame = frame
        view.frame = CGRect(origin: .zero, size: frame.size)
    }
}

/// The screens of the tests: a laptop's and one to its left.
let testScreens = [
    VoiceOverlayScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                       visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 874)),
    VoiceOverlayScreen(frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                       visibleFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1055)),
]

@MainActor
enum Fixture {
    static var presenters: [RecordingPresenter] = []
    static var clicks = 0
    /// Called by the stop button's function, after the count.
    static var onClick: (() -> Void)?

    static func install(messageDuration: TimeInterval = VoiceOverlayMetrics.messageDuration) {
        presenters = []
        clicks = 0
        onClick = nil
        VoiceOverlayHandle.makePresenter = {
            let presenter = RecordingPresenter()
            Fixture.presenters.append(presenter)
            return presenter
        }
        VoiceOverlayHandle.makeEnvironment = {
            VoiceOverlayEnvironment(screens: { testScreens }, focusedScreen: { 0 },
                                    systemLocale: { "zh-Hans-CN" }, messageDuration: messageDuration)
        }
    }

    static func start() -> OpaquePointer {
        zy_voice_overlay_start({ context in
            MainActor.assumeIsolated {
                Fixture.clicks += Int(bitPattern: context)
                Fixture.onClick?()
            }
        }, UnsafeMutableRawPointer(bitPattern: 1))!
    }

    static func pump(_ seconds: TimeInterval = 0.02) {
        let until = Date(timeIntervalSinceNow: seconds)
        repeat {
            _ = RunLoop.main.run(mode: .default, before: until)
        } while Date() < until
    }
}

@MainActor
func mouseEvent(_ type: NSEvent.EventType, view: NSView, at point: CGPoint) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                       windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
                       clickCount: 1, pressure: 1)!
}

@MainActor
func click(_ view: VoiceOverlayView, down: CGPoint, up: CGPoint? = nil) {
    view.mouseDown(with: mouseEvent(.leftMouseDown, view: view, at: down))
    view.mouseUp(with: mouseEvent(.leftMouseUp, view: view, at: up ?? down))
}

@MainActor
func registerWindowTests() {
    typealias T = TestKit
    let stop = VoiceOverlayMetrics.stopCenter(width: 236)

    // First: before any test installs a presenter.
    T.test("window: without zy_voice_overlay_enable_window there is none to make") {
        T.expect(VoiceOverlayHandle.makePresenter == nil, "no presenter by default")
        let before = NSApplication.shared.windows.count
        let overlay = zy_voice_overlay_start(nil, nil)!
        zy_voice_overlay_show_listening(overlay)
        Fixture.pump()
        zy_voice_overlay_show_message(overlay, 0)
        Fixture.pump()
        T.expectEqual(NSApplication.shared.windows.count, before)
        T.expect(VoiceOverlayHandle.makePresenter == nil, "starting and showing do not enable it")
        zy_voice_overlay_stop(overlay)
        Fixture.pump()
    }

    T.test("window: nothing is made until something is shown") {
        Fixture.install()
        let overlay = Fixture.start()
        zy_voice_overlay_update_config(overlay, "en-US", nil, nil)
        zy_voice_overlay_set_anchor(overlay, 10, 10, 1, 18, 0)
        zy_voice_overlay_add_level(overlay, 1, true)
        zy_voice_overlay_hide(overlay)
        zy_voice_overlay_show_partial(overlay, "x", 1)
        zy_voice_overlay_show_message(overlay, 99)
        zy_voice_overlay_show_message(overlay, -1)
        Fixture.pump()
        T.expectEqual(Fixture.presenters.count, 0)
        zy_voice_overlay_stop(overlay)
        zy_voice_overlay_stop(nil)
        zy_voice_overlay_show_listening(nil)
        Fixture.pump()
    }

    T.test("window: a recording from another thread, through every state") {
        Fixture.install()
        let overlay = Fixture.start()
        zy_overlay_check_recording(overlay, nil, 0)
        T.expectEqual(Fixture.presenters.count, 0, "nothing happens before the main thread runs")
        Fixture.pump(0.2)
        guard let window = Fixture.presenters.first else { T.expect(false, "no window"); return }
        T.expect(window.visible)
        T.expectEqual(window.frame, CGRect(x: 638, y: 142, width: 236, height: 52))
        T.expectEqual(window.level, NSWindow.Level.statusBar.rawValue)
        T.expectEqual(window.view.content.mode, .listening)
        T.expect(!window.view.content.english, "auto with a Chinese system")
        T.expectEqual(window.view.content.levels, [Float](repeating: 0.5, count: 22))
        T.expect(window.moves >= 2, "the animation runs: \(window.moves) frames in 0.2 s")

        // Levels fall back slowly when the speaker stops.
        for _ in 0..<22 { zy_voice_overlay_add_level(overlay, 0.9, false) }
        Fixture.pump(0.05)
        let fallen = window.view.content.levels[21]
        T.expect(fallen > 0 && fallen < 0.5, "falling: \(fallen)")

        // The text while speaking widens the bar; the caret on the other screen moves it.
        let text = "第一行\n第二行 👍"
        zy_voice_overlay_show_partial(overlay, text, text.utf8.count)
        zy_voice_overlay_set_anchor(overlay, -400, 300, 1, 18, 100)
        Fixture.pump()
        T.expectEqual(window.view.content.partial, "第一行 第二行 👍")
        T.expectEqual(window.view.fittedPartial, "第一行 第二行 👍")
        T.expectEqual(window.frame, CGRect(x: -1240, y: 72, width: 560, height: 52))
        T.expectEqual(window.level, 101, "above the client's window")

        zy_voice_overlay_update_config(overlay, "en-US", nil, nil)
        Fixture.pump()
        T.expect(window.view.content.english)
        T.expectEqual(window.view.content.mode, .listening, "the configuration keeps the state")
        zy_voice_overlay_update_config(overlay, "zh-TW", nil, nil)
        Fixture.pump()
        T.expectEqual(window.view.content.language, .traditional, "zh-TW: the Traditional table")
        zy_voice_overlay_update_config(overlay, "en-US", nil, nil)
        Fixture.pump()

        // The seconds left, at the stop button; the bar keeps its place and the animation goes on.
        zy_voice_overlay_show_time_left(overlay, 10)
        Fixture.pump()
        T.expectEqual(window.view.content.timeLeft, 10)
        T.expectEqual(window.frame.width, 560)
        let phase = window.view.content.phase
        zy_voice_overlay_show_partial(overlay, nil, 0)
        zy_voice_overlay_show_time_left(overlay, 9)
        Fixture.pump()
        T.expect(window.view.content.timeLeft == 9 && window.view.content.partial.isEmpty)
        T.expect(window.view.content.phase >= phase)
        T.expectEqual(window.frame.width, 236)
        zy_voice_overlay_show_time_left(overlay, -1)
        Fixture.pump()
        T.expect(window.view.content.timeLeft == nil)
        zy_voice_overlay_show_time_left(overlay, 8)

        zy_voice_overlay_show_recognizing(overlay)
        Fixture.pump(0.1)
        T.expect(window.view.content.timeLeft == nil, "only while listening")
        T.expectEqual(window.view.content.mode, .recognizing)
        T.expectEqual(window.frame.width, 236)
        T.expect(window.view.content.phase > 0)

        // A plugin: its name while recording, then the label with the seconds and the kept text.
        zy_voice_overlay_show_listening(overlay)
        zy_voice_overlay_show_partial(overlay, "so far", 6)
        zy_voice_overlay_show_recognizing_plugin(overlay, "Echo", 4, 3, true)
        Fixture.pump()
        T.expectEqual(window.view.content.wait, VoiceOverlayWait(name: "Echo", seconds: 3))
        T.expectEqual(window.view.recognizingLabel, "Recognizing 3 s · Echo · Esc cancels")
        T.expectEqual(window.view.fittedPartial, "so far")
        T.expect(window.view.content.timeLeft == nil, "a new recording clears it")
        T.expectEqual(window.frame.width, 560)
        zy_voice_overlay_show_recognizing(overlay)
        Fixture.pump()
        T.expect(window.view.content.wait == nil && window.view.content.partial.isEmpty)

        zy_voice_overlay_hide(overlay)
        Fixture.pump()
        T.expect(!window.visible)
        let moves = window.moves
        Fixture.pump(0.1)
        T.expectEqual(window.moves, moves, "no animation while hidden")

        zy_overlay_check_recording(overlay, "again", 0)
        Fixture.pump()
        T.expect(window.visible)
        T.expectEqual(Fixture.presenters.count, 1, "one window for the process's life")
        zy_voice_overlay_stop(overlay)
        T.expect(!window.visible, "stop on the main thread hides at once")
        Fixture.pump()
    }

    T.test("window: a message goes away by itself; a newer one gets its own time") {
        Fixture.install(messageDuration: 0.3)
        let overlay = Fixture.start()
        zy_voice_overlay_show_message(overlay, Int32(ZY_VOICE_MESSAGE_NO_SPEECH))
        Fixture.pump(0.2)
        guard let window = Fixture.presenters.first else { T.expect(false, "no window"); return }
        T.expect(window.visible)
        T.expectEqual(window.view.content.message, .noSpeech)
        zy_voice_overlay_show_message(overlay, Int32(ZY_VOICE_MESSAGE_FAILED))
        Fixture.pump(0.2)
        T.expect(window.visible, "0.4 s after the first, 0.2 s after the second")
        T.expectEqual(window.view.content.message, .failed)
        Fixture.pump(0.25)
        T.expect(!window.visible)
        // A message that is followed by a recording does not hide the recording.
        zy_voice_overlay_show_message(overlay, Int32(ZY_VOICE_MESSAGE_NO_TEXT))
        Fixture.pump(0.1)
        zy_voice_overlay_show_listening(overlay)
        Fixture.pump(0.35)
        T.expect(window.visible)
        T.expectEqual(window.view.content.mode, .listening)
        zy_voice_overlay_stop(overlay)
    }

    T.test("window: a text in the place of a message's words, and the text that was cut") {
        Fixture.install(messageDuration: 0.3)
        let overlay = Fixture.start()
        zy_voice_overlay_update_config(overlay, "en-US", nil, nil)
        let trouble = "⚠ Echo\nrecognizer: quota used up"
        zy_voice_overlay_show_trouble(overlay, 99, trouble, trouble.utf8.count)
        Fixture.pump()
        T.expectEqual(Fixture.presenters.count, 0, "a number that is no message is ignored")
        zy_voice_overlay_show_trouble(overlay, Int32(ZY_VOICE_MESSAGE_PLUGIN_FAILED), trouble, trouble.utf8.count)
        Fixture.pump()
        guard let window = Fixture.presenters.first else { T.expect(false, "no window"); return }
        T.expect(window.visible)
        T.expectEqual(window.view.content.message, .pluginFailed)
        T.expectEqual(window.view.messageText, "⚠ Echo recognizer: quota used up")
        // Too long: at most as wide as Windows's bar, with its start and its end.
        let long = "⚠ " + String(repeating: "Wide name ", count: 20) + ": quota used up"
        zy_voice_overlay_show_trouble(overlay, Int32(ZY_VOICE_MESSAGE_PLUGIN_FAILED), long, long.utf8.count)
        Fixture.pump()
        T.expect(window.frame.width <= 560 && window.frame.width > 520, "\(window.frame.width)")
        T.expect(window.view.messageText.hasPrefix("⚠ Wide name ")
                     && window.view.messageText.hasSuffix(": quota used up"), window.view.messageText)
        // Without a text the words, and nothing of the last one.
        zy_voice_overlay_show_trouble(overlay, Int32(ZY_VOICE_MESSAGE_PLUGIN_TIMEOUT), nil, 0)
        Fixture.pump()
        T.expectEqual(window.view.messageText, "The voice plugin did not answer in time")
        zy_voice_overlay_show_trouble(overlay, Int32(ZY_VOICE_MESSAGE_PLUGIN_FAILED), trouble, trouble.utf8.count)
        zy_voice_overlay_show_message(overlay, Int32(ZY_VOICE_MESSAGE_SHORTENED))
        Fixture.pump()
        T.expectEqual(window.view.messageText, "Too long, only the beginning was typed")
        zy_voice_overlay_show_trouble(overlay, Int32(ZY_VOICE_MESSAGE_PLUGIN_FAILED), trouble, trouble.utf8.count)
        Fixture.pump(0.5)
        T.expect(!window.visible, "it goes away as a message does")
        zy_voice_overlay_stop(overlay)
    }

    T.test("stop button: a click calls the function on the main thread, only while listening") {
        Fixture.install()
        let overlay = Fixture.start()
        zy_voice_overlay_show_listening(overlay)
        Fixture.pump()
        guard let view = Fixture.presenters.first?.view else { T.expect(false, "no window"); return }
        T.expect(view.acceptsFirstMouse(for: nil))
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 1)
        click(view, down: CGPoint(x: 100, y: 26))
        click(view, down: stop, up: CGPoint(x: 100, y: 26))
        click(view, down: CGPoint(x: 100, y: 26), up: stop)
        T.expectEqual(Fixture.clicks, 1, "pressed and released on the button")
        view.mouseDown(with: mouseEvent(.leftMouseDown, view: view, at: stop))
        T.expect(view.pressed)
        view.mouseMoved(with: mouseEvent(.mouseMoved, view: view, at: stop))
        T.expect(view.hover)
        view.mouseExited(with: mouseEvent(.mouseMoved, view: view, at: CGPoint(x: 300, y: 26)))
        T.expect(!view.hover && !view.pressed)

        // The service has moved on but the window is not updated yet.
        zy_voice_overlay_show_recognizing(overlay)
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 1)
        Fixture.pump()
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 1, "no button while recognizing")

        // With text the button is at the wide bar's end.
        zy_voice_overlay_show_listening(overlay)
        zy_voice_overlay_show_partial(overlay, "text", 4)
        Fixture.pump()
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 1)
        click(view, down: VoiceOverlayMetrics.stopCenter(width: 560))
        T.expectEqual(Fixture.clicks, 2)

        // What the service does in the function: the next state, or even stop.
        Fixture.onClick = { zy_voice_overlay_show_recognizing(overlay) }
        click(view, down: VoiceOverlayMetrics.stopCenter(width: 560))
        Fixture.pump()
        T.expectEqual(view.content.mode, .recognizing)
        zy_voice_overlay_show_listening(overlay)
        Fixture.pump()
        Fixture.onClick = { zy_voice_overlay_stop(overlay) }
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 4)
        T.expect(Fixture.presenters.first?.visible == false)
        click(view, down: stop)
        T.expectEqual(Fixture.clicks, 4, "never after stop")
        Fixture.pump()
    }

    T.test("threads: every function from C++ threads while the main thread waits for them") {
        Fixture.install()
        let overlay = Fixture.start()
        let calls = zy_overlay_check_hammer(overlay, 8, 500)
        T.expectEqual(calls, 8 * 500 * 12)
        zy_voice_overlay_show_message(overlay, Int32(ZY_VOICE_MESSAGE_NO_MODEL))
        Fixture.pump(0.1)
        T.expectEqual(Fixture.presenters.count, 1)
        T.expectEqual(Fixture.presenters.first?.view.content.mode, .message)
        T.expectEqual(Fixture.presenters.first?.view.content.message, .noModel)
        // Many changes before the main thread runs are one update.
        let before = Fixture.presenters.first?.presents ?? 0
        _ = zy_overlay_check_hammer(overlay, 4, 100)
        zy_overlay_check_recording(overlay, "latest", 0)
        Fixture.pump(0.01)
        T.expectEqual((Fixture.presenters.first?.presents ?? 0) - before, 1)
        T.expectEqual(Fixture.presenters.first?.view.content.partial, "latest")
        zy_overlay_check_stop_on_thread(overlay)
        Fixture.pump(0.05)
        T.expect(Fixture.presenters.first?.visible == false, "stop from another thread hides on the main thread")
    }

    T.test("stop: an update queued before it makes no window afterwards") {
        Fixture.install()
        let overlay = Fixture.start()
        zy_voice_overlay_show_listening(overlay)
        zy_voice_overlay_stop(overlay)
        Fixture.pump(0.05)
        T.expectEqual(Fixture.presenters.count, 0)
    }

    T.test("text: bytes that are not UTF-8 are replaced") {
        Fixture.install()
        let overlay = Fixture.start()
        zy_voice_overlay_show_listening(overlay)
        let bytes: [CChar] = [97, -1, 98, -28]  // a, FF, b, a cut character
        bytes.withUnsafeBufferPointer { zy_voice_overlay_show_partial(overlay, $0.baseAddress, $0.count) }
        Fixture.pump()
        T.expectEqual(Fixture.presenters.first?.view.content.partial, "a\u{FFFD}b\u{FFFD}")
        zy_voice_overlay_show_partial(overlay, nil, 0)
        Fixture.pump()
        T.expectEqual(Fixture.presenters.first?.view.content.partial, "")
        T.expectEqual(Fixture.presenters.first?.frame.width, 236)
        zy_voice_overlay_stop(overlay)
    }

    T.test("panel: never key or main, does not activate, over full screen; never ordered here") {
        let panel = VoiceOverlayPanel()
        T.expect(panel.styleMask.contains(.nonactivatingPanel))
        T.expect(panel.styleMask.contains(.borderless) && !panel.styleMask.contains(.titled))
        T.expect(!panel.canBecomeKey && !panel.canBecomeMain)
        T.expect(panel.becomesKeyOnlyIfNeeded && !panel.hidesOnDeactivate && !panel.ignoresMouseEvents)
        T.expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        T.expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        // A stationary window stays lost from full screen Spaces once one of them has closed.
        T.expect(panel.collectionBehavior.contains(.transient) && !panel.collectionBehavior.contains(.stationary))
        T.expectEqual(panel.level.rawValue, NSWindow.Level.statusBar.rawValue)
        T.expect(!panel.isOpaque && panel.hasShadow)
        T.expect(panel.contentView === panel.view)
        T.expect(panel.view.acceptsFirstMouse(for: nil))
        T.expect(!panel.view.needsPanelToBecomeKey && !panel.view.acceptsFirstResponder)
        T.expect(panel.view.hitTest(CGPoint(x: stop.x, y: 52 - stop.y)) === panel.view)
        var clicks = 0
        panel.view.onStopClicked = { clicks += 1 }
        var content = VoiceOverlayContent()
        content.mode = .listening
        panel.view.apply(content)
        click(panel.view, down: stop)
        T.expectEqual(clicks, 1, "a click in a window that is not key")
        panel.move(frame: CGRect(x: 10, y: 20, width: 560, height: 52))
        T.expectEqual(panel.view.frame.size, CGSize(width: 560, height: 52))
        T.expect(!panel.isVisible)
    }

    T.test("screen: this process has no window on it") {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = all.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == ProcessInfo.processInfo.processIdentifier }
        T.expectEqual(own.count, 0)
        T.expect(NSApplication.shared.windows.allSatisfy { !$0.isVisible })
    }
}
