// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the phrase list of the Quick phrases page does (settings/editor_phrase_panel.cc), apart from
// the view (App/PhraseViews.swift) so that it is tested. The phrases are the file phrases.ini
// (PhraseFile.swift, PhraseDocument.swift); every change is written at once, and every change starts
// from the file as it is now, so what was edited by hand or imported with a backup meanwhile stays:
//   Add, Edit   one phrase at a time: letters (up to 32, not starting with u or v, which start U
//               mode and V mode, unless the phrase edited has that code already), then maybe one "/"
//               (the gather key), the place 1-9 and the text; one line, unless the phrase has
//               several already
//   Remove      asked first
//   Import      Sogou's phrases.ini or Rime's custom_phrase.txt; those not there yet (by letters
//               and text) are added; what was left out is counted, by reason
//   Export      Sogou's way (UTF-16) or Rime's (which has no multi-line or date phrases)
//   Clear       all of them, asked first
// The list shows the first 150.

import Foundation

enum PhraseExportFormat: Sendable, CaseIterable {
    case sogou, rime

    var titleKey: String { self == .sogou ? "phrases.filter_sogou" : "phrases.filter_rime" }
    var fileExtension: String { self == .sogou ? "ini" : "txt" }
    /// The name the save dialog proposes.
    var fileName: String { (self == .sogou ? "phrases" : "custom_phrase") + "." + fileExtension }
}

/// The phrase an edit or a removal is about, as the window showed it.
struct PhraseTarget: Equatable, Sendable {
    var index: Int
    var phrase: CustomPhrase

    /// Where it is in `phrases` now: at its place, else the first one like it.
    func find(in phrases: [CustomPhrase]) -> Int? {
        if index >= 0 && index < phrases.count && phrases[index] == phrase { return index }
        return phrases.firstIndex(of: phrase)
    }
}

/// What the Add / Edit dialog holds.
struct PhraseDraft: Equatable, Identifiable, Sendable {
    let id = UUID()
    /// Nil: adding.
    let original: PhraseTarget?
    var code = ""
    var position = 1
    var text = ""
    /// The phrase has several lines already: the text field keeps them.
    let multiline: Bool
    /// Why it was not saved; the dialog stays open with what was typed.
    var failure: LocalText?

    init(original: PhraseTarget?) {
        self.original = original
        if let phrase = original?.phrase {
            code = phrase.code
            position = phrase.position
            text = phrase.text
        }
        multiline = original?.phrase.textBytes.contains(10) ?? false
    }

    /// The letters, lowercase (the Windows field is ES_LOWERCASE).
    static func lowercased(_ code: String) -> String {
        String(String.UnicodeScalarView(code.unicodeScalars.map {
            $0 >= "A" && $0 <= "Z" ? Unicode.Scalar($0.value + 32)! : $0
        }))
    }

    /// The letters after an edit of the field: lowercase, and what is typed or pasted is taken only
    /// as far as 32 characters hold it (the Windows field's EM_SETLIMITTEXT); what was there stays.
    static func edited(_ old: String, to new: String) -> String {
        let limit = CustomPhrases.maxCodeBytes
        let next = Array(lowercased(new).unicodeScalars)
        if next.count <= limit { return lowercased(new) }
        let previous = Array(old.unicodeScalars)
        var head = 0
        while head < previous.count && head < next.count && previous[head] == next[head] { head += 1 }
        var tail = 0
        while tail < previous.count - head && tail < next.count - head
                && previous[previous.count - 1 - tail] == next[next.count - 1 - tail] {
            tail += 1
        }
        let taken = next[head..<(next.count - tail)].prefix(max(0, limit - head - tail))
        let whole = Array(next[..<head]) + Array(taken) + Array(next[(next.count - tail)...])
        return String(String.UnicodeScalarView(whole.prefix(limit)))
    }

    /// `before`: the code of the phrase edited, which stays allowed whatever it begins with
    /// (phrase_problem of settings/lists_view_model.cc).
    static func isAllowedCode(_ code: String, before: String = "") -> Bool {
        CustomPhrases.isValidCode(code) && (code == before || !(code.hasPrefix("u") || code.hasPrefix("v")))
    }

    /// The text as the file keeps it: "\n" line ends, no line breaks or spaces after it
    /// (phrase_text).
    static func fileText(_ text: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var previous: UInt8 = 0
        for byte in text.utf8 {
            if byte == 13 { bytes.append(10) } else if !(byte == 10 && previous == 13) { bytes.append(byte) }
            previous = byte
        }
        while let last = bytes.last, last == 10 || last == 32 { bytes.removeLast() }
        return bytes
    }

    /// Add / Save can be pressed.
    var canSave: Bool {
        Self.isAllowedCode(code, before: original?.phrase.code ?? "") && !CustomPhrases.isBlank(Self.fileText(text))
    }

