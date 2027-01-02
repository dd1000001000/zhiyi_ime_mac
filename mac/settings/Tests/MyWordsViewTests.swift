// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The wiring of the My words dialogs (App/MyWordsViews.swift) and their buttons on the Word lists
// page, read as text like UserFilesViewTests.swift. Tests/alerts/ shows the dialogs and clicks the
// questions.

import Foundation

@MainActor
func registerMyWordsViewTests() {
    func source(_ name: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + name) }
    func squeezed(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    TestKit.test("views: Add words, Edit and Import… are on the page also while My words is empty") {
        let views = source("WordListViews.swift")
        guard let start = views.range(of: "private var mySection"), let end = views.range(of: "private var myWordsBinding") else {
            return TestKit.fail("no My words section")
        }
        let section = squeezed(String(views[start.lowerBound..<end.lowerBound]))
        // The row of the words is inside the condition; the buttons and the hint come after it closes.
        let after = #"Button(text.tr("wordlists.remove")){lists.askRemoveMyWords()}}}HStack{"#
            + #"Button(text.tr("wordlists.add_words")){lists.openAddWords()}"#
            + #"Button(text.tr("wordlists.edit")){lists.openEditWords()}"#
            // Windows 1.8.2: Export… while it has words, Import… always.
            + #"Spacer()iflists.myWordsHasWords{Button(text.tr("words.export")){chooseMyWordsExportFile()}.disabled(lists.busy)}"#
            + #"Button(text.tr("words.import")){chooseMyWordsFile()}.disabled(lists.busy)}HintText(text.tr("wordlists.hint_add"))"#
        TestKit.expect(section.contains(squeezed(after)), section)
        TestKit.expect(!views.contains("PendingNote"), "nothing of My words waits any more")
        TestKit.expect(source("WordListsPage.swift").contains(".modifier(MyWordsDialogs())"))
        TestKit.expect(views.contains("if lists.lists.isEmpty {"), "no list at all, My words neither")
        // The overlay no longer drops "Add words" from the empty text.
        for language in ["zh-CN", "en-US"] {
            let strings = MyWordsTest.strings(language)
            TestKit.expect(strings("wordlists.empty").contains(language == "zh-CN" ? "添加词" : "Add words"), strings("wordlists.empty"))
        }
    }

    TestKit.test("views: each My words question's buttons make its own call, and leave the question first") {
        let expected: [String: [(String, String)]] = [
            "addedPartly": [("button.ok", "add.acknowledge()")],
            "confirmRemove": [("words.remove_selected", "removeAsked()"), ("words.cancel", "edit.prompt = nil")],
            "readings": [("button.ok", "edit.prompt = nil")],
        ]
        let alerts = scanAlerts(source("MyWordsViews.swift"))
        TestKit.expectEqual(alerts.map(\.shownFor), ["addedPartly", "failed", "confirmRemove", "readings", "failed"])
        for alert in alerts {
            let wanted = alert.shownFor == "failed"
                ? [("button.ok", alert.buttons.first?.action.contains("add.") == true ? "add.prompt = nil" : "edit.prompt = nil")]
                : expected[alert.shownFor] ?? []
            TestKit.expectEqual(alert.buttons.map(\.title), wanted.map(\.0), alert.shownFor)
            for (button, (_, call)) in zip(alert.buttons, wanted) {
                TestKit.expectEqual(squeezed(button.action), squeezed("{\(call)}"), alert.shownFor)
            }
        }
        let failed = alerts.filter { $0.shownFor == "failed" }.compactMap { $0.buttons.first.map { squeezed($0.action) } }
        TestKit.expectEqual(failed, ["{add.prompt=nil}", "{edit.prompt=nil}"], "each dialog leaves its own failure")
        let text = source("MyWordsViews.swift")
        TestKit.expect(firstMatch(#"func removeAsked\(\).*?case let \.confirmRemove\(words, _\)\? = edit\.prompt else \{ return \}\s*answer \{ await edit\.remove\(words\) \}"#,
                                  in: text) != nil, "Remove removes the words of the question")
        TestKit.expect(firstMatch(#"func answer\(.*?\{\s*edit\.prompt = nil\s*Task \{ await work\(\) \}\s*\}"#, in: text) != nil)
        for owner in ["add", "edit"] {
            TestKit.expect(firstMatch(#"\#(owner)\.prompt\.map \{ kind\(of: \$0\) == wanted \} \?\? false \} \},\s*set: \{ _ in \}"#,
                                      in: text) != nil, owner)
        }
        let kinds = allMatches(#"case \.(\w+): return \.(\w+)"#, in: text)
        TestKit.expectEqual(kinds.count, 5)
        for match in kinds { TestKit.expectEqual(match[1], match[2], "kind(of:)") }
    }

    TestKit.test("views: the dialogs' controls act on their own thing") {
        let text = squeezed(source("MyWordsViews.swift"))
        for part in [
            #"Button(text.tr("words.cancel")){close()}"#,
            #"Button(text.tr("words.add")){Task{awaitadd.add()}}.keyboardShortcut(.return,modifiers:.command)"#,
            ".disabled(!add.canAdd)",
            "PlainTextBox(text:add.text,editable:!add.adding&&!add.added,",
            "add.setText($0)",
            "iffinished{close()}",
            #"Button(text.tr("words.previous")){Task{awaitedit.previousPage()}}.disabled(!edit.canGoBack)"#,
            #"Button(text.tr("words.next")){Task{awaitedit.nextPage()}}.disabled(!edit.canGoForward)"#,
            #"Button(text.tr("words.set_reading")){Task{awaitedit.changeReading()}}.disabled(!edit.canSetReading)"#,
            #"Button(text.tr("words.remove_selected")){edit.askRemove()}.disabled(!edit.canRemove)"#,
            #".onDeleteCommand{edit.askRemove()}"#,
            #"Button(text.tr("mac.words.close")){close()}"#,
            #"TextField("",text:query)"#,
            "edit.setQuery(new)",
            "List(selection:selection)",
            "edit.select(new)",
            #"TextField("",text:$edit.reading)"#,
            ".task{awaitedit.load(from:0)}",
            "AddWordsSheet(add:add,text:text,close:close)",
            "EditWordsSheet(edit:edit,text:text,close:close)",
            "awaitlists.closeMyWordsDialog()",
        ] {
            TestKit.expect(text.contains(squeezed(part)), part)
        }
        // No substitution may change what is typed.
        for setting in ["isAutomaticQuoteSubstitutionEnabled", "isAutomaticDashSubstitutionEnabled",
                        "isAutomaticTextReplacementEnabled", "isAutomaticSpellingCorrectionEnabled", "isRichText"] {
            TestKit.expect(text.contains("view.\(setting)=false"), setting)
        }
        TestKit.expect(!text.contains("TextEditor("))
        for word in ["requestJSON", "SocketBackend", "FakeBackend", "addWords(", "previewWords(", "queryWords(", "removeWords(",
                     "setReading(", "FileManager"] {
            TestKit.expect(!text.contains(word), "MyWordsViews.swift uses \(word)")
        }
    }
}
