// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The punctuation card of each language's panel (Languages & input) and its table
// (settings/web/punct_drawer.js of Windows 1.9.0). What they do is Core/PunctuationLogic.swift
// (PunctuationController). The Windows table edits a
// cell on a click and puts the default back on a right click; here the right click (or a Control
// click) opens a menu with that. Tests/PunctuationViewTests.swift reads this file to check what
// each control calls, and Tests/alerts/ clicks the questions.

import AppKit
import SwiftUI

struct PunctuationSection: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var punctuation: PunctuationController
    var language: InputLanguage = .hans

    var body: some View {
        // A language's own panel of the Languages & input page (input_panels.js langHtml): each
        // language has its own table; the auto-pair switch is on the General page since 1.9.0.
        Section(text.tr("input.punct")) {
            if language == .hant {
                let preset = punctuation.hantPreset(of: model.document)
                VStack(alignment: .leading, spacing: 3) {
                    Picker(text.tr("input.hant_punct_preset"), selection: presetBinding) {
                        Text(text.tr("input.hant_punct_corner_marks")).tag("corner")
                        Text(text.tr("input.hant_punct_curly_marks")).tag("curly")
                        // Neither is lit once the six keys type something else.
                        if preset == "custom" { Text(text.tr("input.hant_punct_custom")).tag("custom") }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .disabled(punctuation.busy)
                    HintText(text.tr("input.hant_punct_preset_hint"))
                    if let failure = punctuation.presetFailure {
                        Text(failure.resolve(text.strings)).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                .searchAnchor("punctuation-preset")
            }
            if language == .english {
                HintText(text.tr(hintKey))
                    .searchAnchor("punctuation-en")
            } else {
                HintText(text.tr(hintKey))
                    .searchAnchor("punctuation")
            }
            HStack {
                Button(text.tr("punct.edit")) {
                    let sources = input.languages(input.state)
                    Task { await punctuation.open(language, copySources: sources) }
                }
                .disabled(punctuation.busy)
                Text(PunctuationController.status(of: model.document, language: language).resolve(text.strings))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hintKey: String {
        switch language {
        case .hans, .mixed: return "input.punct_zh_hans_hint"
        case .hant: return "input.punct_zh_hant_hint"
        case .english: return "input.punct_en_hint"
        }
    }

    private var presetBinding: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { punctuation.hantPreset(of: model.document) } },
                set: { chosen in MainActor.assumeIsolated {
                    guard chosen == "corner" || chosen == "curly" else { return }
                    Task { await punctuation.choosePreset(chosen) }
                } })
    }
}

/// The table and the reason it did not open. On the page as a whole, not on the card's section:
/// its rows come and go as the page scrolls.
struct PunctuationDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var punctuation: PunctuationController

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: showsTable) {
                PunctuationSheet(punctuation: punctuation, text: text)
            }
            .alert(failure.title, isPresented: showsFailure, actions: {
                Button(text.tr("button.ok"), role: .cancel) { punctuation.openFailure = nil }
            }, message: { Text(failure.message) })
    }

    private var showsTable: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { punctuation.table != nil } },
                set: { shown in MainActor.assumeIsolated { if !shown { punctuation.cancelPressed(byKey: false) } } })
    }

    private var showsFailure: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { punctuation.openFailure != nil } }, set: { _ in })
    }

    private var failure: PromptText { PromptText(punctuation.openFailure?.resolve(text.strings) ?? "") }
}

private enum PunctColumns {
    static let key: CGFloat = 60
    static let value: CGFloat = 140
    static let join: CGFloat = 130
}

struct PunctuationSheet: View {
    @ObservedObject var punctuation: PunctuationController
    @ObservedObject var text: Localizer

