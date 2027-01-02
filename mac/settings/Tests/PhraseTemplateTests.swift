// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Phrase templates (Windows 1.9.6): the line of the file, the forms the date controls write and read, and
// the dialog over FakeBackend. The line against the C++ reader: Tests/PhraseOracleTests.swift; the outputs
// by the engine itself: Tests/InteropTests.swift.

import Foundation

@MainActor
func registerPhraseTemplateTests() {
    func strings(_ language: String = "zh-CN") -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }
    func template(_ code: String, _ position: Int, _ text: String, _ outputs: [String]) -> CustomPhrase {
        CustomPhrase(code: code, position: position, textBytes: utf8(text), outputs: outputs.map(utf8))
    }
    let tuesday = "${let d = weekday(1, 2)}"

    TestKit.test("templates: the line of the file, read below our heading only") {
        let item = template("xqe", 2, tuesday, [#"${format(d, "MM/DD")}"#, "a\tb\n\u{1}"])
        let line = #"; zhiyi-template-v1={"code":"xqe","outputs":["${format(d, \"MM/DD\")}","a\tb\n\u0001"],"position":2,"text":"${let d = weekday(1, 2)}"}"#
        TestKit.expectEqual(String(decoding: CustomPhrases.templateLine(item), as: UTF8.self), line)
        let heading = CustomPhrases.fileHeading
        TestKit.expectEqual(CustomPhrases.parse(utf8("\(heading)\na,1=x\n\(line)\ny\nb,1=z\n")),
                            [CustomPhrase(code: "a", position: 1, textBytes: utf8("x")), item, CustomPhrase(code: "b", position: 1, textBytes: utf8("z"))],
                            "it ends the entry before it")
        TestKit.expectEqual(CustomPhrases.parse(utf8("a,1=x\n\(line)\n")).count, 1, "another program's comment")
        for (bad, badCode) in [(line.replacingOccurrences(of: #""position":2"#, with: #""position":10"#), false),
                               (line.replacingOccurrences(of: "xqe", with: "1"), true), ("; zhiyi-template-v1={}", false),
                               ("; zhiyi-template-v1=", false), (#"; zhiyi-template-v1={"code":"a","outputs":[],"position":1,"text":""}"#, false)] {
            let read = CustomPhrases.parseCounting(utf8("\(heading)\n\(bad)\n"))
            TestKit.expectEqual(read.phrases, [])
            TestKit.expectEqual([read.skips.badCode, read.skips.badText], badCode ? [1, 0] : [0, 1], bad)
        }
        let rime = CustomPhrases.serializeRime([item])
        TestKit.expectEqual(rime.skipped, 1, "Rime has none")
    }

    TestKit.test("templates: a file keeps them, also damaged ones, and gets our heading for the first") {
        let item = template("xqe", 2, tuesday, ["x"])
        let damaged = "; zhiyi-template-v1={broken"
        var document = PhraseDocument(file: utf8("\(CustomPhrases.fileHeading)\r\n\(damaged)\r\na,1=x\r\n"))
        document.append(item)
        TestKit.expectEqual(document.phrases.count, 2)
        document.remove(at: 0)
        let written = String(decoding: document.bytes(), as: UTF8.self)
        TestKit.expect(written.contains(damaged), written)
        TestKit.expectEqual(CustomPhrases.parse(document.bytes()), [item])
        // Sogou's own file.
        var other = PhraseDocument(file: utf8("; mine\nab,1=x\n"))
        other.append(item)
        TestKit.expectEqual(CustomPhrases.parse(other.bytes()), [CustomPhrase(code: "ab", position: 1, textBytes: utf8("x")), item])
        TestKit.expect(String(decoding: other.bytes(), as: UTF8.self).contains("; mine"))
        other.replace(at: 1, with: template("b", 1, "", ["y"]))
        TestKit.expectEqual(CustomPhrases.parse(other.bytes()).map(\.code), ["ab", "b"])
    }

    TestKit.test("templates: the date controls read only what they write back as it is") {
        for (text, kind, week, weekday, offset) in [(tuesday, TemplateDay.Kind.week, 1, 2, "0"), ("${let d = weekday(-1, 7)}", .week, -1, 7, "0"),
                                                    ("${let d = addDays(today(), -30)}", .days, 1, 2, "-30")] {
            let day = TemplateSource.day(of: text)
            TestKit.expectEqual(day, TemplateDay(kind: kind, week: week, weekday: weekday, offset: offset), text)
            TestKit.expectEqual(day.flatMap(TemplateSource.text), text)
        }
        for text in ["", "${let d = weekday(2, 2)}", "${let d = weekday(1, 8)}", "${let d = weekday(1,2)}", tuesday + "\n", " " + tuesday,
                     "${let d = addDays(today(), 01)}", "${let d = addDays(today(), 3660001)}", "${let e = weekday(1, 2)}"] {
            TestKit.expectEqual(TemplateSource.day(of: text), nil, text.debugDescription)
        }
        for parts in [TemplateSource.Parts(format: "MM/DD"), .init(format: "[\"a\\]", before: "$$5 }", after: " \n$$"), .init(format: "", before: "见")] {
            TestKit.expectEqual(TemplateSource.parts(of: TemplateSource.output(parts)), parts)
        }
        for output in ["", "x", "$${format(d, \"M\")}", #"${format(d,"M")}"#, #"${format(e, "M")}"#, #"${format(d, "M")}${d}"#,
                       #"${upper("a")}${format(d, "M")}"#, #"${format(d, "\u004d")}"#, #"${format(d, "M\nD")}"#, #"${format(d, "M""#] {
            TestKit.expectEqual(TemplateSource.parts(of: output), nil, output.debugDescription)
        }
        for (typed, days) in [("3", 3), (" -3660000 ", -3_660_000), ("3660001", nil), ("", nil), ("1.5", nil), ("+1", nil), ("x", nil)] as [(String, Int?)] {
            TestKit.expectEqual(TemplateDay(kind: .days, offset: typed).offsetDays, days, typed)
        }
        // Weeks begin on Monday, also on a Sunday.
        for (today, day) in [(PhraseTime(year: 2027, month: 1, day: 3), 5), (PhraseTime(year: 2026, month: 12, day: 28), 5)] {
            let found = today.shifted(by: TemplateDay().days(from: today))
            TestKit.expect(found.weekday == 2 && found.day == day, "\(today): \(found)")
        }
    }

    TestKit.test("templates: a phrase becomes the text around the date, and is kept beside its template") {
        let s = strings()
        var draft = PhraseDraft(original: PhraseTarget(index: 0, phrase: CustomPhrase(code: "jh", position: 1, textBytes: utf8("见面$5"))))
        TestKit.expectEqual(draft.modes, PhraseMode.allCases)
        draft.choose(.date, at: NSRange(location: 1, length: 1), s)
        TestKit.expectEqual(draft.mode, .date)
        TestKit.expectEqual(draft.template?.text, tuesday)
        TestKit.expectEqual(draft.template?.outputs.map(\.source), ["见" + #"${format(d, "YYYY年M月D日 dddd")}"# + "$$5"])
        TestKit.expect(draft.savesCopy && !draft.replaces && !draft.canSave, "not tried yet")
        draft.choose(.fixed, s)
        TestKit.expectEqual(draft.text, "见面$5")
        TestKit.expect(!draft.savesCopy && draft.canSave)
        // The formats not used yet come first.
        draft.choose(.date, s)
        for _ in 0..<9 { draft.addOutput(s) }
        TestKit.expectEqual(draft.template?.outputs.count, 8)
        TestKit.expect(draft.template?.outputs.map(\.id).count == Set(draft.template?.outputs.map(\.id) ?? []).count)
        let formats = draft.template?.outputs.compactMap { TemplateSource.parts(of: $0.source)?.format } ?? []
        TestKit.expectEqual(Array(formats.prefix(6)), ["YYYY年M月D日 dddd", "YYYY年M月D日 dddd", "YYYY-MM-DD", "M月D日", "MM/DD", "YYYYMMDD"])
        draft.template?.moveOutput(7, by: -1)
        draft.template?.removeOutput(0)
        TestKit.expectEqual(draft.template?.outputs.count, 7)
        // Old variables mean something else in a template.
        var old = PhraseDraft(original: nil)
        old.text = "#$year"
        old.choose(.expression, s)
        TestKit.expect(old.mode == .fixed && old.failure == .key("phrases.old_variables"))
        // An expression the controls cannot show stays an expression.
        var own = PhraseDraft(original: PhraseTarget(index: 0, phrase: template("a", 1, "", ["${now()}"])))
        TestKit.expect(own.mode == .expression && own.modes == [.date, .expression])
        own.choose(.date, s)
        TestKit.expect(own.mode == .expression && own.failure == .key("phrases.keep_source"))
    }

    TestKit.test("templates: tried on the chosen day, and saved only when it works") {
        let s = strings()
        let folder = makeTemporaryDirectory("templates")
        let phrases = PhrasesController(locator: FixedPhraseFolder(folder: folder), requester: FakeBackend())
        await phrases.load()
        phrases.beginDateTemplate(s)
        TestKit.expect(phrases.editor?.position == 2 && phrases.editor?.mode == .date)
        phrases.editor?.code = "xqe"
        phrases.editor?.template?.reference = PhraseTime(year: 2026, month: 12, day: 31)
        phrases.editor?.addOutput(s)
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expectEqual(phrases.editor?.template?.outputs.map(\.result), ["2027年1月5日 星期二", "2027-01-05"])
        TestKit.expect(phrases.editor?.canSave == true)
        // Days, by a number that is not one.
        phrases.editor?.template?.day.kind = .days
        phrases.editor?.template?.day.offset = "-"
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expectEqual(phrases.editor?.template?.problem, .key("phrases.invalid_offset"))
        TestKit.expect(phrases.editor?.canSave == false)
        phrases.editor?.template?.day.offset = "-1"
        // An empty format.
        phrases.editor?.template?.outputs[1].source = TemplateSource.output(.init(format: ""))
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expect(phrases.editor?.template?.outputs[1].isWrong == true && phrases.editor?.canSave == false)
        phrases.editor?.template?.removeOutput(1)
        // An error of an output is said at it, with its place.
        phrases.editor?.choose(.expression, s)
        TestKit.expectEqual(phrases.editor?.template?.text, "${let d = addDays(today(), -1)}")
        phrases.editor?.addOutput(s)
        phrases.editor?.template?.outputs[1].source = "${x}"
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expectEqual(phrases.editor?.template?.outputs[1].result,
                            s.format("phrases.problem", [s.format("phrases.output", ["2"]), "1", "3", s("phrases.template_error_variable")]))
        phrases.editor?.template?.text = "${oops}"
        await phrases.tryTemplate(s, delay: .zero)
        guard case let .literal(problem)? = phrases.editor?.template?.problem else { return TestKit.fail("no problem shown") }
        TestKit.expect(problem.contains(s("phrases.definitions")), problem)
        phrases.editor?.template?.text = "${let d = addDays(today(), -1)}"
        phrases.editor?.template?.outputs[1].source = "$$5"
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expectEqual(phrases.editor?.template?.outputs.map(\.result), ["2026年12月30日 星期三", "$5"])
        await phrases.saveEditor()
        TestKit.expect(phrases.editor == nil, "\(String(describing: phrases.editor?.failure))")
        TestKit.expectEqual(phrases.phrases, [template("xqe", 2, "${let d = addDays(today(), -1)}", [#"${format(d, "YYYY年M月D日 dddd")}"#, "$$5"])])
        // The row shows what it types, not how it is written.
        await phrases.evaluateRows()
        let typed = phrases.typed[phrases.phrases[0]]
        TestKit.expect(typed?.contains("星期") == true, "\(String(describing: typed))")
        TestKit.expect(PhraseMessages.row(phrases.phrases[0], typed: typed).resolve(s).contains("星期"))
        TestKit.expect(PhraseMessages.row(phrases.phrases[0]).resolve(s).contains("format"), "not known yet: its expression")
        // Nobody to ask: said, and nothing is saved.
        let alone = PhrasesController(locator: FixedPhraseFolder(folder: folder))
        await alone.load()
        alone.beginDateTemplate(s)
        await alone.tryTemplate(s, delay: .zero)
        TestKit.expect(alone.editor?.template?.problem != nil && alone.editor?.canSave == false)
    }

    // The dialog tries the template again when its question changes, and only then.
    TestKit.test("templates: another weekday or week is asked about, and saved") {
        let s = strings()
        let phrases = PhrasesController(locator: FixedPhraseFolder(folder: makeTemporaryDirectory("template-days")), requester: FakeBackend())
        await phrases.load()
        phrases.beginDateTemplate(s)
        phrases.editor?.code = "xqs"
        phrases.editor?.template?.reference = PhraseTime(year: 2026, month: 12, day: 31)
        await phrases.tryTemplate(s, delay: .zero)
        TestKit.expect(phrases.editor?.canSave == true)
        let changes: [(String, (inout TemplateDay) -> Void, String)] = [
            ("weekday", { $0.weekday = 3 }, "2027年1月6日 星期三"), ("week", { $0.week = 0 }, "2026年12月30日 星期三"),
            ("kind", { $0.kind = .days }, "2026年12月31日 星期四"), ("offset", { $0.offset = "1" }, "2027年1月1日 星期五"),
            ("back", { $0.kind = .week }, "2026年12月30日 星期三")]
        for (name, change, typed) in changes {
            let asked = phrases.editor?.question
            if var day = phrases.editor?.template?.day {
                change(&day)
                phrases.editor?.template?.day = day
            }
            TestKit.expect(phrases.editor?.question != asked, "\(name): not asked again")
            await phrases.tryTemplate(s, delay: .zero)
            TestKit.expectEqual(phrases.editor?.template?.outputs.map(\.result), [typed], name)
            // Tried: the same question, or the dialog would ask without end.
            let tried = phrases.editor?.question
            await phrases.tryTemplate(s, delay: .zero)
            TestKit.expectEqual(phrases.editor?.question, tried, name)
        }
        await phrases.saveEditor()
        TestKit.expectEqual(phrases.phrases.map(\.text), ["${let d = weekday(0, 3)}"])
        // An expression of the user's own: the day of the controls is not in it.
        var own = TemplateDraft(text: "${now()}", outputs: ["x"])
        let asked = own.question(byDate: false)
        own.day.weekday = 5
        TestKit.expectEqual(own.question(byDate: false), asked)
    }

    TestKit.test("templates: every text is there in each language, and the views are wired") {
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let s = strings(language)
            TestKit.expectEqual(s("phrases.week_days").components(separatedBy: "|").count, 7, language)
            TestKit.expectEqual(s("phrases.day_names").components(separatedBy: "|").count, 5, language)
            for key in PhraseMode.allCases.map(\.titleKey) + TemplateDay.Kind.allCases.map(\.titleKey) {
                TestKit.expect(s.resolution(of: key).layer != nil, "\(language) \(key)")
            }
            TestKit.expectEqual(Set(TemplateSource.formats(s).map(\.format)).count, 5, language)
        }
        let app = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        let editor = readText(app + "PhraseViews.swift"), fields = readText(app + "PhraseTemplateViews.swift"), page = readText(app + "PhrasesPage.swift")
        for part in ["phrases.beginDateTemplate(text.strings)", ".task(id: phrases.editor?.question) { await phrases.tryTemplate(text.strings) }",
                     "phrases.editor?.choose(new, text.strings)", "phrases.editor?.choose(.date, at: place, text.strings)",
                     "PhraseTemplateFields(phrases: phrases, text: text)", "phrases.evaluateRows()"] {
            TestKit.expect(editor.contains(part), part)
        }
        TestKit.expect(!fields.contains("TextEditor("), "it makes typographic quotes")
        TestKit.expect(page.contains(#"router.show(.wordlists, anchor: "group-filter")"#) && page.contains("phrases.date_hint"))
    }
}
