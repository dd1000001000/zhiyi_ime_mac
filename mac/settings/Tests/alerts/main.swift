// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
//   alert-tests <staged-strings-dir>
//
// The alerts of the real window (App/RootView.swift with its pages, over FakeBackend and a data
// folder that answers from here), in a window that is never shown (SheetSpy.swift): each question's
// button is clicked, and what SwiftUI then asks to present is compared with what the user must see.
// The next alert has to appear however fast the work behind the button is, and the answered question
// must not be asked again. build_settings.sh builds and runs it beside the selftest (it needs a
// window server). What it cannot see: how AppKit animates a real sheet, and the file dialogs (Back
// Up First… opens a save panel: its button is not clicked).

import AppKit
import CryptoKit
import SwiftUI

// MARK: The backend

/// FakeBackend plus the data folder requests (FakeBackend has none).
final class AlertBackend: SettingsBackend, DataFolderTransport, @unchecked Sendable {
    let fake = FakeBackend()
    private let lock = NSLock()
    private var movesAsked = 0
    private var held = false
    private var refusal = ""
    private var existing = false

    var moves: Int { lock.withLock { movesAsked } }
    /// A move is answered only after `releaseMove()` (the input method takes a while).
    func holdMove() { lock.withLock { held = true } }
    func releaseMove() { lock.withLock { held = false } }
    /// The next checks say this (empty: the folder is fine).
    func refuse(_ error: String) { lock.withLock { refusal = error } }
    /// The next checks find data in the folder.
    func haveData() { lock.withLock { existing = true } }

    func loadConfig() async throws -> JSONValue { try await fake.loadConfig() }
    func applyPatch(_ patch: JSONValue) async throws -> JSONValue { try await fake.applyPatch(patch) }
    func info() async throws -> BackendInfo { try await fake.info() }
    func perform(_ action: SettingsAction) async throws { try await fake.perform(action) }
    func changes() async -> AsyncStream<JSONValue> { await fake.changes() }

    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        let operation = try JSONValue.parse(Data(payload)).value(at: ["operation"])?.stringValue ?? ""
        let answer: String
        switch operation {
        case "query":
            answer = #"{"succeeded":true,"path":"/tmp/elsewhere/Zhiyi/","default_path":"/tmp/default/Zhiyi/","is_default":false,"movable":true}"#
        case "check":
            let (error, data) = lock.withLock { (refusal, existing) }
            answer = #"{"succeeded":true,"ok":\#(error.isEmpty),"error":"\#(error)","target":"/tmp/default/Zhiyi/","default":true,"existing":\#(data)}"#
        default:
            lock.withLock { movesAsked += 1 }
            while lock.withLock({ held }) { try await Task.sleep(nanoseconds: 2_000_000) }
            answer = #"{"succeeded":true,"accepted":false,"error":"not_writable"}"#
        }
        return Array(answer.utf8)
    }
}

// MARK: The window

@MainActor
enum Tally {
    static var checks = 0
    static var failures: [String] = []
    static var scenario = ""
}

@MainActor
func expect(_ condition: Bool, _ what: @autoclosure () -> String) {
    Tally.checks += 1
    if !condition { Tally.failures.append("\(Tally.scenario): \(what())") }
}

@MainActor
func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

@MainActor
func wait(_ seconds: Double = 5, until condition: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() >= end { return false }
        await pause(0.01)
    }
    return true
}

@MainActor
struct Screen {
    let backend = AlertBackend()
    let model: ConfigModel
    let files: UserFiles
    let text: Localizer
    let window: SheetWindow
    let folder: URL
    let router: Router

    var backup: BackupController { files.backup }
    var lists: WordListsController { files.wordLists }
    var phrases: PhrasesController { files.phrases }
    /// The data folder of the phrases.
    var dataFolder: URL { folder.appendingPathComponent("data", isDirectory: true) }

    /// The window on `page`. Tall by default, so that every section of the page is there.
    init(_ page: SettingsPage, _ dismissal: Dismissal, strings: URL, height: CGFloat = 1800,
         claimsVisible: Bool = false, updates: UpdateController? = nil, trials: ModelTrials = .none,
         skinTool: (any HelperTool)? = nil,
         schemeTool: (any HelperTool)? = nil, prepare: (AlertBackend) -> Void = { _ in }) async {
        router = Router(initial: page)
        // $TMPDIR first: FileManager's temporary folder does not follow it.
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        folder = temporary.appendingPathComponent("alert-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        prepare(backend)
        model = ConfigModel(backend: backend)
        files = UserFiles(requester: backend.fake, staging: StagingArea(root: folder.appendingPathComponent("staging", isDirectory: true)),
                          folders: InMemoryFolderMemory(), model: model,
                          phraseFolder: FixedPhraseFolder(folder: folder.appendingPathComponent("data", isDirectory: true)),
                          punctuationDefaults: strings.appendingPathComponent("punctuation.json"),
                          appVersion: "1.7.4", updates: updates, trials: trials, skinTool: skinTool,
                          schemeTool: schemeTool)
        text = Localizer(directory: strings)
        text.follow(model)
        await model.load()
        model.set("ui.language", .string("zh-CN"))
        await model.flush()
        window = SheetWindow(contentRect: NSRect(x: -20000, y: -20000, width: 860, height: height),
                             styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.dismissal = dismissal
        window.claimsVisible = claimsVisible
        show(SettingsRootView(model: model, router: router, text: text, files: files))
        await pause(0.2)
    }

    /// Puts `view` in the window, with the objects the pages read.
    func show(_ view: some View) {
        let size = NSRect(origin: .zero, size: window.contentRect(forFrameRect: window.frame).size)
        let hosting = NSHostingView(rootView: view.environmentObject(model).environmentObject(text)
            .environmentObject(files.packs).environmentObject(files.learning).environmentObject(files.voice)
            .environmentObject(files.models).environmentObject(files.skins).environmentObject(files.wordLists))
        window.contentView = hosting
        hosting.frame = size
        hosting.layoutSubtreeIfNeeded()
    }

    func close() {
        window.contentView = nil
        try? FileManager.default.removeItem(at: folder)
    }

    func file(_ name: String, _ content: String) -> URL {
        let url = folder.appendingPathComponent(name)
        try? Data(content.utf8).write(to: url)
        return url
    }

    /// A piece of a question's title that no value changes: the longest literal part of the first
    /// paragraph of its string.
    func title(_ key: String) -> String {
        let first = PromptText(text.tr(key)).title
        return first.split(separator: /\{[^}]*\}/).map(String.init).max { $0.count < $1.count } ?? first
    }

    /// The title of the alert that says `reason`.
    func title(of reason: LocalText) -> String { PromptText(reason.resolve(text.strings)).title }

    var shown: String { sheetTexts(window.attachedSheet?.contentView).first ?? "" }

    /// Waits until the alert whose title holds `expected` is the one on the window.
    func appears(_ expected: String) async -> Bool {
        let found = await wait { shown.contains(expected) }
        expect(found, "the alert \"\(expected)\" did not appear (on the window: \"\(shown)\")")
        await pause(0.4)  // the sheet before it has gone, SwiftUI has settled
        return found
    }

    @discardableResult
    func click(_ key: String) -> Bool {
        let title = text.tr(key)
        guard let button = buttons(in: window.attachedSheet?.contentView).first(where: { $0.title == title }) else {
            expect(false, "no button \(title) on \"\(shown)\"")
            return false
        }
        button.performClick(nil)
        return true
    }

    /// Clicks `key`, waits for the work (`done`), and checks that exactly `titles` were presented
    /// from then on and that the last of them (or nothing) is on the window.
    func answer(_ key: String, then titles: [String], when done: @MainActor () -> Bool) async {
        let before = window.asked.count
        guard click(key) else { return }
        expect(await wait(until: done), "the work behind \(text.tr(key)) did not finish")
        await pause(0.9)
        let new = window.asked.dropFirst(before).map { $0.first ?? "" }
        expect(new.count == titles.count && zip(new, titles).allSatisfy { $0.contains($1) },
               "after \(text.tr(key)): presented \(new), expected \(titles)")
        if let last = titles.last {
            expect(shown.contains(last), "after \(text.tr(key)): \"\(shown)\" is on the window, expected \"\(last)\"")
        } else {
            expect(window.attachedSheet == nil, "after \(text.tr(key)): \"\(shown)\" is on the window, expected none")
        }
    }
}

// MARK: The transitions

@MainActor
func backupTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    for fails in [false, true] {
        Tally.scenario = "backup import\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        let s = await Screen(.dictionary, dismissal, strings: strings)
        defer { s.close() }
        let source = s.folder.appendingPathComponent("a.zhiyi-backup")
        _ = try? await s.backend.fake.exportBackup(path: source.path, timeout: 5)
        await s.backup.beginImport(from: source)
        guard await s.appears(s.title("backup.import_confirm")) else { continue }
        s.click("mac.backup.import_button")
        guard await s.appears(s.title("mac.backup.backup_first")) else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EILSEQ)]) }
        let result = s.title(fails ? "backup.import_invalid" : "backup.imported")
        await s.answer("mac.backup.import_without_button", then: [result]) {
            !s.backup.busy && s.backup.prompt != nil && s.backup.prompt != .backupFirst
        }
        await s.answer("button.ok", then: []) { s.backup.prompt == nil }
    }
    // Back Up First… left something out: the question, Cancel and Import (Windows 1.9.3).
    for cancels in [true, false] {
        Tally.scenario = "backup lacks something, \(cancels ? "Cancel" : "Import"), sheets \(dismissal.name)"
        let s = await Screen(.dictionary, dismissal, strings: strings)
        defer { s.close() }
        let source = s.folder.appendingPathComponent("a.zhiyi-backup")
        _ = try? await s.backend.fake.exportBackup(path: source.path, timeout: 5)
        await s.backend.fake.setBackupProblems(["in_use": ["user.db"]])
        await s.backup.beginImport(from: source)
        guard await s.appears(s.title("backup.import_confirm")) else { continue }
        s.click("mac.backup.import_button")
        guard await s.appears(s.title("mac.backup.backup_first")) else { continue }
        // The button leaves the question and opens the save panel (chooseBackupBeforeImport), which is
        // not opened here: what its answer starts.
        s.backup.prompt = nil
        guard await wait(until: { s.window.attachedSheet == nil }) else {
            expect(false, "the question stayed")
            continue
        }
        await s.backup.backUpFirst(to: s.folder.appendingPathComponent("before.zhiyi-backup"))
        guard await s.appears(s.title("backup.backup_left_out")) else { continue }
        if cancels {
            await s.answer("button.cancel", then: []) { s.backup.prompt == nil }
        } else {
            await s.answer("backup.import_do", then: [s.title("backup.imported")]) { !s.backup.busy && s.backup.prompt == .imported }
        }
        let imports = await s.backend.fake.requests.filter { $0.value.value(at: ["operation"])?.stringValue == "import" }.count
        expect(imports == (cancels ? 0 : 1), "\(imports) imports")
    }
}

