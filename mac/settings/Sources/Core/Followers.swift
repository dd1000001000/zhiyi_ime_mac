// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Alternatives (跟词) and places of words (Windows 1.9.6, issue #126): a word of a list may bring texts
// that follow it among the candidates, and a place where the group starts. The requests
// (query_followers, set_followers, add_words with a group; ipc/src/word_list_control.cc), the rules of a
// group, and the dialogs that show and change them (settings/web/pages/wordlists.js manage, editGroup).
// The views: App/FollowerViews.swift.

import Foundation

/// A word with its alternatives and its place.
struct WordGroup: Equatable, Sendable {
    var word: String
    var items: [String] = []
    /// 1...10; 0: where the word itself stands.
    var position = 0
    /// How many alternatives the group has; `items` may be a part of them.
    var count = 0

    var partial: Bool { count > items.count }

    /// The longest request of one group (web_api_lists.cc group_request).
    static let maxItemsBytes = 16 * 1024
    /// The largest group whose parts are joined for editing (wordlists.js openGroup).
    static let maxJoined = 600
    static let maxPosition = 10

    /// The box's lines as alternatives of `word`: no empty line, no text twice, not the word itself.
    /// A text is taken as it is typed, spaces too.
    static func items(of box: String, word: String) -> [String] {
        var seen: Set<[UInt8]> = [Array(word.utf8)]
        return MyWordOps.boxText(box).components(separatedBy: "\n").filter {
            !$0.trimmingCharacters(in: .whitespaces).isEmpty && seen.insert(Array($0.utf8)).inserted
        }
    }

    /// valid_field of engine/src/word_followers.cc.
    static func validField(_ text: String) -> Bool {
        text.utf8.count < 256 && !text.utf8.contains { $0 < 0x20 || $0 == 0x7f }
    }

    /// Why it cannot be kept (a text key); nil: it can.
    var problem: String? {
        guard ([word] + items).allSatisfy(Self.validField) else { return "wlgroup.bad_field" }
        return JSONValue.array(items.map(JSONValue.string)).serialized().utf8.count > Self.maxItemsBytes ? "wlgroup.too_large" : nil
    }

    static func positionName(_ position: Int) -> LocalText {
        position > 0 ? .filled("wlgroup.slot", [.literal(String(position))]) : .key("wlgroup.natural")
    }

    /// The items of a place's list: as many as the candidate box shows, and the one it has.
    static func positions(_ value: Int, pageSize: Int, required: Bool = false) -> [Int] {
        Array((required ? 1 : 0)...max(value, pageSize))
    }

    /// "This group alone": the candidate box with the group at its place (wordlists.js showGroup),
    /// `pageSize` items a row and at most two rows; nil: a place before the group.
    func sample(pageSize: Int) -> [[String?]] {
        let start = min(max(position, 1), pageSize) - 1
        let all = Array(repeating: String?.none, count: start) + ([word] + items).map(Optional.some)
        let shown = Array(all.prefix(pageSize * 2))
        return stride(from: 0, to: shown.count, by: pageSize).map { Array(shown[$0..<min($0 + pageSize, shown.count)]) }
    }
}

/// A page of the groups of a list.
struct WordGroupsPage: Equatable, Sendable {
    var groups: [WordGroup]
    var offset: Int
    /// Where the next page starts: rows of the answer, not groups.
    var next: Int
    var total: Int
    var revision: String

    var hasMore: Bool { next > offset && next < total }
}

enum FollowerOps {
    /// The rows of a page (web_api_lists.cc words.groups).
    static let pageRows = 60
    static let maxWordBytes = 1024
    /// Both lists of My words in one request.
    static let allMyWords = "my-all"
    /// The list that keeps the user's own groups.
    static let myList = "my-zh"
}

extension ControlRequester {
    /// The groups of the list `id` whose word or alternatives have `query`; `word`: that group only.
    func queryGroups(id: String, query: String, word: String = "", offset: Int) async throws -> WordGroupsPage {
        guard query.utf8.count <= MyWordOps.maxWordBytes, word.utf8.count <= FollowerOps.maxWordBytes, offset >= 0 else {
            throw SettingsError.errno(EINVAL)
        }
        var request: [String: JSONValue] = ["operation": .string("query_followers"), "id": .string(id), "query": .string(query),
                                            "offset": .int(offset), "limit": .int(FollowerOps.pageRows)]
        if !word.isEmpty {
            request["anchor"] = .string(word)
            request["values"] = .array([])
            request["position"] = .int(0)
        }
        let answer = try await wordListRequest(request)
        let rows = try MyWordOps.array(answer, "followers")
        var groups: [WordGroup] = []
        for row in rows {
            guard let parts = row.arrayValue, parts.count == 4, let text = parts[0].stringValue, let value = parts[1].stringValue,
                  let position = parts[2].intValue, let count = parts[3].intValue, position >= 0, count >= 0 else {
                throw SettingsError.malformedReply("an alternative is not [word, text, place, count]")
            }
            if groups.last.map({ $0.word.utf8.elementsEqual(text.utf8) }) != true {
                groups.append(WordGroup(word: text, position: position, count: count))
            }
            if !value.isEmpty { groups[groups.count - 1].items.append(value) }  // "": a place on its own
        }
        return WordGroupsPage(groups: groups, offset: offset, next: offset + rows.count, total: try MyWordOps.total(answer),
                              revision: answer.value(at: ["revision"])?.stringValue ?? "")
    }

