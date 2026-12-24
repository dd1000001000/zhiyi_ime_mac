// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The wiring of the backup card and the Word lists page, read from App/BackupViews.swift and
// App/WordListViews.swift (the views are not built into the tests, as for ViewWiringTests): each
// question's buttons make the controller call the question is about (Import imports, Cancel cancels,
// Remove removes the list the question names), every button moves the prompt on, the pages show
// the new sections, and the views reach the IME only through the controllers. A button leaves its
// question before it returns (also in App/DataFolderCard.swift); that the next alert then appears is
// clicked through in Tests/alerts/.

import Foundation

/// One `.alert(` of a view file: the prompt case it is shown for and its buttons' title keys and
/// actions, in order.
struct ScannedAlert {
    let shownFor: String
    let buttons: [(title: String, action: String)]
}

func scanAlerts(_ source: String) -> [ScannedAlert] {
    let reader = SourceReader(source)
    var alerts: [ScannedAlert] = []
    for start in reader.calls("alert", prefix: ".") {
        let open = start + ".alert".utf8.count
        guard let end = reader.close(of: open) else { continue }
        let args = reader.text((open + 1)..<(end - 1))
        let shownFor = firstMatch(#"isPresented:\s*shows\(\.(\w+)\)"#, in: args)?[1] ?? "?"
        let inner = SourceReader(args)
        var buttons: [(String, String)] = []
        for button in inner.calls("Button") {
            let bOpen = button + "Button".utf8.count
            guard let bEnd = inner.close(of: bOpen) else { continue }
            let title = firstMatch(#"^\s*text\.tr\("([^"]+)"\)"#, in: inner.text((bOpen + 1)..<(bEnd - 1)))?[1] ?? "?"
            buttons.append((title, inner.modifiers(after: bEnd).trailingClosure ?? ""))
        }
        alerts.append(ScannedAlert(shownFor: shownFor, buttons: buttons))
    }
    return alerts
}

@MainActor
func registerUserFilesViewTests() {
    func source(_ name: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + name) }

    /// Prompt case -> [(button title key, the call its action must make)].
    typealias Wiring = [String: [(String, String)]]

    func check(_ file: String, _ expected: Wiring) {
        let alerts = scanAlerts(source(file))
        TestKit.expectEqual(alerts.map(\.shownFor).sorted(), expected.keys.sorted(), "\(file): one alert per prompt case")
        for alert in alerts {
            guard let wanted = expected[alert.shownFor] else { continue }
            TestKit.expectEqual(alert.buttons.map(\.title), wanted.map(\.0), "\(file) \(alert.shownFor): the buttons")
            for (button, (title, call)) in zip(alert.buttons, wanted) {
                let action = button.action.filter { !$0.isWhitespace }
                TestKit.expect(action.contains(call.filter { !$0.isWhitespace }),
                               "\(file) \(alert.shownFor): \(title) calls \(call): \(button.action)")
                // The other buttons' calls are not made by this one (swapped actions fail).
                for (otherTitle, otherCall) in wanted where otherTitle != title && otherCall != call {
                    TestKit.expect(!action.contains(otherCall.filter { !$0.isWhitespace }),
                                   "\(file) \(alert.shownFor): \(title) also calls \(otherCall)")
                }
            }
        }
    }

    TestKit.test("views: the alert reader finds each alert's case and buttons (it is not vacuous)") {
        let sample = """
        X()
            .alert(prompt.title, isPresented: shows(.one), actions: {
                // a ) in a comment
                Button(text.tr("a.yes")) { model.yes(")") }
                Button(text.tr("a.no"), role: .cancel) { model.no() }
            }, message: { Text(prompt.message) })
            .alert(prompt.title, isPresented: shows(.two), actions: {
                Button(text.tr("a.ok"), role: .cancel) { model.prompt = nil }
            }, message: { Text("") })
        """
        let alerts = scanAlerts(sample)
        TestKit.expectEqual(alerts.map(\.shownFor), ["one", "two"])
        TestKit.expectEqual(alerts.first?.buttons.map(\.title) ?? [], ["a.yes", "a.no"])
        TestKit.expect(alerts.first?.buttons.first?.action.contains("model.yes") == true)
        TestKit.expect(alerts.last?.buttons.first?.action.contains("model.prompt = nil") == true)
    }

    TestKit.test("views: each backup question's buttons make its own controller call") {
        check("BackupViews.swift", [
            "askPlugins": [("backup.plugins_with", "exportChoosing(plugins: true)"),
                           ("backup.plugins_without", "exportChoosing(plugins: false)"),
                           ("button.cancel", "backup.prompt = nil")],
            "confirmImport": [("mac.backup.import_button", "backup.confirmImport()"), ("button.cancel", "backup.cancelImport()")],
            "backupFirst": [("mac.backup.backup_first_button", "chooseBackupBeforeImport()"),
                            ("mac.backup.import_without_button", "backup.importWithoutBackup()"),
                            ("button.cancel", "backup.cancelImport()")],
            "backupLeftOut": [("backup.import_do", "backup.importWithoutBackup()"), ("button.cancel", "backup.cancelImport()")],
            "exported": [("mac.backup.show_in_finder", "showExported()"), ("button.ok", "backup.prompt = nil")],
            "imported": [("button.ok", "backup.prompt = nil")],
            "packsMissing": [("mac.backup.open_learning_button", "openLearning()"),
                             ("mac.backup.not_now_button", "backup.prompt = nil")],
            "failed": [("button.ok", "backup.prompt = nil")],
        ])
        let text = source("BackupViews.swift")
        TestKit.expect(firstMatch(#"func openLearning\(\)\s*\{\s*backup\.prompt = nil\s*router\.select\(\.learning\)"#, in: text) != nil)
        // OK of "imported" then asks about missing language packs.
        let ok = scanAlerts(text).first { $0.shownFor == "imported" }?.buttons.first
        TestKit.expect(ok?.action.contains("backup.askForMissingPacks()") == true, "OK of imported: \(ok?.action ?? "none")")
        // Back Up First…: a cancelled save dialog cancels the import; a chosen file backs up, then imports.
        TestKit.expect(firstMatch(#"func chooseBackupBeforeImport\(\).*?backup\.backUpFirst\(to: url\).*?else \{\s*backup\.cancelImport\(\)"#,
                                  in: text) != nil, "Back Up First… backs up to the chosen file, a cancelled dialog cancels")
        TestKit.expect(firstMatch(#"func showExported\(\).*?activateFileViewerSelecting.*?backup\.prompt = nil"#, in: text) != nil)
        TestKit.expect(firstMatch(#"func chooseExportFile\(\).*?backup\.export\(to: url\)"#, in: text) != nil)
        // Export… asks about big plugins before the save dialog; an answer leaves the question first.
        TestKit.expect(firstMatch(#"Button\(text\.tr\("backup\.export"\)\) \{ startExport\(\) \}"#, in: text) != nil)
        TestKit.expect(firstMatch(#"func startExport\(\).*?if await backup\.beginExport\(\) \{ chooseExportFile\(\) \}"#, in: text) != nil)
        TestKit.expect(firstMatch(#"func exportChoosing\(plugins: Bool\)\s*\{\s*backup\.choosePlugins\(plugins\).*?chooseExportFile\(\)"#,
                                  in: text) != nil)
        TestKit.expect(text.contains("backup.importedMessage.resolve(text.strings)"), "imported says what the import said")
        TestKit.expect(firstMatch(#"func chooseBackupToImport\(\).*?backup\.beginImport\(from: url\)"#, in: text) != nil)
        // The save dialog proposes the controller's name with the backup prefix, in the remembered folder.
        TestKit.expect(firstMatch(#"proposedName\(prefix: text\.tr\("backup\.file_prefix"\), in: folder\)"#, in: text) != nil)
        TestKit.expect(firstMatch(#"directoryURL = folder"#, in: text) != nil)
    }

    TestKit.test("views: each word list question's buttons make its own controller call") {
        check("WordListViews.swift", [
            "confirmImport": [("mac.wordlists.import_button", "lists.confirmImport()"), ("button.cancel", "lists.cancelImport()")],
            "confirmRemove": [("wordlists.remove", "removeAsked()"), ("button.cancel", "lists.prompt = nil")],
            "confirmRemoveMyWords": [("wordlists.remove", "lists.removeMyWords()"), ("button.cancel", "lists.prompt = nil")],
            "confirmMyWordsImport": [("words.import_do", "lists.confirmMyWordsImport()"), ("button.cancel", "lists.cancelMyWordsImport()")],
            "readings": [("button.ok", "lists.prompt = nil")],
            "notice": [("button.ok", "lists.prompt = nil")],
            "failed": [("button.ok", "lists.prompt = nil")],
        ])
        let text = source("WordListViews.swift")
        // Remove removes the list its question names.
        TestKit.expect(firstMatch(#"func removeAsked\(\).*?case let \.confirmRemove\(id, _\)\? = lists\.prompt.*?lists\.remove\(id\)"#,
                                  in: text) != nil, "Remove removes the id of the question")
        TestKit.expect(firstMatch(#"func chooseFileToImport\(\).*?lists\.beginImport\(from: url\)"#, in: text) != nil)
        // My words to a file and back (Windows 1.8.2): Export only while it has words.
        TestKit.expect(firstMatch(#"func chooseMyWordsExportFile\(\).*?words\.export_file_name.*?text\.tr\("words\.export_header"\).*?lists\.exportMyWords\(to: url, header: header\)"#,
                                  in: text) != nil)
        TestKit.expect(firstMatch(#"func chooseMyWordsFile\(\).*?lists\.beginMyWordsImport\(from: url\)"#, in: text) != nil)
        TestKit.expect(firstMatch(#"if lists\.myWordsHasWords \{\s*Button\(text\.tr\("words\.export"\)\)"#, in: text) != nil)
        // A list's switch and buttons act on that list.
        TestKit.expect(firstMatch(#"let id = list\.id.*?lists\.setEnabled\(id, on\)"#, in: text) != nil)
        TestKit.expect(text.contains("lists.showReadings(list.id)") && text.contains("lists.askRemove(list.id)"))
        TestKit.expect(text.contains("lists.setMyWordsEnabled(on)") && text.contains("lists.askRemoveMyWords()"))
        TestKit.expect(text.contains(".task { await lists.load() }"), "the page loads its lists")
    }

    // A Task runs after the click returned: a prompt that still names the question then gets it
    // asked again, and the result's alert is not presented (Tests/alerts/ shows that).
    TestKit.test("views: a question's button leaves the question before any work is waited for") {
        for file in ["BackupViews.swift", "WordListViews.swift", "DataFolderCard.swift"] {
            let alerts = scanAlerts(source(file))
            TestKit.expect(!alerts.isEmpty, "\(file): no alerts")
            for alert in alerts {
                for button in alert.buttons {
                    TestKit.expect(!button.action.contains("Task"),
                                   "\(file) \(alert.shownFor): \(button.title) starts a task itself: \(button.action)")
                }
            }
        }
        for (file, owner) in [("BackupViews.swift", "backup"), ("WordListViews.swift", "lists")] {
            TestKit.expect(firstMatch(#"func answer\(.*?\{\s*\#(owner)\.prompt = nil\s*Task \{ await work\(\) \}\s*\}"#,
                                      in: source(file)) != nil, "\(file): answer() leaves the prompt, then waits")
        }
        TestKit.expect(firstMatch(#"func removeAsked\(\).*?lists\.prompt else \{ return \}\s*answer \{ await lists\.remove\(id\) \}"#,
                                  in: source("WordListViews.swift")) != nil, "Remove goes through answer()")
        TestKit.expect(firstMatch(#"func chooseBackupBeforeImport\(\)\s*\{\s*backup\.prompt = nil"#,
                                  in: source("BackupViews.swift")) != nil, "Back Up First… leaves the prompt first")
        let card = source("DataFolderCard.swift")
        TestKit.expect(firstMatch(#"func confirmMove\(\).*?flow\.takeConfirmation\(\).*?Task \{ await flow\.move\(confirmed\) \}"#,
                                  in: card) != nil, "the card's OK takes the confirmation before it waits")
        let ok = scanAlerts(card).first { $0.shownFor == "confirm" }?.buttons.first
        TestKit.expect(ok?.action.contains("confirmMove()") == true, "OK of the move: \(ok?.action ?? "no button")")
    }

    TestKit.test("views: the shown question goes with the prompt's own case, and nothing dismisses it by itself") {
        for (file, owner) in [("BackupViews.swift", "backup"), ("WordListViews.swift", "lists")] {
            let text = source(file)
            // shows(_:) is true exactly for the prompt's case; its setter does nothing (the buttons move on).
            TestKit.expect(firstMatch(#"func shows\(_ wanted: Kind\).*?\#(owner)\.prompt\.map \{ kind\(of: \$0\) == wanted \} \?\? false.*?set: \{ _ in \}"#,
                                      in: text) != nil, "\(file): shows(_:)")
            // kind(of:) maps each case to the kind of the same name.
            for match in allMatches(#"case \.(\w+): return \.(\w+)"#, in: text) {
                TestKit.expectEqual(match[1], match[2], "\(file): kind(of:)")
            }
            TestKit.expect(!allMatches(#"case \.(\w+): return \.(\w+)"#, in: text).isEmpty)
        }
    }

    TestKit.test("views: the Dictionaries page has the backup card, Word lists its section, General a place for the data folder") {
        let bodies = pageBodies()
        TestKit.expect(bodies["DictionaryPage"]?.contains("BackupSection()") == true)
        TestKit.expect(bodies["WordListsPage"]?.contains("WordListsSection()") == true)
        TestKit.expect(bodies["WordListsPage"]?.contains("PendingNote()") == false, "the word lists page is no longer a stub")
        TestKit.expect(bodies["GeneralPage"]?.contains("DataFolderCard()") == true, "the data-folder card")
        let root = source("RootView.swift")
        TestKit.expect(root.contains(".environmentObject(files.backup)") && root.contains(".environmentObject(files.wordLists)"))
    }

    TestKit.test("views: the file views reach the IME only through the controllers") {
        for file in ["BackupViews.swift", "WordListViews.swift"] {
            let text = source(file)
            for word in ["requestJSON", "SocketBackend", "FakeBackend", "StagingArea", "exportBackup", "importBackup",
                         "inspectBackup", "importWordList", "previewWordList", "removeWordList", "setWordList(", "FileManager"] {
                TestKit.expect(!text.contains(word), "\(file) uses \(word)")
            }
        }
    }
}