@MainActor
func wordListTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    func imported(_ s: Screen, _ name: String) async -> Bool {
        await s.lists.beginImport(from: s.file(name, "甲\n乙\n"))
        return await s.appears(s.title("wordlists.preview"))
    }
    for fails in [false, true] {
        Tally.scenario = "word list import\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        guard await imported(s, "a.txt") else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EIO)]) }
        let asked = await s.backend.fake.requests.count
        let failure = s.title(of: UserFileMessages.wordListImportFailure(SettingsError.serverError(EIO)))
        await s.answer("mac.wordlists.import_button", then: fails ? [failure] : []) {
            !s.lists.busy && (fails ? s.lists.prompt?.isFailure == true : !s.lists.lists.isEmpty)
        }
        let requests = await s.backend.fake.requests.count
        expect(requests == asked + 1, "\(requests - asked) import requests")
    }
    for fails in [false, true] {
        Tally.scenario = "word list remove\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        guard await imported(s, "a.txt") else { continue }
        await s.answer("mac.wordlists.import_button", then: []) { !s.lists.lists.isEmpty && !s.lists.busy }
        guard let id = s.lists.lists.first?.id else { expect(false, "no list"); continue }
        s.lists.askRemove(id)
        guard await s.appears(s.title("wordlists.remove_confirm")) else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EIO)]) }
        let failure = s.title(of: UserFileMessages.wordListFailure(SettingsError.serverError(EIO), fallback: "wordlists.error_change"))
        await s.answer("wordlists.remove", then: fails ? [failure] : []) {
            fails ? s.lists.prompt?.isFailure == true : s.lists.lists.isEmpty
        }
    }
    for fails in [false, true] {
        Tally.scenario = "My words remove\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        var mine = WordListInfo()
        mine.id = "my-zh"
        mine.name = "my"
        mine.language = "zh"
        mine.added = 2
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        await s.backend.fake.setWordLists([mine])
        await s.lists.load()
        s.lists.askRemoveMyWords()
        guard await s.appears(s.title("wordlists.mine_remove_confirm")) else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EIO)]) }
        let failure = s.title(of: UserFileMessages.wordListFailure(SettingsError.serverError(EIO), fallback: "wordlists.error_change"))
        await s.answer("wordlists.remove", then: fails ? [failure] : []) {
            fails ? s.lists.prompt?.isFailure == true : s.lists.lists.isEmpty
        }
    }
    // My words from a file (Windows 1.8.2): the question with the count, Cancel adds nothing, Add
    // adds and says how many.
    Tally.scenario = "My words import, sheets \(dismissal.name)"
    let s = await Screen(.wordlists, dismissal, strings: strings)
    defer { s.close() }
    let file = s.file("mine.txt", "# a comment\r\n阿里\r\nword\r\n")
    let question = s.title("words.import_confirm")
    await s.lists.beginMyWordsImport(from: file)
    guard await s.appears(question) else { return }
    let asked = await s.backend.fake.requests.count
    await s.answer("button.cancel", then: []) { s.lists.prompt == nil }
    let after = await s.backend.fake.requests.count
    expect(after == asked, "Cancel sent \(after - asked) requests")
    await s.lists.beginMyWordsImport(from: file)
    guard await s.appears(question) else { return }
    await s.answer("words.import_do", then: [s.title("words.imported")]) { !s.lists.busy && s.lists.prompt != nil }
    await s.answer("button.ok", then: []) { s.lists.prompt == nil }
    expect(s.lists.myWordsHasWords, "the words were not added")
}

@MainActor
func dataFolderTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    for withData in [false, true] {
        Tally.scenario = "data folder move\(withData ? " with data there" : ""), sheets \(dismissal.name)"
        let s = await Screen(.general, dismissal, strings: strings) { backend in
            backend.holdMove()
            if withData { backend.haveData() }
        }
        defer { s.close() }
        // The card with a flow of the test's, as Default would start it (the folder dialog of
        // Change… is not opened).
        let flow = DataFolderFlow(pollInterval: 0.01)
        s.show(Form { DataFolderCard(flow: flow) }.formStyle(.grouped))
        expect(await wait { flow.canChooseDefault }, "the card did not learn where the data is")
        await flow.choose(folder: nil)
        if withData {
            guard await s.appears(s.title("mac.general.data_existing")) else { continue }
            s.click("mac.general.data_replace")
        }
        guard await s.appears(s.title("general.data_confirm")) else { continue }
        // The move is not answered yet and something else redraws the card (a setting that changed
        // elsewhere): the question must not come back (its OK would move again).
        await s.answer("button.ok", then: []) { s.backend.moves == 1 }
        let asked = s.window.asked.count
        s.model.set("theme", .string("moon_dark"))
        await pause(0.6)
        expect(s.window.asked.count == asked && s.window.attachedSheet == nil,
               "the answered question was asked again: \"\(s.shown)\"")
        s.backend.releaseMove()
        await pause(0.5)
        expect(s.window.attachedSheet == nil, "an alert after the refused move: \"\(s.shown)\"")
        expect(s.backend.moves == 1, "\(s.backend.moves) move requests")
    }
}

