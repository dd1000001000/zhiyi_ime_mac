// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The IMKInputController of the input method: glue only. IMK makes one per input session
// (one per client application text field). Every callback converts what IMK gives into the
// adapter's types and calls the adapter (Adapter/InputAdapter.swift), which holds the behaviour:
// the key model, the composition model, the window and the indicator.
//
// All callbacks arrive on the main thread; `onMain` joins them to the @MainActor state. The class
// itself stays nonisolated because the IMK base class is not annotated, and so keeps no state of
// its own: everything lives in `ControllerState`, which is @MainActor.

import AppKit
import Foundation
import InputMethodKit
import ZhiyiBridge

/// An IMK client object (`sender`) on its way to the main actor. IMK hands it over on the main
/// thread and it is only used there; Swift cannot know that for an `Any`.
struct ClientToken: @unchecked Sendable {
    var value: Any?
}

@objc(ZhiyiInputController)
final class ZhiyiInputController: IMKInputController {
    private let state: ControllerState

    override init!(server: IMKServer!, delegate: Any!, client inputClient: Any!) {
        let token = ClientToken(value: inputClient)
        state = onMain { ControllerState(initialClient: token) }
        super.init(server: server, delegate: delegate, client: inputClient)
    }

    deinit {
        // inputControllerWillClose normally got here first; this is the net below it.
        let state = state
        DispatchQueue.main.async {
            MainActor.assumeIsolated { state.shutdown() }
        }
    }

    // MARK: Events

    /// keyDown and flagsChanged (the latter lets the engine see Shift / Control taps and Caps
    /// Lock). IMK has no key up. Recognising flagsChanged also stops IMK from committing the
    /// composition on a click elsewhere: the adapter detects that itself.
    override func recognizedEvents(_ sender: Any!) -> Int {
        Int(NSEvent.EventTypeMask([.keyDown, .flagsChanged]).rawValue)
    }

    override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
        guard let event else { return false }
        let type = event.type
        guard type == .keyDown || type == .flagsChanged else { return false }
        let keyCode = event.keyCode
        let flags = ModifierFlags(rawValue: event.modifierFlags.rawValue)
        // isARepeat is only defined for key events.
        let isRepeat = type == .keyDown && event.isARepeat
        let client = ClientToken(value: sender)
        let state = state
        return onMain {
            if type == .keyDown {
                return state.keyDown(KeyInput(keyCode: keyCode, flags: flags, isRepeat: isRepeat), client: client)
            }
            return state.flagsChanged(ModifierEvent(keyCode: keyCode, flags: flags), client: client)
        }
    }

    // MARK: Focus and composition

    override func activateServer(_ sender: Any!) {
        super.activateServer(sender)
        let client = ClientToken(value: sender)
        let state = state
        onMain { state.activate(client: client) }
    }

    override func deactivateServer(_ sender: Any!) {
        let client = ClientToken(value: sender)
        let state = state
        onMain { state.deactivate(client: client) }
        super.deactivateServer(sender)
    }

    /// The system wants the composition ended now (another input source, a click in applications
    /// that send it): the engine's commit as typed replaces the marked text.
    override func commitComposition(_ sender: Any!) {
        let client = ClientToken(value: sender)
        let state = state
        onMain { state.commitComposition(client: client) }
    }

    override func cancelComposition() {
        let client = ClientToken(value: self.client())
        let state = state
        onMain { state.cancelComposition(client: client) }
    }

    override func inputControllerWillClose() {
        let state = state
        onMain { state.shutdown() }
        super.inputControllerWillClose()
    }

    // MARK: Input mode

    /// The system's input mode of this input method was chosen (issue #62: Simplified `.Hans` or
    /// Traditional `.Hant`, Info.plist ComponentInputModeDict). IMK sends it with
    /// kTextServiceInputModePropertyTag; other tags go to IMK.
    override func setValue(_ value: Any!, forTag tag: Int, client sender: Any!) {
        guard tag == kTextServiceInputModePropertyTag, let mode = value as? String else {
            return super.setValue(value, forTag: tag, client: sender)
        }
        let client = ClientToken(value: sender)
        let state = state
        onMain { state.inputModeSelected(mode, client: client) }
    }

    // MARK: Menu

    override func menu() -> NSMenu! {
        let action = #selector(menuAction(_:))
        let state = state
        return onMain { state.makeMenu(action: action) }
    }

    /// A chosen menu item (IMK passes the info dictionary or the item).
    @objc func menuAction(_ sender: Any?) {
        let info = ClientToken(value: sender)
        let own = ClientToken(value: self.client())
        let state = state
        onMain { state.performMenuAction(info: info, ownClient: own) }
    }
}

