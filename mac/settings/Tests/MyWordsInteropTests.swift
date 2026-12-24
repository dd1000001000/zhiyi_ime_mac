// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// My words against the C++ codec (ipc/src/word_list_control.cc, built into Tests/interop/
// control_interop_server.cc): the requests made here are the ones the C++ encoder makes, the two
// sides take and refuse the same ones, and the C++ encoder's answers are read back member by member
// by the dialogs' controllers over the real ControlServer. The services behind the codec are the
// test server's own small ones, not server/src/word_list_service.cc.

import Darwin
import Foundation

@MainActor
func registerMyWordsInteropTests(server binary: String) {
    /// The request `call` makes, as FakeBackend received it.
    func made(_ call: (FakeBackend) async -> Void) async -> JSONValue {
        let fake = FakeBackend()
        await call(fake)
        return await fake.requests.first?.value ?? .null
    }
    /// What the C++ side makes of the bytes: "refused", or the request encoded again.
    func theirs(_ value: JSONValue) async -> JSONValue? {
        let bytes = Array(value.serialized().utf8)
        let answer = await InteropServer.once(binary, ["reencode-wordlist", bytes.map { String(format: "%02x", $0) }.joined()])
        guard answer.hasPrefix("ok ") else { return nil }
        return try? JSONValue.parse(String(answer.dropFirst(3)))
    }

    TestKit.test("interop: the My words requests are the C++ encoder's, member for member") {
        let awkward = "行长 hang'zhang\n\"quoted\" \\ back\ttab\u{1}\u{1F600}"
        let word = MyWord(language: "zh", text: "阿里", syllables: "a li", wubi: "bsjf", guessed: true)
        let bare = MyWord(language: "zh", text: "词")
        let english = MyWord(language: "en", text: "machine learning")
        let requests: [(String, JSONValue)] = [
            ("preview", await made { _ = try? await $0.previewWords(awkward) }),
            ("add", await made { _ = try? await $0.addWords(awkward) }),
            ("add more", await made { _ = try? await $0.addWords(awkward, more: true) }),
            ("query all", await made { _ = try? await $0.queryWords("", offset: 0, limit: 100) }),
            ("query", await made { _ = try? await $0.queryWords("hang zh", offset: 300, limit: 200) }),
            ("set_reading", await made { try? await $0.setReading(word, pinyin: "e li") }),
            ("set_reading bare", await made { try? await $0.setReading(bare, pinyin: "ci") }),
            ("remove", await made { try? await $0.removeWords([word, bare, english]) }),
        ]
        for (name, request) in requests {
            TestKit.expect(request.isObject, name)
            TestKit.expectEqual(await theirs(request), request, name)
        }
    }

    TestKit.test("interop: the C++ decoder draws the limits where this side does") {
        func json(_ text: String) -> JSONValue { try! JSONValue.parse(text) }
        func a(_ count: Int) -> String { String(repeating: "a", count: count) }
        func box(_ bytes: Int) -> JSONValue { json(#"{"operation":"preview_words","text":"\#(a(bytes))"}"#) }
        func query(_ q: Int, _ limit: Int) -> JSONValue { json(#"{"operation":"query_words","query":"\#(a(q))","offset":0,"limit":\#(limit)}"#) }
        func remove(_ words: Int, text: Int = 1, wubi: Int = 0) -> JSONValue {
            let word = #"{"language":"zh","text":"\#(a(text))","wubi":"\#(a(wubi))"}"#
            return json(#"{"operation":"remove_words","words":[\#(Array(repeating: word, count: words).joined(separator: ","))]}"#)
        }
        let max = MyWordOps.maxWordBytes
        let taken: [(String, JSONValue)] = [
            ("box at the limit", box(MyWordOps.maxTextBytes)), ("search at the limit", query(max, MyWordOps.maxPage)),
            ("most words", remove(MyWordOps.maxPage)), ("longest word", remove(1, text: max, wubi: MyWordOps.maxWubiBytes)),
        ]
        let refused: [(String, JSONValue)] = [
            ("box over", box(MyWordOps.maxTextBytes + 1)), ("empty box", box(0)), ("search over", query(max + 1, 1)),
            ("limit 0", query(0, 0)), ("limit over", query(0, MyWordOps.maxPage + 1)), ("too many words", remove(MyWordOps.maxPage + 1)),
            ("no words", remove(0)), ("word over", remove(1, text: max + 1)), ("code over", remove(1, wubi: MyWordOps.maxWubiBytes + 1)),
            ("English reading", json(#"{"operation":"set_reading","word":{"language":"en","text":"x"},"pinyin":"x"}"#)),
        ]
        for (name, request) in taken { TestKit.expect(await theirs(request) != nil, "\(name) is taken") }
        for (name, request) in refused { TestKit.expect(await theirs(request) == nil, "\(name) is refused") }
    }

    TestKit.test("interop: Add words and Edit My words through the real codec and ControlServer") {
        let directory = makeSocketDirectory()
        defer { removeSocketDirectory(directory) }
        let path = directory + "/zhiyi-w.sock"
        guard let server = InteropServer(binary: binary, arguments: ["serve", path, "{}"]) else {
            return TestKit.fail("the C++ server did not start")
        }
        defer { server.finish() }
        guard await server.ready() else { return TestKit.fail("the C++ server is not ready") }
        let backend = SocketBackend(socketPath: path, options: SocketTest.options())
        defer { backend.stop() }

        // Every member of a line, as the C++ encoder writes it.
        let lines = try? await backend.previewWords("fields")
        let text = "行长"
        TestKit.expectEqual(lines, [
            MyWordLine(line: 1, text: text, language: "zh", status: "added", syllables: "hang zhang", wubi: "tvta", guessed: true,
                       pinyinKnown: true),
            MyWordLine(line: 2, text: text, language: "zh", status: "added", syllables: "xing chang", wubiKnown: true),
            MyWordLine(line: 3, text: "say \"hi\"\t\\", language: "en", status: "added", code: "sayhi"),
            MyWordLine(line: 4, text: text, language: "zh", status: "invalid", problem: "syllable_count"),
            MyWordLine(line: 5, text: text, language: "zh", status: "existing"),
            MyWordLine(line: 6, text: text, language: "zh", status: "in_list"),
        ])

        let add = AddWordsController(requester: backend, scheduler: ManualScheduler())
        add.setText("阿里 a li ~\r\nmachine learning")
        await add.add()
        TestKit.expect(add.finished && add.prompt == nil, "\(String(describing: add.prompt))")
        let again = AddWordsController(requester: backend, scheduler: ManualScheduler())
        again.setText("阿里 a li ~")
        await again.preview()
        TestKit.expectEqual(again.newCount, 0)
        let nothing = await SocketTest.error { _ = try await backend.addWords("阿里 a li ~") } as? WordListRefusal
        TestKit.expectEqual(nothing?.code, WordListOps.errorNothingNew)
        let many = await SocketTest.error { _ = try await backend.previewWords((0..<101).map { "w\($0)" }.joined(separator: "\n")) }
        TestKit.expectEqual((many as? WordListRefusal)?.code, MyWordOps.errorTooManyLines)

        let edit = EditWordsController(requester: backend, scheduler: ManualScheduler())
        await edit.load(from: 0)
        let ali = MyWord(language: "zh", text: "阿里", syllables: "a li", wubi: "wb", guessed: true)
        TestKit.expectEqual(edit.words, [MyWord(language: "en", text: "machine learning"), ali])
        TestKit.expectEqual(edit.total, 2)
        edit.select([1])
        edit.reading = "bad"
        await edit.changeReading()
        TestKit.expectEqual(edit.prompt, .failed(.key("words.reading_bad", named: ["problem": .key("words.problem_not_pinyin")])),
                            "the problem member of the C++ answer")
        edit.prompt = nil
        let known = await SocketTest.error { try await backend.setReading(ali, pinyin: "a li") } as? WordListRefusal
        TestKit.expectEqual(known?.code, MyWordOps.errorReadingKnown)
        edit.reading = "e li"
        await edit.changeReading()
        TestKit.expect(edit.prompt == nil, "\(String(describing: edit.prompt))")
        TestKit.expectEqual(edit.words.last, MyWord(language: "zh", text: "阿里", syllables: "e li", wubi: "wb"))
        // The word is identified by what the page showed; the old identity is gone.
        let stale = await SocketTest.error { try await backend.removeWords([ali]) } as? WordListRefusal
        TestKit.expectEqual(stale?.code, Int(ENODATA))
        edit.select([0, 1])
        edit.askRemove()
        guard case let .confirmRemove(chosen, _)? = edit.prompt else { return TestKit.fail("no question") }
        await edit.remove(chosen)
        TestKit.expect(edit.prompt == nil && edit.total == 0 && edit.words.isEmpty, "\(String(describing: edit.prompt))")
    }
}
