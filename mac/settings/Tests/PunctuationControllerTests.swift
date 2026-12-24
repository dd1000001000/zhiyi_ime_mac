// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The table of custom punctuation (Core/PunctuationLogic.swift) over a stand-in for the input
// method that keeps the user's settings file in a folder, writes patches into it and reports only
// what the engine understands, as the real one does.

import Foundation

/// The runtime snapshot's punctuation.keys: what load_punctuation kept, as config.cc writes it
/// (PunctuationOracleTests compares this with the C++ code).
func punctEngineKeys(_ items: [JSONValue]) -> [JSONValue] {
    var order: [UInt8] = []
    for item in items {
        guard let key = PunctList.key(of: item), let members = item.objectValue,
              !PunctList.setting(of: members).isEmpty else { continue }
        order.removeAll { $0 == key }
        order.append(key)
    }
    let settings = PunctList.read(items)
    return order.map { key in
        let setting = settings[key]!
        var members: [String: JSONValue] = ["key": .string(Punctuation.keyText(key))]
        if let half = setting.half { members["half"] = half.json }
        if let full = setting.full { members["full"] = full.json }
        if let join = setting.join { members["join_code"] = .bool(join) }
        return .object(members)
    }
}

actor PunctServer: SettingsBackend {
    let file: URL
    private(set) var patches: [JSONValue] = []
    private var user: JSONValue
    private var failure: SettingsError?

    init(folder: URL, user text: String?) {
        file = folder.appendingPathComponent("default.json")
        if let text { try? Data(text.utf8).write(to: file) }
        user = text.flatMap { try? JSONValue.parse($0) } ?? .object([:])
    }

    func failPatches(_ error: SettingsError?) { failure = error }

    private func snapshot() -> JSONValue {
        let items = user.value(at: ["punctuation", "keys"])?.arrayValue ?? []
        var document = ConfigSchema.defaultDocument()
        // The page keys the user saved, as the input method's answer has them.
        for name in ["page_up", "page_down"] {
            if let saved = user.value(at: ["shortcuts", name]) { document = document.setting(["shortcuts", name], to: saved) }
        }
        // Traditional's table follows Simplified's while the file has none (config.cc).
        let hant = user.value(at: ["punctuation", "zh_hant"])
        let hantItems = hant?.isObject == true ? hant?.value(at: ["keys"])?.arrayValue ?? [] : items
        let english = user.value(at: ["punctuation", "en", "keys"])?.arrayValue ?? []
        return document.setting(["punctuation", "keys"], to: .array(punctEngineKeys(items)))
            .setting(Punctuation.path(.hant), to: .array(punctEngineKeys(hantItems)))
            .setting(Punctuation.path(.english), to: .array(punctEngineKeys(english)))
    }

    func loadConfig() async throws -> JSONValue { snapshot() }

    func applyPatch(_ patch: JSONValue) async throws -> JSONValue {
        patches.append(patch)
        if let failure { throw failure }
        user = MergePatch.apply(patch, to: user)
        try Data(user.serialized().utf8).write(to: file, options: .atomic)
        return snapshot()
    }

    func info() async throws -> BackendInfo { BackendInfo(version: "", build: "") }
    func perform(_ action: SettingsAction) async throws {}
    func changes() async -> AsyncStream<JSONValue> { AsyncStream { $0.finish() } }
}

struct PunctMovingFolder: PhraseFolderLocator {
    func dataFolder() async throws -> URL { throw PhraseError.moving }
}

@MainActor
struct PunctWindow {
    let folder: URL
    let server: PunctServer
    let model: ConfigModel
    let table: PunctuationController
    var file: URL { folder.appendingPathComponent("default.json") }