    /// The phrase to write; throws why the file cannot hold it.
    func phrase() throws -> CustomPhrase {
        let bytes = Self.fileText(text)
        if bytes.count > CustomPhrases.maxPhraseBytes { throw PhraseError.tooLong }
        let phrase = CustomPhrase(code: code, position: min(max(position, 1), CustomPhrases.maxPosition), textBytes: bytes)
        // As the input method would read it from the file.
        let file = [0xEF, 0xBB, 0xBF] + CustomPhrases.serialize([phrase])
        guard canSave, CustomPhrases.parse(file) == [phrase] else { throw PhraseError.unstorable }
        return phrase
    }
}

enum PhraseMessages {
    static func reason(_ error: Error) -> LocalText {
        guard let error = error as? PhraseError else {
            return .failure(ConfigModel.settingsErrorNonisolated(error))
        }
        switch error {
        case .changed: return .key("mac.phrases.changed")
        case let .unreadable(path): return .key("mac.phrases.unreadable", args: [path])
        case .unstorable: return .key("mac.phrases.unstorable")
        case .tooLong: return .key("mac.phrases.too_long")
        case let .fileTooLarge(path): return .key("mac.phrases.file_too_large", args: [path])
        case .moving: return .key("general.data_moving")
        case .exportOverOwn: return .key("mac.phrases.export_own")
        case .full: return .key("mac.phrases.full", args: [String(CustomPhrases.maxPhrases)])
        }
    }

    /// `what` failed, and why.
    static func failure(_ what: String, _ error: Error) -> LocalText { .lines([.key(what), reason(error)]) }

    /// `message`, and what the file had that was not read, by reason (with_phrase_skips of
    /// settings/lists_view_model.cc).
    private static func with(_ skips: PhraseSkips, _ message: LocalText) -> LocalText {
        if skips.total == 0 { return message }
        let reasons = [(skips.badCode, "phrases.skip_code"), (skips.badText, "phrases.skip_text"),
                       (skips.badRow, "phrases.skip_row"), (skips.overLimit, "phrases.skip_limit")]
            .filter { $0.0 > 0 }.map { LocalText.key($0.1, named: ["count": .literal(String($0.0))]) }
        let joined = reasons.dropFirst().reduce(reasons[0]) {
            .joined([$0, .key("phrases.skip_separator"), $1], separator: "")
        }
        return .key("phrases.imported_skipped",
                    named: ["imported": message, "count": .literal(String(skips.total)), "reasons": joined])
    }

    static func imported(added: Int, read: Int, _ skips: PhraseSkips) -> LocalText {
        with(skips, .key("phrases.imported", named: ["read": .literal(String(read)), "added": .literal(String(added))]))
    }

    /// The file has no phrase to import.
    static func notImported(_ skips: PhraseSkips) -> LocalText {
        // Only lines of no phrase at all: another kind of file, whose lines are not worth counting.
        with(skips.total > skips.badRow ? skips : PhraseSkips(), .key("phrases.error_format"))
    }

    /// One line of the list: the letters, the place, the first line of the phrase (40 characters).
    static func row(_ phrase: CustomPhrase) -> LocalText {
        let end = phrase.textBytes.firstIndex(of: 10)
        var shown = String(decoding: phrase.textBytes[..<(end ?? phrase.textBytes.endIndex)], as: UTF8.self)
        if end != nil { shown += "…" }
        if shown.count > 40 { shown = String(shown.prefix(40)) + "…" }
        return .joined([.literal(phrase.code), .key("phrases.position_n", named: ["n": .literal(String(phrase.position))]),
                        .literal(shown)], separator: "    ")
    }
}

@MainActor
final class PhrasesController: ObservableObject {
    static let rowLimit = 150

    enum Prompt: Equatable {
        case confirmRemove(PhraseTarget, LocalText)
        /// The phrases the question counts.
        case confirmClear([CustomPhrase], LocalText)
        case notice(LocalText)
        case failed(LocalText)
    }

    @Published private(set) var phrases: [CustomPhrase] = []
    /// How many more the file holds than the input method reads (CustomPhrases.maxPhrases).
    @Published private(set) var beyondLimit = 0
    /// The file was read (else the list says it is being read).
    @Published private(set) var loaded = false
    /// Why the list cannot be changed: the file could not be read, or cannot be written back.
    @Published private(set) var blocked: LocalText?
    @Published private(set) var busy = false
    @Published var editor: PhraseDraft?
    @Published var prompt: Prompt?

    let locator: any PhraseFolderLocator
    /// Counts the changes: a read that began before one is out of date.
    private var generation = 0
    /// Called just before the file is replaced (the tests change it there).
    var beforeReplace: @Sendable () -> Void = {}