    /// Keeps `group` in the list `id`, or only its place; refused (ESTALE) when the lists changed since
    /// `revision`. A group without alternatives and place is removed.
    func setGroup(id: String, _ group: WordGroup, positionOnly: Bool, revision: String) async throws -> [WordListInfo] {
        guard !group.word.isEmpty, group.word.utf8.count <= FollowerOps.maxWordBytes,
              (0...WordGroup.maxPosition).contains(group.position) else { throw SettingsError.errno(EINVAL) }
        var request = Self.groupFields(group, positionOnly: positionOnly)
        request["operation"] = .string("set_followers")
        request["id"] = .string(id)
        request["revision"] = .string(revision)
        if positionOnly { request["position_only"] = .bool(true) }
        return try Self.lists(of: try await wordListRequest(request))
    }

    /// Adds alternatives and a place to a word of My words, and with `text` the words of the box too.
    func addWords(_ text: String, group: WordGroup) async throws -> [MyWordLine] {
        guard text.utf8.count <= MyWordOps.maxTextBytes, !group.word.isEmpty else { throw SettingsError.errno(EINVAL) }
        var request = Self.groupFields(group, positionOnly: false)
        request["operation"] = .string("add_words")
        request["text"] = .string(text)
        return try MyWordOps.array(try await wordListRequest(request), "lines").map(MyWordOps.line)
    }

    private static func groupFields(_ group: WordGroup, positionOnly: Bool) -> [String: JSONValue] {
        ["anchor": .string(group.word), "values": .array(positionOnly ? [] : group.items.map(JSONValue.string)),
         "position": .int(group.position)]
    }
}

// MARK: - The groups of a list

@MainActor
final class GroupsController: ObservableObject {
    enum Prompt: Equatable {
        case failed(LocalText)
    }

    static let searchDelay: TimeInterval = 0.25

    /// The list; nil: My words.
    let source: WordListInfo?
    @Published var prompt: Prompt?
    @Published private(set) var query = ""
    @Published private(set) var page: WordGroupsPage?
    @Published private(set) var selection: Int?
    @Published private(set) var loading = false
    /// The group to edit, whole when it can be (WordListsController opens its dialog).
    @Published private(set) var opened: EditGroupController?

    let requester: any ControlRequester
    let pageSize: Int
    private let scheduler: any Scheduler
    private var timer: ScheduledWork?
    private var asked = 0
    /// Where the pages before this one start.
    private var history: [Int] = []

    init(requester: any ControlRequester, source: WordListInfo?, pageSize: Int, scheduler: any Scheduler = MainScheduler()) {
        self.requester = requester
        self.source = source
        self.pageSize = pageSize
        self.scheduler = scheduler
    }

    var listID: String { source?.id ?? FollowerOps.myList }
    var groups: [WordGroup] { page?.groups ?? [] }

    var pageText: LocalText {
        guard let page else { return .literal("") }
        if page.total == 0 { return .key("words.page_empty") }
        return .key("words.page", named: ["from": .literal(String(page.offset + 1)), "to": .literal(String(page.next)),
                                          "total": .literal(String(page.total))])
    }

    var canGoBack: Bool { !loading && !history.isEmpty }
    var canGoForward: Bool { !loading && page?.hasMore == true }
    var canEdit: Bool { !loading && selection.map(groups.indices.contains) == true }

    func select(_ row: Int?) {
        if row != selection { selection = row.flatMap { groups.indices.contains($0) ? $0 : nil } }
    }

    func setQuery(_ new: String) {
        guard !new.utf8.elementsEqual(query.utf8) else { return }
        query = new
        timer?.cancel()
        timer = scheduler.schedule(after: Self.searchDelay) { [weak self] in
            Task { await self?.search() }
        }
    }

    private func search() async {
        history = []
        await load(from: 0)
    }

    /// The page shown (at first the first one), read again.
    func reload() async { await load(from: page?.offset ?? 0) }

    func previousPage() async {
        guard canGoBack else { return }
        await load(from: history.removeLast())
    }

    func nextPage() async {
        guard canGoForward, let page else { return }
        history.append(page.offset)
        await load(from: page.next)
    }