/// The Quick phrases page: Remove and Clear ask and do what they say, their results are shown, and
/// the Add dialog goes away only when the phrase is saved.
@MainActor
func phraseTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "phrases, sheets \(dismissal.name)"
    let s = await Screen(.phrases, dismissal, strings: strings, claimsVisible: true)
    defer { s.close() }
    let file = PhraseFile.url(inDataFolder: s.dataFolder)
    func write(_ content: String) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(content.utf8).write(to: file)
    }
    func onDisk() -> [String] { CustomPhrases.parse((try? Data(contentsOf: file)).map(Array.init) ?? []).map(\.code) }
    expect(await wait { s.phrases.loaded }, "the page did not read the phrases")
    write("a,1=x\nb,1=y\nc,1=z\n")
    await s.phrases.load()

    s.phrases.askRemove(1)
    guard await s.appears(s.title("phrases.remove_confirm")) else { return }
    await s.answer("button.cancel", then: []) { s.phrases.prompt == nil }
    expect(onDisk() == ["a", "b", "c"], "Cancel removed: \(onDisk())")
    s.phrases.askRemove(1)
    guard await s.appears(s.title("phrases.remove_confirm")) else { return }
    await s.answer("phrases.remove", then: []) { s.phrases.phrases.count == 2 && !s.phrases.busy }
    expect(onDisk() == ["a", "c"], "Remove removed the wrong one: \(onDisk())")

    s.phrases.askClear()
    guard await s.appears(s.title("phrases.clear_confirm")) else { return }
    await s.answer("button.cancel", then: []) { s.phrases.prompt == nil }
    expect(onDisk() == ["a", "c"], "Cancel cleared: \(onDisk())")
    // The file changed after the question: the failure is shown.
    s.phrases.askClear()
    guard await s.appears(s.title("phrases.clear_confirm")) else { return }
    write("a,1=x\nc,1=z\nd,1=w\n")
    let changed = s.title(of: PhraseMessages.failure("phrases.error_save", PhraseError.changed))
    await s.answer("phrases.clear", then: [changed]) { !s.phrases.busy && s.phrases.prompt != nil }
    expect(onDisk() == ["a", "c", "d"], "a changed file was cleared: \(onDisk())")
    await s.answer("button.ok", then: []) { s.phrases.prompt == nil }
    s.phrases.askClear()
    guard await s.appears(s.title("phrases.clear_confirm")) else { return }
    await s.answer("phrases.clear", then: []) { s.phrases.phrases.isEmpty && !s.phrases.busy }
    expect(onDisk().isEmpty, "Clear left: \(onDisk())")

    await s.phrases.importFile(s.file("in.ini", "e,1=v\n"))
    guard await s.appears(s.title("phrases.imported")) else { return }
    await s.answer("button.ok", then: []) { s.phrases.prompt == nil }

    // The Add dialog: a sheet that stays while the phrase cannot be saved.
    s.phrases.beginAdd()
    expect(await wait { s.window.attachedSheet != nil }, "no Add dialog")
    await pause(0.4)
    // The letters field, typed and pasted into: no more than 32 letters, in the box too.
    if let sheet = s.window.attachedSheet, let box = textFields(in: sheet.contentView).first(where: \.isEditable) {
        sheet.makeFirstResponder(box)
        if let editor = box.currentEditor() as? NSTextView {
            editor.insertText(String(repeating: "Q", count: 40), replacementRange: editor.selectedRange())
            await pause(0.3)
            let full = String(repeating: "q", count: 32)
            expect(s.phrases.editor?.code == full, "pasted: \(s.phrases.editor?.code ?? "-")")
            expect(box.stringValue == full, "the box shows \(box.stringValue.count) characters")
            editor.insertText("z", replacementRange: NSRange(location: 32, length: 0))
            await pause(0.3)
            expect(s.phrases.editor?.code == full, "typed past the end: \(s.phrases.editor?.code ?? "-")")
            expect(box.stringValue == full && editor.string == full, "the box shows \(box.stringValue) / \(editor.string)")
        } else {
            expect(false, "the letters field has no editor")
        }
        sheet.makeFirstResponder(nil)
    } else {
        expect(false, "no letters field in the Add dialog")
    }
    // "Insert date" at the caret of the phrase's box, the "#" put first, and Undo.
    if let sheet = s.window.attachedSheet, let box = textFields(in: sheet.contentView).filter(\.isEditable).last {
        sheet.makeFirstResponder(box)
        if let editor = box.currentEditor() as? NSTextView {
            editor.insertText("ab", replacementRange: editor.selectedRange())
            await pause(0.3)
            PhraseEditorSheet.insert("$week", into: editor, selection: NSRange(location: 1, length: 0))
            await pause(0.5)
            expect(s.phrases.editor?.text == "#a$weekb", "inserted: \(s.phrases.editor?.text ?? "-")")
            PhraseEditorSheet.insert("$year", into: editor, selection: NSRange(location: 0, length: 0))
            await pause(0.3)
            expect(s.phrases.editor?.text == "#$yeara$weekb", "not before the #: \(s.phrases.editor?.text ?? "-")")
        } else {
            expect(false, "the phrase field has no editor")
        }
        sheet.makeFirstResponder(nil)
    } else {
        expect(false, "no phrase field in the Add dialog")
    }
    s.phrases.editor?.code = "f"
    s.phrases.editor?.text = String(repeating: "x", count: CustomPhrases.maxPhraseBytes + 1)
    await s.phrases.saveEditor()
    await pause(0.6)
    expect(s.window.attachedSheet != nil && s.phrases.editor?.failure != nil, "the dialog closed without saving")
    expect(onDisk() == ["e"], "\(onDisk())")
    s.phrases.editor?.text = "x\n;kept"  // any line can be stored since Windows 1.9.3
    await s.phrases.saveEditor()
    expect(await wait { s.window.attachedSheet == nil }, "the dialog stayed after the save")
    expect(onDisk() == ["e", "f"], "\(onDisk())")
    s.phrases.beginEdit(0)
    expect(await wait { s.window.attachedSheet != nil }, "no Edit dialog")
    await pause(0.4)
    s.phrases.cancelEditor()
    expect(await wait { s.window.attachedSheet == nil }, "the dialog stayed after Cancel")
}

/// Custom punctuation: why it did not open, the table as a sheet of the Languages & input page
/// (Simplified Chinese's, Windows 1.9.0), and, the
/// table shown by itself (its question is a sheet of the table), its edit box and the question of
/// Reset all. The table's own buttons are drawn by SwiftUI, not NSButtons, and cannot be clicked
/// here: what they call is checked by PunctuationViewTests.
@MainActor
func punctuationTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "punctuation, sheets \(dismissal.name)"
    let s = await Screen(.input, dismissal, strings: strings, claimsVisible: true)
    defer { s.close() }
    let table = s.files.punctuation
    let file = s.dataFolder.appendingPathComponent("default.json")
    try? FileManager.default.createDirectory(at: s.dataFolder, withIntermediateDirectories: true)

    try? Data("{ not json".utf8).write(to: file)
    await table.open()
    guard await s.appears(s.title("mac.punct.error_open")) else { return }
    expect(table.table == nil, "the table opened over a damaged file")
    await s.answer("button.ok", then: []) { table.openFailure == nil }

    try? FileManager.default.removeItem(at: file)
    await table.open()
    expect(await wait { s.window.attachedSheet != nil }, "no table")
    await pause(0.4)
    table.cancelPressed(byKey: false)
    expect(await wait { s.window.attachedSheet == nil }, "the sheet stayed after Cancel")

    // A key changed before: the table by itself (the page, and so its own sheet, is gone).
    s.model.setPunctuationKeys([.object(["key": .string(","), "half": .string("x")])])
    await s.model.flush()
    s.show(PunctuationSheet(punctuation: table, text: s.text))
    await table.open()
    await pause(0.5)
    expect(table.table != nil && s.window.attachedSheet == nil, "the table by itself: \"\(s.shown)\"")
    let content = s.window.contentView
    let comma = UInt8(ascii: ",")
    func boxes() -> [String] { textFields(in: content).filter(\.isEditable).map(\.stringValue) }
    expect(boxes().isEmpty, "a box before any cell was clicked: \(boxes())")
    table.beginEdit(comma, fullWidth: false)
    expect(await wait { boxes() == ["x"] }, "the box of the cell being edited: \(boxes())")
    table.beginEdit(comma, fullWidth: true)
    expect(await wait { boxes() == ["，"] }, "the box after another cell: \(boxes())")
    await pause(0.3)
    expect(table.edit?.fullWidth == true, "the box of the first cell ended the second's edit")
    table.cancelEdit()
    expect(await wait { boxes().isEmpty }, "the box stayed: \(boxes())")

    // Tab and Shift+Tab, pressed in the box: the text is kept and the box closes.
    for (characters, flags, typed) in [("\t", NSEvent.ModifierFlags(), "t"), ("\u{19}", NSEvent.ModifierFlags.shift, "s")] {
        table.beginEdit(comma, fullWidth: false)
        expect(await wait { boxes().count == 1 && s.window.firstResponder is NSTextView }, "no box with the focus")
        await pause(0.3)
        guard let editor = s.window.firstResponder as? NSTextView,
              let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                         windowNumber: s.window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48) else {
            expect(false, "no editor or no event")
            break
        }
        editor.selectAll(nil)
        editor.insertText(typed, replacementRange: editor.selectedRange())
        expect(await wait { table.edit?.text == typed }, "typed: \(table.edit?.text ?? "-")")
        s.window.sendEvent(key)
        expect(await wait { table.edit == nil && boxes().isEmpty }, "the box stayed after Tab \(typed): \(boxes())")
        expect(table.value(comma, fullWidth: false) == typed, "not kept: \(table.value(comma, fullWidth: false))")
    }

    table.askResetAll()
    guard await s.appears(s.title("punct.reset_all_confirm")) else { return }
    await s.answer("button.cancel", then: []) { table.resetQuestion == nil }
    expect(table.isChanged(comma, .half), "Cancel reset the keys")
    table.askResetAll()
    guard await s.appears(s.title("punct.reset_all_confirm")) else { return }
    await s.answer("punct.reset_all", then: []) { table.resetQuestion == nil && !table.canResetAll }
    let saved = await s.backend.fake.config.value(at: ["punctuation", "keys"])
    expect(saved?.arrayValue?.count == 1, "Reset all saved before OK: \(saved?.serialized() ?? "nil")")
    table.cancelPressed(byKey: false)
}

@MainActor
func textFields(in view: NSView?) -> [NSTextField] {
    guard let view else { return [] }
    return ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
}

// MARK: My words

@MainActor
func textView(in view: NSView?) -> NSTextView? {
    guard let view else { return nil }
    if let text = view as? NSTextView, !text.isFieldEditor { return text }
    return view.subviews.lazy.compactMap { textView(in: $0) }.first
}

