// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The wiring of the phrase list (App/PhraseViews.swift), read as text like UserFilesViewTests.swift:
// each question's buttons make the call the question is about, the dialog's fields edit their own
// part of the draft, and the page shows the section. Tests/alerts/ clicks the questions.

import Foundation

@MainActor
func registerPhraseViewTests() {
    func source(_ name: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + name) }

    TestKit.test("views: each phrase question's buttons make its own call, and leave the question first") {
        let expected: [String: [(String, String)]] = [
            "confirmRemove": [("phrases.remove", "removeAsked()"), ("button.cancel", "phrases.prompt = nil")],
            "confirmClear": [("phrases.clear", "clearAsked()"), ("button.cancel", "phrases.prompt = nil")],
            "notice": [("button.ok", "phrases.prompt = nil")],
            "failed": [("button.ok", "phrases.prompt = nil")],
        ]
        let text = source("PhraseViews.swift")
        let alerts = scanAlerts(text)
        TestKit.expectEqual(alerts.map(\.shownFor).sorted(), expected.keys.sorted())
        for alert in alerts {
            TestKit.expectEqual(alert.buttons.map(\.title), expected[alert.shownFor]?.map(\.0) ?? [], alert.shownFor)
            for (button, (_, call)) in zip(alert.buttons, expected[alert.shownFor] ?? []) {
                TestKit.expectEqual(button.action.filter { !$0.isWhitespace }, "{\(call)}".filter { !$0.isWhitespace }, alert.shownFor)
            }
        }
        TestKit.expect(firstMatch(#"func answer\(.*?\{\s*phrases\.prompt = nil\s*Task \{ await work\(\) \}\s*\}"#, in: text) != nil)
        TestKit.expect(firstMatch(#"func removeAsked\(\).*?case let \.confirmRemove\(target, _\)\? = phrases\.prompt else \{ return \}\s*answer \{ await phrases\.remove\(target\) \}"#,
                                  in: text) != nil, "Remove removes the phrase of the question")
        TestKit.expect(firstMatch(#"func clearAsked\(\).*?case let \.confirmClear\(asked, _\)\? = phrases\.prompt else \{ return \}\s*answer \{ await phrases\.clear\(asked\) \}"#,
                                  in: text) != nil, "Clear clears what the question counted")
        TestKit.expect(firstMatch(#"func shows\(_ wanted: Kind\).*?phrases\.prompt\.map \{ kind\(of: \$0\) == wanted \} \?\? false.*?set: \{ _ in \}"#,
                                  in: text) != nil)
        let kinds = allMatches(#"case \.(\w+): return \.(\w+)"#, in: text)
        TestKit.expectEqual(kinds.count, 4)
        for match in kinds { TestKit.expectEqual(match[1], match[2], "kind(of:)") }
    }

    TestKit.test("views: the phrase buttons, rows and dialog fields act on their own thing") {
        let text = source("PhraseViews.swift")
        for (title, call) in [("phrases.add", "phrases.beginAdd()"), ("phrases.import", "chooseFileToImport()"),
                              ("phrases.clear", "phrases.askClear()"), ("phrases.edit", "phrases.beginEdit(index)"),
                              ("phrases.remove", "phrases.askRemove(index)"), ("phrases.cancel", "phrases.cancelEditor()")] {
            TestKit.expect(text.contains("Button(text.tr(\"\(title)\")) { \(call) }"), "\(title) calls \(call)")
        }
        TestKit.expect(text.contains("Button(text.tr(format.titleKey)) { chooseExportFile(format) }"))
        TestKit.expect(firstMatch(#"func chooseFileToImport\(\).*?phrases\.importFile\(url\)"#, in: text) != nil)
        TestKit.expect(firstMatch(#"func chooseExportFile\(_ format: PhraseExportFormat\).*?nameFieldStringValue = format\.fileName.*?phrases\.export\(to: url, format: format\)"#,
                                  in: text) != nil)
        TestKit.expect(text.contains("TextField(\"\", text: code)") && text.contains("selection: position")
                       && text.contains("TextEditor(text: phraseText)") && text.contains("TextField(\"\", text: phraseText)"))
        TestKit.expect(text.contains("let next = PhraseDraft.edited(phrases.editor?.code ?? \"\", to: new)"))
        TestKit.expect(text.contains("phrases.editor?.position = new") && text.contains("phrases.editor?.text = new"))
        TestKit.expect(text.contains(".disabled(phrases.busy || phrases.editor?.canSave != true)"), "Add / Save needs letters and text")
        TestKit.expect(text.contains("await phrases.saveEditor()"))
        // "Insert date" and what the phrase types now (Windows 1.9.5).
        TestKit.expect(text.contains("Menu(text.tr(\"phrases.insert_date\"))") && text.contains("insertDate(item.variables)"))
        TestKit.expect(text.contains("PhraseDates.items(language: text.strings.language)"), "the dates of the window's language")
        TestKit.expect(text.contains("PhraseDates.preview(typed)") && text.contains("phrases.now"))
        TestKit.expectEqual(allMatches(#"\.focused\(\$writing\)"#, in: text).count, 2, "both boxes of the phrase")
        TestKit.expect(text.contains("ForEach(1...CustomPhrases.maxPosition"), "places 1 to 9")
        TestKit.expect(text.contains(".task { await phrases.load() }"), "the page reads the file")
        TestKit.expect(text.contains("if let key = phrases.emptyTextKey"), "the empty text only when there are none")
        TestKit.expect(!text.contains("\"phrases.empty\""))
        TestKit.expect(text.contains("Array(phrases.rows.enumerated())") && text.contains("if phrases.hasMore"))
        for word in ["requestJSON", "SocketBackend", "FakeBackend", "PhraseFile", "PhraseDocument", "FileManager", "Data("] {
            TestKit.expect(!text.contains(word), "PhraseViews.swift uses \(word)")
        }
    }

    TestKit.test("phrases: \"Insert date\" goes to the caret, never before the #, and says what it types") {
        func inserted(_ text: String, _ at: Int, _ length: Int = 0, _ variables: String = "$week") -> String {
            let place = PhraseDates.insertion(in: text, selection: NSRange(location: at, length: length))
            let marked = (place.addsMark ? "#" + text : text) as NSString
            return marked.replacingCharacters(in: place.range, with: variables)
        }
        TestKit.expectEqual(inserted("", 0), "#$week")
        TestKit.expectEqual(inserted("第周", 1), "#第$week周")
        TestKit.expectEqual(inserted("#第周", 2), "#第$week周")
        TestKit.expectEqual(inserted("#ab", 0), "#$weekab")
        TestKit.expectEqual(inserted("#[+1]ab", 3), "#[+1]$weekab")
        TestKit.expectEqual(inserted("#[+1ab", 1), "#$week[+1ab", "no day offset")
        TestKit.expectEqual(inserted("abc", 1, 1), "#a$weekc", "over what is selected")
        TestKit.expectEqual(inserted("#abc", 0, 2), "#$weekbc", "the # stays")
        TestKit.expectEqual(inserted("a", 99), "#a$week")
        let now = PhraseTime(year: 2027, month: 1, day: 3, hour: 9, minute: 5)
        func types(_ language: String) -> [String] {
            PhraseDates.items(language: language).map { PhraseDates.preview("#" + $0.variables, at: now) ?? "-" }
        }
        TestKit.expectEqual(types("zh-CN"), ["2027年1月3日", "1月3日", "20270103", "53", "星期日", "09:05"])
        TestKit.expectEqual(types("en-US"), ["2027-01-03", "01-03", "20270103", "53", "星期日", "09:05"])
        TestKit.expectEqual(PhraseDates.preview("#[+1]$week", at: now), "01")
        for plain in ["", "a", "$year", "#", "#abc", "#$nothing"] { TestKit.expectEqual(PhraseDates.preview(plain, at: now), nil, plain) }
        let windows = readText(TestKit.repositoryRoot + "/settings/web/pages/phrases.js")
        if !windows.isEmpty {
            for language in ["zh-CN", "en-US"] {
                for item in PhraseDates.items(language: language) { TestKit.expect(windows.contains("\"\(item.variables)\""), item.variables) }
            }
        }
        for language in ["zh-CN", "zh-TW", "en-US"] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            for item in PhraseDates.items(language: language) { TestKit.expect(strings.resolution(of: item.titleKey).layer != nil, item.titleKey) }
        }
    }

    TestKit.test("views: the Quick phrases page has the switches and the list, and nothing pending") {
        let page = source("PhrasesPage.swift")
        TestKit.expect(page.contains("PhrasesSection()"))
        TestKit.expect(page.contains(".modifier(PhraseDialogs())"), "the dialogs and the reading of the file")
        TestKit.expect(!page.contains("PendingNote()") && !page.contains("phrases.empty"))
        TestKit.expect(source("RootView.swift").contains(".environmentObject(files.phrases)"))
    }
}
