// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// My words (Core/MyWords.swift, MyWordsLogic.swift) on the FakeBackend: the limits and the request
// JSON, the preview and Add of the Add words dialog, the pages, search, readings and removal of the
// Edit dialog. The JSON against the C++ codec is Tests/MyWordsInteropTests.swift, the views
// Tests/MyWordsViewTests.swift and Tests/alerts/.

import Foundation

@MainActor
enum MyWordsTest {
    static func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    static func requests(_ fake: FakeBackend) async -> [JSONValue] { await fake.requests.map(\.value) }

    static func operations(_ fake: FakeBackend) async -> [String] {
        await fake.requests.map { $0.value.value(at: ["operation"])?.stringValue ?? "?" }
    }

    static func count(_ fake: FakeBackend) async -> Int { await fake.requests.count }

    /// Waits for `count` requests to have reached the fake.
    static func reached(_ fake: FakeBackend, _ count: Int) async -> Bool {
        for _ in 0..<2000 {
            if await fake.requests.count >= count { return true }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    static func add() -> (FakeBackend, ManualScheduler, AddWordsController) {
        let fake = FakeBackend()
        let clock = ManualScheduler()
        return (fake, clock, AddWordsController(requester: fake, scheduler: clock))
    }

    static func edit(_ words: [MyWord]) async -> (FakeBackend, ManualScheduler, EditWordsController) {
        let fake = FakeBackend()
        await fake.setMyWords(words)
        let clock = ManualScheduler()
        let edit = EditWordsController(requester: fake, scheduler: clock)
        await edit.load(from: 0)
        return (fake, clock, edit)
    }

    /// `count` English words, w000 the oldest.
    static func english(_ count: Int) -> [MyWord] {
        (0..<count).map { MyWord(language: "en", text: String(format: "w%03d", $0)) }
    }

    static let ali = MyWord(language: "zh", text: "阿里", syllables: "a li", wubi: "bsjf", guessed: true)
    static let bank = MyWord(language: "zh", text: "行长", syllables: "hang zhang")

    static func answer(_ operation: String, ok: Bool = true, code: Int = 0, _ extra: String = "") -> JSONValue {
        SocketTest.json("{\"operation\":\"\(operation)\",\"succeeded\":\(ok),\"error_code\":\(code)\(extra.isEmpty ? "" : "," + extra)}")
    }
}

/// Gives the answers of the fake only when told to, each by the number of its request, so that a
/// later one can be answered first.
private final class GatedRequester: ControlRequester, @unchecked Sendable {
    let fake: FakeBackend
    private let lock = NSLock()
    private var count = 0
    private var opened: Set<Int> = []

    init(_ fake: FakeBackend) { self.fake = fake }

    var arrived: Int { lock.withLock { count } }
    func answer(_ number: Int) { lock.withLock { _ = opened.insert(number) } }

    func requestJSON(_ kind: ControlRequestKind, _ value: JSONValue, timeout: TimeInterval?) async throws -> JSONValue {
        let number = lock.withLock { () -> Int in
            count += 1
            return count
        }
        let result = try await fake.requestJSON(kind, value, timeout: timeout)
        while !lock.withLock({ opened.contains(number) }) { try await Task.sleep(nanoseconds: 1_000_000) }
        return result
    }
}

@MainActor
func registerMyWordsTests() {
    TestKit.test("mywords: the limits, codes and delays are the C++ ones") {
        let root = TestKit.repositoryRoot + "/"
        func source(_ path: String) -> String { readText(root + path) }
        let engine = source("engine/include/cxxime/word_list.h")
        let control = source("ipc/include/cxxime/word_list_control.h")
        let codec = source("ipc/src/word_list_control.cc")
        let dialog = source("settings/editor_my_words.cc")
        @MainActor func has(_ text: String, _ pattern: String) { TestKit.expect(firstMatch(pattern, in: text) != nil, pattern) }
        has(engine, #"kMaxMyWordLines = \#(MyWordOps.maxLines);"#)
        has(engine, #"kMaxMyWordTextBytes = \#(MyWordOps.maxTextBytes / 1024) \* 1024;"#)
        has(codec, #"kMaxWordBytes = \#(MyWordOps.maxWordBytes);"#)
        has(codec, #"word\.wubi\.size\(\) <= \#(MyWordOps.maxWubiBytes) "#)
        has(control, #"kMaxMyWordsPage = \#(MyWordOps.maxPage);"#)
        has(dialog, #"kEditPageSize = \#(MyWordOps.pageSize);"#)
        has(dialog, #"kPreviewDelayMs = \#(Int(AddWordsController.previewDelay * 1000));"#)
        has(dialog, #"kSearchDelayMs = \#(Int(EditWordsController.searchDelay * 1000));"#)
        for (name, code) in [("TooManyLines", MyWordOps.errorTooManyLines), ("Reading", MyWordOps.errorReading),
                             ("ReadingKnown", MyWordOps.errorReadingKnown)] {
            has(control, "kWordListError\(name) = 0x\(String(code, radix: 16, uppercase: true));")
        }
        for id in WordListOps.myWordsIDs { has(engine, "WordListId\\[\\] = \"\(id)\";") }
    }

    TestKit.test("mywords: the box is sent with LF line ends and its word lines are counted") {
        TestKit.expectEqual(MyWordOps.boxText("a\r\nb\rc\nd\u{2028}e\u{2029}f\u{85}g\r\r\nh"), "a\nb\nc\nd\ne\nf\ng\n\nh")
        TestKit.expectEqual(MyWordOps.boxText("hang'zhang “x”"), "hang'zhang “x”", "nothing else is changed")
        TestKit.expectEqual(MyWordOps.wordLineCount(""), 0)
        TestKit.expectEqual(MyWordOps.wordLineCount("\n \n\t\n\u{3000}\u{3000}\n# 注释\n  # x\n\u{3000}#y"), 0)
        TestKit.expectEqual(MyWordOps.wordLineCount("行长\n\nmachine learning\n  阿里 a li\n#no\n\u{3000}词"), 4)
        // A mark combined with the '#' or the space does not hide the byte.
        TestKit.expectEqual(MyWordOps.wordLineCount("#\u{301}\n \u{301}"), 1)
    }

    TestKit.test("mywords: each request is the JSON of word_list_control.cc") {
        let fake = FakeBackend()
        await fake.setMyWords([MyWordsTest.ali])
        _ = try? await fake.previewWords("行长\nmachine learning")
        _ = try? await fake.addWords("词语")
        _ = try? await fake.addWords("词语", more: true)
        _ = try? await fake.queryWords("ali", offset: 100, limit: 100)
        try? await fake.setReading(MyWordsTest.ali, pinyin: "e li")
        try? await fake.removeWords([MyWord(language: "en", text: "x"), MyWordsTest.bank])
        let expected = [
            #"{"operation":"preview_words","text":"行长\nmachine learning"}"#,
            #"{"operation":"add_words","text":"词语"}"#,
            #"{"operation":"add_words","text":"词语","more":true}"#,
            #"{"operation":"query_words","query":"ali","offset":100,"limit":100}"#,
            #"{"operation":"set_reading","word":{"language":"zh","text":"阿里","syllables":"a li","wubi":"bsjf","guessed":true},"pinyin":"e li"}"#,
            #"{"operation":"remove_words","words":[{"language":"en","text":"x"},{"language":"zh","text":"行长","syllables":"hang zhang"}]}"#,
        ].map(SocketTest.json)
        TestKit.expectEqual(await MyWordsTest.requests(fake), expected)
    }

    TestKit.test("mywords: a request the input method would drop the connection on is not sent") {
        let fake = FakeBackend()
        let long = String(repeating: "a", count: 257)
        let calls: [(String, @Sendable () async throws -> Void)] = [
            ("empty box", { _ = try await fake.previewWords("") }),
            ("box over 32 KiB", { _ = try await fake.addWords(String(repeating: "a", count: 32 * 1024 + 1)) }),
            ("long search", { _ = try await fake.queryWords(long, offset: 0, limit: 1) }),
            ("limit 0", { _ = try await fake.queryWords("", offset: 0, limit: 0) }),
            ("limit 201", { _ = try await fake.queryWords("", offset: 0, limit: 201) }),
            ("reading of an English word", { try await fake.setReading(MyWord(language: "en", text: "x"), pinyin: "x") }),
            ("empty reading", { try await fake.setReading(MyWordsTest.ali, pinyin: "") }),
            ("long reading", { try await fake.setReading(MyWordsTest.ali, pinyin: long) }),
            ("no words", { try await fake.removeWords([]) }),
            ("201 words", { try await fake.removeWords(MyWordsTest.english(201)) }),
            ("a long word", { try await fake.removeWords([MyWord(language: "en", text: long)]) }),
            ("a word of no language", { try await fake.removeWords([MyWord(language: "", text: "x")]) }),
            ("a long code", { try await fake.removeWords([MyWord(language: "zh", text: "字", wubi: String(repeating: "a", count: 17))]) }),
        ]
        for (name, call) in calls {
            let error = await SocketTest.error { try await call() }
            TestKit.expectEqual(error as? SettingsError, .errno(EINVAL), name)
        }
        TestKit.expectEqual(await MyWordsTest.count(fake), 0)
    }

    TestKit.test("mywords: an answer is read as the C++ decoder reads it, and a wrong type is refused") {
        let fake = FakeBackend()
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("preview_words", #""lines":[{"text":"a"}]"#))
        TestKit.expectEqual(try? await fake.previewWords("a"), [MyWordLine(text: "a")])
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("preview_words"))
        TestKit.expectEqual(try? await fake.previewWords("a"), [], "no lines member")
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("query_words"))
        TestKit.expectEqual(try? await fake.queryWords("", offset: 0, limit: 1), MyWordsPage(words: [], total: 0))
        for bad in [#""lines":1"#, #""lines":[1]"#, #""lines":[{"line":"1"}]"#, #""lines":[{"line":-1}]"#,
                    #""lines":[{"text":1}]"#, #""lines":[{"guessed":1}]"#, #""lines":[{"pinyin_known":"true"}]"#] {
            await fake.scriptAnswer(.wordList, MyWordsTest.answer("preview_words", bad))
            let error = await SocketTest.error { _ = try await fake.previewWords("a") } as? SettingsError
            TestKit.expect(error.map { if case .malformedReply = $0 { return true } else { return false } } == true, bad)
        }
        for bad in [#""total":"2""#, #""total":-1"#, #""my_words":{}"#, #""my_words":[{"wubi":false}]"#] {
            await fake.scriptAnswer(.wordList, MyWordsTest.answer("query_words", bad))
            TestKit.expect(await SocketTest.error { _ = try await fake.queryWords("", offset: 0, limit: 1) } != nil, bad)
        }
        // A refusal carries the code and the problem of a reading.
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("set_reading", ok: false, code: MyWordOps.errorReading,
                                                             #""problem":"syllable_count""#))
        let refusal = await SocketTest.error { try await fake.setReading(MyWordsTest.ali, pinyin: "a") } as? WordListRefusal
        TestKit.expectEqual(refusal?.code, MyWordOps.errorReading)
        TestKit.expectEqual(refusal?.problem, "syllable_count")
        // An answer to another operation is not taken.
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("list"))
        TestKit.expect(await SocketTest.error { try await fake.removeWords([MyWordsTest.ali]) } != nil)
    }

    TestKit.test("mywords: the rows say reading, code and status in both languages") {
        let zh = MyWordsTest.strings("zh-CN"), en = MyWordsTest.strings("en-US")
        func preview(_ line: MyWordLine) -> String { MyWordsText.previewRow(line).resolve(zh) }
        var line = MyWordLine(line: 3, text: "行长", language: "zh", status: "added", syllables: "hang zhang", wubi: "tvta")
        TestKit.expectEqual(preview(line), "3. 行长    hang zhang · 五笔 tvta    新增")
        line.guessed = true
        line.pinyinKnown = true
        TestKit.expectEqual(preview(line), "3. 行长    hang zhang（推算） · 五笔 tvta    新增五笔（拼音系统词库已有）")
        line.pinyinKnown = false
        line.wubiKnown = true
        line.wubi = ""
        line.syllables = ""
        TestKit.expectEqual(preview(line), "3. 行长    五笔打不出    新增拼音（五笔系统词库已有）")
        for (status, word) in [("existing", "系统词库已有"), ("in_list", "我的词表已有"), ("repeated", "和前面的行重复")] {
            line.status = status
            TestKit.expectEqual(preview(line), "3. 行长    五笔打不出    \(word)")
        }
        TestKit.expectEqual(preview(MyWordLine(line: 1, text: "B站", language: "zh", status: "invalid", problem: "mixed")),
                            "1. B站    无法使用：中英混合的词请用快捷短语")
        TestKit.expectEqual(MyWordsText.previewRow(MyWordLine(line: 2, text: "machine learning", language: "en", status: "added",
                                                              code: "machinelearning")).resolve(en),
                            "2. machine learning    typed machinelearning    new")
        // Every problem has its own text; one this build does not know is "not a word".
        let problems = ["not_pinyin", "syllable_count", "no_reading", "extra_text", "mixed", "not_text", "too_long"]
        TestKit.expectEqual(problems.map { MyWordsText.problem($0).key }, problems.map { "words.problem_\($0)" })
        TestKit.expectEqual(MyWordsText.problem("newer").key, "words.problem_not_text")
        TestKit.expectEqual(MyWordsText.wordRow(MyWordsTest.ali).resolve(zh), "阿里    a li（推算） · 五笔 bsjf")
        TestKit.expectEqual(MyWordsText.wordRow(MyWord(language: "zh", text: "词", wubi: "ngnk")).resolve(zh),
                            "词    五笔 ngnk · 拼音系统词库已有")
        TestKit.expectEqual(MyWordsText.wordRow(MyWord(language: "en", text: "x")).resolve(en), "x    English")
    }

    // MARK: Add words

    TestKit.test("mywords: the preview comes 0.4 s after the typing stops, once") {
        let (fake, clock, add) = MyWordsTest.add()
        add.setText("行")
        clock.advance(by: 0.3)
        add.setText("行长")
        clock.advance(by: 0.39)
        TestKit.expectEqual(clock.pendingCount, 1, "each change starts the pause again")
        TestKit.expectEqual(await MyWordsTest.count(fake), 0)
        clock.advance(by: 0.02)
        TestKit.expect(await eventually { add.previewIsCurrent })
        TestKit.expectEqual(await MyWordsTest.requests(fake), [SocketTest.json(#"{"operation":"preview_words","text":"行长"}"#)])
        TestKit.expectEqual(add.rows.count, 1)
        TestKit.expect(add.canAdd)
        add.setText("行长")  // the same text again: nothing to ask
        TestKit.expectEqual(clock.pendingCount, 0)
        add.setText("")
        clock.advance(by: 1)
        TestKit.expect(await eventually { add.previewIsCurrent })
        TestKit.expectEqual(add.summary, .key("words.preview_empty"))
        TestKit.expect(add.rows.isEmpty && !add.canAdd)
        TestKit.expectEqual(await MyWordsTest.count(fake), 1, "nothing is sent for an empty box")
        add.setText("x")
        add.close()
        TestKit.expectEqual(clock.pendingCount, 0, "a closed dialog asks nothing")
    }

    TestKit.test("mywords: the summary counts what is new, known and unusable") {
        let (fake, _, add) = MyWordsTest.add()
        await fake.setMyWords([MyWord(language: "en", text: "old")])
        add.setText("# 一行注释\r\n阿里 a li\r\nnew word\r\nold\r\nnew word\r\n行长 hang")
        await add.preview()
        TestKit.expectEqual(add.summary.resolve(MyWordsTest.strings("zh-CN")),
                            "将添加 2 个（中文 1，英文 1）· 已有或重复 2 个 · 无法使用 1 个")
        TestKit.expectEqual(add.rows.count, 5)
        TestKit.expectEqual(add.newCount, 2)
        TestKit.expectEqual(await fake.myWordsKept.count, 1, "a preview keeps nothing")
        TestKit.expectEqual(await MyWordsTest.requests(fake).first?.value(at: ["text"])?.stringValue,
                            "# 一行注释\n阿里 a li\nnew word\nold\nnew word\n行长 hang")
    }

    TestKit.test("mywords: more than 100 lines or 32 KiB is said, not sent") {
        let (fake, _, add) = MyWordsTest.add()
        add.setText((0..<101).map { "w\($0)" }.joined(separator: "\n"))
        await add.preview()
        let tooMany = LocalText.key("words.too_many_lines", named: ["max": .literal("100"), "count": .literal("101")])
        TestKit.expectEqual(add.summary, tooMany)
        TestKit.expect(add.rows.isEmpty && !add.canAdd)
        await add.add()
        TestKit.expectEqual(await MyWordsTest.count(fake), 0)
        add.setText("#" + String(repeating: "x", count: 32 * 1024) + "\nword")
        await add.preview()
        TestKit.expectEqual(add.summary.key, "words.too_many_lines")
        TestKit.expectEqual(await MyWordsTest.count(fake), 0)
        // 100 lines and a comment are taken.
        add.setText((0..<100).map { "w\($0)" }.joined(separator: "\n") + "\n# end")
        await add.preview()
        TestKit.expectEqual(add.newCount, 100)
        // The input method counts differently and refuses: the same message.
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("preview_words", ok: false, code: MyWordOps.errorTooManyLines))
        add.setText("a")
        await add.preview()
        TestKit.expectEqual(add.summary.key, "words.too_many_lines")
    }

    TestKit.test("mywords: an answer for the box as it was is dropped") {
        let (fake, clock, add) = MyWordsTest.add()
        add.setText("one")
        await fake.holdRequests()
        let first = Task { await add.preview() }
        TestKit.expect(await MyWordsTest.reached(fake, 1))
        add.setText("two\nthree")
        await fake.releaseRequests()
        await first.value
        TestKit.expect(add.rows.isEmpty && !add.canAdd && !add.previewIsCurrent, "\(add.rows)")
        clock.advance(by: 0.5)
        TestKit.expect(await eventually { add.previewIsCurrent })
        TestKit.expectEqual(add.newCount, 2)
    }

    TestKit.test("mywords: Add previews a changed box first, then adds it and is done") {
        let (fake, _, add) = MyWordsTest.add()
        add.setText("阿里\r\nmachine learning")
        await add.add()  // before the pause was over
        TestKit.expectEqual(await MyWordsTest.operations(fake), ["preview_words", "add_words"])
        TestKit.expectEqual(await MyWordsTest.requests(fake).last?.value(at: ["text"])?.stringValue, "阿里\nmachine learning")
        TestKit.expect(add.finished && add.added && add.prompt == nil && !add.canAdd)
        TestKit.expectEqual(await fake.myWordsKept.map(\.text), ["阿里", "machine learning"])
        await add.add()
        TestKit.expectEqual(await MyWordsTest.count(fake), 2, "not twice")
    }

    TestKit.test("mywords: lines left out are counted, and OK then closes") {
        let (fake, _, add) = MyWordsTest.add()
        await fake.setMyWords([MyWord(language: "en", text: "old")])
        add.setText("old\nfresh\nfresh")
        await add.preview()
        await add.add()
        TestKit.expectEqual(add.prompt, .addedPartly(.key("words.added_partial", named: ["added": .literal("1"), "skipped": .literal("2")])))
        TestKit.expect(!add.finished && !add.canAdd, "the dialog waits for OK, and nothing more is added")
        add.acknowledge()
        TestKit.expect(add.finished && add.prompt == nil)
    }

    TestKit.test("mywords: nothing new adds nothing") {
        let (fake, _, add) = MyWordsTest.add()
        await fake.setMyWords([MyWord(language: "en", text: "old")])
        add.setText("old")
        await add.preview()
        TestKit.expect(!add.canAdd)
        await add.add()
        TestKit.expectEqual(await MyWordsTest.operations(fake), ["preview_words"])
        TestKit.expect(!add.finished)
    }

    TestKit.test("mywords: a refused or failed Add says why and keeps what was typed") {
        let failures: [(JSONValue?, SettingsError?, LocalText)] = [
            (MyWordsTest.answer("add_words", ok: false, code: WordListOps.errorNothingNew), nil, .key("words.nothing_new")),
            (MyWordsTest.answer("add_words", ok: false, code: WordListOps.errorStorage), nil, .key("wordlists.error_storage")),
            (MyWordsTest.answer("add_words", ok: false, code: Int(EIO)), nil, .key("words.error_add")),
            (SocketTest.json(#"{"nonsense":true}"#), nil, .key("words.error_add")),
            (nil, .serverUnavailable, .failure(.serverUnavailable)),
        ]
        for (answer, error, expected) in failures {
            let (fake, _, add) = MyWordsTest.add()
            add.setText("新词")
            await add.preview()
            if let answer { await fake.scriptAnswer(.wordList, answer) }
            if let error { await fake.failNextRequests([error]) }
            await add.add()
            TestKit.expectEqual(add.prompt, .failed(expected))
            TestKit.expect(!add.added && !add.finished && add.text == "新词", "\(expected)")
            TestKit.expectEqual(await MyWordsTest.operations(fake), ["preview_words", "add_words", "preview_words"], "previewed again")
            add.acknowledge()
            TestKit.expect(!add.finished, "OK of a failure does not close")
        }
    }

    TestKit.test("mywords: a preview that fails says so and Add does nothing") {
        let (fake, _, add) = MyWordsTest.add()
        add.setText("新词")
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("preview_words", ok: false, code: Int(EIO)))
        await add.preview()
        TestKit.expectEqual(add.summary, .key("words.error_load"))
        await fake.failNextRequests([.timedOut])
        add.setText("新词2")
        await add.preview()
        TestKit.expectEqual(add.summary, .failure(.timedOut))
        TestKit.expect(!add.canAdd)
    }

    TestKit.test("mywords: two Adds at once send one") {
        let (fake, _, add) = MyWordsTest.add()
        add.setText("词语")
        await add.preview()
        await fake.holdRequests()
        let first = Task { await add.add() }
        TestKit.expect(await MyWordsTest.reached(fake, 2))
        TestKit.expect(add.adding && !add.canAdd)
        // Not awaited before the release: a second request would be held too, and wait for ever.
        var secondReturned = false
        let second = Task {
            await add.add()
            secondReturned = true
        }
        TestKit.expect(await eventually { secondReturned }, "the second Add waits for an answer of its own")
        await fake.releaseRequests()
        await first.value
        await second.value
        TestKit.expectEqual(await MyWordsTest.operations(fake), ["preview_words", "add_words"])
    }

    // MARK: Edit

    TestKit.test("mywords: Edit shows 100 words at a time, newest first, and the last page when its own is gone") {
        let (fake, _, edit) = await MyWordsTest.edit(MyWordsTest.english(250))
        let en = MyWordsTest.strings("en-US")
        TestKit.expectEqual(await MyWordsTest.requests(fake), [SocketTest.json(#"{"operation":"query_words","query":"","offset":0,"limit":100}"#)])
        TestKit.expectEqual(edit.words.count, 100)
        TestKit.expectEqual(edit.words.first?.text, "w249")
        TestKit.expectEqual(edit.pageText.resolve(en), "1–100 of 250")
        TestKit.expect(!edit.canGoBack && edit.canGoForward)
        await edit.previousPage()
        TestKit.expectEqual(await MyWordsTest.count(fake), 1, "no page before the first")
        await edit.nextPage()
        await edit.nextPage()
        TestKit.expectEqual(edit.pageText.resolve(en), "201–250 of 250")
        TestKit.expect(edit.canGoBack && !edit.canGoForward)
        await edit.nextPage()
        TestKit.expectEqual(edit.offset, 200)
        await edit.previousPage()
        TestKit.expectEqual(edit.pageText.resolve(en), "101–200 of 250")
        await edit.nextPage()
        // Every word of the last page removed: the page before it is shown.
        edit.select(Set(0..<50))
        edit.askRemove()
        guard case let .confirmRemove(chosen, question)? = edit.prompt else { return TestKit.fail("no question") }
        TestKit.expectEqual(question, .key("words.remove_confirm", named: ["count": .literal("50")]))
        await edit.remove(chosen)
        TestKit.expectEqual(edit.pageText.resolve(en), "101–200 of 200")
        TestKit.expect(edit.prompt == nil && edit.selection.isEmpty)
        TestKit.expectEqual(await fake.myWordsKept.count, 200)
        TestKit.expectEqual(await fake.myWordsKept.first?.text, "w050", "the 50 oldest were on the last page: they went")
    }

    TestKit.test("mywords: the search waits 0.3 s and starts at the first page") {
        let (fake, clock, edit) = await MyWordsTest.edit(MyWordsTest.english(250))
        await edit.nextPage()
        edit.setQuery("w1")
        clock.advance(by: 0.2)
        edit.setQuery("w24")
        clock.advance(by: 0.29)
        TestKit.expectEqual(await MyWordsTest.count(fake), 2)
        clock.advance(by: 0.02)
        TestKit.expect(await eventually { edit.total == 10 }, "\(edit.total)")
        TestKit.expectEqual(edit.offset, 0)
        TestKit.expectEqual(await MyWordsTest.requests(fake).last,
                            SocketTest.json(#"{"operation":"query_words","query":"w24","offset":0,"limit":100}"#))
        edit.setQuery("nothing")
        await edit.load(from: 0)
        TestKit.expectEqual(edit.pageText, .key("words.page_empty"))
        TestKit.expect(edit.words.isEmpty && !edit.canGoBack && !edit.canGoForward)
        // A search longer than any word finds nothing without asking.
        let asked = await MyWordsTest.count(fake)
        edit.setQuery(String(repeating: "w", count: 257))
        await edit.load(from: 0)
        TestKit.expectEqual(await MyWordsTest.count(fake), asked)
        TestKit.expectEqual(edit.total, 0)
        TestKit.expect(edit.prompt == nil)
    }

    TestKit.test("mywords: an old page answered after a newer one is dropped") {
        let fake = FakeBackend()
        await fake.setMyWords(MyWordsTest.english(250))
        let gate = GatedRequester(fake)
        let edit = EditWordsController(requester: gate, scheduler: ManualScheduler())
        edit.setQuery("w0")
        let old = Task { await edit.load(from: 0) }
        TestKit.expect(await eventually { gate.arrived == 1 })
        edit.setQuery("w00")
        let new = Task { await edit.load(from: 0) }
        TestKit.expect(await eventually { gate.arrived == 2 })
        gate.answer(2)
        await new.value
        TestKit.expectEqual(edit.total, 10, "w00x")
        gate.answer(1)
        await old.value
        TestKit.expectEqual(edit.total, 10, "the answer for w0 came last")
        TestKit.expectEqual(edit.words.first?.text, "w009")
    }

    TestKit.test("mywords: Next or Back while a search waits shows the first page of the search") {
        // "w" finds all 250: a page after the first exists in what is searched for too.
        for forward in [true, false] {
            let (fake, clock, edit) = await MyWordsTest.edit(MyWordsTest.english(250))
            await edit.nextPage()
            if !forward { await edit.nextPage() }
            edit.setQuery("w")
            if forward { await edit.nextPage() } else { await edit.previousPage() }
            TestKit.expectEqual(edit.offset, 0, forward ? "Next" : "Back")
            TestKit.expectEqual(await MyWordsTest.requests(fake).last,
                                SocketTest.json(#"{"operation":"query_words","query":"w","offset":0,"limit":100}"#))
            TestKit.expectEqual(clock.pendingCount, 0)
            await edit.nextPage()
            TestKit.expectEqual(edit.offset, 100, "the next one is of the search shown")
        }
    }

    TestKit.test("mywords: a change while a search waits shows the first page of the search") {
        let words = (0..<150).map { MyWord(language: "zh", text: String(Character(Unicode.Scalar(0x4E00 + $0)!)), syllables: "kai") }
        for change in ["reading", "refused reading", "remove", "failed remove"] {
            let (fake, clock, edit) = await MyWordsTest.edit(words)
            await edit.nextPage()
            TestKit.expectEqual(edit.offset, 100)
            edit.setQuery("k")
            edit.select([0])
            if change.hasSuffix("reading") {
                if change == "refused reading" {
                    await fake.scriptAnswer(.wordList, MyWordsTest.answer("set_reading", ok: false, code: Int(ENODATA)))
                }
                edit.reading = "kan"
                await edit.changeReading()
            } else {
                edit.askRemove()
                guard case let .confirmRemove(chosen, _)? = edit.prompt else { return TestKit.fail("no question") }
                if change == "failed remove" {
                    await fake.scriptAnswer(.wordList, MyWordsTest.answer("remove_words", ok: false, code: Int(EIO)))
                }
                await edit.remove(chosen)
            }
            TestKit.expectEqual(edit.offset, 0, change)
            TestKit.expectEqual(await MyWordsTest.requests(fake).last,
                                SocketTest.json(#"{"operation":"query_words","query":"k","offset":0,"limit":100}"#), change)
            TestKit.expectEqual(clock.pendingCount, 0, change)
        }
    }

    TestKit.test("mywords: a request too large for one message says that the words could not be read or added") {
        // Within the box's 32 KiB, but each quote is two bytes of JSON: more than a message holds.
        // Nothing is sent (there is no socket at this path).
        let socket = SocketBackend(socketPath: makeTemporaryDirectory("nosocket").appendingPathComponent("s").path,
                                   options: SocketTest.options())
        let add = AddWordsController(requester: socket, scheduler: ManualScheduler())
        add.setText(String(repeating: "\"", count: MyWordOps.maxTextBytes))
        let error = await SocketTest.error { _ = try await socket.previewWords(add.text) }
        TestKit.expectEqual(error as? SettingsError, .serverError(EOVERFLOW))
        await add.preview()
        TestKit.expectEqual(add.summary, .key("words.error_load"))
        TestKit.expect(!add.canAdd && add.prompt == nil)
        for fallback in ["words.error_add", "words.error_change"] {
            TestKit.expectEqual(MyWordsText.failure(SettingsError.serverError(EOVERFLOW), fallback: fallback), .key(fallback))
        }
    }

    TestKit.test("mywords: a page that cannot be read says so and keeps nothing selected") {
        let (fake, _, edit) = await MyWordsTest.edit(MyWordsTest.english(150))
        edit.select([0])
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("query_words", ok: false, code: Int(EIO)))
        await edit.nextPage()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.error_load")))
        TestKit.expect(edit.offset == 0 && edit.words.count == 100 && edit.selection.isEmpty)
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("query_words", ok: false, code: WordListOps.errorStorage))
        await edit.load(from: 0)
        TestKit.expectEqual(edit.prompt, .failed(.key("wordlists.error_storage")))
    }

    TestKit.test("mywords: the reading box is for one Chinese word, and keeps what is typed") {
        let (_, _, edit) = await MyWordsTest.edit([MyWord(language: "en", text: "x"), MyWordsTest.bank, MyWordsTest.ali])
        TestKit.expectEqual(edit.words.map(\.text), ["阿里", "行长", "x"], "newest first, Chinese before English")
        TestKit.expect(!edit.canSetReading && !edit.canRemove)
        edit.select([0])
        TestKit.expectEqual(edit.reading, "a li")
        TestKit.expect(edit.canSetReading && edit.canRemove)
        edit.reading = "e li"
        edit.select([0])  // the list says its selection again
        TestKit.expectEqual(edit.reading, "e li")
        for other: Set<Int> in [[2], [0, 1], [], [7]] {
            edit.select(other)
            TestKit.expect(!edit.canSetReading && edit.reading.isEmpty, "\(other)")
            TestKit.expectEqual(edit.canRemove, !edit.selection.isEmpty)
        }
        TestKit.expect(edit.selection.isEmpty, "a row that is not there is not selected")
    }

    TestKit.test("mywords: Change reading sends the selected word and shows the new reading") {
        let (fake, _, edit) = await MyWordsTest.edit([MyWordsTest.bank, MyWordsTest.ali])
        edit.select([0])
        await edit.changeReading()  // as it is
        edit.reading = ""
        await edit.changeReading()
        TestKit.expectEqual(await MyWordsTest.operations(fake), ["query_words"], "nothing to change")
        edit.reading = "e li"
        await edit.changeReading()
        TestKit.expectEqual(await MyWordsTest.requests(fake).dropFirst().first, SocketTest.json(
            #"{"operation":"set_reading","word":{"language":"zh","text":"阿里","syllables":"a li","wubi":"bsjf","guessed":true},"pinyin":"e li"}"#))
        TestKit.expectEqual(edit.words.first?.syllables, "e li")
        TestKit.expect(edit.prompt == nil && edit.selection.isEmpty && !edit.busy)
    }

    TestKit.test("mywords: a reading refused says why and stays in the box") {
        let (fake, _, edit) = await MyWordsTest.edit([MyWordsTest.ali])
        edit.select([0])
        edit.reading = "a"
        await edit.changeReading()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.reading_bad", named: ["problem": .key("words.problem_syllable_count")])))
        TestKit.expect(edit.reading == "a" && edit.selection == [0], "to be corrected")
        edit.prompt = nil
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("set_reading", ok: false, code: MyWordOps.errorReadingKnown))
        await edit.changeReading()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.reading_known")))
        edit.prompt = nil
        let asked = await MyWordsTest.count(fake)
        edit.reading = String(repeating: "a", count: 257)
        await edit.changeReading()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.reading_bad", named: ["problem": .key("words.problem_not_pinyin")])))
        TestKit.expectEqual(await MyWordsTest.count(fake), asked)
        // Anything else: the page is read again, then the failure is shown.
        edit.prompt = nil
        edit.reading = "e li"
        await fake.scriptAnswer(.wordList, MyWordsTest.answer("set_reading", ok: false, code: Int(ENODATA)))
        await edit.changeReading()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.error_change")))
        TestKit.expectEqual(await MyWordsTest.operations(fake).suffix(2), ["set_reading", "query_words"])
        TestKit.expectEqual(await fake.myWordsKept.first?.syllables, "a li")
    }

    TestKit.test("mywords: Remove asks first and removes exactly the words of the question") {
        let (fake, _, edit) = await MyWordsTest.edit(MyWordsTest.english(5))
        edit.askRemove()
        TestKit.expect(edit.prompt == nil, "nothing selected: no question")
        edit.select([3, 1])
        edit.askRemove()
        guard case let .confirmRemove(chosen, _)? = edit.prompt else { return TestKit.fail("no question") }
        TestKit.expectEqual(chosen.map(\.text), ["w003", "w001"], "in the order of the rows")
        TestKit.expectEqual(await fake.myWordsKept.count, 5, "asking removes nothing")
        edit.select([0])  // the selection moves while the question is up
        await edit.remove(chosen)
        TestKit.expectEqual(await fake.myWordsKept.map(\.text), ["w000", "w002", "w004"])
        TestKit.expectEqual(edit.words.map(\.text), ["w004", "w002", "w000"])
        // Gone already: said, and the page shows what is kept.
        await edit.remove(chosen)
        TestKit.expectEqual(edit.prompt, .failed(.key("words.error_change")))
        TestKit.expectEqual(edit.words.count, 3)
        TestKit.expect(!edit.busy)
    }

    TestKit.test("mywords: words that Swift calls equal are told apart by their bytes") {
        // U+F900 is canonically the same as U+8C48: Swift's == says so, the input method does not.
        let compat = MyWord(language: "zh", text: "\u{F900}", syllables: "kai")
        let plain = MyWord(language: "zh", text: "\u{8C48}", syllables: "kai")
        let (fake, _, edit) = await MyWordsTest.edit([compat, plain])
        TestKit.expectEqual(edit.words.count, 2)
        edit.select([1])
        edit.askRemove()
        guard case let .confirmRemove(chosen, _)? = edit.prompt else { return TestKit.fail("no question") }
        await edit.remove(chosen)
        TestKit.expectEqual(await fake.myWordsKept.map { Array($0.text.utf8) }, [Array(plain.text.utf8)])
    }

    TestKit.test("mywords: the page opens one dialog at a time and reads its lists again when it closes") {
        let s = await FilesTest.setup()
        await s.lists.load()
        TestKit.expect(s.lists.myWords.isEmpty)
        s.lists.openEditWords()
        s.lists.openAddWords()
        TestKit.expectEqual(s.lists.myWordsDialog?.id, "edit", "one at a time")
        await s.lists.closeMyWordsDialog()
        TestKit.expect(s.lists.myWordsDialog == nil)
        s.lists.openAddWords()
        guard case let .add(add)? = s.lists.myWordsDialog else { return TestKit.fail("no Add dialog") }
        add.setText("阿里\nword")
        await add.add()
        TestKit.expect(s.lists.myWords.isEmpty, "the page reads again when the dialog closes")
        await s.lists.closeMyWordsDialog()
        TestKit.expectEqual(s.lists.myWords.map(\.id).sorted(), ["my-en", "my-zh"])
        let asked = await MyWordsTest.count(s.fake)
        await s.lists.closeMyWordsDialog()
        TestKit.expectEqual(await MyWordsTest.count(s.fake), asked, "closing nothing reads nothing")
        // A fresh dialog starts empty.
        s.lists.openAddWords()
        guard case let .add(second)? = s.lists.myWordsDialog else { return TestKit.fail("no second dialog") }
        TestKit.expect(second.text.isEmpty && !second.finished)
    }

    // MARK: To a file and back (Windows 1.8.2, lists_view_model.cc my_words_*; Core/MyWordsFile.swift)

    TestKit.test("mywords file: Export writes the header as comments, CRLF, Chinese then English, oldest first") {
        // As query_words gives them: newest first.
        let words = [MyWord(language: "en", text: "new"), MyWord(language: "zh", text: "中国", syllables: "zhong guo"),
                     MyWord(language: "zh", text: "桂", wubi: "sffg"), MyWord(language: "en", text: "old one"),
                     MyWordsTest.bank, MyWord(language: "zh", text: "")]
        let text = MyWordsFile.exportText(words, header: "Zhiyi\n\nline two\r")
        TestKit.expectEqual(text, "# Zhiyi\r\n#\r\n# line two\r\n行长 hang zhang\r\n桂\r\n中国 zhong guo\r\nold one\r\nnew\r\n")
        TestKit.expectEqual(MyWordsFile.exportText([], header: ""), "")
        // The header of the strings, read back, is all comments.
        let header = MyWordsTest.strings("zh-CN")("words.export_header")
        let read = MyWordsFile.boxes(MyWordsFile.text(of: Data(MyWordsFile.exportText(words, header: header).utf8)))
        TestKit.expectEqual(read.boxes, ["行长 hang zhang\n桂\n中国 zhong guo\nold one\nnew\n"])
        TestKit.expectEqual(read.tooLong, 0)
    }

    TestKit.test("mywords file: UTF-16 by its BOM, UTF-8 with or without one, else GBK") {
        let words = "中国 zhong guo\r\nword\n"
        let expected = "中国 zhong guo\nword\n"
        var little: [UInt8] = [0xFF, 0xFE], big: [UInt8] = [0xFE, 0xFF]
        for unit in words.utf16 {
            little += [UInt8(unit & 0xFF), UInt8(unit >> 8)]
            big += [UInt8(unit >> 8), UInt8(unit & 0xFF)]
        }
        TestKit.expectEqual(MyWordsFile.text(of: Data(little)), expected, "UTF-16 LE")
        TestKit.expectEqual(MyWordsFile.text(of: Data(big)), expected, "UTF-16 BE")
        TestKit.expectEqual(MyWordsFile.text(of: Data([0xEF, 0xBB, 0xBF] + Array(words.utf8))), expected, "UTF-8, BOM dropped")
        TestKit.expectEqual(MyWordsFile.text(of: Data(words.utf8)), expected)
        // 中国 in GBK, as an older Notepad saves "ANSI".
        TestKit.expectEqual(MyWordsFile.text(of: Data([0xD6, 0xD0, 0xB9, 0xFA, 0x0D, 0x0A, 0x61])), "中国\na")
        TestKit.expectEqual(MyWordsFile.text(of: Data()), "")
        // An odd last byte of UTF-16 is left out, as on Windows.
        TestKit.expectEqual(MyWordsFile.text(of: Data([0xFF, 0xFE, 0x61, 0x00, 0x62])), "a")
    }

    TestKit.test("mywords file: boxes of at most 100 lines and 32 KiB, comments and long lines left out") {
        let lines = (0..<101).map { String(format: "w%03d", $0) }
        let text = "# a comment\n\n  \n" + lines.joined(separator: "\n") + "\n"
        let split = MyWordsFile.boxes(text)
        TestKit.expectEqual(split.boxes.count, 2)
        TestKit.expectEqual(MyWordOps.wordLineCount(split.boxes[0]), MyWordOps.maxLines)
        TestKit.expectEqual(split.boxes[1], "w100\n", "the 101st line starts the next box")
        TestKit.expectEqual(split.tooLong, 0)
        // A line longer than a box is counted and left out; the bytes start a new box.
        let long = String(repeating: "a", count: MyWordOps.maxTextBytes)
        let half = String(repeating: "b", count: MyWordOps.maxTextBytes / 2)
        let sized = MyWordsFile.boxes("x\n" + long + "\n" + half + "\n" + half + "\n")
        TestKit.expectEqual(sized.tooLong, 1)
        TestKit.expectEqual(sized.boxes, ["x\n" + half + "\n", half + "\n"])
        TestKit.expect(sized.boxes.allSatisfy { $0.utf8.count <= MyWordOps.maxTextBytes })
        TestKit.expectEqual(MyWordsFile.boxes("# only\n\n").boxes, [])
    }

    TestKit.test("mywords file: Export reads every page and writes the file, or says why not") {
        let s = await FilesTest.setup()
        let file = s.documents.appendingPathComponent("mine.txt")
        await s.lists.exportMyWords(to: file, header: "H")
        TestKit.expectEqual(s.lists.prompt, .failed(.key("words.export_empty")))
        TestKit.expect(!FileManager.default.fileExists(atPath: file.path))
        await s.fake.setMyWords(MyWordsTest.english(450) + [MyWordsTest.bank])
        await s.lists.exportMyWords(to: file, header: "H")
        let queries = await s.fake.requests.compactMap { $0.value.value(at: ["operation"])?.stringValue == "query_words" ? $0.value : nil }
        TestKit.expectEqual(queries.map { $0.value(at: ["offset"])?.intValue ?? -1 }, [0, 0, 200, 400], "a page at a time")
        TestKit.expect(queries.allSatisfy { $0.value(at: ["limit"])?.intValue == MyWordOps.maxPage })
        TestKit.expectEqual(s.lists.prompt, .notice(.key("words.exported", named: ["count": .literal("451"), "path": .literal(file.path)])))
        let written = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        TestKit.expect(written.hasPrefix("# H\r\n行长 hang zhang\r\nw000\r\nw001\r\n"), String(written.prefix(40)))
        TestKit.expect(written.hasSuffix("w449\r\n") && !written.contains("\u{FEFF}"))
        // A folder that cannot be written.
        await s.lists.exportMyWords(to: s.documents.appendingPathComponent("no/such/folder/x.txt"), header: "H")
        TestKit.expectEqual(s.lists.prompt, .failed(.key("words.export_failed")))
        // A page that cannot be read.
        await s.fake.failNextRequests([.serverError(EIO)])
        await s.lists.exportMyWords(to: file, header: "H")
        if case .failed? = s.lists.prompt {} else { TestKit.fail("a failed page: \(String(describing: s.lists.prompt))") }
    }

    TestKit.test("mywords file: Import asks with the count, adds a box at a time and says what was added") {
        let s = await FilesTest.setup()
        let file = s.documents.appendingPathComponent("words.txt")
        let lines = ["# header", "阿里", "word"] + (0..<120).map { String(format: "e%03d", $0) }
        try? Data(lines.joined(separator: "\r\n").utf8).write(to: file)
        await s.lists.beginMyWordsImport(from: file)
        TestKit.expectEqual(s.lists.prompt, .confirmMyWordsImport(.key("words.import_confirm", named: [
            "name": .literal("words.txt"), "count": .literal("122")])))
        // Cancel sends nothing.
        let before = await MyWordsTest.count(s.fake)
        s.lists.cancelMyWordsImport()
        TestKit.expect(s.lists.prompt == nil && s.lists.pendingMyWords.map(\.boxes) == nil)
        await s.lists.confirmMyWordsImport()
        TestKit.expectEqual(await MyWordsTest.count(s.fake), before)
        // Add: two boxes, then the lists again.
        await s.lists.beginMyWordsImport(from: file)
        await s.lists.confirmMyWordsImport()
        let adds = await s.fake.requests.filter { $0.value.value(at: ["operation"])?.stringValue == "add_words" }
        TestKit.expectEqual(adds.count, 2)
        TestKit.expect(adds.allSatisfy { $0.value.value(at: ["more"]) == .bool(true) }, "the words are typed after the list that follows")
        TestKit.expectEqual(await s.fake.requests.last?.value, SocketTest.json(#"{"operation":"list"}"#))
        TestKit.expectEqual(s.lists.prompt, .notice(.key("words.imported", named: ["added": .literal("122"), "skipped": .literal("0")])))
        TestKit.expectEqual(s.lists.myWords.map(\.id).sorted(), ["my-en", "my-zh"], "the lists are read again")
        TestKit.expect(s.lists.myWordsHasWords)
        // Again: every box has nothing new.
        await s.lists.beginMyWordsImport(from: file)
        await s.lists.confirmMyWordsImport()
        TestKit.expectEqual(s.lists.prompt, .notice(.key("words.import_nothing_new", named: ["added": .literal("0"), "skipped": .literal("122")])))
    }

    TestKit.test("mywords file: Import refuses a file without words or over 64 MB, and stops at an error") {
        let s = await FilesTest.setup()
        let empty = s.documents.appendingPathComponent("empty.txt")
        try? Data("# nothing\n\n".utf8).write(to: empty)
        await s.lists.beginMyWordsImport(from: empty)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("words.import_empty")))
        await s.lists.beginMyWordsImport(from: s.documents.appendingPathComponent("missing.txt"))
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_open")))
        let large = s.documents.appendingPathComponent("large.txt")
        FileManager.default.createFile(atPath: large.path, contents: nil)
        if let handle = try? FileHandle(forWritingTo: large) {
            try? handle.truncate(atOffset: UInt64(MyWordsFile.maxFileBytes + 1))
            try? handle.close()
        }
        await s.lists.beginMyWordsImport(from: large)
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_too_large")))
        // The second box fails: what was added is said, the rest is not sent.
        let file = s.documents.appendingPathComponent("three.txt")
        try? Data((0..<250).map { "w\($0)" }.joined(separator: "\n").utf8).write(to: file)
        await s.lists.beginMyWordsImport(from: file)
        let added = MyWordsTest.answer("add_words", #""lines":[{"line":1,"text":"w0","language":"en","status":"added"},{"line":2,"text":"w1","language":"en","status":"existing"}]"#)
        await s.fake.scriptAnswer(.wordList, added)
        await s.fake.scriptAnswer(.wordList, MyWordsTest.answer("add_words", ok: false, code: WordListOps.errorStorage))
        await s.lists.confirmMyWordsImport()
        let adds = await s.fake.requests.filter { $0.value.value(at: ["operation"])?.stringValue == "add_words" }
        TestKit.expectEqual(adds.count, 2, "the third box is not sent")
        TestKit.expectEqual(await s.fake.requests.last?.value, SocketTest.json(#"{"operation":"list"}"#), "what was added is put to use")
        TestKit.expectEqual(s.lists.prompt, .notice(.key("words.import_stopped", named: ["added": .literal("1"), "skipped": .literal("1")])))
        // Failing at the first box: nothing added, the reason.
        await s.lists.beginMyWordsImport(from: file)
        await s.fake.scriptAnswer(.wordList, MyWordsTest.answer("add_words", ok: false, code: WordListOps.errorStorage))
        await s.lists.confirmMyWordsImport()
        TestKit.expectEqual(s.lists.prompt, .failed(.key("wordlists.error_storage")))
    }

}