    private func load(from offset: Int) async {
        timer?.cancel()
        timer = nil
        asked += 1
        let this = asked
        loading = true
        do {
            // A search longer than a word may be finds nothing (and cannot be sent).
            var read = WordGroupsPage(groups: [], offset: 0, next: 0, total: 0, revision: "")
            if query.utf8.count <= MyWordOps.maxWordBytes {
                read = try await requester.queryGroups(id: listID, query: query, offset: offset)
            }
            guard this == asked else { return }
            loading = false
            // The last group of the last page went: from the start.
            if read.groups.isEmpty, offset > 0 {
                history = []
                return await load(from: 0)
            }
            page = read
            selection = read.groups.isEmpty ? nil : 0
        } catch {
            guard this == asked else { return }
            loading = false
            if error is CancellationError { return }
            page = nil
            selection = nil
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_load"))
        }
    }

    /// Edit…: a group with more alternatives than the page has is read whole, from the same state of the
    /// lists; one too large for that opens with its place alone to change.
    func open() async {
        guard canEdit, let selection, let page else { return }
        var group = groups[selection]
        if group.partial && group.count <= WordGroup.maxJoined {
            asked += 1
            let this = asked
            loading = true
            var items: [String] = []
            var offset = 0
            do {
                while true {
                    let part = try await requester.queryGroups(id: listID, query: "", word: group.word, offset: offset)
                    guard this == asked else { return }
                    guard part.revision == page.revision, let read = part.groups.first else {
                        loading = false
                        return await reload()  // the lists changed: what is shown is not what is kept
                    }
                    items += read.items
                    guard part.hasMore, items.count < group.count else { break }
                    offset = part.next
                }
            } catch {
                guard this == asked else { return }
                loading = false
                if !(error is CancellationError) {
                    prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_load"))
                }
                return
            }
            loading = false
            var whole = group
            whole.items = items
            if !whole.partial, whole.problem != "wlgroup.too_large" { group = whole }
        }
        opened = EditGroupController(requester: requester, source: source, group: group, revision: page.revision, pageSize: pageSize)
    }

    /// The group's dialog is closed.
    func reopened() { opened = nil }

    func close() {
        timer?.cancel()
        timer = nil
        asked += 1
        loading = false
    }
}

// MARK: - One group

@MainActor
final class EditGroupController: ObservableObject {
    enum Prompt: Equatable {
        case confirmRemove(LocalText)
        case failed(LocalText)
    }

    let source: WordListInfo?
    /// As it is kept.
    let group: WordGroup
    let pageSize: Int
    @Published var prompt: Prompt?
    /// The box: an alternative a line.
    @Published var box: String
    @Published var position: Int
    @Published private(set) var busy = false
    @Published private(set) var finished = false

    let requester: any ControlRequester
    private let revision: String

    init(requester: any ControlRequester, source: WordListInfo?, group: WordGroup, revision: String, pageSize: Int) {
        self.requester = requester
        self.source = source
        self.group = group
        self.revision = revision
        self.pageSize = pageSize
        box = group.items.joined(separator: "\n")
        position = group.position
    }

    /// An imported list keeps what its file says, and a group shown in part must not be replaced by the
    /// part: only the place changes.
    var readOnly: Bool { source != nil || group.partial }
    /// The group as the dialog has it.
    var value: WordGroup {
        let items = readOnly ? group.items : WordGroup.items(of: box, word: group.word)
        return WordGroup(word: group.word, items: items, position: position, count: readOnly ? group.count : items.count)
    }
    /// What the dialog says under its title.
    var note: LocalText {
        group.partial ? .filled("wlgroup.partial", [.literal(String(group.count))]) : .key(readOnly ? "wlgroup.imported" : "wlgroup.local")
    }
    var problem: String? { readOnly ? nil : value.problem }
    /// A group that is only a place needs one.
    var positions: [Int] { WordGroup.positions(position, pageSize: pageSize, required: readOnly && group.count == 0) }
    var sample: WordGroup? { problem == nil && !group.partial ? value : nil }
    var canSave: Bool { !busy && problem == nil && (readOnly || !value.items.isEmpty || position > 0) }
    var canRemove: Bool { source == nil && !busy }

    func save() async {
        guard canSave else { return }
        await send(value, positionOnly: readOnly)
    }

    func askRemove() {
        guard canRemove else { return }
        prompt = .confirmRemove(.joined([
            .filled("wlgroup.remove_title", [.literal(SchemeText.oneLine(group.word))]),
            .lines([.filled("wlgroup.counts", [.literal("1"), .literal(String(group.count))]), .key("wlgroup.remove_hint")]),
        ], separator: "\n\n"))
    }

