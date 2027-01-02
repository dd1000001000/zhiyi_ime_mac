// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the two My words dialogs of the Word lists page do (settings/editor_my_words.cc), apart from
// the views (App/MyWordsViews.swift) so that it is tested.
//
//   Add words  up to 100 lines; a preview 0.4 s after the typing stops says what the input method
//              makes of each line. Add takes the new ones: the box is previewed first when the
//              preview is not of the box as it is. Lines left out are counted in a notice; a refusal
//              is shown and the box keeps what was typed. One word can be given alternatives and a
//              place (Followers.swift): then it is added as a word only when that is ticked.
//   Edit       a page of 100 words at a time, searched 0.3 s after the typing stops; one Chinese
//              word selected can be given another reading; the selected words are removed after a
//              question, which names exactly the words that then go. The same dialog shows the words of an
//              imported list (Manage, Windows 1.9.6), which cannot be changed.
//
// Changes take effect at once. The page reads its lists again when a dialog closes.

import Foundation

/// The texts of the dialogs' rows.
enum MyWordsText {
    static func problem(_ problem: String) -> LocalText {
        switch problem {
        case "not_pinyin": return .key("words.problem_not_pinyin")
        case "syllable_count": return .key("words.problem_syllable_count")
        case "no_reading": return .key("words.problem_no_reading")
        case "extra_text": return .key("words.problem_extra_text")
        case "mixed": return .key("words.problem_mixed")
        case "too_long": return .key("words.problem_too_long")
        default: return .key("words.problem_not_text")
        }
    }

    static func status(_ line: MyWordLine) -> LocalText {
        switch line.status {
        case "added":
            // Nothing new to type, but added: the user's own word (Dict::is_own_word).
            if line.pinyinKnown && (line.wubiKnown || line.wubi.isEmpty) { return .key("words.status_existing") }
            // Half known: only the Wubi code (or only the reading) goes in.
            if line.pinyinKnown { return .key("words.status_added_wubi") }
            if line.wubiKnown { return .key("words.status_added_pinyin") }
            return .key("words.status_added")
        case "existing": return .key("words.status_existing")
        case "in_list": return .key("words.status_in_list")
        case "repeated": return .key("words.status_repeated")
        default: return .key("words.status_invalid", named: ["problem": problem(line.problem)])
        }
    }

    /// "zhang san feng（推算） · 五笔 xddd"
    static func reading(syllables: String, guessed: Bool, wubi: String) -> LocalText {
        var parts: [LocalText] = []
        if !syllables.isEmpty {
            parts.append(.literal(syllables))
            if guessed { parts.append(.key("words.guessed")) }
            parts.append(.literal(" · "))
        }
        parts.append(wubi.isEmpty ? .key("words.wubi_none") : .key("words.wubi", named: ["code": .literal(wubi)]))
        return .joined(parts, separator: "")
    }

    /// A preview row: "3. 行长    hang zhang · 五笔 tvta    新增".
    static func previewRow(_ line: MyWordLine) -> LocalText {
        let head = LocalText.literal("\(line.line). \(line.text)")
        if line.status == "invalid" { return .joined([head, status(line)], separator: "    ") }
        let how = line.language == "en"
            ? LocalText.key("words.typed_as", named: ["code": .literal(line.code)])
            : reading(syllables: line.syllables, guessed: line.guessed, wubi: line.wubi)
        return .joined([head, how, status(line)], separator: "    ")
    }

    /// A row of the Edit dialog: "行长    hang zhang · 五笔 tvta" / "machine learning    英文".
    static func wordRow(_ word: MyWord) -> LocalText {
        let head = LocalText.literal(word.text)
        if word.language == "en" { return .joined([head, .key("words.english")], separator: "    ") }
        var how = reading(syllables: word.syllables, guessed: word.guessed, wubi: word.wubi)
        // No reading of its own: the system dictionary types it with pinyin already.
        if word.syllables.isEmpty { how = .joined([how, .key("words.pinyin_in_dictionary")], separator: " · ") }
        return .joined([head, how], separator: "    ")
    }