/// The questions of the two dialogs, each dialog's content in the window itself (an alert of a real
/// sheet would be asked of the sheet's window, which is not a SheetWindow); the Add words box typed
/// into; and the page opening and closing its dialogs.
@MainActor
func myWordsTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    func word(_ text: String) -> MyWord { MyWord(language: "en", text: text) }
    for fails in [false, true] {
        Tally.scenario = "Edit My words remove\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        await s.backend.fake.setMyWords([word("one"), word("two"), word("three")])
        let edit = EditWordsController(requester: s.backend.fake)
        s.show(EditWordsSheet(edit: edit, text: s.text, close: {}))
        guard await wait(until: { edit.loaded }) else { expect(false, "the dialog did not read the words"); continue }
        edit.select([1])
        edit.askRemove()
        guard await s.appears(s.title("words.remove_confirm")) else { continue }
        await s.answer("words.cancel", then: []) { edit.prompt == nil }
        var kept = await s.backend.fake.myWordsKept.map(\.text)
        expect(kept == ["one", "two", "three"], "Cancel removed: \(kept)")
        edit.askRemove()
        guard await s.appears(s.title("words.remove_confirm")) else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EIO)]) }
        let failure = s.title(of: MyWordsText.failure(SettingsError.serverError(EIO), fallback: "words.error_change"))
        await s.answer("words.remove_selected", then: fails ? [failure] : []) {
            !edit.busy && (fails ? edit.prompt != nil : edit.total == 2)
        }
        kept = await s.backend.fake.myWordsKept.map(\.text)
        expect(kept == (fails ? ["one", "two", "three"] : ["one", "three"]), "Remove left: \(kept)")
        if fails { await s.answer("button.ok", then: []) { edit.prompt == nil } }
    }
    do {
        Tally.scenario = "Edit My words refused reading, sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        await s.backend.fake.setMyWords([MyWord(language: "zh", text: "阿里", syllables: "a li")])
        let edit = EditWordsController(requester: s.backend.fake)
        s.show(EditWordsSheet(edit: edit, text: s.text, close: {}))
        guard await wait(until: { edit.loaded }) else { expect(false, "the dialog did not read the words"); return }
        edit.select([0])
        edit.reading = "a"
        await edit.changeReading()
        guard await s.appears(s.title("words.reading_bad")) else { return }
        await s.answer("button.ok", then: []) { edit.prompt == nil }
        expect(edit.reading == "a", "the reading typed went: \(edit.reading)")
    }
    do {
        Tally.scenario = "Add words, sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        await s.backend.fake.setMyWords([word("old")])
        let add = AddWordsController(requester: s.backend.fake)
        var closed = 0
        s.show(AddWordsSheet(add: add, text: s.text, close: { closed += 1 }))
        await pause(0.3)
        guard let box = textView(in: s.window.contentView) else { expect(false, "no box"); return }
        expect(!box.isAutomaticQuoteSubstitutionEnabled && !box.isAutomaticDashSubstitutionEnabled && !box.isRichText
               && !box.isAutomaticTextReplacementEnabled && !box.isAutomaticSpellingCorrectionEnabled, "the box may change what is typed")
        box.insertText("old\n行长 hang'zhang\nfresh", replacementRange: box.selectedRange())
        expect(add.text == "old\n行长 hang'zhang\nfresh", "typed text: \(add.text)")
        // The preview comes by itself (the real clock).
        expect(await wait(until: { add.previewIsCurrent && !add.rows.isEmpty }), "no preview")
        expect(add.rows.count == 3, "\(add.rows.count) rows")
        // Letters an input method is still composing are not the box's text.
        let typed = add.text
        box.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: box.selectedRange())
        // Set from a program, the marked text posts no change by itself: post it, so the box is asked.
        box.didChangeText()
        expect(box.hasMarkedText() && box.string == typed + "ni", "nothing is being composed: \(box.string)")
        expect(add.text == typed, "composing letters were taken: \(add.text)")
        box.insertText("你", replacementRange: box.markedRange())
        expect(add.text == typed + "你", "the composed word: \(add.text)")
        await add.add()
        guard await s.appears(s.title("words.added_partial")) else { return }
        expect(closed == 0, "closed before OK")
        await s.answer("button.ok", then: []) { add.finished }
        expect(closed == 1, "closed \(closed) times")
        expect(!box.isEditable, "the box can still be typed in")
    }
    do {
        Tally.scenario = "Add words refused, sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        let add = AddWordsController(requester: s.backend.fake)
        s.show(AddWordsSheet(add: add, text: s.text, close: { expect(false, "closed") }))
        add.setText("fresh")
        await add.preview()
        await s.backend.fake.failNextRequests([.serverError(EIO)])
        await add.add()
        guard await s.appears(s.title(of: MyWordsText.failure(SettingsError.serverError(EIO), fallback: "words.error_add"))) else { return }
        await s.answer("button.ok", then: []) { add.prompt == nil }
        expect(textView(in: s.window.contentView)?.string == "fresh", "what was typed is gone")
    }
    do {
        Tally.scenario = "the page's My words dialogs, sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings, claimsVisible: true)
        defer { s.close() }
        for open in [s.lists.openEditWords, s.lists.openAddWords] {
            open()
            expect(await wait { s.window.attachedSheet != nil }, "no dialog")
            await pause(0.4)
            await s.lists.closeMyWordsDialog()
            expect(await wait { s.window.attachedSheet == nil }, "the dialog stayed")
            await pause(0.4)
        }
        // Add with every line new: the dialog goes by itself and the page shows My words.
        s.lists.openAddWords()
        expect(await wait { s.window.attachedSheet != nil }, "no Add dialog")
        await pause(0.4)
        guard case let .add(add)? = s.lists.myWordsDialog else { expect(false, "no controller"); return }
        add.setText("fresh")
        await add.add()
        expect(await wait { s.window.attachedSheet == nil && s.lists.myWordsDialog == nil }, "the dialog stayed after Add")
        expect(await wait { s.lists.myWords.map(\.id) == ["my-en"] }, "the page does not show My words: \(s.lists.myWords)")
    }
}

/// Alternatives and mixed files (Windows 1.9.6): a group removed, and the questions that come only when
/// the sheet of the lines has gone, a new list and one replaced.
@MainActor
func wordGroupTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    for fails in [false, true] {
        Tally.scenario = "alternatives remove\(fails ? " that fails" : ""), sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings)
        defer { s.close() }
        await s.backend.fake.setWordLists([WordListInfo(id: "my-zh", name: "my", language: "zh", added: 1)])
        await s.backend.fake.setGroups([WordGroup(word: "开心", items: ["开心😄"], position: 2)], in: "my-zh")
        await s.lists.load()
        s.lists.openEditWords()
        guard case let .groups(groups)? = s.lists.myWordsDialog else { expect(false, "no groups"); continue }
        // The page's own dialog reads them when it appears.
        expect(await wait { !groups.loading && groups.groups.count == 1 }, "the groups were not read")
        await pause(0.4)
        groups.select(0)
        await s.lists.openGroup()
        guard case let .group(edit, _)? = s.lists.myWordsDialog else {
            expect(false, "no group: loading \(groups.loading), \(groups.groups.count) groups, selected \(String(describing: groups.selection))")
            continue
        }
        // On the window itself: a sheet of a sheet is not this spy's.
        s.show(EditGroupSheet(edit: edit, text: s.text, close: {}))
        await pause(0.3)
        edit.askRemove()
        guard await s.appears(s.title("wlgroup.remove_title")) else { continue }
        await s.answer("words.cancel", then: []) { edit.prompt == nil }
        edit.askRemove()
        guard await s.appears(s.title("wlgroup.remove_title")) else { continue }
        if fails { await s.backend.fake.failNextRequests([.serverError(EIO)]) }
        let failure = s.title(of: MyWordsText.failure(SettingsError.serverError(EIO), fallback: "words.error_change"))
        await s.answer("wordlists.remove", then: fails ? [failure] : []) {
            !edit.busy && (fails ? edit.prompt?.isFailure == true : edit.finished)
        }
        let left = await s.backend.fake.fakeGroups("my-zh").count
        expect(left == (fails ? 1 : 0), "\(left) groups")
        if fails { await s.answer("button.ok", then: []) { edit.prompt == nil } }
    }
    for replaces in [false, true] {
        Tally.scenario = "mixed file\(replaces ? " in the place of a list" : ""), sheets \(dismissal.name)"
        let s = await Screen(.wordlists, dismissal, strings: strings, claimsVisible: true)
        defer { s.close() }
        if replaces {
            await s.backend.fake.setWordLists([WordListInfo(id: "list-1", name: "旧表", language: "zh", added: 1)])
            await s.lists.load()
        }
        await s.lists.beginImport(from: s.file("a.txt", "你好\n开心\t😄\n哭\t哭\n"), replacing: replaces ? "list-1" : "")
        guard case let .mixed(mixed)? = s.lists.myWordsDialog else { expect(false, "no dialog"); continue }
        expect(await wait { s.window.attachedSheet != nil }, "no dialog on the window")
        await pause(0.4)
        await mixed.preview()
        await s.lists.closeMyWordsDialog()
        // The sheet goes, its onDismiss asks.
        guard await s.appears(s.title("wordlists.preview")) else { continue }
        await s.answer(replaces ? "web.replace" : "mac.wordlists.import_button", then: []) {
            !s.lists.busy && s.lists.prompt == nil && s.lists.fileLists.first?.groups == 1
        }
        expect(s.lists.fileLists.count == 1, "\(s.lists.fileLists)")
    }
}

/// "Clear app input records" (Windows 1.9.6) asks, and only its button clears.
@MainActor
func appStateTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "app input records, sheets \(dismissal.name)"
    let s = await Screen(.input, dismissal, strings: strings)
    defer { s.close() }
    let input = s.files.input
    func cleared() async -> Int { await s.backend.fake.performedActions.filter { $0 == .clearAppLanguages }.count }
    input.confirmingClear = true
    guard await s.appears(s.title("input.memory_clear")) else { return }
    await s.answer("button.cancel", then: []) { !input.confirmingClear }
    var count = await cleared()
    expect(count == 0, "Cancel cleared")
    input.confirmingClear = true
    guard await s.appears(s.title("input.memory_clear")) else { return }
    await s.answer("input.memory_clear", then: []) { input.clearResult != nil }
    count = await cleared()
    expect(count == 1 && input.clearResult?.failed == false, "cleared \(count) times: \(String(describing: input.clearResult))")
}

// MARK: The refusal of the data folder card

