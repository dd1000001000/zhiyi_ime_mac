// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What only AppEnvironment wires, and so no other check sees (build_and_check.sh runs this with
// --wiring-check): its adapters ask the keyboard's state, and the system's changes reach the one
// that is active. The real engine; made-up devices, keyboard, input box, window and indicator.

import Foundation
import ZhiyiBridge

@MainActor
enum WiringCheck {
    private final class Window: ConfigurableCandidateWindow {
        var isVisible: Bool { false }
        var displayedCandidateCount: Int { 0 }
        var supportsExpandedPanel: Bool { false }
        func configure(style: CandidateStyle, catalog: ThemeCatalog) {}
        func update(_ content: CandidateWindowContent) {}
        func show(caretRect: CGRect, clientWindowLevel: Int) {}
        func move(toCaretRect caretRect: CGRect) {}
        func hide() {}
        func resetPlacement() {}
        func setHandlers(owner: AnyObject, onCandidateSelected: @escaping @MainActor (Int) -> Void,
                         onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                         onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                         onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {}
        func clearHandlers(owner: AnyObject) {}
    }

    private final class Indicator: StatusIndicator {
        func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) {}
        func showLanguage(_ language: Language, caretRect: CGRect, clientWindowLevel: Int, duration: TimeInterval) {}
        func hide() {}
    }

    /// An input box that stays empty: nothing here types.
    private final class Field: TextClient {
        var bundleIdentifier: String? { "wiring.field" }
        var clientIdentifier: String? { "wiring-field-1" }
        var windowLevel: Int { 0 }
        var isSecureInputActive: Bool { false }
        func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
        func markedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
        func text(in range: NSRange) -> String? { range.length == 0 ? "" : nil }
        func lineRect(forCharacterIndex index: Int) -> CGRect? { CGRect(x: 100, y: 400, width: 1, height: 18) }
        var documentLength: Int? { 0 }
        func moveCaret(to location: Int) -> Bool { location == 0 }
        func retype(_ text: String, endingAt location: Int) -> Bool { false }
        func insertText(_ text: String, replacementRange: NSRange) {}
        func setMarkedText(_ text: MarkedText, replacementRange: NSRange) {}
        func clearMarkedText() {}
    }

    private final class Keyboard {
        var held: ModifierFlags = []
    }

    private static var micOpen: Bool { ZYTVoiceWorld.report()["mic_open"] as? Bool == true }

    /// The main run loop runs (the adapter's timers) until `condition`, for `seconds` at most. Less
    /// than the 5 s after which the recorder gives up a silent microphone by itself.
    private static func wait(seconds: Double = 3, _ condition: () -> Bool) -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            if Date() >= deadline { return false }
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
        }
        return true
    }

    static func run(identity: Result<ProductIdentity, IdentityError>, dataDirectory: URL?) -> Int32 {
        guard case .success(let identity) = identity,
              ProcessInfo.processInfo.environment["ZHIYI_HOME"] != nil else {
            FileHandle.standardError.write(Data("wiring-check: no identity, or ZHIYI_HOME not set\n".utf8))
            return 2
        }
        let host = ServiceHost(identity: identity, dataDirectory: dataDirectory)
        host.voiceDevices = ZYTVoiceWorld.devices()
        guard host.start(backgroundWorkers: false) else {
            FileHandle.standardError.write(Data("wiring-check: the engine did not start\n".utf8))
            return 2
        }
        ZYTVoiceWorld.installModels()

        var failures = 0
        func check(_ passed: Bool, _ what: String) {
            if !passed { failures += 1 }
            print("\(passed ? "ok  " : "FAIL")  \(what)")
        }

        let keyboard = Keyboard()
        let environment = AppEnvironment(identity: identity, host: host, window: Window(),
                                         indicator: Indicator(), modifierState: { keyboard.held }, mouseClicks: { 0 })
        environment.loadConfiguration()
        let field = Field()
        let adapter = environment.makeAdapter()
        adapter.activate(client: field)

        // The right Control, held to speak (the caller's settings).
        func rightControl(down: Bool) {
            keyboard.held = down ? [.control, .rightControl] : []
            _ = adapter.handleFlagsChanged(ModifierEvent(keyCode: 62, flags: keyboard.held), client: field)
        }

        rightControl(down: true)
        check(wait { micOpen }, "a held voice modifier records")
        keyboard.held = []  // released, and no event says so
        check(wait { !micOpen }, "an adapter of the environment asks what the keyboard holds")
        _ = wait { !adapter.isVoiceActive }
        rightControl(down: false)  // late

        rightControl(down: true)
        check(wait { micOpen }, "it records again")
        environment.systemDidChange(.spaceChanged)
        check(!micOpen && !adapter.isVoiceActive,
              "a change of the system reaches the active adapter: its recording is dropped")
        rightControl(down: false)

        environment.closeAllAdapters()
        host.stop()
        print("wiring: \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