    /// A change that failed: the damaged index and a connection problem say so, else `fallback`.
    /// So does a request too large to be sent (a box that grows past a message when written as
    /// JSON), as on Windows: the general message for it is about saving settings.
    static func failure(_ error: Error, fallback: String) -> LocalText {
        if case SettingsError.serverError(EOVERFLOW) = error { return .key(fallback) }
        // A word of too many alternatives.
        if (error as? WordListRefusal)?.code == WordListOps.errorFollowerLimit { return .key("wordlists.mixed_limit") }
        return UserFileMessages.wordListFailure(error, fallback: fallback)
    }
}

// MARK: - Add words

@MainActor
final class AddWordsController: ObservableObject {
    enum Prompt: Equatable {
        /// Added, but not every line (words.added_partial): OK closes the dialog.
        case addedPartly(LocalText)
        case failed(LocalText)
    }

    /// editor_my_words.cc kPreviewDelayMs.
    static let previewDelay: TimeInterval = 0.4

    @Published var prompt: Prompt?
    /// The box.
    @Published private(set) var text = ""
    /// The preview: one row a line, and the line under them.
    @Published private(set) var rows: [LocalText] = []
    @Published private(set) var summary = LocalText.key("words.preview_empty")
    /// Lines the preview found new.
    @Published private(set) var newCount = 0
    @Published private(set) var adding = false
    /// The words went in; nothing more is added from this box.
    @Published private(set) var added = false
    /// The dialog is done: close it.
    @Published private(set) var finished = false

    // The group of the one word (wordlists.js addWords).
    /// The box of alternatives, one a line.
    @Published var items = ""
    /// 1...10; 0: after the word.
    @Published var position = 0
    /// Add the word itself too.
    @Published var addsWord = false
    @Published private(set) var lines: [MyWordLine] = []

    let requester: any ControlRequester
    /// Opened for a word that is there ("Add alternatives…").
    let existingWord: String
    let pageSize: Int
    private let scheduler: any Scheduler
    private var timer: ScheduledWork?
    /// Counts the changes of the box; an answer for an older box is dropped.
    private var version = 0
    private var previewedVersion = 0
    /// The word `addsWord` was set for.
    private var tickedFor = ""

    init(requester: any ControlRequester, existingWord: String = "", pageSize: Int = 7,
         scheduler: any Scheduler = MainScheduler()) {
        self.requester = requester
        self.existingWord = existingWord
        self.pageSize = pageSize
        self.scheduler = scheduler
        if !existingWord.isEmpty {
            text = existingWord
            version = 1
        }
    }

    /// The preview is of the box as it is.
    var previewIsCurrent: Bool { previewedVersion == version }