/// Reddish pixels in the part of `scroll` that shows (the card's refusal is the only red text), of
/// every second pixel of every second row, from the bytes (`colorAt` is too slow for a 2x bitmap).
@MainActor
func redPixels(_ scroll: NSScrollView) -> Int {
    let view = scroll.contentView
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return -1 }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    guard let data = bitmap.bitmapData, bitmap.samplesPerPixel >= 3, bitmap.bitsPerSample == 8 else { return -1 }
    // Red, green, blue come first, or after alpha.
    let first = bitmap.bitmapFormat.contains(.alphaFirst) ? 1 : 0
    var red = 0
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            let pixel = data + y * bitmap.bytesPerRow + x * bitmap.bitsPerPixel / 8 + first
            if pixel[0] > 160, pixel[1] < 130, pixel[2] < 130 { red += 1 }
        }
    }
    return red
}

@MainActor
func scrollViews(in view: NSView) -> [NSScrollView] {
    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
}

/// Scrolls to the end; a lazy form learns its height as it scrolls, so again until it stays.
/// Returns how far that is.
@MainActor
func scrollToEnd(_ scroll: NSScrollView) async -> CGFloat {
    var end: CGFloat = -1
    for _ in 0..<10 {
        let height = scroll.documentView?.frame.height ?? 0
        let next = max(0, height - scroll.contentView.bounds.height) + scroll.contentInsets.bottom
        if next == end { break }
        end = next
        scroll.contentView.scroll(to: NSPoint(x: 0, y: end))
        scroll.reflectScrolledClipView(scroll.contentView)
        await pause(0.2)
    }
    return end
}

/// The card at the end of a page that scrolls, the page scrolled to its end: the whole of a refused
/// folder's text must be in what shows, without scrolling again.
@MainActor
func refusalIsInSight(_ strings: URL) async {
    Tally.scenario = "refused data folder at the end of a page"
    let s = await Screen(.general, Dismissal.all[0], strings: strings, height: 480) { $0.refuse("protected_folder") }
    defer { s.close() }
    let flow = DataFolderFlow(pollInterval: 0.01)
    s.show(Form {
        Section { ForEach(0..<20, id: \.self) { Text("row \($0)") } }
        DataFolderCard(flow: flow)
    }.formStyle(.grouped))
    expect(await wait { flow.canChooseDefault }, "the card did not learn where the data is")
    await pause(0.3)
    guard let content = s.window.contentView, let scroll = scrollViews(in: content).first else {
        expect(false, "no scroll view")
        return
    }
    let before = await scrollToEnd(scroll)
    expect(before > 0, "the page does not scroll")
    expect(redPixels(scroll) == 0, "red before the refusal: \(redPixels(scroll)) pixels")
    await flow.choose(folder: nil)
    expect(flow.notice != nil, "the folder was not refused")
    await pause(0.8)
    let seen = redPixels(scroll)
    // Everything red there is: the page is longer now by the text, and its end shows all of it.
    let after = await scrollToEnd(scroll)
    let whole = redPixels(scroll)
    expect(after > before && whole > 50, "the refusal was not drawn (\(whole) red pixels)")
    expect(seen * 10 >= whole * 9, "only \(seen) of \(whole) red pixels of the refusal show without scrolling")
}

// MARK: The switch keys

/// A key event of the keyboard, handed to the application as one from the window server is: only
/// there do the app's event monitors see it.
@MainActor
func press(_ window: NSWindow, _ keyCode: UInt16, _ flags: UInt, _ type: NSEvent.EventType = .keyDown,
           at time: TimeInterval = 0) {
    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: flags),
                                       timestamp: time, windowNumber: window.windowNumber, context: nil, characters: "",
                                       charactersIgnoringModifiers: "", isARepeat: false, keyCode: keyCode) else {
        expect(false, "no key event")
        return
    }
    NSApp.sendEvent(event)
}

/// What the recorder is told of the keys of the session: now is 100, `lastKey` when one last went
/// down. (The real count would see the keys of whoever works at this Mac.)
final class PretendKeyboard: @unchecked Sendable {
    private let lock = NSLock()
    private var at: Double = -1_000_000
    var lastKey: Double {
        get { lock.withLock { at } }
        set { lock.withLock { at = newValue } }
    }
    var activity: KeyboardActivity { KeyboardActivity(secondsSinceKeyDown: { 100 - self.lastKey }, uptime: { 100 }) }
}

/// The switch key cards of the Keys and Voice input pages: a recorded key reaches the input method, a
/// taken one is refused, the clear buttons clear their own row, and each page's Restore defaults asks
/// and restores its own boxes. (The box and the Restore button are drawn by SwiftUI and take no click
/// here: what they call is called.)
@MainActor
func switchKeyTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "switch keys, sheets \(dismissal.name)"
    let s = await Screen(.keys, dismissal, strings: strings)
    defer { s.close() }
    let editor = SwitchKeysEditor()
    let voiceEditor = SwitchKeysEditor()
    let keyboard = PretendKeyboard()
    let recorder = KeyRecorder(activity: keyboard.activity)
    s.show(Form {
        SwitchKeysCard(page: .keys, editor: editor, recorder: recorder)
        SwitchKeysCard(page: .voice, editor: voiceEditor, recorder: recorder)
    }.formStyle(.grouped))
    await pause(0.3)
    func shown(_ slot: SwitchSlot) -> String { String(describing: SwitchKeys(document: s.model.document).choice(slot)) }
    func saved(_ name: String) async -> String {
        await s.model.flush()
        return (try? await s.backend.loadConfig())?.value(at: ["shortcuts", name])?.stringValue ?? "(none)"
    }
    let control = KeyRecording.Flag.control, shift = KeyRecording.Flag.shift

    // Control+Shift+K for punctuation.
    recorder.record(.punctuation, into: editor, in: s.model)
    press(s.window, 40, control | shift)
    expect(recorder.slot == nil, "still recording after a key")
    var punct = await saved("punct_toggle")
    expect(punct == "Ctrl+Shift+K", "recorded: \(punct)")
    // The monitor is gone: the next key changes nothing.
    press(s.window, 38, control | shift)
    punct = await saved("punct_toggle")
    expect(punct == "Ctrl+Shift+K", "a key after the recording was taken: \(punct)")

    // The same keys for the width: refused, and nothing changes.
    let width = await saved("shape_toggle")
    recorder.record(.width, into: editor, in: s.model)
    press(s.window, 40, control | shift)
    expect(editor.refused == .init(slot: .width, reason: .takenBy(.punctuation)), "not refused: \(String(describing: editor.refused))")
    let after = await saved("shape_toggle")
    expect(after == width, "the refused key was written: \(after)")

    // Escape keeps the key; a click would end the recording the same way.
    recorder.record(.punctuation, into: editor, in: s.model)
    press(s.window, 53, 0)
    punct = await saved("punct_toggle")
    expect(recorder.slot == nil && punct == "Ctrl+Shift+K", "Escape: \(punct)")

    // A tap of the right Control, with its device bit, for the style switch.
    recorder.start(.inputStyle, flags: 0) { editor.choose($0, $1, in: s.model) }
    press(s.window, 62, control | 0x2000, .flagsChanged)
    press(s.window, 62, 0, .flagsChanged)
    await s.model.flush()
    expect(SwitchKeys(document: s.model.document).choice(.inputStyle) == .tap(.control, .either),
           "tap: \(shown(.inputStyle))")

    // Option+Space taken by another program: only Option arrives, and it is no tap.
    let option = KeyRecording.Flag.option
    recorder.start(.inputStyle, flags: 0) { editor.choose($0, $1, in: s.model) }
    await pause(0.3)
    // 改错's row is there only while 改错 is on.
    // 混输's is among its other settings, not in this list.
    let rows = SwitchSlot.allCases.filter { $0 != .correct && $0 != .mixed }.count
    expect(SwitchKeys(document: s.model.document).correctResting, "改错 is on")
    // The style's row, from its clear button to the next row's.
    func rowHeight() -> CGFloat {
        let middles = buttons(in: s.window.contentView).map { $0.convert($0.bounds, to: nil).midY }.sorted(by: >)
        return middles.count == rows ? middles[1] - middles[2] : 0
    }
    let waiting = rowHeight()
    expect(waiting > 0, "the rows were not found")
    keyboard.lastKey = 95
    press(s.window, 58, option, .flagsChanged, at: 90)
    press(s.window, 58, 0, .flagsChanged, at: 96)
    await s.model.flush()
    expect(recorder.slot == .inputStyle && recorder.rejection == .takenElsewhere,
           "a tap was taken although a key went elsewhere: \(shown(.inputStyle))")
    expect(SwitchKeys(document: s.model.document).choice(.inputStyle) == .tap(.control, .either), "\(shown(.inputStyle))")
    // Why not is under the row, on lines of its own: the box would cut the sentence off.
    await pause(0.3)
    expect(rowHeight() >= waiting + 12, "no reason under the row: its height went from \(waiting) to \(rowHeight())")
    // The last key was before the modifier went down (the event's own time says when).
    keyboard.lastKey = 50
    press(s.window, 58, option, .flagsChanged, at: 90)
    press(s.window, 58, 0, .flagsChanged, at: 96)
    await s.model.flush()
    expect(recorder.slot == nil && SwitchKeys(document: s.model.document).choice(.inputStyle) == .tap(.option, .either),
           "tap after typing: \(shown(.inputStyle))")
    await pause(0.3)

    // The clear buttons, in the order of the rows: the third clears punctuation only.
    let clears = buttons(in: s.window.contentView)
    expect(clears.count == rows, "\(clears.count) buttons")
    if clears.count == rows {
        let sorted = clears.sorted { $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY }
        sorted[2].performClick(nil)
        punct = await saved("punct_toggle")
        expect(punct == "disabled", "cleared: \(punct)")
        let still = await saved("shape_toggle")
        expect(still == width, "another row was cleared: \(still)")
    }

    // The voice key: a key another switch has is refused, a free one is saved.
    let before = await saved("voice_input")
    recorder.record(.voice, into: voiceEditor, in: s.model)
    press(s.window, 49, shift)
    expect(voiceEditor.refused == .init(slot: .voice, reason: .takenBy(.width)), "voice not refused: \(String(describing: voiceEditor.refused))")
    var voice = await saved("voice_input")
    expect(voice == before, "the refused key was written: \(voice)")
    recorder.record(.voice, into: voiceEditor, in: s.model)
    press(s.window, 9, control | shift)
    voice = await saved("voice_input")
    expect(voice == "Ctrl+Shift+V", "recorded: \(voice)")
    await pause(0.3)

    // Restore defaults of the Keys page.
    let patches = await s.backend.fake.receivedPatches.count
    editor.askRestore()
    guard await s.appears(s.title("keys.restore_confirm")) else { return }
    await s.answer("button.cancel", then: []) { !editor.confirmingRestore }
    let sent = await s.backend.fake.receivedPatches.count
    expect(sent == patches, "Cancel changed something")
    editor.askRestore()
    guard await s.appears(s.title("keys.restore_confirm")) else { return }
    await s.answer("keys.restore", then: []) { !editor.confirmingRestore }
    punct = await saved("punct_toggle")
    let style = await saved("english_style")
    // Windows 1.9.5 (reset_switch_keys): punctuation and width have no key after it.
    let restoredWidth = await saved("shape_toggle")
    expect(punct == "disabled" && restoredWidth == "disabled" && style == "Ctrl+;", "not the defaults: \(punct), \(restoredWidth), \(style)")
    voice = await saved("voice_input")
    expect(voice == "Ctrl+Shift+V", "the voice key is the Voice input page's: \(voice)")
    // The Voice input page's: the voice key goes (it has no default).
    voiceEditor.askRestore()
    guard await s.appears(s.title("voice.key_restore_confirm")) else { return }
    await s.answer("keys.restore", then: []) { !voiceEditor.confirmingRestore }
    voice = await saved("voice_input")
    expect(voice == "disabled", "the voice key stayed: \(voice)")
    let stays = await saved("english_style")
    expect(stays == "Ctrl+;", "the Keys page's boxes were touched: \(stays)")
}

