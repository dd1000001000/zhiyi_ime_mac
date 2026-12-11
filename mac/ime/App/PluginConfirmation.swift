// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window in which a model plugin is allowed to run (ZYBService.pluginQuestionHandler). The
// settings program only asks for the confirmation; the question is shown and answered here, in the
// input method's own window, because the answer lets the input method give typed text and the
// microphone to a program. Not allowing is the default: Return, Escape and the close button are all
// no, and only the other button says yes.

import AppKit

/// What the window shows.
struct PluginQuestionText: Equatable {
    var title: String
    /// The whole question; shown where it can be scrolled.
    var message: String
    /// The code signature of the program that would be started, "" for none. Not part of
    /// `message`: no text of a plugin's can stand in its place.
    var signature: String
    var allow: String
    var refuse: String

    static func signatureLine(state: String, signer: String, team: String, quarantined: Bool,
                              chinese: Bool) -> String {
        if state.isEmpty { return "" }
        var line: String
        switch state {
        case "apple":
            line = chinese ? "代码签名：macOS 自带的程序" : "Code signature: part of macOS"
        case "signed":
            var who = signer.isEmpty ? (chinese ? "未知的签名者" : "an unknown signer") : signer
            if !team.isEmpty { who += chinese ? "（团队 \(team)）" : " (team \(team))" }
            line = (chinese ? "代码签名：" : "Code signature: ") + who
        case "untrusted":
            line = chinese ? "代码签名：证书不是 Apple 签发的，无法确认签名者是谁"
                           : "Code signature: a certificate Apple did not issue, so who signed it cannot be told"
        case "adhoc":
            line = chinese ? "代码签名：没有签名者身份（ad-hoc）" : "Code signature: no signer identity (ad-hoc)"
        case "unsigned":
            line = chinese ? "代码签名：未签名" : "Code signature: not signed"
        default:
            line = chinese ? "代码签名：无效或无法读取" : "Code signature: invalid or unreadable"
        }
        if quarantined { line += chinese ? "\n这个程序带有“从网络下载”的标记。" : "\nThis program is marked as downloaded." }
        line += chinese ? "\n签名只说明被启动的这个程序文件，不包括它读取的脚本和数据。"
                        : "\nThe signature covers only the program that is started, not the scripts or data it reads."
        return line
    }
}

/// One question at a time.
@MainActor
final class PluginConfirmation: NSObject, NSWindowDelegate {
    private(set) var panel: NSPanel?
    private(set) var allowButton: NSButton?
    private(set) var refuseButton: NSButton?
    private var answer: ((Bool) -> Void)?
    /// Puts the window on screen. Tests replace it.
    var present: @MainActor (NSPanel) -> Void = { panel in
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
    }

    func ask(_ text: PluginQuestionText, answer: @escaping (Bool) -> Void) {
        finish(false)  // a window still open was not answered: no
        self.answer = answer

        let size = NSSize(width: 520, height: 440)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.title = text.title
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self

        let scroll = NSTextView.scrollableTextView()
        if let body = scroll.documentView as? NSTextView {
            body.string = text.message
            body.isEditable = false
            body.isSelectable = true
            body.font = .systemFont(ofSize: NSFont.systemFontSize)
            body.textContainerInset = NSSize(width: 6, height: 6)
        }
        scroll.borderType = .bezelBorder

        let signature = NSTextField(wrappingLabelWithString: text.signature)
        signature.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        signature.isSelectable = true
        signature.isHidden = text.signature.isEmpty

        let refuse = NSButton(title: text.refuse, target: self, action: #selector(refusePressed))
        refuse.keyEquivalent = "\r"
        let allow = NSButton(title: text.allow, target: self, action: #selector(allowPressed))
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [space, allow, refuse])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [scroll, signature, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = EscapingView(frame: NSRect(origin: .zero, size: size))
        content.escape = { [weak self] in self?.finish(false) }
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            signature.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            content.widthAnchor.constraint(equalToConstant: size.width),
            content.heightAnchor.constraint(equalToConstant: size.height),
        ])
        panel.contentView = content
        panel.initialFirstResponder = refuse

        self.panel = panel
        allowButton = allow
        refuseButton = refuse
        present(panel)
    }

    /// The question is not waiting any more: the window goes.
    func withdraw() { finish(false) }

    @objc private func allowPressed() { finish(true) }
    @objc private func refusePressed() { finish(false) }

    func windowWillClose(_ notification: Notification) { finish(false) }

    private func finish(_ yes: Bool) {
        guard let reply = answer else { return }
        answer = nil
        let window = panel
        panel = nil
        allowButton = nil
        refuseButton = nil
        window?.delegate = nil
        window?.orderOut(nil)
        reply(yes)
    }

    private final class EscapingView: NSView {
        var escape: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { escape?() }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.keyCode == 53 {  // Escape
                escape?()
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
    }
}