    private var trimmed: String { MyWordOps.boxText(text).trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSingle: Bool { !trimmed.contains("\n") }
    /// The box's only line, as it was read.
    private var line: MyWordLine? { isSingle && previewIsCurrent && lines.count == 1 ? lines[0] : nil }

    /// The word the alternatives are of; "" none.
    var word: String {
        if let line, line.status != "invalid" { return line.text }
        return isSingle && !trimmed.contains(where: \.isWhitespace) ? trimmed : ""
    }
    var group: WordGroup {
        let items = WordGroup.items(of: self.items, word: word)
        return WordGroup(word: word, items: items, position: position, count: items.count)
    }
    /// Alternatives or a place are given.
    var isGrouped: Bool { position > 0 || !items.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The box can be given a group, or was.
    var showsGroup: Bool { isSingle || isGrouped }
    var canAddWord: Bool { line?.status == "added" }
    /// "Also add … as a regular word" is there.
    var asksForWord: Bool { isGrouped && !word.isEmpty }
    /// Only the group is kept: the preview of the words says nothing then.
    var keepsGroupOnly: Bool { asksForWord && !(addsWord && canAddWord) }
    var groupProblem: String? { asksForWord ? group.problem : nil }
    var sample: WordGroup? { asksForWord && groupProblem == nil ? group : nil }

    /// What is said about the group (a text key).
    var groupNote: String? {
        guard isGrouped, previewIsCurrent else { return nil }
        if !isSingle { return "wlgroup.single" }
        if word.isEmpty { return "wlgroup.need_word" }
        if position == 0 && group.items.isEmpty { return "wlgroup.need_item" }
        if let groupProblem { return groupProblem }
        guard keepsGroupOnly, let line, !line.known, !["existing", "in_list", "repeated"].contains(line.status) else { return nil }
        return "wlgroup.missing"
    }

    var canAdd: Bool {
        guard !adding, !added else { return false }
        guard isGrouped else { return newCount > 0 }
        return isSingle && !word.isEmpty && groupProblem == nil && (position > 0 || !group.items.isEmpty)
    }

    /// The tick follows the word: a new word is added with its alternatives, one that is there is not.
    private func followWord() {
        if tickedFor != word {
            tickedFor = word
            addsWord = canAddWord && line?.known == false && existingWord.isEmpty
        }
        if !canAddWord { addsWord = false }
    }

    func setText(_ new: String) {
        guard !new.utf8.elementsEqual(text.utf8) else { return }
        text = new
        version += 1
        timer?.cancel()
        timer = scheduler.schedule(after: Self.previewDelay) { [weak self] in
            Task { await self?.preview() }
        }
    }

    /// Asks the input method what it makes of the box (nothing is kept).
    func preview() async {
        timer?.cancel()
        timer = nil
        let asked = version
        let box = MyWordOps.boxText(text)
        let count = MyWordOps.wordLineCount(box)
        func show(_ summary: LocalText, _ rows: [LocalText] = [], new: Int = 0, lines: [MyWordLine] = []) {
            self.summary = summary
            self.rows = rows
            self.lines = lines
            newCount = new
            previewedVersion = asked
            followWord()
        }
        let tooMany = LocalText.key("words.too_many_lines", named: [
            "max": .literal(String(MyWordOps.maxLines)), "count": .literal(String(count)),
        ])
        if count == 0 { return show(.key("words.preview_empty")) }
        if count > MyWordOps.maxLines || box.utf8.count > MyWordOps.maxTextBytes { return show(tooMany) }
        do {
            let lines = try await requester.previewWords(box)
            guard asked == version else { return }
            var zh = 0, en = 0, known = 0, invalid = 0
            for line in lines {
                if line.status == "added" {
                    if line.language == "en" { en += 1 } else { zh += 1 }
                } else if line.status == "invalid" {
                    invalid += 1
                } else {
                    known += 1
                }
            }
            show(.key("words.summary", named: [
                "added": .literal(String(zh + en)), "zh": .literal(String(zh)), "en": .literal(String(en)),
                "known": .literal(String(known)), "invalid": .literal(String(invalid)),
            ]), lines.map(MyWordsText.previewRow), new: zh + en, lines: lines)
        } catch {
            guard asked == version, !(error is CancellationError) else { return }
            if (error as? WordListRefusal)?.code == MyWordOps.errorTooManyLines { return show(tooMany) }
            show(MyWordsText.failure(error, fallback: "words.error_load"))
        }
    }

    /// Add: the new words go into My words.
    func add() async {
        guard !adding, !added else { return }
        adding = true
        defer { adding = false }
        if !previewIsCurrent { await preview() }
        // Only what the preview shows is added.
        adding = false
        guard previewIsCurrent, canAdd else { return }
        adding = true
        do {
            let lines = isGrouped
                ? try await requester.addWords(keepsGroupOnly ? "" : MyWordOps.boxText(trimmed), group: group)
                : try await requester.addWords(MyWordOps.boxText(text))
            added = true
            let new = lines.filter { $0.status == "added" }.count
            if lines.count > new {
                prompt = .addedPartly(.key("words.added_partial", named: [
                    "added": .literal(String(new)), "skipped": .literal(String(lines.count - new)),
                ]))
            } else {
                finished = true
            }
        } catch {
            let reason: LocalText
            if (error as? WordListRefusal)?.code == WordListOps.errorNothingNew {
                reason = .key("words.nothing_new")
            } else {
                reason = MyWordsText.failure(error, fallback: "words.error_add")
            }
            await preview()  // (an answer that did not come may have added them: the rows say so)
            prompt = .failed(reason)
        }
    }

    /// OK of the notice about the lines left out.
    func acknowledge() {
        prompt = nil
        if added { finished = true }
    }

    /// The dialog is gone.
    func close() {
        timer?.cancel()
        timer = nil
    }
}

// MARK: - Edit

@MainActor
final class EditWordsController: ObservableObject {
    enum Prompt: Equatable {
        /// Remove these words? (words.remove_confirm)
        case confirmRemove([MyWord], LocalText)
        /// The readings worked out for the list.
        case readings(LocalText)
        case failed(LocalText)
    }

    /// How many worked-out readings the readings prompt lists (kShownGuessedWords).
    static let shownReadings = 40
    /// editor_my_words.cc kSearchDelayMs.
    static let searchDelay: TimeInterval = 0.3

    @Published var prompt: Prompt?
    @Published private(set) var query = ""
    /// The page shown, from `offset` of the `total` words the search finds.
    @Published private(set) var words: [MyWord] = []
    @Published private(set) var offset = 0
    @Published private(set) var total = 0
    @Published private(set) var loaded = false
    /// Rows of `words` (by number: two words may be equal to Swift and not to the input method).
    @Published private(set) var selection: Set<Int> = []
    /// The reading box.
    @Published var reading = ""
    @Published private(set) var busy = false

    let requester: any ControlRequester
    /// The imported list whose words these are; nil: My words.
    let source: WordListInfo?
    private let scheduler: any Scheduler
    private var timer: ScheduledWork?
    /// Counts the pages asked for; the answer to an older one is dropped.
    private var asked = 0
    /// The search whose page is shown: `offset` counts the words that one finds.
    private var shownQuery = ""

    init(requester: any ControlRequester, source: WordListInfo? = nil, scheduler: any Scheduler = MainScheduler()) {
        self.requester = requester
        self.source = source
        self.scheduler = scheduler
    }

    var rows: [LocalText] { words.map(MyWordsText.wordRow) }

    var pageText: LocalText {
        if !loaded { return .literal("") }
        if total == 0 { return .key("words.page_empty") }
        return .key("words.page", named: ["from": .literal(String(offset + 1)), "to": .literal(String(offset + words.count)),
                                          "total": .literal(String(total))])
    }

    var canGoBack: Bool { offset > 0 && !busy }
    var canGoForward: Bool { offset + words.count < total && !busy }

    /// The one Chinese word selected: it can be given alternatives, and in My words another reading.
    var readingWord: MyWord? {
        guard selection.count == 1, let row = selection.first, words.indices.contains(row),
              words[row].language == "zh" else { return nil }
        return words[row]
    }

    var canJoin: Bool { readingWord != nil && !busy }
    var canSetReading: Bool { source == nil && canJoin }
    var canRemove: Bool { source == nil && !selection.isEmpty && !busy }
    var hasReadings: Bool { (source?.guessed ?? 0) > 0 }

    func select(_ rows: Set<Int>) {
        let valid = rows.filter { words.indices.contains($0) }
        guard valid != selection else { return }  // the list says it again: the reading typed stays
        selection = valid
        reading = readingWord?.syllables ?? ""
    }

    func setQuery(_ new: String) {
        guard !new.utf8.elementsEqual(query.utf8) else { return }
        query = new
        timer?.cancel()
        timer = scheduler.schedule(after: Self.searchDelay) { [weak self] in
            Task { await self?.load(from: 0) }
        }
    }

    /// The page at `start` of the words the search finds.
    func load(from start: Int) async {
        timer?.cancel()
        timer = nil
        asked += 1
        let this = asked
        let search = query
        do {
            var start = max(0, start)
            var page = MyWordsPage(words: [], total: 0)
            // A search longer than a word may be finds nothing (and cannot be sent).
            if search.utf8.count <= MyWordOps.maxWordBytes {
                page = try await requester.queryWords(search, offset: start, limit: MyWordOps.pageSize, list: source?.id ?? "")
                // Past the end (the last words of the last page removed): the last page.
                if page.total > 0, start >= page.total {
                    start = (page.total - 1) / MyWordOps.pageSize * MyWordOps.pageSize
                    page = try await requester.queryWords(search, offset: start, limit: MyWordOps.pageSize, list: source?.id ?? "")
                }
            }
            guard this == asked else { return }
            words = page.words
            total = page.total
            offset = page.total == 0 ? 0 : start
            shownQuery = search
            loaded = true
            selection = []
            reading = ""
        } catch {
            guard this == asked, !(error is CancellationError) else { return }
            selection = []
            reading = ""
            prompt = .failed(MyWordsText.failure(error, fallback: "words.error_load"))
        }
    }

    // A search not yet shown (waiting, or not answered) goes first, from its first page: the page
    // numbers shown are of another search.
    private var searchIsShown: Bool { query.utf8.elementsEqual(shownQuery.utf8) }

    func previousPage() async {
        guard canGoBack else { return }
        await load(from: searchIsShown ? offset - MyWordOps.pageSize : 0)
    }

    func nextPage() async {
        guard canGoForward else { return }
        await load(from: searchIsShown ? offset + MyWordOps.pageSize : 0)
    }

    /// The page shown, read again after a change.
    private func reload() async {
        await load(from: searchIsShown ? offset : 0)
    }

    func changeReading() async {
        guard canSetReading, let word = readingWord else { return }
        let pinyin = reading
        guard !pinyin.isEmpty, !pinyin.utf8.elementsEqual(word.syllables.utf8) else { return }
        guard pinyin.utf8.count <= MyWordOps.maxWordBytes else {
            prompt = .failed(Self.badReading("not_pinyin"))
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await requester.setReading(word, pinyin: pinyin)
            await reload()
        } catch {
            if error is CancellationError { return }
            switch (error as? WordListRefusal)?.code {
            case MyWordOps.errorReading:  // the selection and what was typed stay, to be corrected
                prompt = .failed(Self.badReading((error as? WordListRefusal)?.problem ?? ""))
            case MyWordOps.errorReadingKnown:
                prompt = .failed(.key("words.reading_known"))
            default:
                await reload()  // show what is kept now
                prompt = .failed(MyWordsText.failure(error, fallback: "words.error_change"))
            }
        }
    }

    private static func badReading(_ problem: String) -> LocalText {
        .key("words.reading_bad", named: ["problem": MyWordsText.problem(problem)])
    }

    /// The readings worked out for the list (show_guessed_readings).
    func showReadings() async {
        guard let source, hasReadings else { return }
        do {
            let words = try await requester.guessedReadings(id: source.id)
            var parts: [LocalText] = [.key("wordlists.guessed_intro", named: ["name": .literal(source.name)]), .literal("")]
            parts += words.prefix(Self.shownReadings).map { .literal($0.text + "    " + $0.pinyin) }
            if source.guessed > Self.shownReadings {
                parts += [.literal(""), .key("wordlists.guessed_more", named: ["count": .literal(String(source.guessed))])]
            }
            prompt = .readings(.lines(parts))
        } catch {
            if error is CancellationError { return }
            prompt = .failed(MyWordsText.failure(error, fallback: "wordlists.error_load"))
        }
    }

    func askRemove() {
        guard canRemove else { return }
        let chosen = selection.sorted().map { words[$0] }
        prompt = .confirmRemove(chosen, .key("words.remove_confirm", named: ["count": .literal(String(chosen.count))]))
    }

    /// The question was answered yes: the words it named go.
    func remove(_ chosen: [MyWord]) async {
        prompt = nil
        guard !busy, !chosen.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            try await requester.removeWords(chosen)
            await reload()
        } catch {
            if error is CancellationError { return }
            await reload()
            prompt = .failed(MyWordsText.failure(error, fallback: "words.error_change"))
        }
    }

    /// The dialog is gone.
    func close() {
        timer?.cancel()
        timer = nil
    }
}

// MARK: - Which dialog is open

enum MyWordsDialog: Identifiable {
    case add(AddWordsController)
    case edit(EditWordsController)
    /// The alternatives and places of My words or of a list, and one of them; closing that one goes back.
    case groups(GroupsController)
    case group(EditGroupController, back: GroupsController)
    /// The lines of a file that can be read both ways.
    case mixed(MixedImportController)