// MARK: The voice sample

/// The Voice input page's "Delete your voice sample?": Cancel keeps it, Delete asks the input method.
@MainActor
func ownVoiceTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "voice sample, sheets \(dismissal.name)"
    let s = await Screen(.voice, dismissal, strings: strings)
    defer { s.close() }
    let own = s.files.ownVoice
    await s.backend.fake.changeOwnVoice { $0.status.sample = true }
    await own.refresh()
    await pause(0.3)
    let question = s.title("voice.own_delete_confirm")
    own.askDelete()
    guard await s.appears(question) else { return }
    await s.answer("button.cancel", then: []) { !own.asksDelete }
    expect(own.hasSample && own.work == nil, "Cancel deleted the sample")
    own.askDelete()
    guard await s.appears(question) else { return }
    await s.answer("voice.own_delete", then: []) { !own.asksDelete }
    await own.work?.value
    let asked = await s.backend.fake.ownVoiceStore.asked
    expect(!own.hasSample && asked.filter { $0 == "delete" }.count == 1, "\(asked)")
}

// MARK: The Learning page

/// A language pack with no entries (engine/include/cxxime/glossary.h): enough to count as installed.
func emptyPack(_ source: String, _ target: String) -> Data {
    func code(_ text: String) -> [UInt8] { Array(text.utf8) + [UInt8](repeating: 0, count: 8 - text.utf8.count) }
    var out: [UInt8] = Array("ZYGLOSS\0".utf8) + [1, 0, 0, 0, 1, 0, 0, 0]
    out += code(source) + code(target)
    out += [UInt8](repeating: 0, count: 40) + [96, 0, 0, 0, 96, 0, 0, 0, 0, 0, 0, 0]
    out += [UInt8](repeating: 0, count: 96 - out.count)
    return Data(out)
}

@MainActor
func popUps(in view: NSView?) -> [NSPopUpButton] {
    guard let view else { return [] }
    return (view as? NSPopUpButton).map { [$0] } ?? view.subviews.flatMap { popUps(in: $0) }
}

/// The page as the window shows it: the language menus grey what has no pack and a choice reaches
/// the settings; the packs' question does what its buttons say, and a notice waits for the answer.
@MainActor
func learningTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "learning, sheets \(dismissal.name)"
    let s = await Screen(.learning, dismissal, strings: strings)
    defer { s.close() }
    let file = s.dataFolder.appendingPathComponent("glossary/zh-en.gloss")
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? emptyPack("zh", "en").write(to: file)
    let packs = s.files.packs
    await packs.load()
    expect(packs.row("zh-en")?.installed != nil, "the pack was not found: \(String(describing: packs.problem))")
    await pause(0.5)

    func menu(_ source: String) -> NSPopUpButton? {
        popUps(in: s.window.contentView).first { $0.identifier == LanguagePopUp.identifier(source) }
    }
    guard let chinese = menu("zh"), let english = menu("en") else {
        expect(false, "no language menus: \(popUps(in: s.window.contentView).compactMap(\.identifier?.rawValue))")
        return
    }
    func enabled(_ button: NSPopUpButton) -> [String] {
        button.itemArray.filter(\.isEnabled).compactMap { $0.representedObject as? String }
    }
    expect(chinese.numberOfItems == 8 && english.numberOfItems == 8, "\(chinese.numberOfItems) \(english.numberOfItems)")
    expect(enabled(chinese) == ["", "en"], "Chinese: \(enabled(chinese))")
    expect(enabled(english) == [""], "English: \(enabled(english))")
    expect(chinese.titleOfSelectedItem == s.text.tr("learning.off"), "\(chinese.titleOfSelectedItem ?? "-")")
    // Choosing in the menu.
    let layout = (try? await s.backend.loadConfig())?.value(at: ["style", "layout"])
    chinese.menu?.performActionForItem(at: 1)
    await pause(0.3)
    await s.model.flush()
    let saved = try? await s.backend.loadConfig()
    expect(saved?.value(at: ["learning", "chinese_target"])?.stringValue == "en", "the choice was not saved")
    // Windows 1.8.2: the layout stays as it is.
    expect(saved?.value(at: ["style", "layout"]) == layout, "the layout was changed")
    expect(chinese.titleOfSelectedItem == s.text.tr("lang.en"), "after choosing: \(chinese.titleOfSelectedItem ?? "-")")
    // A change that came from elsewhere is shown.
    s.model.set("learning.chinese_target", .string(""))
    await pause(0.4)
    expect(menu("zh")?.titleOfSelectedItem == s.text.tr("learning.off"), "\(menu("zh")?.titleOfSelectedItem ?? "-")")
    s.model.set("learning.chinese_target", .string("en"))
    await pause(0.4)
    expect(menu("zh")?.titleOfSelectedItem == s.text.tr("lang.en"), "\(menu("zh")?.titleOfSelectedItem ?? "-")")

    // The question: Cancel keeps the pack.
    let question = s.title("learning.remove_confirm")
    packs.askRemove(.glossary("zh-en"))
    guard await s.appears(question) else { return }
    await s.answer("button.cancel", then: []) { packs.question == nil }
    expect(FileManager.default.fileExists(atPath: file.path), "Cancel removed the pack")
    // A notice that arrives while the question is open waits for the answer.
    packs.askRemove(.glossary("zh-en"))
    guard await s.appears(question) else { return }
    let before = s.window.asked.count
    packs.notice = PackNotice(text: .literal("NOTICE-WAITING"))
    await pause(0.6)
    expect(s.shown.contains(question) && s.window.asked.count == before, "the notice took the question's place: \(s.shown)")
    await s.answer("button.cancel", then: ["NOTICE-WAITING"]) { packs.question == nil }
    await s.answer("button.ok", then: []) { packs.notice == nil }
    // The other order: a question that comes while a notice is open waits for its OK.
    packs.notice = PackNotice(text: .literal("NOTICE-FIRST"))
    guard await s.appears("NOTICE-FIRST") else { return }
    let asked = s.window.asked.count
    packs.askRemove(.glossary("zh-en"))
    await pause(0.6)
    expect(s.shown.contains("NOTICE-FIRST") && s.window.asked.count == asked, "the question took the notice's place: \(s.shown)")
    await s.answer("button.ok", then: [question]) { packs.notice == nil }
    await s.answer("button.cancel", then: []) { packs.question == nil }
    // Remove: the file goes and the language falls back to Off.
    packs.askRemove(.glossary("zh-en"))
    guard await s.appears(question) else { return }
    await s.answer("learning.remove", then: []) { packs.row("zh-en")?.installed == nil && s.model.string("learning.chinese_target").isEmpty }
    expect(!FileManager.default.fileExists(atPath: file.path), "the pack is still there")
    await pause(0.4)
    expect(menu("zh").map(enabled) == [""], "after removing: \(menu("zh").map(enabled) ?? [])")
}

// MARK: The Voice input page