    var body: some View {
        let language = punctuation.table?.language ?? .hans
        VStack(alignment: .leading, spacing: 8) {
            Text(text.tr("punct.card") + " · " + text.tr(InputNames.language(language))).font(.title2.bold())
            HStack(spacing: 8) {
                // English's columns are just half and full width.
                Text(text.tr("punct.col_key")).frame(width: PunctColumns.key, alignment: .leading)
                Text(text.tr(language == .english ? "punct.col_half_plain" : "punct.col_half"))
                    .frame(width: PunctColumns.value, alignment: .leading)
                Text(text.tr(language == .english ? "punct.col_full_plain" : "punct.col_full"))
                    .frame(width: PunctColumns.value, alignment: .leading)
                Text(text.tr("punct.col_join")).frame(width: PunctColumns.join, alignment: .leading)
            }
            .font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Punctuation.customKeys, id: \.self) { key in
                        PunctuationRow(punctuation: punctuation, text: text, key: key)
                    }
                }
                .padding(4)
            }
            .frame(height: 320)
            .border(.separator)
            HintText([language == .english ? text.tr("punct.hint_en") : language == .hant ? text.tr("punct.hint_zh_hant") : "",
                      text.tr("punct.table_hint")].filter { !$0.isEmpty }.joined(separator: " "))
            if let notice = punctuation.notice {
                Text(notice.resolve(text.strings))
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(text.tr("punct.reset_all")) { punctuation.askResetAll() }
                    .disabled(punctuation.busy || !punctuation.canResetAll)
                let sources = punctuation.table?.copySources ?? []
                if !sources.isEmpty {
                    Menu(text.tr("punct.copy_from")) {
                        ForEach(sources, id: \.self) { source in
                            Button(text.tr(InputNames.language(source))) { Task { await punctuation.copy(from: source) } }
                        }
                    }
                    .fixedSize()
                    .disabled(punctuation.busy)
                }
                Spacer()
                if punctuation.busy { ProgressView().controlSize(.small) }
                Button(text.tr("button.cancel")) { punctuation.cancelPressed(byKey: pressedByKey) }
                    .keyboardShortcut(.cancelAction)
                    .disabled(punctuation.busy)
                Button(text.tr("button.ok")) {
                    let byKey = pressedByKey
                    Task { await punctuation.okPressed(byKey: byKey) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(punctuation.busy)
            }
        }
        .padding(20)
        .frame(width: 540)
        .alert(question.title, isPresented: showsQuestion, actions: {
            Button(text.tr("punct.reset_all"), role: .destructive) { punctuation.resetAll() }
            Button(text.tr("button.cancel"), role: .cancel) { punctuation.resetQuestion = nil }
        }, message: { Text(question.message) })
    }

    /// Return and Escape press OK and Cancel: with a cell open they are about the cell.
    private var pressedByKey: Bool { NSApp.currentEvent?.type == .keyDown }

    private var showsQuestion: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { punctuation.resetQuestion != nil } }, set: { _ in })
    }

    private var question: PromptText { PromptText(punctuation.resetQuestion?.resolve(text.strings) ?? "") }
}

struct PunctuationRow: View {
    @ObservedObject var punctuation: PunctuationController
    @ObservedObject var text: Localizer
    let key: UInt8

    var body: some View {
        HStack(spacing: 8) {
            Text(Punctuation.keyText(key))
                .font(.body.monospaced())
                .foregroundStyle(color(nil))
                .frame(width: PunctColumns.key, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu { Button(text.tr("mac.punct.reset_row")) { punctuation.reset(key, nil) } }
            valueCell(fullWidth: false)
            valueCell(fullWidth: true)
            Button { punctuation.toggleJoin(key) } label: {
                cellLabel(text.tr(punctuation.joinKey(key)), .join, width: PunctColumns.join)
            }
            .buttonStyle(.plain)
            // A page key's cell is gray and cannot be switched; its menu still gives the default.
            .disabled(punctuation.isPageKey(key))
            .accessibilityLabel(label("punct.col_join", text.tr(punctuation.joinKey(key))))
            .contextMenu { Button(text.tr("mac.punct.reset_cell")) { punctuation.reset(key, .join) } }
        }
    }

    @ViewBuilder
    private func valueCell(fullWidth: Bool) -> some View {
        let title = fullWidth ? "punct.col_full" : "punct.col_half"
        if punctuation.edit?.key == key && punctuation.edit?.fullWidth == fullWidth {
            PunctuationCellField(punctuation: punctuation, key: key, fullWidth: fullWidth)
                .accessibilityLabel(label(title, ""))
                .frame(width: PunctColumns.value)
        } else {
            Button { punctuation.beginEdit(key, fullWidth: fullWidth) } label: {
                cellLabel(punctuation.value(key, fullWidth: fullWidth), fullWidth ? .full : .half, width: PunctColumns.value)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label(title, punctuation.value(key, fullWidth: fullWidth)))
            .contextMenu { Button(text.tr("mac.punct.reset_cell")) { punctuation.reset(key, fullWidth ? .full : .half) } }
        }
    }

    private func cellLabel(_ shown: String, _ column: PunctColumn, width: CGFloat) -> some View {
        Text(shown)
            .lineLimit(1)
            .foregroundStyle(column == .join && punctuation.isPageKey(key) ? .secondary : color(column))
            .padding(.horizontal, 4)
            .frame(width: width, height: 22, alignment: .leading)
            .contentShape(Rectangle())
    }

    private func color(_ column: PunctColumn?) -> Color { punctuation.isChanged(key, column) ? .blue : .primary }

    private func label(_ column: String, _ value: String) -> String {
        "\(Punctuation.keyText(key))  \(text.tr(column))  \(value)"
    }
}

/// The box of the cell being edited: Return, Tab and a click elsewhere keep the text and close it
/// (the VK_TAB and VK_RETURN of the Windows box).
struct PunctuationCellField: View {
    @ObservedObject var punctuation: PunctuationController
    let key: UInt8
    let fullWidth: Bool
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: typed)
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit { punctuation.endEdit(key: key, fullWidth: fullWidth) }
            // Tab moves nowhere from this box by itself. Shift+Tab arrives as U+0019.
            .onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")]) { _ in
                // While an input method composes, the key is its own.
                if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
                punctuation.endEdit(key: key, fullWidth: fullWidth)
                return .handled
            }
            .onChange(of: focused) { _, now in
                if !now { punctuation.endEdit(key: key, fullWidth: fullWidth) }
            }
    }

    private var typed: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { punctuation.edit?.text ?? "" } },
                set: { new in MainActor.assumeIsolated { punctuation.type(new, key: key, fullWidth: fullWidth) } })
    }
}
