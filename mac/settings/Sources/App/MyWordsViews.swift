// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The two My words dialogs of the Word lists page (settings/editor_my_words.cc), as sheets: Add words
// (the box, the preview, Add and Cancel; Command-Return adds) and Edit My words (search, the page of
// words, previous and next, the reading of one selected word, Remove selected, Close). What the
// controls do is Core/MyWordsLogic.swift. The dialogs about alternatives are in FollowerViews.swift. As in BackupViews.swift every question is an `.alert(`
// with `isPresented: shows(.<case>)` whose buttons each move the prompt on before they return,
// Tests/MyWordsViewTests.swift reads this file to check what each button calls, and Tests/alerts/
// clicks them.

import AppKit
import SwiftUI

/// Shows the dialog that is open. On the page as a whole, not on a section of its form: those come
/// and go as the page scrolls.
struct MyWordsDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var lists: WordListsController

    func body(content: Content) -> some View {
        // One sheet: a dialog that opens another gives its place to it. A question that follows a dialog
        // waits until the sheet is gone.
        content.sheet(isPresented: open, onDismiss: { lists.dialogIsGone() }) {
            Group {
                switch lists.myWordsDialog {
                case let .add(add)?: AddWordsSheet(add: add, text: text, close: close)
                case let .edit(edit)?: EditWordsSheet(edit: edit, text: text, close: close)
                case let .groups(groups)?: GroupsSheet(groups: groups, text: text, close: close)
                case let .group(edit, _)?: EditGroupSheet(edit: edit, text: text, close: close)
                case let .mixed(mixed)?: MixedImportSheet(mixed: mixed, text: text, close: close)
                case nil: EmptyView()
                }
            }
            .id(lists.myWordsDialog?.id)
            .environmentObject(text)
            .environmentObject(lists)
        }
    }

    private var open: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { lists.myWordsDialog != nil } },
                set: { shown in MainActor.assumeIsolated { if !shown { close() } } })
    }

    private func close() {
        Task { await lists.closeMyWordsDialog() }
    }
}

// MARK: - Add words

struct AddWordsSheet: View {
    @ObservedObject var add: AddWordsController
    @ObservedObject var text: Localizer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.tr("words.dialog_add")).font(.title2.bold())
            HintText(text.format("words.add_hint", named: ["max": String(MyWordOps.maxLines)]))
            PlainTextBox(text: add.text, editable: !add.adding && !add.added, label: text.tr("words.dialog_add")) {
                add.setText($0)
            }
            .frame(height: add.showsGroup ? 76 : 130)
            .border(.separator)
            if add.showsGroup { groupPart }
            if add.keepsGroupOnly {
                HintText(text.tr("wlgroup.just_group"))
            } else {
                wordsPart
            }
            HStack {
                if add.adding {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.working")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(text.tr("words.cancel")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(add.adding)
                // Not the default button: Return makes a new line in the box.
                Button(text.tr("words.add")) { Task { await add.add() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!add.canAdd)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 560)
        .interactiveDismissDisabled(add.adding)
        .onChange(of: add.finished) { _, finished in
            if finished { close() }
        }
        .alert(prompt.title, isPresented: shows(.addedPartly), actions: {
            Button(text.tr("button.ok"), role: .cancel) { add.acknowledge() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { add.prompt = nil }
        }, message: { Text(prompt.message) })
    }

    /// What the input method makes of the lines.
    private var wordsPart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.tr("words.preview_label"))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(add.rows.enumerated()), id: \.offset) { _, row in
                        Text(row.resolve(text.strings)).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }
            .frame(height: add.showsGroup ? 84 : 150)
            .border(.separator)
            Text(add.summary.resolve(text.strings))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The alternatives and the place of the one word.
    private var groupPart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.tr("wlgroup.values"))
            PlainTextBox(text: add.items, editable: !add.adding && !add.added, label: text.tr("wlgroup.values"),
                         placeholder: text.tr("wlgroup.example"), takesFocus: !add.existingWord.isEmpty) {
                add.items = $0
            }
            .frame(height: 76)
            .border(.separator)
            HStack {
                Text(text.tr("wlgroup.position"))
                GroupPlacePicker(text: text, positions: WordGroup.positions(add.position, pageSize: add.pageSize),
                                 label: text.tr("wlgroup.position"), position: $add.position)
                    .disabled(add.adding || add.added)
            }
            HintText(text.tr("wlgroup.order"))
            if add.asksForWord {
                Toggle(text.strings.format("wlgroup.add_base", [add.word]), isOn: $add.addsWord)
                    .disabled(!add.canAddWord || add.adding || add.added)
            }
            if let note = add.groupNote {
                Text(text.tr(note)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let sample = add.sample { GroupSample(text: text, group: sample, pageSize: add.pageSize) }
            HintText(text.tr("wlgroup.local"))
        }
    }

    private enum Kind { case addedPartly, failed }

    private func kind(of prompt: AddWordsController.Prompt) -> Kind {
        switch prompt {
        case .addedPartly: return .addedPartly
        case .failed: return .failed
        }
    }

    /// Shown while the prompt is of `kind`; every button sets the prompt itself.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { add.prompt.map { kind(of: $0) == wanted } ?? false } },
                set: { _ in })
    }

    private var prompt: PromptText {
        switch add.prompt {
        case let .addedPartly(notice)?, let .failed(notice)?: return PromptText(notice.resolve(text.strings))
        case nil: return PromptText("")
        }
    }
}