/// The page as the window shows it: the removal of the chosen model asks by its name, Cancel keeps
/// it, Remove takes it and, with no other model, turns voice input off (R6). (The opener of the
/// microphone pane is the one that opens nothing: UserFiles' default.)
@MainActor
func voiceTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "voice input, sheets \(dismissal.name)"
    let s = await Screen(.voice, dismissal, strings: strings)
    defer { s.close() }
    let folder = s.dataFolder.appendingPathComponent("local/voice", isDirectory: true)
    let version = folder.appendingPathComponent("v1", isDirectory: true)
    try? FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
    for name in VoiceModelKind.senseVoice.requiredFiles {
        try? Data("x".utf8).write(to: version.appendingPathComponent(name))
    }
    try? Data(#"{"version":1,"dir":"v1"}"#.utf8).write(to: folder.appendingPathComponent("voice.json"))
    let packs = s.files.packs
    await packs.load()
    expect(packs.voices[.senseVoice]?.installed != nil, "the model was not found: \(String(describing: packs.problem))")
    expect(s.model.set("voice.enable", .bool(true)), "voice input could not be turned on")
    await pause(0.5)

    let question = s.title("voice.remove_model_confirm")
    packs.askRemove(.voice(.senseVoice))
    guard await s.appears(question) else { return }
    await s.answer("button.cancel", then: []) { packs.question == nil }
    expect(packs.voices[.senseVoice]?.installed != nil && s.model.bool("voice.enable"), "Cancel removed the model")
    packs.askRemove(.voice(.senseVoice))
    guard await s.appears(question) else { return }
    await s.answer("learning.remove", then: []) { packs.voices[.senseVoice]?.installed == nil && !s.model.bool("voice.enable") }
    expect(!FileManager.default.fileExists(atPath: version.path), "the model's files are still there")
    expect(!s.model.set("voice.enable", .bool(true)), "turned on without a model")
}

// MARK: The Models and Skins pages

/// The plugins' questions: replace or keep both, delete; and no question for a model that is not
/// downloaded (Windows 1.8.2, R1: the row does not offer it).
@MainActor
func modelsTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "models, sheets \(dismissal.name)"
    let s = await Screen(.models, dismissal, strings: strings)
    defer { s.close() }
    let models = s.files.models
    await s.files.packs.load()
    await models.refresh()
    await pause(0.5)
    let zip = s.file("mine.zip", "zip")

    await models.importPlugin(zip)
    expect(models.installedRows.map(\.id).contains("mine"), "not imported: \(String(describing: models.note))")
    let exists = s.title("models.exists_title")
    for (button, count) in [("button.cancel", 2), ("web.keep_both", 3), ("web.replace", 3)] {
        await models.importPlugin(zip)
        guard await s.appears(exists) else { return }
        await s.answer(button, then: []) { models.question == nil && !models.busy }
        expect(models.installedRows.count == count, "\(button): \(models.installedRows.map(\.id))")
    }

    models.select("mine")
    let delete = s.title("models.delete_confirm")
    for button in ["button.cancel", "models.delete"] {
        models.askDelete()
        guard await s.appears(delete) else { return }
        await s.answer(button, then: []) { models.question == nil && !models.busy }
    }
    expect(!models.installedRows.map(\.id).contains("mine"), "not deleted")

    // Chosen in the row, as the picker does it: not offered, so nothing happens.
    let asked = s.window.asked.count
    s.model.roleBinding("plugins.voice").wrappedValue = RoleValue.qwen
    await pause(0.6)
    expect(s.window.asked.count == asked && models.question == nil, "a question for a model that is not downloaded")
    expect(s.model.string("voice.model") != "qwen3-asr" && !s.model.bool("voice.enable"), "a model that is not here was chosen")
}

/// The skins' questions: replace or keep both, delete.
@MainActor
func skinTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "skins, sheets \(dismissal.name)"
    let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.temporaryDirectory
    let own = temporary.appendingPathComponent("alert-skins-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: own) }
    let tool = FakeSkinTool(folder: own.path)
    let s = await Screen(.skin, dismissal, strings: strings, skinTool: tool)
    defer { s.close() }
    let skins = s.files.skins
    await skins.load()
    await pause(0.5)
    let zip = s.file("sakura.zip", "zip")

    await skins.importSkin(zip)
    expect(skins.listed.map(\.id).contains("sakura"), "not imported: \(String(describing: skins.failure))")
    let exists = s.title("skin.import_exists_sheet")
    for (button, count) in [("button.cancel", 3), ("web.keep_both", 4), ("web.replace", 4)] {
        await skins.importSkin(zip)
        guard await s.appears(exists) else { return }
        await s.answer(button, then: []) { skins.question == nil && !skins.working }
        expect(skins.listed.count == count, "\(button): \(skins.listed.map(\.id))")
    }

    let delete = s.title("skin.delete_confirm")
    for button in ["button.cancel", "skin.delete"] {
        skins.askDelete("sakura", strings: s.text.strings)
        guard await s.appears(delete) else { return }
        await s.answer(button, then: []) { skins.question == nil && !skins.working }
    }
    expect(!skins.listed.map(\.id).contains("sakura"), "not deleted")
}

/// The schemes' questions on a pinyin panel (replace or keep both, delete, what an import said)
/// and the manager's sheet.
@MainActor
func schemeTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "schemes, sheets \(dismissal.name)"
    // claimsVisible: SwiftUI presents a `.sheet` only then.
    let s = await Screen(.input, dismissal, strings: strings, claimsVisible: true, schemeTool: FakeSchemeTool())
    defer { s.close() }
    let schemes = s.files.schemeManager
    await s.files.schemes.load()
    await pause(0.5)
    let zip = s.file("moqi.zip", "zip")
    func imported() -> [String] { schemes.entries(.shuangpin).filter { !$0.builtin }.map(\.packID) }
    let done = s.title("scheme.import_done")

    await schemes.importPack(zip)
    guard await s.appears(done) else { return }
    await s.answer("button.ok", then: []) { schemes.message == nil }
    expect(imported() == ["moqi"], "not imported: \(imported())")

    let exists = s.title("scheme.import_exists_sheet")
    for (button, after) in [("button.cancel", [String]()), ("web.keep_both", [done]), ("web.replace", [done])] {
        await schemes.importPack(zip)
        guard await s.appears(exists) else { return }
        await s.answer(button, then: after) { schemes.question == nil && !schemes.working }
        if !after.isEmpty { await s.answer("button.ok", then: []) { schemes.message == nil } }
    }
    expect(imported().sorted() == ["moqi", "moqi-2"], "after the three answers: \(imported())")

    // A table of several aux schemes (Windows 1.9.1): a button each, or none; the name of a
    // column is the button's title (the key fallback of `answer` is the key itself).
    let column = s.title("aux_import.pick_column")
    for (button, after) in [("button.cancel", [String]()), ("zrm", [done])] {
        await schemes.importPack(s.file("wanxiang.csv", "字,xhxm,zrm\n张,gc,zh\n"))
        guard await s.appears(column) else { return }
        await s.answer(button, then: after) { schemes.question == nil && !schemes.working }
        if !after.isEmpty { await s.answer("button.ok", then: []) { schemes.message == nil } }
    }
    let tables = schemes.entries(.aux).filter { !$0.builtin }.map(\.packID)
    expect(tables == ["wanxiang"], "the table chosen: \(tables)")

    // Deleting: one that is not in use, then the one in use (the fallback's message follows).
    s.model.set("engine.shuangpin_scheme", .string("custom:moqi"))
    await s.model.flush()
    let delete = s.title("scheme.delete_confirm")
    schemes.select("custom:moqi-2")
    for button in ["button.cancel", "scheme.delete"] {
        schemes.askDelete()
        guard await s.appears(delete) else { return }
        await s.answer(button, then: []) { schemes.question == nil && !schemes.working }
    }
    schemes.select("custom:moqi")
    schemes.askDelete()
    guard await s.appears(s.title("scheme.delete_in_use")) else { return }
    let fallback = s.title("scheme.deleted_fallback")
    await s.answer("scheme.delete", then: [fallback]) { schemes.question == nil && !schemes.working }
    await s.answer("button.ok", then: []) { schemes.message == nil }
    expect(imported().isEmpty, "not deleted: \(imported())")
    expect(s.model.string("engine.shuangpin_scheme") == "xiaohe_shuangpin", "the default is chosen")

    // The manager.
    await schemes.open(.shuangpin).value
    // The sheet's own texts and buttons are SwiftUI's: only that a sheet is there can be seen.
    let up = await wait { s.window.attachedSheet != nil }
    expect(up, "the manager did not appear")
    schemes.managing = false
    let gone = await wait { s.window.attachedSheet == nil }
    expect(gone, "the manager did not close")
}

