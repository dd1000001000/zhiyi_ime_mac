// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 记忆, a sub-page of 高级模型 (settings/web/playground/memory.js, web_api_memory.cc): the user's notes
// and the changes 自动记忆 made. Every edit acts at once and the list is read again after it. The view:
// App/MemoryViews.swift.

import Foundation

@MainActor
final class MemoryController: ObservableObject {
    /// The note being written; nil: none.
    struct Draft: Identifiable, Equatable {
        var id = UUID()
        /// nil: a new one.
        var note: MemoryNote?
        var text: String
        var error: LocalText?
    }

    /// Changes shown before "more".
    static let shownChanges = 5
    /// Notes shown at a time: there can be thousands, and the changes stand below them.
    static let rowStep = 100

    /// nil: not read.
    @Published private(set) var list: MemoryList?
    /// Why it could not be read.
    @Published private(set) var problem: LocalText?
    @Published var search = "" { didSet { if search != oldValue { rows = Self.rowStep } } }
    @Published private(set) var showsAllChanges = false
    @Published var draft: Draft?
    @Published var notice: PackNotice?
    @Published var confirmingClear = false
    /// An edit is on its way.
    @Published private(set) var working = false
    @Published private var rows = MemoryController.rowStep

    private let requester: any ControlRequester
    /// The last request: an older one's answer is dropped.
    private var asked = 0
    /// The last edit (the tests wait for it).
    private(set) var edit: Task<Void, Never>?

    init(requester: any ControlRequester) { self.requester = requester }

    // MARK: Reading

    /// When the sub-page is shown, the app comes to the front, and after each edit.
    func load() async {
        asked += 1
        let mine = asked
        let answer: Result<MemoryList, Error>
        do { answer = .success(try await requester.memoryList()) } catch { answer = .failure(error) }
        guard mine == asked, !Task.isCancelled else { return }
        switch answer {
        case let .success(read):
            if list != read { list = read }
            problem = nil
        case let .failure(error):
            list = nil
            problem = text(error)
        }
    }

    /// Each time the sub-page is entered.
    func opened() async {
        search = ""
        showsAllChanges = false
        rows = Self.rowStep
        await load()
    }

    private func text(_ error: Error) -> LocalText {
        if let refusal = error as? MemoryRefusal { return refusal.text(limits) }
        return .failure(ConfigModel.settingsErrorNonisolated(error))
    }

    // MARK: What the page shows

    var limits: MemoryLimits { list?.limits ?? MemoryLimits() }
    var globalCount: Int { list?.notes.filter(\.global).count ?? 0 }
    var isFull: Bool { (list?.notes.count ?? 0) >= limits.notes }
    var globalFull: Bool { globalCount >= limits.global }
    var canAdd: Bool { list != nil && !isFull && !working }

    private var words: String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private func matches(_ note: MemoryNote) -> Bool { words.isEmpty || note.text.lowercased().contains(words) }

    var globals: [MemoryNote] { list?.notes.filter { $0.global && matches($0) } ?? [] }
    private var allOthers: [MemoryNote] { list?.notes.filter { !$0.global && matches($0) } ?? [] }
    var others: [MemoryNote] { Array(allOthers.prefix(rows)) }
    /// How many more there are than `others`.
    var hiddenOthers: Int { max(0, allOthers.count - rows) }
    func showMoreRows() { rows += Self.rowStep }

    /// Instead of the notes; nil while there are some, or nothing was read.
    var emptyKey: String? {
        guard list != nil, globals.isEmpty, allOthers.isEmpty else { return nil }
        return words.isEmpty ? "playground.uni.memory_empty" : "playground.uni.memory_no_match"
    }

    var changes: [MemoryChange] {
        let all = list?.changes ?? []
        return showsAllChanges ? all : Array(all.prefix(Self.shownChanges))
    }
    /// How many "more" adds; 0: all fit.
    var hiddenChanges: Int { max(0, (list?.changes.count ?? 0) - Self.shownChanges) }
    func toggleChanges() { showsAllChanges.toggle() }

    var canClear: Bool { !(list?.notes.isEmpty ?? true) || !(list?.changes.isEmpty ?? true) }

    static func text(_ change: MemoryChange) -> LocalText {
        switch change.kind {
        case .add: return .key("playground.uni.memory_added", args: [change.new])
        case .change: return .key("playground.uni.memory_changed", args: [change.old, change.new])
        case .delete: return .key("playground.uni.memory_deleted", args: [change.old])
        }
    }

    /// Unix seconds as the list of AI changes writes a time.
    static func when(_ seconds: Int, _ text: McpText, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: Double(seconds)))
        return text.when(String(format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                                parts.hour ?? 0, parts.minute ?? 0))
    }

    // MARK: Editing

    func startAdding() { if canAdd { draft = Draft(note: nil, text: "") } }
    func startEditing(_ note: MemoryNote) { draft = Draft(note: note, text: note.text) }
    func cancelDraft() { if !working { draft = nil } }

    /// Characters as the input method counts them.
    static func length(_ text: String) -> Int { text.unicodeScalars.count }

    var canSaveDraft: Bool {
        guard let draft, !working else { return false }
        return !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && Self.length(draft.text) <= limits.chars
    }

    /// The sheet's Save: it stays open with the reason when the note was refused.
    func saveDraft() {
        guard canSaveDraft, let draft else { return }
        self.draft?.error = nil
        let change = draft.note.map { MemoryEdit.edit(id: $0.id, old: $0.text, text: draft.text) }
            ?? .add(text: draft.text, global: false)
        run(change) { [weak self] error in
            guard let self else { return }
            guard let error else { self.draft = nil; return }
            if self.draft?.id == draft.id { self.draft?.error = self.text(error) } else { self.notice = PackNotice(text: self.text(error)) }
        }
    }

    func setGlobal(_ note: MemoryNote, _ global: Bool) {
        guard !global || !globalFull else { return }
        run(.setGlobal(id: note.id, old: note.text, global: global), refused)
    }
    func delete(_ note: MemoryNote) { run(.delete(id: note.id, old: note.text), refused) }

    func askClear() { if canClear { confirmingClear = true } }
    func clear() { run(.clear, refused) }

    private var refused: @MainActor (Error?) -> Void {
        { [weak self] error in
            if let self, let error { self.notice = PackNotice(text: self.text(error)) }
        }
    }

    private func run(_ change: MemoryEdit, _ done: @escaping @MainActor (Error?) -> Void) {
        guard !working else { return }
        working = true
        edit = Task { [weak self, requester] in
            var failure: Error?
            do { try await requester.editMemory(change) } catch { failure = error }
            self?.working = false
            done(failure)
            // Also after a refusal: another window or 自动记忆 may have changed it.
            await self?.load()
        }
    }
}
