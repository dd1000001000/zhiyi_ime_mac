// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The dialogs about alternatives (跟词) and places (settings/web/pages/wordlists.js manage, editGroup,
// reviewMixed): the groups of My words or of an imported list, one group, and the lines of a mixed file
// that can be read both ways. MyWordsDialogs (MyWordsViews.swift) shows them. What the controls do is
// Core/Followers.swift. Every question is an `.alert(` with `isPresented: shows(.<case>)` whose buttons
// each move the prompt on before they return; Tests/MyWordsViewTests.swift reads this file, and
// Tests/alerts/ clicks them.

import SwiftUI

/// Words | Alternatives and places: the two halves of a list.
struct ListTabs: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var lists: WordListsController
    let groups: Bool

    var body: some View {
        Picker(text.tr("wlgroup.tab"), selection: shown) {
            Text(text.tr("mixedimport.word")).tag(false)
            Text(text.tr("wlgroup.tab")).tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    private var shown: Binding<Bool> {
        Binding(get: { groups }, set: { new in MainActor.assumeIsolated { lists.showGroups(new) } })
    }
}

/// "Where the group starts".
struct GroupPlacePicker: View {
    @ObservedObject var text: Localizer
    let positions: [Int]
    let label: String
    let position: Binding<Int>
    /// The name of 0: after the word, or "skip" for a line of a file.
    var none = "wlgroup.natural"

    var body: some View {
        Picker(label, selection: position) {
            ForEach(positions, id: \.self) { place in
                Text(place == 0 ? text.tr(none) : WordGroup.positionName(place).resolve(text.strings)).tag(place)
            }
        }
        .labelsHidden()
        .fixedSize()
    }
}

/// This group alone in the candidate box: a click on an item says what it types.
struct GroupSample: View {
    @ObservedObject var text: Localizer
    let group: WordGroup
    let pageSize: Int
    @State private var shown: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HintText(text.tr("wlgroup.preview"))
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(group.sample(pageSize: pageSize).enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 10) {
                            ForEach(Array(row.enumerated()), id: \.offset) { index, item in
                                if let item {
                                    Button { shown = item } label: {
                                        Text("\(index + 1) " + item).lineLimit(1)
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    Text("\(index + 1) …").foregroundStyle(.tertiary).accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
                .padding(8)
            }
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            if let shown, ([group.word] + group.items).contains(shown) {
                Text(text.strings.format("wlgroup.commit", [shown])).textSelection(.enabled)
            }
        }
    }
}

// MARK: - The groups of a list

struct GroupsSheet: View {
    @EnvironmentObject var lists: WordListsController
    @ObservedObject var groups: GroupsController
    @ObservedObject var text: Localizer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(groups.source?.name ?? text.tr("words.dialog_edit")).font(.title2.bold()).lineLimit(2)
            ListTabs(groups: true)
            TextField(text.tr("wlgroup.search"), text: query)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
            HStack(spacing: 8) {
                Text(text.tr("wlgroup.original")).frame(width: 130, alignment: .leading)
                Text(text.tr("followers.title")).frame(maxWidth: .infinity, alignment: .leading)
                Text(text.tr("wlgroup.start")).frame(width: 130, alignment: .leading)
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .accessibilityHidden(true)
            List(selection: selection) {
                ForEach(Array(groups.groups.enumerated()), id: \.offset) { index, group in
                    HStack(spacing: 8) {
                        Text(group.word).frame(width: 130, alignment: .leading)
                        Text(group.items.isEmpty ? text.tr("mixedimport.self")
                                : group.items.joined(separator: "\u{3000}") + (group.partial ? " …" : ""))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(WordGroup.positionName(group.position).resolve(text.strings)).frame(width: 130, alignment: .leading)
                    }
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .tag(index)
                }
            }
            .frame(height: 260)
            .border(.separator)
            HStack {
                Button(text.tr("words.previous")) { Task { await groups.previousPage() } }
                    .disabled(!groups.canGoBack)
                Button(text.tr("words.next")) { Task { await groups.nextPage() } }
                    .disabled(!groups.canGoForward)
                Text(groups.pageText.resolve(text.strings)).foregroundStyle(.secondary)
                if groups.loading { ProgressView().controlSize(.small) }
                Spacer()
                Button(text.tr("wlgroup.edit")) { Task { await lists.openGroup() } }
                    .disabled(!groups.canEdit)
            }
            HintText(text.tr("wlgroup.local"))
            HStack {
                Spacer()
                Button(text.tr("mac.words.close")) { close() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 600)
        .task { await groups.reload() }
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { groups.prompt = nil }
        }, message: { Text(prompt.message) })
    }

    private var query: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { groups.query } },
                set: { new in MainActor.assumeIsolated { groups.setQuery(new) } })
    }

    private var selection: Binding<Int?> {
        Binding(get: { MainActor.assumeIsolated { groups.selection } },
                set: { new in MainActor.assumeIsolated { groups.select(new) } })
    }

    private enum Kind { case failed }

    /// Shown while the prompt is of `kind`; every button sets the prompt itself.
    private func shows(_ wanted: Kind) -> Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { groups.prompt != nil } }, set: { _ in })
    }

    private var prompt: PromptText {
        switch groups.prompt {
        case let .failed(reason)?: return PromptText(reason.resolve(text.strings))
        case nil: return PromptText("")
        }
    }
}

// MARK: - One group