    var id: String {
        switch self {
        case .add: return "add"
        case .edit: return "edit"
        case .groups: return "groups"
        case .group: return "group"
        case .mixed: return "mixed"
        }
    }
}

extension WordListsController {
    func openAddWords() {
        guard myWordsDialog == nil else { return }
        myWordsDialog = .add(AddWordsController(requester: requester, pageSize: pageSize()))
    }

    /// "Add alternatives…" of the word selected in the Edit dialog, which it takes the place of.
    func openAddAlternatives(from edit: EditWordsController) {
        guard case .edit(let shown)? = myWordsDialog, shown === edit, edit.canJoin, let word = edit.readingWord else { return }
        edit.close()
        let add = AddWordsController(requester: requester, existingWord: word.text, pageSize: pageSize())
        myWordsDialog = .add(add)
        Task { await add.preview() }
    }

    /// Edit… of My words: its groups when it has any (wordlists.js manage).
    func openEditWords() {
        guard myWordsDialog == nil else { return }
        show(groups: myWords.contains { $0.groups > 0 }, of: nil)
    }

    /// Manage of an imported list.
    func openList(_ id: String) {
        guard myWordsDialog == nil, let list = lists.first(where: { $0.id == id }) else { return }
        show(groups: list.groups > 0, of: list)
    }

