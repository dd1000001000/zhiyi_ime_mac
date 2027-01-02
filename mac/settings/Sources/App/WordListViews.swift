// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Word lists page's content (settings/editor_word_list_panel.cc): the imported lists, each with
// its switch, Manage, Replace and Remove; the filter for those with alternatives; Import…; and My words: its row
// (switch and Remove, when it has words), Add words… and Edit… (their dialogs: MyWordsViews.swift),
// and its Export… (while it has words) and Import… of a word-a-line file (Core/MyWordsFile.swift).
// What the controls do is
// Core/UserFilesLogic.swift (WordListsController). As in BackupViews.swift every question is an
// `.alert(` with `isPresented: shows(.<case>)` whose buttons each move the prompt on before they
// return (`answer`), Tests/UserFilesViewTests.swift reads this file to check what each button
// calls, and Tests/alerts/ clicks them.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct WordListsSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var lists: WordListsController
    @Environment(\.searchTarget) private var target

    // Two sections side by side in the page's form (not a Group: a modifier of a Group goes to each
    // of its views, which would load twice and show every question twice). The questions and the
    // load hang on the first.
    var body: some View {
        filesSection
        .task { await lists.load() }
        // A search result, or Manage of the Quick phrases page, asks for the lists with alternatives.
        .onChange(of: target, initial: true) { _, target in
            if target?.anchor == "group-filter" { lists.onlyGroups = true }
        }
        .alert(prompt.title, isPresented: shows(.confirmImport), actions: {
            Button(text.tr("mac.wordlists.import_button")) { answer { await lists.confirmImport() } }
            Button(text.tr("button.cancel"), role: .cancel) { lists.cancelImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.confirmReplace), actions: {
            Button(text.tr("web.replace")) { answer { await lists.confirmImport() } }
            Button(text.tr("button.cancel"), role: .cancel) { lists.cancelImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.confirmRemove), actions: {
            Button(text.tr("wordlists.remove"), role: .destructive) { removeAsked() }
            Button(text.tr("button.cancel"), role: .cancel) { lists.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.confirmRemoveMyWords), actions: {
            Button(text.tr("wordlists.remove"), role: .destructive) { answer { await lists.removeMyWords() } }
            Button(text.tr("button.cancel"), role: .cancel) { lists.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.confirmMyWordsImport), actions: {
            Button(text.tr("words.import_do")) { answer { await lists.confirmMyWordsImport() } }
            Button(text.tr("button.cancel"), role: .cancel) { lists.cancelMyWordsImport() }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.notice), actions: {
            Button(text.tr("button.ok"), role: .cancel) { lists.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { lists.prompt = nil }
        }, message: { Text(prompt.message) })
        mySection
    }

    private var filesSection: some View {
        Section(text.tr("wordlists.card_imported")) {
            HintText(text.tr("wordlists.hint"))
                .searchAnchor("wordlists-list")
            HStack {
                Button(text.tr("wordlists.import")) { Self.chooseFileToImport(lists, text) }
                    .disabled(lists.busy)
                if lists.busy {
                    ProgressView().controlSize(.small)
                    Text(text.tr("mac.working")).foregroundStyle(.secondary)
                }
            }
            // No list at all, My words neither (the text names Add words too).
            if lists.lists.isEmpty {
                HintText(text.tr(lists.loaded ? "wordlists.empty" : "wordlists.loading"))
            }
            Toggle(text.tr("wlgroup.filter"), isOn: $lists.onlyGroups)
                .searchAnchor("group-filter")
            if !lists.fileLists.isEmpty && lists.shownLists.isEmpty { HintText(text.tr("wlgroup.empty")) }
            ForEach(lists.shownLists) { list in
                WordListRow(list: list)
            }
        }
    }

    private var mySection: some View {
        Section(text.tr("wordlists.mine")) {
            if !lists.myWords.isEmpty {
                HStack(alignment: .top) {
                    Toggle(isOn: myWordsBinding) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text.tr("wordlists.mine"))
                            HintText(lists.myWordsDetail.resolve(text.strings))
                        }
                    }
                    Spacer()
                    Button(text.tr("wordlists.remove")) { lists.askRemoveMyWords() }
                }
            }
            HStack {
                Button(text.tr("wordlists.add_words")) { lists.openAddWords() }
                Button(text.tr("wordlists.edit")) { lists.openEditWords() }
                Spacer()
                if lists.myWordsHasWords {
                    Button(text.tr("words.export")) { chooseMyWordsExportFile() }
                        .disabled(lists.busy)
                }
                Button(text.tr("words.import")) { chooseMyWordsFile() }
                    .disabled(lists.busy)
            }
            HintText(text.tr("wordlists.hint_add"))
                .searchAnchor("my-words")
        }
    }

    private var myWordsBinding: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { lists.myWordsEnabled } },
                set: { on in MainActor.assumeIsolated { _ = Task { await lists.setMyWordsEnabled(on) } } })
    }

    private enum Kind { case confirmImport, confirmReplace, confirmRemove, confirmRemoveMyWords, confirmMyWordsImport, notice, failed }

    private func kind(of prompt: WordListsController.Prompt) -> Kind {
        switch prompt {
        case .confirmImport: return .confirmImport
        case .confirmReplace: return .confirmReplace
        case .confirmRemove: return .confirmRemove
        case .confirmRemoveMyWords: return .confirmRemoveMyWords
        case .confirmMyWordsImport: return .confirmMyWordsImport
        case .notice: return .notice
        case .failed: return .failed
        }
    }

    /// A button whose work is waited for: the question is left first (BackupViews.swift, `answer`).
    private func answer(_ work: @escaping @MainActor () async -> Void) {
        lists.prompt = nil
        Task { await work() }
    }

    /// Shown while the prompt is of `kind`; every button sets the prompt itself.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { lists.prompt.map { kind(of: $0) == wanted } ?? false } },
                set: { _ in })
    }

    private var prompt: PromptText {
        switch lists.prompt {
        case let .confirmImport(question)?, let .confirmReplace(question)?, let .confirmRemove(_, question)?, let .confirmRemoveMyWords(question)?,
             let .confirmMyWordsImport(question)?, let .notice(question)?, let .failed(question)?:
            return PromptText(question.resolve(text.strings))
        case nil:
            return PromptText("")
        }
    }

    /// Remove of the list the question names.
    private func removeAsked() {
        guard case let .confirmRemove(id, _)? = lists.prompt else { return }
        answer { await lists.remove(id) }
    }

    /// Import…, or Replace… of the list `id`.
    static func chooseFileToImport(_ lists: WordListsController, _ text: Localizer, replacing id: String = "") {
        let panel = NSOpenPanel()
        panel.title = text.tr("wordlists.pick_file")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // The kinds the input method reads (the Windows dialog's filter); the page checks the name
        // again, as a type can take in other extensions (public.plain-text: .md too).
        panel.allowedContentTypes = WordListOps.extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await lists.beginImport(from: url, replacing: id) }
    }

    /// My words' Export…: where the file goes (a .txt; the header in the window's language).
    private func chooseMyWordsExportFile() {
        let panel = NSSavePanel()
        panel.title = text.tr("words.export_title")
        panel.nameFieldStringValue = text.tr("words.export_file_name")
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let header = text.tr("words.export_header")
        Task { await lists.exportMyWords(to: url, header: header) }
    }

    /// My words' Import…: a .txt or any file (the Windows dialog offers both filters).
    private func chooseMyWordsFile() {
        let panel = NSOpenPanel()
        panel.title = text.tr("words.import_title")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await lists.beginMyWordsImport(from: url) }
    }
}

/// One imported list: its switch (with the details under its name), Manage, Replace, Remove.
struct WordListRow: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var lists: WordListsController
    let list: WordListInfo

    var body: some View {
        HStack(alignment: .top) {
            Toggle(isOn: enabledBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(list.name)
                        if let kind = WordListsController.formatKey(list) {
                            Text(text.tr(kind)).font(.caption).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                                .fixedSize()
                        }
                    }
                    HintText(WordListsController.detail(of: list).resolve(text.strings))
                }
            }
            Spacer()
            Button(text.tr("wlgroup.manage")) { lists.openList(list.id) }
            Button(text.tr("web.replace")) { WordListsSection.chooseFileToImport(lists, text, replacing: list.id) }
                .disabled(lists.busy)
            Button(text.tr("wordlists.remove")) { lists.askRemove(list.id) }
        }
    }

    private var enabledBinding: Binding<Bool> {
        let id = list.id
        return Binding(get: { MainActor.assumeIsolated { lists.lists.first { $0.id == id }?.enabled ?? false } },
                       set: { on in MainActor.assumeIsolated { _ = Task { await lists.setEnabled(id, on) } } })
    }
}