/// A box of plain lines. Not a TextEditor: that one puts typographic quotes and dashes in place of
/// the typed ones, which would change a reading ("hang'zhang") or a word.
struct PlainTextBox: NSViewRepresentable {
    let text: String
    let editable: Bool
    let label: String
    /// Shown while the box is empty.
    var placeholder = ""
    /// Expressions, not words.
    var isCode = false
    /// Has the keyboard when it appears.
    var takesFocus = true
    let changed: @MainActor (String) -> Void

    /// Draws the example of an empty box.
    final class Box: NSTextView {
        var placeholder = ""

        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
            let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
            (placeholder as NSString).draw(at: origin, withAttributes: [
                .font: font ?? .systemFont(ofSize: NSFont.systemFontSize), .foregroundColor: NSColor.placeholderTextColor,
            ])
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var changed: @MainActor (String) -> Void
        init(_ changed: @escaping @MainActor (String) -> Void) { self.changed = changed }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            MainActor.assumeIsolated {
                // Letters still being composed by an input method are not the text yet.
                if !view.hasMarkedText() { changed(view.string) }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(changed) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = Box.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        (view as? Box)?.placeholder = placeholder
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.font = isCode ? .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular) : .preferredFont(forTextStyle: .body)
        view.setAccessibilityLabel(label)
        view.string = text
        view.delegate = context.coordinator
        if takesFocus { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.changed = changed
        guard let view = scroll.documentView as? NSTextView else { return }
        view.isEditable = editable
        if !view.hasMarkedText(), view.string != text { view.string = text }
    }
}

// MARK: - Edit

struct EditWordsSheet: View {
    @EnvironmentObject var lists: WordListsController
    @ObservedObject var edit: EditWordsController
    @ObservedObject var text: Localizer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(edit.source?.name ?? text.tr("words.dialog_edit")).font(.title2.bold()).lineLimit(2)
            HStack {
                ListTabs(groups: false).disabled(edit.busy)
                Spacer()
                if edit.hasReadings {
                    Button(text.tr("wordlists.view")) { Task { await edit.showReadings() } }
                }
            }
            Text(text.tr("words.search"))
            TextField("", text: query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityLabel(text.tr("words.search"))
            List(selection: selection) {
                ForEach(Array(edit.rows.enumerated()), id: \.offset) { index, row in
                    Text(row.resolve(text.strings))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .tag(index)
                }
            }
            .frame(height: 280)
            .border(.separator)
            .onDeleteCommand { edit.askRemove() }
            HStack {
                Button(text.tr("words.previous")) { Task { await edit.previousPage() } }
                    .disabled(!edit.canGoBack)
                Button(text.tr("words.next")) { Task { await edit.nextPage() } }
                    .disabled(!edit.canGoForward)
                Text(edit.pageText.resolve(text.strings)).foregroundStyle(.secondary)
                if edit.busy {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.working")).foregroundStyle(.secondary)
                }
            }
            // The words of an imported list are its file's.
            if edit.source == nil {
                HStack {
                    Text(text.tr("words.reading"))
                    TextField("", text: $edit.reading)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .accessibilityLabel(text.tr("words.reading"))
                        .disabled(!edit.canSetReading)
                        .onSubmit { Task { await edit.changeReading() } }
                    Button(text.tr("words.set_reading")) { Task { await edit.changeReading() } }
                        .disabled(!edit.canSetReading)
                    Button(text.tr("words.remove_selected")) { edit.askRemove() }
                        .disabled(!edit.canRemove)
                }
            }
            HStack {
                Button(text.tr("wlgroup.join")) { lists.openAddAlternatives(from: edit) }
                    .disabled(!edit.canJoin)
                Spacer()
                Button(text.tr("mac.words.close")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(edit.busy)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 600)
        .interactiveDismissDisabled(edit.busy)
        .task { await edit.load(from: 0) }
        .alert(prompt.title, isPresented: shows(.confirmRemove), actions: {
            Button(text.tr("words.remove_selected"), role: .destructive) { removeAsked() }
            Button(text.tr("words.cancel"), role: .cancel) { edit.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.readings), actions: {
            Button(text.tr("button.ok"), role: .cancel) { edit.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { edit.prompt = nil }
        }, message: { Text(prompt.message) })
    }

    private var query: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { edit.query } },
                set: { new in MainActor.assumeIsolated { edit.setQuery(new) } })
    }

    private var selection: Binding<Set<Int>> {
        Binding(get: { MainActor.assumeIsolated { edit.selection } },
                set: { new in MainActor.assumeIsolated { edit.select(new) } })
    }

    private enum Kind { case confirmRemove, readings, failed }

    private func kind(of prompt: EditWordsController.Prompt) -> Kind {
        switch prompt {
        case .confirmRemove: return .confirmRemove
        case .readings: return .readings
        case .failed: return .failed
        }
    }

    /// A button whose work is waited for: the question is left first (BackupViews.swift, `answer`).
    private func answer(_ work: @escaping @MainActor () async -> Void) {
        edit.prompt = nil
        Task { await work() }
    }

    /// Shown while the prompt is of `kind`; every button sets the prompt itself.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { edit.prompt.map { kind(of: $0) == wanted } ?? false } },
                set: { _ in })
    }

    private var prompt: PromptText {
        switch edit.prompt {
        case let .confirmRemove(_, question)?, let .readings(question)?, let .failed(question)?: return PromptText(question.resolve(text.strings))
        case nil: return PromptText("")
        }
    }

    /// Remove of the words the question names.
    private func removeAsked() {
        guard case let .confirmRemove(words, _)? = edit.prompt else { return }
        answer { await edit.remove(words) }
    }
}
