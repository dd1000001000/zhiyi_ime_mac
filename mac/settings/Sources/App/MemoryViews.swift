// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 记忆, a sub-page of 高级模型 (settings/web/playground/memory.js): what 自动记忆 may do, the notes, and
// the changes 自动记忆 made. The rules are Core/MemoryLogic.swift.

import SwiftUI

struct MemoryRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    @EnvironmentObject var models: ModelsController  // what is wrong with its plugin
    @EnvironmentObject var memory: MemoryController

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Picker(text.tr("playground.uni.memory_auto"),
                       selection: Binding(get: { advanced.modelAccess }, set: { advanced.setModelAccess($0) })) {
                    Text(text.tr("playground.uni.memory_can_read")).tag("read")
                    Text(text.tr("playground.uni.memory_can_add")).tag("add")
                    Text(text.tr("playground.uni.memory_can_edit")).tag("edit")
                }
                .pickerStyle(.segmented)
                .disabled(!advanced.canSwitch(.modelAccess))
                DescribedHint(description: text.tr("playground.uni.memory_auto_desc"), hint: advanced.hint(.modelAccess))
            }
            .searchAnchor("uni-memory-auto")
            OwnModelRow(function: .modelAccess)
        }
        Section {
            HStack {
                TextField(text.tr("playground.uni.memory_search"), text: $memory.search,
                          prompt: Text(text.tr("playground.uni.memory_search")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                Button(text.tr("playground.uni.memory_add")) { memory.startAdding() }
                    .disabled(!memory.canAdd)
                    .help(memory.isFull ? text.strings.format("playground.uni.memory_full", [String(memory.limits.notes)])
                                        : text.tr("playground.uni.memory_add"))
            }
            .searchAnchor("uni-memory-list")
            if let problem = memory.problem { HintText(problem.resolve(text.strings)) }
            if let broken = memory.list?.broken, !broken.isEmpty {
                Label(text.strings.format("playground.uni.memory_broken", [broken]), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let empty = memory.emptyKey { HintText(text.tr(empty)) }
        }
        // Read each time the sub-page is entered, and when the app comes to the front.
        .task { await memory.opened() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await memory.load() }
        }
        if !memory.globals.isEmpty {
            Section {
                ForEach(memory.globals) { MemoryNoteRow(note: $0) }
            } header: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.tr("playground.uni.memory_global") + " \(memory.globalCount) / \(memory.limits.global)")
                    HintText(text.tr("playground.uni.memory_global_hint"))
                }
            }
        }
        if !memory.others.isEmpty {
            Section(text.tr("playground.uni.memory_others")) {
                ForEach(memory.others) { MemoryNoteRow(note: $0) }
                if memory.hiddenOthers > 0 {
                    Button(text.strings.format("playground.mcp.more", [String(memory.hiddenOthers)])) { memory.showMoreRows() }
                }
            }
        }
        if !memory.changes.isEmpty {
            Section(text.tr("playground.uni.memory_changes")) {
                ForEach(Array(memory.changes.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MemoryController.text(change).resolve(text.strings)).fixedSize(horizontal: false, vertical: true)
                        HintText(MemoryController.when(change.time, McpText(strings: text.strings)))
                    }
                }
                if memory.hiddenChanges > 0 {
                    Button(memory.showsAllChanges ? text.tr("playground.mcp.less")
                           : text.strings.format("playground.mcp.more", [String(memory.hiddenChanges)])) { memory.toggleChanges() }
                }
            }
        }
        if memory.canClear {
            Section {
                Button(text.tr("playground.uni.memory_clear"), role: .destructive) { memory.askClear() }
                    .disabled(memory.working)
            }
        }
    }
}

struct MemoryNoteRow: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var memory: MemoryController
    let note: MemoryNote

    var body: some View {
        let blocked = !note.global && memory.globalFull
        VStack(alignment: .leading, spacing: 4) {
            Text(note.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            HStack {
                HintText((note.auto ? text.tr("playground.uni.memory_by_auto") + " · " : "")
                         + MemoryController.when(note.changed, McpText(strings: text.strings)))
                Spacer()
                Button(text.tr(note.global ? "playground.uni.memory_unset_global" : "playground.uni.memory_set_global")) {
                    memory.setGlobal(note, !note.global)
                }
                .disabled(blocked || memory.working)
                .help(blocked ? text.strings.format("playground.uni.memory_global_full", [String(memory.limits.global)]) : "")
                Button(text.tr("phrases.edit")) { memory.startEditing(note) }.disabled(memory.working)
                Button(text.tr("phrases.remove")) { memory.delete(note) }.disabled(memory.working)
            }
            .controlSize(.small)
        }
    }
}

/// Writing a note.
struct MemorySheet: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var memory: MemoryController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text.tr(memory.draft?.note == nil ? "playground.uni.memory_add" : "playground.uni.memory_edit")).font(.headline)
            TextEditor(text: Binding(get: { memory.draft?.text ?? "" }, set: { memory.draft?.text = $0 }))
                .font(.body)
                .frame(minHeight: 100)
                .border(Color(nsColor: .separatorColor))
            HStack(alignment: .top) {
                if let error = memory.draft?.error {
                    Text(error.resolve(text.strings)).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                let length = MemoryController.length(memory.draft?.text ?? "")
                Text(verbatim: "\(length) / \(memory.limits.chars)")
                    .font(.callout)
                    .foregroundStyle(length > memory.limits.chars ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            }
            HStack {
                Spacer()
                Button(text.tr("button.cancel"), role: .cancel) { memory.cancelDraft() }.keyboardShortcut(.cancelAction)
                Button(text.tr("phrases.save")) { memory.saveDraft() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!memory.canSaveDraft)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// The sheet, the question before clearing, and what was refused.
struct MemoryDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var memory: MemoryController

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { MainActor.assumeIsolated { memory.draft != nil } },
                                        set: { shown in MainActor.assumeIsolated { if !shown { memory.cancelDraft() } } })) {
                MemorySheet()
                    .environmentObject(text)
                    .environmentObject(memory)
            }
            .alert(question.title, isPresented: $memory.confirmingClear) {
                Button(text.tr("phrases.remove"), role: .destructive) { memory.clear() }
                Button(text.tr("button.cancel"), role: .cancel) {}
            } message: {
                Text(question.message)
            }
            .alert(notice.title, isPresented: Binding(get: { MainActor.assumeIsolated { memory.notice != nil } }, set: { _ in })) {
                Button(text.tr("button.ok"), role: .cancel) { memory.notice = nil }
            } message: {
                Text(notice.message)
            }
    }

    private var question: PromptText { PromptText(text.tr("playground.uni.memory_clear_confirm")) }
    private var notice: PromptText { PromptText(memory.notice?.text.resolve(text.strings) ?? "") }
}