    func remove() async {
        prompt = nil
        guard canRemove else { return }
        await send(WordGroup(word: group.word), positionOnly: false)
    }

    private func send(_ value: WordGroup, positionOnly: Bool) async {
        busy = true
        defer { busy = false }
        do {
            _ = try await requester.setGroup(id: source?.id ?? FollowerOps.myList, value, positionOnly: positionOnly, revision: revision)
            finished = true
        } catch {
            if error is CancellationError { return }
            prompt = .failed(UserFileMessages.wordListFailure(error, fallback: "wordlists.error_change"))
        }
    }
}

// MARK: - The lines of a mixed file

@MainActor
final class MixedImportController: ObservableObject {
    static let pageRows = 80

    let file: MixedFile
    /// The list the file takes the place of.
    let replacing: WordListInfo?
    let pageSize: Int
    @Published private(set) var rows: [MixedRow]
    /// What a line without a choice of its own is.
    @Published var otherwise = MixedChoice.word
    @Published private(set) var choices: [Int: MixedChoice] = [:]
    /// Places that are not the inherited ones; 0 skips the line.
    @Published private(set) var positions: [Int: Int] = [:]
    @Published private(set) var busy = false
    @Published private(set) var failure: LocalText?
    /// The preview it ended with; the question is WordListsController's.
    private(set) var result: (token: String, skipped: Int, preview: WordListPreview)?
    @Published private(set) var finished = false

    let requester: any ControlRequester
    private var seen: [Int: MixedRow] = [:]
    private var starts = [0]
    private var next: Int

    init(requester: any ControlRequester, file: MixedFile, replacing: WordListInfo?, pageSize: Int) {
        self.requester = requester
        self.file = file
        self.replacing = replacing
        self.pageSize = pageSize
        rows = file.rows
        next = file.next
        remember(file.rows)
    }

    private func remember(_ rows: [MixedRow]) {
        for row in rows where row.word != nil { seen[row.line] = row }
    }

    // MARK: Choices

    func choose(_ choice: MixedChoice?, line: Int) {
        failure = nil
        choices[line] = choice
    }

    func position(of row: MixedRow) -> Int { positions[row.line] ?? row.inherited }

    func place(_ row: MixedRow, at position: Int) {
        failure = nil
        positions[row.line] = position == row.inherited ? nil : position
    }

    /// How many of the lines are imported as things are.
    var taken: Int {
        var count = file.inherited + (otherwise == .skip ? 0 : file.ambiguous)
        for choice in choices.values { count += (choice == .skip ? 0 : 1) - (otherwise == .skip ? 0 : 1) }
        for (line, position) in positions { count += (position > 0 ? 1 : 0) - ((seen[line]?.inherited ?? 0) > 0 ? 1 : 0) }
        return count
    }

    /// A word given two places.
    var conflict: String? {
        var places: [[UInt8]: Int] = [:]
        for (line, position) in positions.sorted(by: { $0.key < $1.key }) where position > 0 {
            guard let word = seen[line]?.word else { continue }
            if let other = places.updateValue(position, forKey: Array(word.utf8)), other != position { return word }
        }
        return nil
    }

    var summary: LocalText { .filled("mixedimport.result", [.literal(String(file.total)), .literal(String(taken))]) }
    var canContinue: Bool { !busy && conflict == nil && (file.automatic || taken > 0) }

    // MARK: Pages

    var hasPages: Bool { file.total > file.rows.count }
    var pageText: LocalText {
        let pages = max((file.total + Self.pageRows - 1) / Self.pageRows, starts.count + (next < file.total ? 1 : 0))
        return .filled("mixedimport.page", [.literal(String(starts.count)), .literal(String(pages))])
    }
    var canGoBack: Bool { !busy && starts.count > 1 }
    var canGoForward: Bool { !busy && next < file.total }

    func previousPage() async {
        guard canGoBack else { return }
        await turn(to: Array(starts.dropLast()))
    }

    func nextPage() async {
        guard canGoForward else { return }
        await turn(to: starts + [next])
    }

    private func turn(to starts: [Int]) async {
        busy = true
        failure = nil
        defer { busy = false }
        do {
            let page = try await requester.mixedRows(token: file.token, offset: starts.last ?? 0)
            rows = page.rows
            next = page.next
            remember(page.rows)
            self.starts = starts
        } catch {
            if !(error is CancellationError) { failure = UserFileMessages.wordListImportFailure(error) }
        }
    }

    /// "Review import": what the choices bring.
    func preview() async {
        guard canContinue else { return }
        busy = true
        failure = nil
        defer { busy = false }
        do {
            result = try await requester.previewMixed(token: file.token, choices: choices, otherwise: otherwise, positions: positions)
            finished = true
        } catch {
            if !(error is CancellationError) { failure = UserFileMessages.wordListImportFailure(error) }
        }
    }
}
