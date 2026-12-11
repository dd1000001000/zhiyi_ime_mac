// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window that allows a model plugin (App/PluginConfirmation.swift): not allowing is the default,
// every way of leaving it answers once, and only the Allow button says yes. No window is put on
// screen here (`present` is replaced).

import AppKit

@MainActor
func registerPluginConfirmationTests() {
    final class Answers {
        var all: [Bool] = []
    }

    func text() -> PluginQuestionText {
        PluginQuestionText(title: "title", message: "line one\nline two", signature: "signed", allow: "Allow",
                           refuse: "Don't Allow")
    }

    func opened() -> (PluginConfirmation, Answers) {
        _ = NSApplication.shared
        let confirmation = PluginConfirmation()
        confirmation.present = { _ in }
        let answers = Answers()
        confirmation.ask(text()) { answers.all.append($0) }
        return (confirmation, answers)
    }

    TestKit.test("plugin question: Return is not allowing, and the button says so") {
        let (confirmation, answers) = opened()
        TestKit.expectEqual(confirmation.refuseButton?.keyEquivalent, "\r")
        TestKit.expectEqual(confirmation.allowButton?.keyEquivalent, "")
        TestKit.expectEqual(confirmation.panel?.title, "title")
        TestKit.expect(confirmation.panel?.initialFirstResponder === confirmation.refuseButton)
        TestKit.expect(confirmation.panel?.isVisible == false)
        confirmation.refuseButton?.performClick(nil)
        TestKit.expectEqual(answers.all, [false])
        TestKit.expect(confirmation.panel == nil)
    }

    TestKit.test("plugin question: only the Allow button allows") {
        let (confirmation, answers) = opened()
        let allow = confirmation.allowButton
        allow?.performClick(nil)
        allow?.performClick(nil)  // the window is gone: nothing more is answered
        TestKit.expectEqual(answers.all, [true])
    }

    TestKit.test("plugin question: closing, Escape and withdrawing are no") {
        var (confirmation, answers) = opened()
        confirmation.panel?.close()
        TestKit.expectEqual(answers.all, [false])
        (confirmation, answers) = opened()
        confirmation.panel?.contentView?.cancelOperation(nil)
        TestKit.expectEqual(answers.all, [false])
        (confirmation, answers) = opened()
        confirmation.withdraw()
        confirmation.withdraw()
        TestKit.expectEqual(answers.all, [false])
    }

    TestKit.test("plugin question: a new question answers the open one with no") {
        let (confirmation, first) = opened()
        let second = Answers()
        confirmation.ask(text()) { second.all.append($0) }
        TestKit.expectEqual(first.all, [false])
        TestKit.expectEqual(second.all, [])
        confirmation.allowButton?.performClick(nil)
        TestKit.expectEqual(first.all, [false])
        TestKit.expectEqual(second.all, [true])
    }

    TestKit.test("plugin question: what the signature line says") {
        func line(_ state: String, signer: String = "", team: String = "", quarantined: Bool = false) -> String {
            PluginQuestionText.signatureLine(state: state, signer: signer, team: team, quarantined: quarantined,
                                             chinese: false)
        }
        TestKit.expectEqual(line(""), "")
        TestKit.expect(line("unsigned").contains("not signed"))
        TestKit.expect(line("adhoc").contains("ad-hoc"))
        TestKit.expect(line("untrusted").contains("Apple did not issue"))
        TestKit.expect(!line("untrusted", signer: "Someone", team: "ABC").contains("Someone"))
        TestKit.expect(!line("untrusted", signer: "Someone", team: "ABC").contains("ABC"))
        TestKit.expect(line("broken").contains("invalid"))
        TestKit.expect(line("something new").contains("invalid"))
        TestKit.expect(line("apple").contains("part of macOS"))
        TestKit.expect(line("signed", signer: "Someone", team: "ABC").contains("Someone (team ABC)"))
        TestKit.expect(line("unsigned", quarantined: true).contains("downloaded"))
        TestKit.expect(line("signed", signer: "Someone").contains("not the scripts or data"))
        TestKit.expect(PluginQuestionText.signatureLine(state: "unsigned", signer: "", team: "", quarantined: false,
                                                        chinese: true).contains("未签名"))
    }
}