    init(locator: any PhraseFolderLocator) {
        self.locator = locator
    }

    var canChange: Bool { loaded && blocked == nil && !busy }
    var canExport: Bool { loaded && !phrases.isEmpty && !busy }
    var rows: ArraySlice<CustomPhrase> { phrases.prefix(Self.rowLimit) }
    var hasMore: Bool { phrases.count > Self.rowLimit }
    /// The text instead of the list: reading, or none. Nil when there are rows or the file could
    /// not be read.
    var emptyTextKey: String? {
        if !loaded { return blocked == nil ? "phrases.loading" : nil }
        return phrases.isEmpty && blocked == nil ? "phrases.empty" : nil
    }

    private struct Snapshot: Sendable {
        var phrases: [CustomPhrase]
        var beyondLimit: Int
        var lossless: Bool
        var path: String
    }

    /// Reads the file again (the page appears, the window comes to the front).
    func load() async {
        if busy { return }
        let at = generation
        do {
            let folder = try await locator.dataFolder()
            let snapshot = try await Task.detached { () throws -> Snapshot in
                let document = PhraseDocument(file: try PhraseFile.read(inDataFolder: folder))
                return Snapshot(phrases: document.phrases, beyondLimit: document.beyondLimit.count,
                                lossless: document.lossless,
                                path: PhraseFile.url(inDataFolder: folder).path)
            }.value
            if at != generation { return }
            phrases = snapshot.phrases
            beyondLimit = snapshot.beyondLimit
            loaded = true
            blocked = snapshot.lossless ? nil : PhraseMessages.reason(PhraseError.unreadable(path: snapshot.path))
        } catch {
            if at != generation || error is CancellationError { return }
            phrases = []
            beyondLimit = 0
            loaded = false
            blocked = PhraseMessages.failure("mac.phrases.error_read", error)
        }
    }

    /// Reads the file, applies `change` and writes it when the phrases differ. `change` returns the
    /// phrases there must be afterwards: nothing is written unless the new file reads as exactly
    /// those (followed, when the file holds more than are read, by the first of the others).
    private func write(_ change: @escaping @Sendable (inout PhraseDocument) throws -> [CustomPhrase]) async throws {
        generation += 1
        busy = true
        defer { busy = false }
        let folder = try await locator.dataFolder()
        let before = beforeReplace
        let written = try await Task.detached { () throws -> (phrases: [CustomPhrase], beyond: Int) in
            let file = try PhraseFile.read(inDataFolder: folder)
            var document = PhraseDocument(file: file)
            let path = PhraseFile.url(inDataFolder: folder).path
            if !document.lossless { throw PhraseError.unreadable(path: path) }
            let old = document.phrases
            let others = document.beyondLimit
            let wanted = try change(&document)
            if wanted == old { return (old, others.count) }
            let read = Array((wanted + others).prefix(CustomPhrases.maxPhrases))
            let bytes = document.bytes()
            if bytes.count > PhraseFile.maxBytes { throw PhraseError.fileTooLarge(path: path) }
            if CustomPhrases.parse(bytes) != read { throw PhraseError.unstorable }
            // A GBK or Big5 file becomes UTF-8: guessing the encoding can be wrong, so its bytes are kept.
            let suffix = document.encoding == .big5 ? ".big5-backup" : ".gbk-backup"
            try PhraseFile.replace(inDataFolder: folder, with: bytes, expecting: file,
                                   keepingCopy: document.encoding.isGuess ? suffix : nil, beforeRename: before)
            return (read, wanted.count + others.count - read.count)
        }.value
        generation += 1
        phrases = written.phrases
        beyondLimit = written.beyond
        loaded = true
        blocked = nil
    }

    /// A change that failed: say why, and show the file as it is now.
    private func report(_ what: String, _ error: Error) async {
        if error is CancellationError { return }
        await load()
        prompt = .failed(PhraseMessages.failure(what, error))
    }

    // MARK: Add and Edit

    func beginAdd() {
        guard canChange else { return }
        if phrases.count >= CustomPhrases.maxPhrases {
            prompt = .failed(PhraseMessages.reason(PhraseError.full))
            return
        }
        editor = PhraseDraft(original: nil)
    }

    func beginEdit(_ index: Int) {
        guard canChange, index >= 0, index < phrases.count else { return }
        editor = PhraseDraft(original: PhraseTarget(index: index, phrase: phrases[index]))
    }

    func cancelEditor() {
        if !busy { editor = nil }
    }

