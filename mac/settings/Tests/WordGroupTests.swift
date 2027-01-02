// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Alternatives and places of words, mixed files and replacing a list (Windows 1.9.6): Followers.swift,
// ListTools.swift, the word lists' dialogs over FakeBackend, and how App/FollowerViews.swift is wired. The
// same requests through the input method's own code: Tests/InteropTests.swift.

import Foundation

@MainActor
func registerWordGroupTests() {
    func listed(_ setup: FilesTest.Setup, _ info: WordListInfo, _ groups: [WordGroup]) async {
        await setup.fake.setWordLists([info])
        await setup.fake.setGroups(groups, in: info.id)
        await setup.lists.load()
    }

    TestKit.test("groups: the box gives each text once, as typed; the limits; the sample of the window") {
        TestKit.expectEqual(WordGroup.items(of: " a \r\nb\n\nb\n   \nword\nB", word: "word"), [" a ", "b", "B"])
        var group = WordGroup(word: "开心", items: ["开心😄", "😄"], position: 3)
        TestKit.expectEqual(group.problem, nil)
        TestKit.expectEqual(group.sample(pageSize: 5), [[nil, nil, "开心", "开心😄", "😄"]])
        group.position = 0
        TestKit.expectEqual(group.sample(pageSize: 2), [["开心", "开心😄"], ["😄"]], "a second row, no more")
        group.items = ["a\tb"]
        TestKit.expectEqual(group.problem, "wlgroup.bad_field")
        group.items = [String(repeating: "长", count: 85)]
        TestKit.expectEqual(group.problem, nil, "255 bytes")
        group.items = [String(repeating: "长", count: 85) + "x"]
        TestKit.expectEqual(group.problem, "wlgroup.bad_field", "256 bytes")
        group.items = (0..<200).map { String($0) + String(repeating: "长", count: 60) }
        TestKit.expectEqual(group.problem, "wlgroup.too_large")
        TestKit.expectEqual(WordGroup.positions(0, pageSize: 5), [0, 1, 2, 3, 4, 5])
        TestKit.expectEqual(WordGroup.positions(8, pageSize: 5, required: true), Array(1...8), "the place it has stays in the list")
    }

    TestKit.test("groups: a list with alternatives opens on them; pages, search, a place saved, an old state refused") {
        let s = await FilesTest.setup()
        let many = WordGroup(word: "多", items: (0..<150).map { "值\($0)" }, position: 2)
        await listed(s, WordListInfo(id: "list-1", name: "表情", language: "zh", added: 2),
                     [WordGroup(word: "开心", items: ["开心😄"]), many, WordGroup(word: "哭", position: 4)])
        TestKit.expectEqual(WordListsController.formatKey(s.lists.lists[0]), "wlgroup.mixed")
        s.lists.openList("list-1")
        guard case let .groups(groups)? = s.lists.myWordsDialog else { return TestKit.fail("not the groups") }
        await groups.reload()
        TestKit.expectEqual(groups.groups.map(\.word), ["开心", "多"], "60 rows a page")
        TestKit.expect(groups.groups[1].partial && groups.canGoForward && !groups.canGoBack)
        await groups.nextPage()
        TestKit.expectEqual(groups.groups.map(\.word), ["多"], "the rest of it")
        TestKit.expect(groups.canGoBack)
        // Edited, it is read whole.
        await s.lists.openGroup()
        guard case let .group(edit, back)? = s.lists.myWordsDialog else { return TestKit.fail("no group open") }
        TestKit.expectEqual(edit.group.items, many.items)
        TestKit.expect(back === groups && edit.readOnly && !edit.canRemove, "an imported list keeps its alternatives")
        TestKit.expectEqual(edit.note, .key("wlgroup.imported"))
        edit.box = "changed"
        edit.position = 5
        await edit.save()
        TestKit.expect(edit.finished && edit.prompt == nil)
        let kept = await s.fake.fakeGroups("list-1")
        TestKit.expectEqual(kept[1].items, many.items)
        TestKit.expectEqual(kept[1].position, 5)
        let sent = await s.fake.requests.last?.value
        TestKit.expectEqual(sent?.value(at: ["operation"]), .string("source_set_followers"))
        TestKit.expectEqual(sent?.value(at: ["position_only"]), .bool(true))
        TestKit.expectEqual(sent?.value(at: ["values"]), .array([]))
        // Closed: back to the groups; the lists changed meanwhile, so an old one is refused.
        await s.lists.closeMyWordsDialog()
        guard case let .groups(again)? = s.lists.myWordsDialog, again === groups else { return TestKit.fail("not back") }
        groups.setQuery("哭")
        await groups.reload()
        TestKit.expectEqual(groups.groups.map(\.word), ["哭"])
        await s.lists.openGroup()
        guard case let .group(old, _)? = s.lists.myWordsDialog else { return TestKit.fail("no group open") }
        TestKit.expectEqual(old.positions.first, 1, "a group that is only a place needs one")
        await s.fake.scriptAnswer(.wordList, SocketTest.json(#"{"operation":"set_followers","succeeded":false,"error_code":\#(ESTALE)}"#))
        await old.save()
        TestKit.expect(!old.finished)
        TestKit.expectEqual(old.prompt, .failed(.key("wordlists.stale")))
        await s.lists.closeMyWordsDialog()
        await s.lists.closeMyWordsDialog()
        TestKit.expect(s.lists.myWordsDialog == nil)
    }

    TestKit.test("groups: My words: alternatives with and without the word, changed and removed after a question") {
        let s = await FilesTest.setup()
        await s.lists.load()
        s.lists.openAddWords()
        guard case let .add(add)? = s.lists.myWordsDialog else { return TestKit.fail("no Add words") }
        add.setText("开心")
        await add.preview()
        add.items = "开心😄\n😄"
        add.position = 2
        TestKit.expect(add.isGrouped && add.asksForWord && add.canAdd, "\(String(describing: add.groupNote))")
        add.setText("开心\n难过")
        TestKit.expect(!add.canAdd, "alternatives are of one word")
        await add.preview()
        TestKit.expectEqual(add.groupNote, "wlgroup.single")
        add.setText("开心")
        await add.preview()
        await add.add()
        TestKit.expect(add.added, "\(String(describing: add.prompt))")
        await s.lists.closeMyWordsDialog()
        TestKit.expectEqual(await s.fake.fakeGroups("my-zh"), [WordGroup(word: "开心", items: ["开心😄", "😄"], position: 2, count: 2)])
        TestKit.expectEqual(s.lists.myWords.reduce(0) { $0 + $1.groups }, 1)
        // Edit… opens on them now.
        s.lists.openEditWords()
        guard case let .groups(groups)? = s.lists.myWordsDialog else { return TestKit.fail("not the groups") }
        await groups.reload()
        await s.lists.openGroup()
        guard case let .group(edit, _)? = s.lists.myWordsDialog else { return TestKit.fail("no group open") }
        TestKit.expect(!edit.readOnly && edit.canRemove && edit.canSave)
        edit.box = ""
        edit.position = 0
        TestKit.expect(!edit.canSave, "nothing left: Remove is for that")
        edit.askRemove()
        guard case .confirmRemove? = edit.prompt else { return TestKit.fail("not asked") }
        TestKit.expectEqual(await s.fake.fakeGroups("my-zh").count, 1, "asking removes nothing")
        await edit.remove()
        TestKit.expect(edit.finished && edit.prompt == nil)
        TestKit.expectEqual(await s.fake.fakeGroups("my-zh"), [])
        await s.lists.closeMyWordsDialog()
        // The other tab, and "Add alternatives…" of a word.
        s.lists.showGroups(false)
        guard case let .edit(words)? = s.lists.myWordsDialog else { return TestKit.fail("not the words") }
        await words.load(from: 0)
        guard let row = words.words.firstIndex(where: { $0.language == "zh" }) else { return TestKit.fail("no word: \(words.words)") }
        words.select([row])
        s.lists.openAddAlternatives(from: words)
        guard case let .add(more)? = s.lists.myWordsDialog else { return TestKit.fail("not Add words") }
        TestKit.expectEqual(more.text, words.words[row].text)
        await more.preview()
        more.items = "x"
        TestKit.expect(more.keepsGroupOnly && more.canAdd, "the word is there already")
    }

    TestKit.test("mixed files: the lines are asked about, counted and paged; the question waits for the dialog") {
        let s = await FilesTest.setup()
        await s.lists.load()
        let folder = makeTemporaryDirectory("mixed")
        let file = folder.appendingPathComponent("混合.txt")
        // 2 plain, 1 alternative, 100 of both kinds, 1 place.
        writeFile("你好\n世界\n开心\t😄\n" + (0..<100).map { "?词\($0)\t值\($0)\n" }.joined() + "哭\t哭\n", to: file)
        await s.lists.beginImport(from: file)
        TestKit.expectEqual(FilesTest.staged(s.staging), [], "the input method has the file")
        guard case let .mixed(mixed)? = s.lists.myWordsDialog else { return TestKit.fail("no dialog: \(String(describing: s.lists.prompt))") }
        TestKit.expect(s.lists.prompt == nil && mixed.hasPages && mixed.canContinue)
        TestKit.expectEqual(mixed.summary, .filled("mixedimport.result", [.literal("101"), .literal("100")]), "words, but the place is skipped")
        mixed.otherwise = .skip
        TestKit.expectEqual(mixed.taken, 0)
        TestKit.expect(mixed.canContinue, "the plain lines come in all the same")
        mixed.choose(.follower, line: 4)
        mixed.choose(.word, line: 5)
        TestKit.expectEqual(mixed.taken, 2)
        mixed.choose(nil, line: 5)
        await mixed.nextPage()
        TestKit.expectEqual(mixed.rows.count, 21)
        guard let place = mixed.rows.last, place.word == "哭" else { return TestKit.fail("no place line") }
        mixed.place(place, at: 3)
        TestKit.expectEqual(mixed.taken, 2)
        await mixed.previousPage()
        TestKit.expectEqual(mixed.rows.first?.line, 4)
        TestKit.expectEqual(mixed.choices, [4: .follower], "kept over the pages")
        await mixed.preview()
        TestKit.expect(mixed.finished, "\(String(describing: mixed.failure))")
        await s.lists.closeMyWordsDialog()
        TestKit.expect(s.lists.myWordsDialog == nil && s.lists.prompt == nil, "not yet: the sheet is still there")
        s.lists.dialogIsGone()
        guard case .confirmImport? = s.lists.prompt else { return TestKit.fail("no question") }
        s.lists.onlyGroups = true
        await s.lists.confirmImport()
        TestKit.expectEqual(s.lists.prompt, nil)
        TestKit.expectEqual(s.lists.fileLists.map(\.groups), [3])
        TestKit.expect(!s.lists.onlyGroups, "the new list is seen")
        // Closed instead: forgotten, nothing asked.
        await s.lists.beginImport(from: file)
        await s.lists.closeMyWordsDialog()
        s.lists.dialogIsGone()
        TestKit.expect(s.lists.prompt == nil && s.lists.pending == nil)
        for _ in 0..<200 {
            if await s.fake.mixedStore == nil { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        TestKit.expect(await s.fake.mixedStore == nil, "cancelled")
    }

    TestKit.test("mixed files: replacing a list keeps its places and its switch; two places of a word are refused") {
        let s = await FilesTest.setup()
        await listed(s, WordListInfo(id: "list-1", name: "旧表", language: "zh", enabled: false, added: 5), [WordGroup(word: "哭", items: ["😭"], position: 4)])
        let file = makeTemporaryDirectory("replace").appendingPathComponent("新表.txt")
        writeFile("你好\n哭\t哭\n哭\t哭\n", to: file)
        await s.lists.beginImport(from: file, replacing: "list-1")
        guard case let .mixed(mixed)? = s.lists.myWordsDialog else { return TestKit.fail("no dialog: \(String(describing: s.lists.prompt))") }
        TestKit.expectEqual(mixed.replacing?.name, "旧表")
        TestKit.expectEqual(mixed.rows.map { mixed.position(of: $0) }, [4, 4], "inherited")
        mixed.place(mixed.rows[0], at: 2)
        mixed.place(mixed.rows[1], at: 3)
        TestKit.expectEqual(mixed.conflict, "哭")
        TestKit.expect(!mixed.canContinue)
        mixed.place(mixed.rows[1], at: 2)
        TestKit.expect(mixed.conflict == nil && mixed.canContinue)
        await mixed.preview()
        await s.lists.closeMyWordsDialog()
        s.lists.dialogIsGone()
        guard case let .confirmReplace(question)? = s.lists.prompt else { return TestKit.fail("no question") }
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let text = question.resolve(UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory)))
            TestKit.expect(text.contains("旧表") && !text.contains("{"), "\(language): \(text)")
        }
        await s.lists.confirmImport()
        TestKit.expectEqual(s.lists.fileLists.map(\.id), ["list-1"])
        TestKit.expectEqual(s.lists.fileLists.map(\.enabled), [false])
        TestKit.expectEqual(await s.fake.fakeGroups("list-1").map(\.position), [2])
    }

    TestKit.test("mixed files: what the input method refuses is said, and a file it forgot must be opened again") {
        let s = await FilesTest.setup()
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(ListToolsRefusal(key: "wordlists.mixed_empty")), .key("wordlists.mixed_empty"))
        let gone = await SocketTest.error { try await s.fake.mixedRows(token: "nobody", offset: 0) }
        TestKit.expectEqual(gone as? ListToolsRefusal, ListToolsRefusal(key: "wordlists.stale"))
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(WordListRefusal(code: Int(ESTALE))), .key("wordlists.stale"))
        TestKit.expectEqual(UserFileMessages.wordListImportFailure(WordListRefusal(code: WordListOps.errorFollowerLimit)), .key("wordlists.mixed_limit"))
        for name in ["a.txt", "a.TSV", "a.csv"] { TestKit.expect(ListToolsOps.mayBeMixed(name), name) }
        TestKit.expectEqual(ListToolsOps.shownName("词表.txt"), "词表.txt")
        for (long, ending) in [(String(repeating: "\u{d55c}", count: 100) + ".txt", ".txt"), (String(repeating: "👨‍👩‍👧", count: 20) + ".csv", ".csv")] {
            let shown = ListToolsOps.shownName(long)
            TestKit.expect(shown.utf8.count <= 255 && shown.utf8.count > 225 && shown.hasSuffix("…" + ending), shown)
        }
        for name in ["a.scel", "a.dict.yaml", "txt"] { TestKit.expect(!ListToolsOps.mayBeMixed(name), name) }
    }

    TestKit.test("views: the dialogs of alternatives are wired to their own thing") {
        let text = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/FollowerViews.swift")
        let squeezed = text.filter { !$0.isWhitespace }
        for part in ["lists.showGroups(new)", "awaitlists.openGroup()", "awaitgroups.previousPage()", "awaitgroups.nextPage()",
                     ".task{awaitgroups.reload()}", "groups.setQuery(new)", "edit.askRemove()", "awaitedit.save()", "awaitmixed.preview()",
                     "awaitmixed.previousPage()", "awaitmixed.nextPage()", "mixed.choose(new,line:row.line)", "mixed.place(row,at:new)",
                     ".disabled(!edit.canSave)", ".disabled(!mixed.canContinue)", ".disabled(!groups.canEdit)"] {
            TestKit.expect(squeezed.contains(part), part)
        }
        let alerts = scanAlerts(text)
        TestKit.expectEqual(alerts.map(\.shownFor), ["failed", "confirmRemove", "failed"])
        TestKit.expectEqual(alerts.map { $0.buttons.map(\.title) }, [["button.ok"], ["wordlists.remove", "words.cancel"], ["button.ok"]])
        TestKit.expect(alerts[1].buttons[0].action.contains("answer { await edit.remove() }"))
        for (alert, owner) in zip([alerts[0], alerts[2]], ["groups", "edit"]) {
            TestKit.expect(alert.buttons[0].action.contains("\(owner).prompt = nil"), alert.buttons[0].action)
        }
        let dialogs = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/MyWordsViews.swift")
        TestKit.expect(dialogs.contains("onDismiss: { lists.dialogIsGone() }"), "the question comes after the sheet")
    }
}