/// The search box in the real window: Command+F, typing, the arrows, Return and Esc.
@MainActor
func searchKeys(_ strings: URL) async {
    Tally.scenario = "search keys"
    let s = await Screen(.general, Dismissal.all[0], strings: strings, height: 700)
    defer { s.close() }
    let search = s.files.search
    func editor() -> NSTextView? {
        let editor = s.window.firstResponder as? NSTextView
        return editor?.delegate is NSSearchField ? editor : nil
    }
    func command(_ selector: Selector) { editor()?.doCommand(by: selector) }
    guard let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                     windowNumber: s.window.windowNumber, context: nil, characters: "f",
                                     charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3) else {
        return expect(false, "no event")
    }
    expect(editor() == nil, "the search field has the keyboard before Command+F")
    _ = s.window.performKeyEquivalent(with: key)
    let focused = await wait { editor() != nil }
    expect(focused, "Command+F did not reach the search field (\(String(describing: s.window.firstResponder)))")
    guard focused else { return }

    editor()?.insertText("皮肤", replacementRange: NSRange(location: NSNotFound, length: 0))
    let found = await wait { search.results.count > 1 }
    expect(found, "typing found nothing (query \"\(search.query)\")")
    command(#selector(NSResponder.moveDown(_:)))
    expect(search.active == 1, "Down: \(search.active)")
    command(#selector(NSResponder.moveUp(_:)))
    expect(search.active == 0, "Up: \(search.active)")
    command(#selector(NSResponder.insertNewline(_:)))
    expect(s.router.selection == .skin && search.query.isEmpty, "Return: \(s.router.selection), \"\(search.query)\"")
    let emptied = await wait { editor()?.string.isEmpty ?? true }
    expect(emptied, "the field kept \"\(editor()?.string ?? "")\"")

    _ = s.window.performKeyEquivalent(with: key)
    _ = await wait { editor() != nil }
    editor()?.insertText("page", replacementRange: NSRange(location: NSNotFound, length: 0))
    _ = await wait { search.searching }
    command(#selector(NSResponder.cancelOperation(_:)))
    expect(search.query.isEmpty && (editor()?.string.isEmpty ?? true), "Esc: \"\(search.query)\"")
}

// MARK: The reminder of a new version

/// A feed with one newer release, whose package it writes itself: nothing is requested.
struct AlertFeed: UpdateFeed {
    static let package = Data("a package".utf8)
    var product: String { "ZhiyiTest" }
    var host: String { "GitHub" }
    func page(for release: UpdateRelease) -> URL? { nil }
    func latest() async throws -> UpdateRelease {
        UpdateRelease(version: "1.8.0", file: "ZhiyiTest-v1.8.0.pkg", size: UInt64(Self.package.count),
                      sha256: PackFiles.hex(SHA256.hash(data: Self.package)), published: "2026-12-08",
                      notes: ["zh-CN": "更新说明", "en-US": "What is new"])
    }
    func download(_ release: UpdateRelease, to destination: URL, progress: @escaping PackProgressHandler) async throws {
        try Self.package.write(to: destination)
    }
}

@MainActor
final class Opened {
    var packages: [URL] = []
}

@MainActor
func updateTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    for answer in ["update.prompt_later", "update.prompt_skip", "update.install"] {
        Tally.scenario = "the new version's reminder, \(answer), sheets \(dismissal.name)"
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let own = temporary.appendingPathComponent("alert-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: own) }
        let folders = UpdateFolders(stateFile: own.appendingPathComponent("update-state.json"),
                                    downloads: own.appendingPathComponent("updates", isDirectory: true))
        let opened = Opened()
        let updates = UpdateController(feed: AlertFeed(), currentVersion: "1.7.4", folders: folders,
                                       openInstaller: { opened.packages.append($0); return true })
        let s = await Screen(.general, dismissal, strings: strings, updates: updates)
        defer { s.close() }
        updates.follow(s.model)
        guard await s.appears(s.title("update.prompt_main")) else { continue }
        expect(sheetTexts(s.window.attachedSheet?.contentView).contains("更新说明"), "the notes are not in the reminder")
        await s.answer(answer, then: []) {
            updates.prompt == nil && updates.activity == .idle && (answer != "update.install" || !opened.packages.isEmpty)
        }
        let state = folders.readState()
        expect(state.skippedVersion == (answer == "update.prompt_skip" ? "1.8.0" : ""), "skipped: \(state.skippedVersion)")
        expect(opened.packages.count == (answer == "update.install" ? 1 : 0), "\(opened.packages.count) packages opened")
        expect(s.router.selection == (answer == "update.install" ? .update : .general), "the page is \(s.router.selection)")
    }
}

/// After "the backup was imported": the question about language packs that are not here.
@MainActor
func missingPacksTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    for answer in ["mac.backup.open_learning_button", "mac.backup.not_now_button"] {
        Tally.scenario = "backup with missing packs, \(answer), sheets \(dismissal.name)"
        let s = await Screen(.dictionary, dismissal, strings: strings)
        defer { s.close() }
        try? FileManager.default.createDirectory(at: s.dataFolder, withIntermediateDirectories: true)
        s.model.set("learning.chinese_target", .string("ja"))
        await s.model.flush()
        let source = s.folder.appendingPathComponent("a.zhiyi-backup")
        _ = try? await s.backend.fake.exportBackup(path: source.path, timeout: 5)
        await s.backup.beginImport(from: source)
        guard await s.appears(s.title("backup.import_confirm")) else { continue }
        s.click("mac.backup.import_button")
        guard await s.appears(s.title("mac.backup.backup_first")) else { continue }
        await s.answer("mac.backup.import_without_button", then: [s.title("backup.imported")]) {
            !s.backup.busy && s.backup.prompt == .imported
        }
        await s.answer("button.ok", then: [s.title("backup.packs_missing")]) { s.backup.prompt != nil && s.backup.prompt != .imported }
        await s.answer(answer, then: []) { s.backup.prompt == nil }
        let page: SettingsPage = answer == "mac.backup.open_learning_button" ? .learning : .dictionary
        expect(s.router.selection == page, "the page is \(s.router.selection)")
    }
}

/// A translator whose trial fails is turned off with a message.
@MainActor
func translatorTrialTransitions(_ dismissal: Dismissal, _ strings: URL) async {
    Tally.scenario = "translator trial, sheets \(dismissal.name)"
    var trials = ModelTrials()
    trials.translator = { _, _, _ in TranslatorTrial(works: false) }
    let s = await Screen(.learning, dismissal, strings: strings, trials: trials)
    defer { s.close() }
    let folder = s.dataFolder.appendingPathComponent("translator", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder.appendingPathComponent("v5"), withIntermediateDirectories: true)
    try? Data("model".utf8).write(to: folder.appendingPathComponent("v5/m.gguf"))
    try? Data(#"{"version":5,"dir":"v5","model":"m.gguf"}"#.utf8).write(to: folder.appendingPathComponent("translator.json"))
    await s.files.packs.load()
    await pause(0.3)
    expect(s.model.request("learning.translator", .bool(true)) == .done, "not turned on")
    guard await s.appears(s.title("learning.translator_card_failed")) else { return }
    expect(!s.model.bool("learning.translator"), "still on")
    await s.answer("button.ok", then: []) { s.files.packs.notice == nil }
}

/// The window follows General > Settings window theme (not the candidate box's colors), and a link's
/// address can be copied (to a pasteboard of the test's own: the user's is not touched).
@MainActor
func themeAndLinks(_ strings: URL) async {
    Tally.scenario = "theme and links"
    let s = await Screen(.general, Dismissal.all[0], strings: strings)
    defer {
        s.close()
        NSApplication.shared.appearance = nil
    }
    for (theme, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua), ("dark", .darkAqua)] {
        s.model.set("ui.settings_theme", .string(theme))
        expect(await wait { NSApplication.shared.appearance?.name == appearance },
               "\(theme): the appearance is \(NSApplication.shared.appearance?.name.rawValue ?? "the system's")")
    }
    s.model.set("theme", .string("moon_light"))
    await pause(0.3)
    expect(NSApplication.shared.appearance?.name == .darkAqua, "the candidate box's colors changed the window")
    s.model.set("ui.settings_theme", .string("system"))
    expect(await wait { NSApplication.shared.appearance == nil }, "the window does not follow the system again")
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("zhiyi-alert-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("before", forType: .string)
    expect(WebLink.copy(URL(string: AboutLinks.project)!, to: pasteboard), "not copied")
    expect(pasteboard.string(forType: .string) == AboutLinks.project, "\(pasteboard.string(forType: .string) ?? "nothing")")
}

extension WordListsController.Prompt {
    var isFailure: Bool { if case .failed = self { return true } else { return false } }
}

extension EditGroupController.Prompt {
    var isFailure: Bool { if case .failed = self { return true } else { return false } }
}

guard CommandLine.arguments.count > 1 else {
    FileHandle.standardError.write(Data("alert-tests <staged-strings-dir>\n".utf8))
    exit(2)
}
let strings = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
NSApplication.shared.setActivationPolicy(.prohibited)
installGuard()
Task { @MainActor in
    for dismissal in Dismissal.all {
        await backupTransitions(dismissal, strings)
        await missingPacksTransitions(dismissal, strings)
        await wordListTransitions(dismissal, strings)
        await dataFolderTransitions(dismissal, strings)
        await phraseTransitions(dismissal, strings)
        await switchKeyTransitions(dismissal, strings)
        await punctuationTransitions(dismissal, strings)
        await myWordsTransitions(dismissal, strings)
        await wordGroupTransitions(dismissal, strings)
        await appStateTransitions(dismissal, strings)
        await learningTransitions(dismissal, strings)
        await voiceTransitions(dismissal, strings)
        await ownVoiceTransitions(dismissal, strings)
        await modelsTransitions(dismissal, strings)
        await skinTransitions(dismissal, strings)
        await schemeTransitions(dismissal, strings)
        await updateTransitions(dismissal, strings)
        await translatorTrialTransitions(dismissal, strings)
    }
    await themeAndLinks(strings)
    await searchKeys(strings)
    await refusalIsInSight(strings)
    Tally.scenario = "the screen"
    expect(screenAttempts.isEmpty, "something would have been shown: \(screenAttempts)")
    for failure in Tally.failures { print("FAIL \(failure)") }
    print("alert tests: \(Tally.checks) checks, \(Tally.failures.count) failures")
    exit(Tally.failures.isEmpty ? 0 : 1)
}
RunLoop.main.run()