/// The state of one controller, on the main actor.
@MainActor
final class ControllerState {
    private var adapter: InputAdapter?
    private var textClient: IMKTextClient?

    init(initialClient: ClientToken) {
        // No environment (the app delegate did not set it up): every key passes through.
        adapter = AppEnvironment.current?.makeAdapter()
        _ = bind(initialClient)
    }

    // MARK: Events

    func keyDown(_ key: KeyInput, client: ClientToken) -> Bool {
        guard let adapter, let client = bind(client) else { return false }
        return adapter.handleKeyDown(key, client: client)
    }

    func flagsChanged(_ event: ModifierEvent, client: ClientToken) -> Bool {
        guard let adapter, let client = bind(client) else { return false }
        return adapter.handleFlagsChanged(event, client: client)
    }

    func activate(client token: ClientToken) {
        guard let client = bind(token) else { return }
        // The key positions the shell translates are the ANSI ones.
        client.input.overrideKeyboard(withKeyboardNamed: IMKTextClient.keyboardLayout)
        adapter?.activate(client: client)
        showFailureNoticeIfNeeded(client)
    }

    func deactivate(client token: ClientToken) {
        if let client = bind(token) { adapter?.deactivate(client: client) }
    }

    func commitComposition(client token: ClientToken) {
        if let client = bind(token) { adapter?.commitComposition(client: client) }
    }

    func cancelComposition(client token: ClientToken) {
        if let client = bind(token) { adapter?.cancelComposition(client: client) }
    }

    /// The controller goes away: ends the composition and the session. Idempotent.
    func shutdown() {
        guard let adapter else { return }
        adapter.close()
        AppEnvironment.current?.forget(adapter)
        self.adapter = nil
        textClient = nil
    }

    func inputModeSelected(_ mode: String, client token: ClientToken) {
        adapter?.inputModeSelected(mode, client: bind(token))
    }

    // MARK: Menu

    func makeMenu(action: Selector) -> NSMenu? {
        guard let environment = AppEnvironment.current else { return nil }
        let status = (adapter?.session as? BridgeBackedSession)?.raw.status().imeStatus
            ?? environment.host.currentStatus()
        guard let status else { return nil }
        let items = environment.host.menuItems(for: status)
        return items.isEmpty ? nil : InputMethodMenu.make(items: items, action: action)
    }

    func performMenuAction(info: ClientToken, ownClient: ClientToken) {
        guard let command = InputMethodMenu.command(from: info.value),
              let environment = AppEnvironment.current else { return }
        switch command {
        // The Settings item has its own action (openSettingsAction); a command that arrives here
        // some other way opens the same nested settings program.
        case .exit, .about, .settings:
            environment.performApplicationCommand(command)
        default:
            let commandClient = ClientToken(value: InputMethodMenu.client(from: info.value))
            let client = bind(commandClient) ?? bind(ownClient)
            adapter?.performMenuCommand(command, client: client)
        }
    }

    // MARK: Helpers

    /// The wrapper of the client of this call. The same client object keeps its wrapper; a nil
    /// or foreign sender keeps the one before.
    private func bind(_ token: ClientToken) -> IMKTextClient? {
        if let current = textClient, current.isWrapping(token.value) { return current }
        if let fresh = IMKTextClient(sender: token.value) {
            textClient = fresh
            return fresh
        }
        return textClient
    }

    /// After a failed start every key passes through; say so once, by the caret.
    private func showFailureNoticeIfNeeded(_ client: IMKTextClient) {
        guard let environment = AppEnvironment.current, environment.host.takeFailureNotice() else { return }
        let name = environment.identity.displayName
        let message = systemPrefersChinese() ? "\(name)未能启动" : "\(name) failed to start"
        let caret = client.lineRect(forCharacterIndex: client.selectedRange().location) ?? .zero
        environment.indicator.show(message, caretRect: caret, clientWindowLevel: client.windowLevel)
    }
}