    /// Add / Save of the dialog. It closes only when the file was written.
    func saveEditor() async {
        guard !busy, let draft = editor, draft.canSave else { return }
        do {
            let phrase = try draft.phrase()
            let original = draft.original
            try await write { document in
                var wanted = document.phrases
                if let original {
                    guard let index = original.find(in: wanted) else { throw PhraseError.changed }
                    wanted[index] = phrase
                    document.replace(at: index, with: phrase)
                } else {
                    if wanted.count >= CustomPhrases.maxPhrases { throw PhraseError.full }
                    wanted.append(phrase)
                    document.append(phrase)
                }
                return wanted
            }
            editor = nil
        } catch {
            if error is CancellationError { return }
            await load()
            editor?.failure = PhraseMessages.failure("phrases.error_save", error)
        }
    }

    // MARK: Remove and Clear

    func askRemove(_ index: Int) {
        guard canChange, index >= 0, index < phrases.count else { return }
        let target = PhraseTarget(index: index, phrase: phrases[index])
        prompt = .confirmRemove(target, .key("phrases.remove_confirm", named: ["phrase": PhraseMessages.row(target.phrase)]))
    }

    func remove(_ target: PhraseTarget) async {
        guard !busy else { return }
        prompt = nil
        do {
            try await write { document in
                var wanted = document.phrases
                guard let index = target.find(in: wanted) else { throw PhraseError.changed }
                wanted.remove(at: index)
                document.remove(at: index)
                return wanted
            }
        } catch {
            await report("phrases.error_save", error)
        }
    }

    func askClear() {
        guard canChange, !phrases.isEmpty else { return }
        var question = LocalText.key("phrases.clear_confirm", named: ["count": .literal(String(phrases.count))])
        // Only what is listed is cleared; the question says what stays.
        if beyondLimit > 0 {
            let stays = LocalText.key("mac.phrases.clear_beyond",
                                      args: [String(beyondLimit), String(CustomPhrases.maxPhrases)])
            question = .joined([question, stays], separator: "\n\n")
        }
        prompt = .confirmClear(phrases, question)
    }

    /// `asked`: the phrases of the question; others in the file now would be lost unasked.
    func clear(_ asked: [CustomPhrase]) async {
        guard !busy else { return }
        prompt = nil
        do {
            try await write { document in
                if document.phrases != asked { throw PhraseError.changed }
                document.removeAll()
                return []
            }
        } catch {
            await report("phrases.error_save", error)
        }
    }

    // MARK: Import and Export

    private final class ImportCount: @unchecked Sendable {
        var added = 0
        var overLimit = 0
    }

    func importFile(_ url: URL) async {
        guard canChange else { return }
        let read: [CustomPhrase]
        var skips: PhraseSkips
        do {
            (read, skips) = try await Task.detached { CustomPhrases.parseAny(try PhraseFile.read(url) ?? []) }.value
        } catch {
            prompt = .failed(PhraseMessages.failure("wordlists.error_open", error))
            return
        }
        if read.isEmpty {
            prompt = .failed(PhraseMessages.notImported(skips))
            return
        }
        let count = ImportCount()
        do {
            // (merge_custom_phrases)
            try await write { document in
                struct Known: Hashable {
                    let code: String
                    let text: [UInt8]
                }
                var wanted = document.phrases
                var known = Set(wanted.map { Known(code: $0.code, text: $0.textBytes) })
                for phrase in read where !known.contains(Known(code: phrase.code, text: phrase.textBytes)) {
                    if wanted.count >= CustomPhrases.maxPhrases {
                        count.overLimit += 1
                        continue
                    }
                    known.insert(Known(code: phrase.code, text: phrase.textBytes))
                    wanted.append(phrase)
                    document.append(phrase)
                    count.added += 1
                }
                return wanted
            }
        } catch {
            await report("phrases.error_save", error)
            return
        }
        skips.overLimit += count.overLimit
        prompt = .notice(PhraseMessages.imported(added: count.added, read: read.count, skips))
    }

    /// Writes the phrases of the file as it is now to `url`.
    func export(to url: URL, format: PhraseExportFormat) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let folder = try await locator.dataFolder()
            let (count, skipped) = try await Task.detached { () throws -> (Int, Int) in
                let phrases = PhraseDocument(file: try PhraseFile.read(inDataFolder: folder)).phrases
                if phrases.isEmpty { throw PhraseError.changed }
                let output = format == .rime ? CustomPhrases.serializeRime(phrases)
                    : (bytes: CustomPhrases.sogouExport(phrases), skipped: 0)
                try PhraseFile.export(output.bytes, to: url, own: PhraseFile.url(inDataFolder: folder))
                return (phrases.count - output.skipped, output.skipped)
            }.value
            prompt = .notice(.key(skipped > 0 ? "phrases.exported_skipped" : "phrases.exported",
                                  named: ["count": .literal(String(count)), "skipped": .literal(String(skipped))]))
        } catch {
            if error is CancellationError { return }
            prompt = .failed(PhraseMessages.failure("phrases.error_export", error))
        }
    }
}