struct EditGroupSheet: View {
    @ObservedObject var edit: EditGroupController
    @ObservedObject var text: Localizer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.strings.format("wlgroup.edit_title", [edit.group.word])).font(.title2.bold()).lineLimit(2)
            HintText((edit.source.map { $0.name + "\n" } ?? "") + edit.note.resolve(text.strings))
            Text(text.tr("wlgroup.values"))
            PlainTextBox(text: edit.box, editable: !edit.readOnly && !edit.busy, label: text.tr("wlgroup.values")) { edit.box = $0 }
                .frame(height: 130)
                .border(.separator)
            HStack {
                Text(text.tr("wlgroup.position"))
                GroupPlacePicker(text: text, positions: edit.positions, label: text.tr("wlgroup.position"), position: $edit.position)
                    .disabled(edit.busy)
            }
            HintText(text.tr("wlgroup.order"))
            if let problem = edit.problem {
                Text(text.tr(problem)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let sample = edit.sample { GroupSample(text: text, group: sample, pageSize: edit.pageSize) }
            HStack {
                if edit.source == nil {
                    Button(text.tr("wlgroup.remove"), role: .destructive) { edit.askRemove() }
                        .disabled(!edit.canRemove)
                }
                Spacer()
                Button(text.tr("words.cancel")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(edit.busy)
                Button(text.tr("phrases.save")) { Task { await edit.save() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!edit.canSave)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 560)
        .interactiveDismissDisabled(edit.busy)
        .onChange(of: edit.finished) { _, finished in
            if finished { close() }
        }
        .alert(prompt.title, isPresented: shows(.confirmRemove), actions: {
            Button(text.tr("wordlists.remove"), role: .destructive) { answer { await edit.remove() } }
            Button(text.tr("words.cancel"), role: .cancel) { edit.prompt = nil }
        }, message: { Text(prompt.message) })
        .alert(prompt.title, isPresented: shows(.failed), actions: {
            Button(text.tr("button.ok"), role: .cancel) { edit.prompt = nil }
        }, message: { Text(prompt.message) })
    }

    private enum Kind { case confirmRemove, failed }

    private func kind(of prompt: EditGroupController.Prompt) -> Kind {
        switch prompt {
        case .confirmRemove: return .confirmRemove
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
        case let .confirmRemove(question)?, let .failed(question)?: return PromptText(question.resolve(text.strings))
        case nil: return PromptText("")
        }
    }
}

// MARK: - The lines of a mixed file

struct MixedImportSheet: View {
    @ObservedObject var mixed: MixedImportController
    @ObservedObject var text: Localizer
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mixed.replacing.map { text.strings.format("wlgroup.replace", [$0.name]) } ?? text.tr("mixedimport.title"))
                .font(.title2.bold()).lineLimit(2)
            HintText(text.tr("mixedimport.review"))
            if mixed.file.ambiguous > 0 {
                Picker(text.tr("mixedimport.bulk"), selection: $mixed.otherwise) {
                    ForEach(MixedChoice.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                }
                .fixedSize()
                .disabled(mixed.busy)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(mixed.rows) { row in
                        HStack(spacing: 8) {
                            Text(String(row.line)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 52, alignment: .trailing)
                            Text(row.text.replacingOccurrences(of: "\t", with: "  →  "))
                                .lineLimit(2).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            picker(row)
                        }
                        .padding(.vertical, 4).padding(.horizontal, 8)
                        Divider()
                    }
                }
            }
            .frame(height: 280)
            .border(.separator)
            .disabled(mixed.busy)
            HStack {
                if mixed.hasPages {
                    Button(text.tr("words.previous")) { Task { await mixed.previousPage() } }
                        .disabled(!mixed.canGoBack)
                    Button(text.tr("words.next")) { Task { await mixed.nextPage() } }
                        .disabled(!mixed.canGoForward)
                    Text(mixed.pageText.resolve(text.strings)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(mixed.summary.resolve(text.strings)).foregroundStyle(.secondary)
            }
            if let word = mixed.conflict {
                Text(text.strings.format("wlgroup.conflict", [word]))
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let failure = mixed.failure {
                Text(failure.resolve(text.strings)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if mixed.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button(text.tr("button.cancel")) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(mixed.busy)
                Button(text.tr("mixedimport.continue")) { Task { await mixed.preview() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!mixed.canContinue)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .frame(width: 640)
        .interactiveDismissDisabled(mixed.busy)
        .onChange(of: mixed.finished) { _, finished in
            if finished { close() }
        }
    }

    /// An ordinary line: what it is taken as. "word<Tab>word": the place, or skipped.
    @ViewBuilder private func picker(_ row: MixedRow) -> some View {
        let label = text.strings.format("mixedimport.line", [String(row.line)])
        if row.word != nil {
            GroupPlacePicker(text: text, positions: WordGroup.positions(mixed.position(of: row), pageSize: mixed.pageSize), label: label,
                             position: Binding(get: { MainActor.assumeIsolated { mixed.position(of: row) } },
                                               set: { new in MainActor.assumeIsolated { mixed.place(row, at: new) } }),
                             none: "mixedimport.skip")
        } else {
            Picker(label, selection: Binding(get: { MainActor.assumeIsolated { mixed.choices[row.line] } },
                                             set: { new in MainActor.assumeIsolated { mixed.choose(new, line: row.line) } })) {
                Text(text.strings.format("mixedimport.inherit", [text.tr(mixed.otherwise.titleKey)])).tag(MixedChoice?.none)
                ForEach(MixedChoice.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag(Optional($0)) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}