    init(_ user: String? = nil, defaults: URL? = nil, locator: (any PhraseFolderLocator)? = nil) async {
        folder = makeTemporaryDirectory("punct")
        server = PunctServer(folder: folder, user: user)
        model = ConfigModel(backend: server, scheduler: ManualScheduler())
        await model.load()
        table = PunctuationController(model: model, locator: locator ?? FixedPhraseFolder(folder: folder),
                                      defaultsURL: defaults ?? URL(fileURLWithPath: TestKit.repositoryRoot + "/data/punctuation.json"))
    }

    var text: String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    var items: [JSONValue] { (try? JSONValue.parse(text))?.value(at: ["punctuation", "keys"])?.arrayValue ?? [] }
    func write(_ content: String) { try? Data(content.utf8).write(to: file) }

    /// Types `text` into a cell and presses Return, as the view does.
    func enter(_ key: Character, _ text: String, fullWidth: Bool = false) async {
        let key = key.asciiValue!
        table.beginEdit(key, fullWidth: fullWidth)
        table.type(text, key: key, fullWidth: fullWidth)
        await table.okPressed(byKey: true)
    }
}

@MainActor
func registerPunctuationControllerTests() {
    func code(_ character: Character) -> UInt8 { character.asciiValue! }
    @MainActor func same(_ items: [JSONValue], _ json: String, _ what: String = "") {
        TestKit.expectEqual(JSONValue.array(items).serialized(), JSONValue.array(punctItems(json)).serialized(), what)
    }

    TestKit.test("punct table: a value that starts with U+FEFF does not keep the table shut") {
        let w = await PunctWindow("{\"punctuation\": {\"keys\": [{\"key\": \",\", \"half\": \"\u{FEFF}x\"}]}}")
        await w.table.open()
        TestKit.expectEqual(w.table.openFailure, nil)
        TestKit.expectEqual(w.table.value(code(","), fullWidth: false).unicodeScalars.map(\.value), [0xFEFF, 0x78])
        await w.enter(".", "y")
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table == nil, "saved")
        TestKit.expect(w.text.utf8.starts(with: "{".utf8) && w.text.unicodeScalars.contains("\u{FEFF}"), "the value stays as it was: \(w.text)")
    }

    TestKit.test("punct table: it shows the package's values with the user's on top") {
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": "[", "half": ["「", "」"]}, {"key": "@", "join_code": false}]}}"#)
        await w.table.open()
        TestKit.expectEqual(w.table.openFailure, nil)
        TestKit.expect(w.table.table != nil)
        TestKit.expectEqual(w.table.value(code("["), fullWidth: false), "「 」")
        TestKit.expectEqual(w.table.value(code("["), fullWidth: true), "［")
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "。")
        TestKit.expectEqual(w.table.joinKey(code("@")), "punct.join_commit")
        TestKit.expectEqual(w.table.joinKey(code("+")), "punct.join_code")
        TestKit.expect(w.table.isChanged(code("["), .half) && !w.table.isChanged(code("["), .full))
        TestKit.expect(!w.table.isChanged(code("["), .join) && w.table.isChanged(code("["), nil))
        TestKit.expect(w.table.isChanged(code("@"), .join) && !w.table.isChanged(code("."), nil))
        TestKit.expect(w.table.canResetAll)
    }

    TestKit.test("punct table: the page keys are marked and their join behaviour cannot be switched") {
        // The defaults, - and =.
        let w = await PunctWindow()
        await w.table.open()
        for key in [code("-"), code("=")] {
            TestKit.expect(w.table.isPageKey(key))
            TestKit.expectEqual(w.table.joinKey(key), "punct.join_page_key")
            w.table.toggleJoin(key)
            TestKit.expect(!w.table.isChanged(key, nil), "nothing to switch")
        }
        TestKit.expect(!w.table.isPageKey(code("[")))
        await w.table.okPressed(byKey: false)
        let patches = await w.server.patches
        TestKit.expectEqual(patches.count, 0)

        // The keys of "Keys > Candidate pages" as they are when the table is opened; a key's other
        // cells and the reset of a join stored earlier still work.
        let user = #"{"punctuation": {"keys": [{"key": "[", "join_code": true}]}}"#
        let other = await PunctWindow(user)
        TestKit.expectEqual(other.model.request("shortcuts.page_up", .string("[")), .done)
        TestKit.expectEqual(other.model.request("shortcuts.page_down", .string("]")), .done)
        await other.table.open()
        TestKit.expect(other.table.isPageKey(code("[")) && other.table.isPageKey(code("]")))
        TestKit.expect(!other.table.isPageKey(code("-")) && other.table.joinKey(code("-")) != "punct.join_page_key")
        TestKit.expectEqual(other.table.joinKey(code("[")), "punct.join_page_key")
        TestKit.expect(other.table.isChanged(code("["), .join))
        other.table.reset(code("["), .join)
        TestKit.expect(!other.table.isChanged(code("["), .join))
        await other.enter("]", "」")  // Return in the cell keeps the text; not the default 】
        await other.table.okPressed(byKey: false)
        TestKit.expectEqual(other.table.table, nil, "saved")
        TestKit.expect(other.text.contains("」"), other.text)
        TestKit.expect(!JSONValue.array(other.items).serialized().contains("join_code"), other.text)
        // Traditional's table, written for the first time, keeps what it typed before (the 1.8 upgrade).
        same((try? JSONValue.parse(other.text))?.value(at: Punctuation.path(.hant))?.arrayValue ?? [],
             #"[{"key": "[", "join_code": true}]"#)
    }

    TestKit.test("punct table: OK writes the changed cells into the user's list; the rest stays") {
        let kept = #"{"key": "/", "half": "mine"}, {"key": ".", "half": "。。", "note": "n"}, 42"#
        let w = await PunctWindow(#"{"theme": "moon_dark", "extra": {"a": 1}, "punctuation": {"other": true, "keys": [\#(kept)]}}"#)
        await w.table.open()
        await w.enter("[", "「 」")
        await w.enter("[", "『 』", fullWidth: true)
        w.table.toggleJoin(code("*"))
        TestKit.expectEqual(w.table.joinKey(code("*")), "punct.join_commit")
        var patches = await w.server.patches
        TestKit.expectEqual(patches.count, 0, "nothing is saved before OK")
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table == nil && w.table.notice == nil, "closed")
        same(w.items, #"[\#(kept), {"key": "*", "join_code": false}, {"key": "[", "half": ["「", "」"], "full": ["『", "』"]}]"#)
        let written = try? JSONValue.parse(w.text)
        TestKit.expectEqual(written?.value(at: ["theme"]), .string("moon_dark"))
        TestKit.expectEqual(written?.value(at: ["extra", "a"]), .int(1))
        TestKit.expectEqual(written?.value(at: ["punctuation", "other"]), .bool(true))
        patches = await w.server.patches
        TestKit.expectEqual(patches.count, 1)
        TestKit.expectEqual(patches.first?.objectValue?.keys.sorted(), ["punctuation"])
        TestKit.expectEqual(PunctuationController.status(of: w.model.document),
                            .key("mac.punct.changed", named: ["count": .literal("3")]))
    }

    TestKit.test("punct table: Cancel writes nothing; OK with nothing changed writes nothing") {
        let user = #"{"punctuation": {"keys": [{"key": ",", "half": "，"}]}}"#
        let w = await PunctWindow(user)
        await w.table.open()
        await w.enter(".", "x")
        w.table.cancelPressed(byKey: false)
        TestKit.expect(w.table.table == nil)
        await w.table.open()
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "。", "the draft was forgotten")
        // A box opened and left as it was, and a join switched twice, change nothing; a value the
        // user's file holds that equals the package's stays as it is.
        w.table.beginEdit(code(","), fullWidth: false)
        w.table.beginEdit(code("."), fullWidth: false)
        w.table.toggleJoin(code("@"))
        w.table.toggleJoin(code("@"))
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table == nil)
        let patches = await w.server.patches
        TestKit.expectEqual(patches.count, 0)
        TestKit.expectEqual(w.text, user)
    }

    TestKit.test("punct table: the package's value is no setting; an empty box is the default") {
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": ".", "half": "x", "full": "y"}, {"key": ",", "half": "z"}]}}"#)
        await w.table.open()
        await w.enter(".", "。")
        TestKit.expect(!w.table.isChanged(code("."), .half))
        await w.enter(".", "  ", fullWidth: true)
        TestKit.expectEqual(w.table.value(code("."), fullWidth: true), "．")
        await w.enter(",", "")
        await w.table.okPressed(byKey: false)
        same(w.items, "[]")
        TestKit.expectEqual(PunctuationController.status(of: w.model.document), .key("mac.punct.all_default"))
    }

    TestKit.test("punct table: a value that cannot be used changes nothing and keeps the table open") {
        let w = await PunctWindow()
        await w.table.open()
        await w.enter(".", "123456789")
        TestKit.expectEqual(w.table.notice, .key("mac.punct.invalid", args: ["123456789"]))
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "。")
        TestKit.expect(w.table.edit == nil)
        await w.enter(".", "ok")
        TestKit.expectEqual(w.table.notice, nil)
        // OK with a bad box open: the table stays, with the good change still in it.
        w.table.beginEdit(code(","), fullWidth: false)
        w.table.type("a b c", key: code(","), fullWidth: false)
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table != nil)
        TestKit.expectEqual(w.table.notice?.key, "mac.punct.invalid")
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "ok")
        var patches = await w.server.patches
        TestKit.expectEqual(patches.count, 0)
        await w.table.okPressed(byKey: false)
        patches = await w.server.patches
        TestKit.expectEqual(patches.count, 1)
        same(w.items, #"[{"key": ".", "half": "ok"}]"#)
    }

    TestKit.test("punct table: Return and Esc are about the open box; OK keeps its text") {
        let w = await PunctWindow()
        await w.table.open()
        w.table.beginEdit(code("."), fullWidth: false)
        TestKit.expectEqual(w.table.edit?.text, "。", "the box holds what the key types now")
        w.table.type("a", key: code("."), fullWidth: false)
        w.table.cancelPressed(byKey: true)
        TestKit.expect(w.table.edit == nil && w.table.table != nil, "Esc closed the box only")
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "。")
        w.table.beginEdit(code("."), fullWidth: false)
        w.table.type("b", key: code("."), fullWidth: false)
        await w.table.okPressed(byKey: true)
        TestKit.expect(w.table.edit == nil && w.table.table != nil, "Return kept the box's text only")
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "b")
        // The focus leaving a box that is no longer open does not end the one that is.
        w.table.beginEdit(code(","), fullWidth: false)
        w.table.endEdit(key: code("."), fullWidth: false)
        w.table.endEdit(key: code(","), fullWidth: true)
        w.table.type("other", key: code("."), fullWidth: false)
        TestKit.expectEqual(w.table.edit?.key, code(","))
        TestKit.expectEqual(w.table.edit?.text, "，")
        w.table.type("c", key: code(","), fullWidth: false)
        await w.table.okPressed(byKey: false)
        same(w.items, #"[{"key": ",", "half": "c"}, {"key": ".", "half": "b"}]"#)
        await w.table.open()
        w.table.beginEdit(code("."), fullWidth: false)
        w.table.cancelPressed(byKey: false)
        TestKit.expect(w.table.table == nil, "the Cancel button closes the table")
    }

    TestKit.test("punct table: a cell, a row and all keys go back to the default") {
        let user = #"""
            {"punctuation": {"keys": [{"key": ".", "half": "a", "full": "b", "join_code": true},
                                      {"key": ",", "half": "c", "mine": 1}, {"key": ";", "full": "d"}, {"key": "/", "half": "e"}]}}
            """#
        let w = await PunctWindow(user)
        await w.table.open()
        w.table.reset(code("."), .full)
        TestKit.expectEqual(w.table.value(code("."), fullWidth: true), "．")
        TestKit.expect(w.table.isChanged(code("."), .half) && w.table.isChanged(code("."), .join))
        w.table.reset(code("."), .join)
        TestKit.expect(!w.table.isChanged(code("."), .join) && w.table.isChanged(code("."), .half))
        w.table.reset(code("."), nil)
        TestKit.expect(!w.table.isChanged(code("."), nil))
        w.table.askResetAll()
        TestKit.expectEqual(w.table.resetQuestion, .key("punct.reset_all_confirm", named: ["count": .literal("2")]))
        w.table.resetQuestion = nil
        TestKit.expect(w.table.isChanged(code(","), .half), "not yet: only asked")
        w.table.askResetAll()
        w.table.resetAll()
        TestKit.expect(w.table.resetQuestion == nil && !w.table.canResetAll)
        w.table.askResetAll()
        TestKit.expectEqual(w.table.resetQuestion, nil, "nothing to reset")
        var patches = await w.server.patches
        TestKit.expectEqual(patches.count, 0)
        await w.table.okPressed(byKey: false)
        patches = await w.server.patches
        TestKit.expectEqual(patches.count, 1)
        // What the engine does not understand is not a changed key: it stays.
        same(w.items, #"[{"key": ",", "mine": 1}, {"key": "/", "half": "e"}]"#)
    }

    TestKit.test("punct table: what changed elsewhere while it was open is kept") {
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": ".", "half": "a"}]}}"#)
        await w.table.open()
        await w.enter(",", "mine")
        // Another writer (a backup import) changes other keys through the input method.
        let outside = punctItems(#"[{"key": ".", "half": "b"}, {"key": ";", "half": "s", "new": 1}]"#)
        let patch = JSONValue.object([:]).setting(["punctuation", "keys"], to: .array(outside))
        let reply = try! await w.server.applyPatch(patch)
        w.model.receive(external: reply)
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table == nil, "saved")
        same(w.items, #"[{"key": ".", "half": "b"}, {"key": ";", "half": "s", "new": 1}, {"key": ",", "half": "mine"}]"#)
    }

    TestKit.test("punct table: a file that writing would damage is not touched, and the reason is said") {
        for (content, key) in [("{ not json", "mac.punct.unreadable"), ("[1]", "mac.punct.unreadable"),
                               (#"{"punctuation": "mine"}"#, "mac.punct.not_a_list"),
                               (#"{"punctuation": {"keys": "mine"}}"#, "mac.punct.not_a_list"),
                               (#"{"punctuation": {"keys": [{"key": ".", "half": "by hand"}]}}"#, "mac.punct.differs")] {
            // At opening.
            let w = await PunctWindow()
            w.write(content)
            await w.table.open()
            TestKit.expect(w.table.table == nil, "\(content): opened")
            TestKit.expectEqual(w.table.openFailure,
                                .lines([.key("mac.punct.error_open"), .key(key, args: [w.file.path])]), content)
            // At OK, the file having changed after the table opened.
            let later = await PunctWindow()
            await later.table.open()
            await later.enter(",", "mine")
            later.write(content)
            await later.table.okPressed(byKey: false)
            TestKit.expect(later.table.table != nil, "\(content): the table closed and the edit is gone")
            TestKit.expectEqual(later.table.notice,
                                .lines([.key("mac.punct.error_save"), .key(key, args: [later.file.path])]), content)
            TestKit.expectEqual(later.table.value(code(","), fullWidth: false), "mine")
            TestKit.expectEqual(w.text, content)
            TestKit.expectEqual(later.text, content)
            let first = await w.server.patches, second = await later.server.patches
            TestKit.expectEqual(first.count + second.count, 0, "\(content): a patch was sent")
        }
        // What the engine ignores in the file (here a value too long) is no difference: it stays.
        let ignored = await PunctWindow()
        ignored.write(#"{"punctuation": {"keys": [{"key": ".", "half": "far too long"}]}}"#)
        await ignored.table.open()
        TestKit.expectEqual(ignored.table.openFailure, nil)
        await ignored.enter(",", "mine")
        await ignored.table.okPressed(byKey: false)
        same(ignored.items, #"[{"key": ".", "half": "far too long"}, {"key": ",", "half": "mine"}]"#)
        // A file that cannot be read is not taken for a missing one.
        let w = await PunctWindow()
        try? FileManager.default.createDirectory(at: w.file, withIntermediateDirectories: false)
        await w.table.open()
        TestKit.expect(w.table.table == nil)
        TestKit.expectEqual(w.table.openFailure,
                            .lines([.key("mac.punct.error_open"), .failure(.errno(EISDIR, path: w.file.path))]))
    }

    TestKit.test("punct table: a failed save keeps the table and what was typed; OK again saves") {
        let w = await PunctWindow()
        await w.table.open()
        await w.enter(".", "x")
        await w.server.failPatches(.timedOut)
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table != nil && !w.table.busy)
        TestKit.expectEqual(w.table.notice, .lines([.key("mac.punct.error_save"), .failure(.timedOut)]))
        TestKit.expectEqual(w.table.value(code("."), fullWidth: false), "x")
        TestKit.expectEqual(w.text, "")
        await w.server.failPatches(nil)
        await w.table.okPressed(byKey: false)
        TestKit.expect(w.table.table == nil)
        same(w.items, #"[{"key": ".", "half": "x"}]"#)
    }

    TestKit.test("punct table: without the table of defaults, the folder or a loaded window it does not open") {
        let missing = URL(fileURLWithPath: "/private/var/empty/zhiyi/punctuation.json")
        let w = await PunctWindow(defaults: missing)
        await w.table.open()
        TestKit.expectEqual(w.table.openFailure,
                            .lines([.key("mac.punct.error_open"), .key("mac.punct.no_defaults", args: [missing.path])]))
        let moving = await PunctWindow(locator: PunctMovingFolder())
        await moving.table.open()
        TestKit.expectEqual(moving.table.openFailure, .lines([.key("mac.punct.error_open"), .key("general.data_moving")]))
        let gone = await PunctWindow(locator: FixedPhraseFolder(folder: URL(fileURLWithPath: "/private/var/empty/zhiyi-gone")))
        await gone.table.open()
        TestKit.expect(gone.table.table == nil && gone.table.openFailure != nil, "a data folder that is not there")
        let idle = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        let table = PunctuationController(model: idle, locator: FixedPhraseFolder(folder: makeTemporaryDirectory("punct-idle")),
                                          defaultsURL: URL(fileURLWithPath: TestKit.repositoryRoot + "/data/punctuation.json"))
        await table.open()
        TestKit.expectEqual(table.openFailure, .lines([.key("mac.punct.error_open"), .failure(.serverUnavailable)]))
    }

    TestKit.test("punct table: each language has its own table over its own defaults") {
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": ",", "half": "x"}]}}"#)
        await w.table.open(.english, copySources: [.hans, .english, .hant])
        TestKit.expectEqual(w.table.table?.language, .english)
        TestKit.expectEqual(w.table.table?.copySources, [.hans, .hant], "not itself")
        TestKit.expectEqual(w.table.value(code(","), fullWidth: false), ",", "English types the key itself")
        TestKit.expectEqual(w.table.value(code(","), fullWidth: true), "，")
        TestKit.expect(!w.table.canResetAll)
        await w.enter(".", "。")
        await w.table.okPressed(byKey: false)
        let written = try? JSONValue.parse(w.text)
        same(written?.value(at: ["punctuation", "en", "keys"])?.arrayValue ?? [], #"[{"key": ".", "half": "。"}]"#)
        same(w.items, #"[{"key": ",", "half": "x"}]"#, "Simplified's list stays")
        TestKit.expectEqual(written?.value(at: ["punctuation", "zh_hant"]), nil, "an English edit does not freeze Traditional's")
        TestKit.expectEqual(PunctuationController.status(of: w.model.document, language: .english),
                            .key("mac.punct.changed", named: ["count": .literal("1")]))

        await w.table.open(.hant)
        TestKit.expectEqual(w.table.value(code("["), fullWidth: false), "「", "Traditional's corner brackets")
        TestKit.expectEqual(w.table.value(code(","), fullWidth: false), "x", "it follows Simplified's keys until it has its own")
        w.table.cancelPressed(byKey: false)
    }

    TestKit.test("punct table: the first write of a Chinese table writes Traditional's too (the 1.8 upgrade)") {
        // Simplified edited: Traditional keeps what it typed before (Simplified's old list).
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": ",", "half": "x"}]}}"#)
        await w.table.open(.hans)
        await w.enter(".", "y")
        await w.table.okPressed(byKey: false)
        var written = try? JSONValue.parse(w.text)
        same(w.items, #"[{"key": ",", "half": "x"}, {"key": ".", "half": "y"}]"#)
        same(written?.value(at: Punctuation.path(.hant))?.arrayValue ?? [], #"[{"key": ",", "half": "x"}]"#,
             "Traditional's table is what it was")
        // Then Simplified alone changes.
        await w.table.open(.hans)
        await w.enter(";", "z")
        await w.table.okPressed(byKey: false)
        written = try? JSONValue.parse(w.text)
        same(written?.value(at: Punctuation.path(.hant))?.arrayValue ?? [], #"[{"key": ",", "half": "x"}]"#)

        // Traditional edited first: its table starts from Simplified's.
        let v = await PunctWindow(#"{"punctuation": {"keys": [{"key": ",", "half": "x"}]}}"#)
        await v.table.open(.hant)
        await v.enter(".", "y")
        await v.table.okPressed(byKey: false)
        written = try? JSONValue.parse(v.text)
        same(written?.value(at: Punctuation.path(.hant))?.arrayValue ?? [], #"[{"key": ",", "half": "x"}, {"key": ".", "half": "y"}]"#)
        same(v.items, #"[{"key": ",", "half": "x"}]"#)
    }

    TestKit.test("punct table: copy from another language, and Traditional's presets") {
        let w = await PunctWindow(#"{"punctuation": {"keys": [{"key": ",", "half": "x"}], "zh_hant": {"keys": []}}}"#)
        TestKit.expectEqual(w.table.hantPreset(of: w.model.document), "corner")
        await w.table.open(.hant, copySources: [.hans, .english, .hant])
        await w.table.copy(from: .hans)
        TestKit.expectEqual(w.table.value(code(","), fullWidth: false), "x")
        TestKit.expectEqual(w.table.value(code("["), fullWidth: false), "【", "Simplified's bracket")
        TestKit.expectEqual(w.table.notice, .filled("punct.copied", [.key("input.lang_zh_hans")]))
        w.table.cancelPressed(byKey: false)
        TestKit.expectEqual(w.text.contains("【"), false, "a copy is only a draft")

        await w.table.choosePreset("curly")
        TestKit.expectEqual(w.table.presetFailure, nil)
        TestKit.expectEqual(w.table.hantPreset(of: w.model.document), "curly")
        let file = repositoryPunctTable()
        let hant = PunctList.read((try? JSONValue.parse(w.text))?.value(at: Punctuation.path(.hant))?.arrayValue ?? [])
        TestKit.expectEqual(file.defaults(for: .hant).applying(hant).entry(code("\""), fullWidth: false),
                            file.entry(code("\""), fullWidth: false), "curly quotes as Simplified's")
        await w.table.choosePreset("corner")
        TestKit.expectEqual(w.table.hantPreset(of: w.model.document), "corner")
        same((try? JSONValue.parse(w.text))?.value(at: Punctuation.path(.hant))?.arrayValue ?? [], "[]")
        // A key of the six changed by hand: neither is lit.
        await w.table.open(.hant)
        await w.enter("[", "〔")
        await w.table.okPressed(byKey: false)
        TestKit.expectEqual(w.table.hantPreset(of: w.model.document), "custom")
    }

    TestKit.test("punct: the language defaults, copy and presets (punctuation_table.cc)") {
        let file = repositoryPunctTable()
        let hans = file.defaults(for: .hans), hant = file.defaults(for: .hant), english = file.defaults(for: .english)
        TestKit.expectEqual(hans, file)
        TestKit.expectEqual(hant.entry(code("\""), fullWidth: true), .pair("「", "」"))
        TestKit.expectEqual(hant.entry(code(","), fullWidth: false), file.entry(code(","), fullWidth: false))
        TestKit.expectEqual(english.entry(code("@"), fullWidth: false), .commit("@"))
        TestKit.expectEqual(english.entry(code("@"), fullWidth: true), .commit("＠"))
        TestKit.expectEqual(english.joinCode, file.joinCode, "English keeps the file's In pinyin keys")
        // Copying a table onto its own defaults is no setting; onto another's, every cell that differs.
        TestKit.expectEqual(Punctuation.copyKeys(from: hant, toDefaults: hant).count, 0)
        let fromHans = Punctuation.copyKeys(from: hans, toDefaults: hant)
        TestKit.expectEqual(Set(fromHans.keys), Set(Punctuation.hantPresetKeys))
        let back = hant.applying(fromHans)
        for key in Punctuation.customKeys {
            TestKit.expectEqual(back.entry(key, fullWidth: false), hans.entry(key, fullWidth: false), "half \(key)")
            TestKit.expectEqual(back.entry(key, fullWidth: true), hans.entry(key, fullWidth: true), "full \(key)")
        }
        let copied = english.applying(Punctuation.copyKeys(from: hant, toDefaults: english))
        for key in Punctuation.customKeys {
            TestKit.expectEqual(copied.entry(key, fullWidth: false), hant.entry(key, fullWidth: false), "half \(key)")
            TestKit.expectEqual(copied.entry(key, fullWidth: true), hant.entry(key, fullWidth: true), "full \(key)")
        }
        // The presets and their detection.
        TestKit.expectEqual(Punctuation.hantPreset(of: [:], file: file), "corner")
        TestKit.expectEqual(Punctuation.applyingHantPreset("corner", to: fromHans, file: file), [:])
        TestKit.expectEqual(Punctuation.applyingHantPreset("curly", to: [:], file: file), fromHans)
        TestKit.expectEqual(Punctuation.applyingHantPreset("square", to: [:], file: file), nil)
        TestKit.expectEqual(Punctuation.hantPreset(of: fromHans, file: file), "curly")
        var mixed = fromHans
        mixed[code("[")] = nil
        TestKit.expectEqual(Punctuation.hantPreset(of: mixed, file: file), "custom")
        // A key outside the six keeps its value through a preset.
        let other: PunctSettings = [code(","): PunctSetting(half: .commit("x"))]
        TestKit.expectEqual(Punctuation.applyingHantPreset("curly", to: other, file: file)?[code(",")], PunctSetting(half: .commit("x")))
    }

    TestKit.test("punct table: the app's context carries the table of data/ (UserFiles)") {
        let model = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        let folder = makeTemporaryDirectory("punct-files")
        let defaults = URL(fileURLWithPath: TestKit.stagedStringsDirectory + "/punctuation.json")
        let files = UserFiles(requester: FakeBackend(), staging: StagingArea(root: folder), folders: InMemoryFolderMemory(),
                              model: model, phraseFolder: FixedPhraseFolder(folder: folder), punctuationDefaults: defaults)
        await model.load()
        await files.punctuation.open()
        TestKit.expectEqual(files.punctuation.openFailure, nil)
        TestKit.expectEqual(files.punctuation.table?.defaults, repositoryPunctTable())
    }
}