    private func show(groups: Bool, of source: WordListInfo?) {
        myWordsDialog = groups
            ? .groups(GroupsController(requester: requester, source: source, pageSize: pageSize()))
            : .edit(EditWordsController(requester: requester, source: source))
    }

    /// The other tab of the dialog that is open.
    func showGroups(_ groups: Bool) {
        switch myWordsDialog {
        case let .edit(edit)? where groups && !edit.busy:
            edit.close()
            show(groups: true, of: edit.source)
        case let .groups(list)? where !groups:
            list.close()
            show(groups: false, of: list.source)
        default: break
        }
    }

    /// Edit… of the group selected.
    func openGroup() async {
        guard case let .groups(list)? = myWordsDialog else { return }
        await list.open()
        guard let group = list.opened, case let .groups(shown)? = myWordsDialog, shown === list else { return }
        myWordsDialog = .group(group, back: list)
    }

    /// The dialog is closed: the page shows what the input method keeps now.
    func closeMyWordsDialog() async {
        switch myWordsDialog {
        case let .add(add)?: add.close()
        case let .edit(edit)?: edit.close()
        case let .groups(list)?: list.close()
        case let .group(_, back)?:
            back.reopened()
            myWordsDialog = .groups(back)
            await load()
            return
        case let .mixed(mixed)?:
            finishMixed(mixed)
            return
        case nil: return
        }
        myWordsDialog = nil
        await load()
    }
}
