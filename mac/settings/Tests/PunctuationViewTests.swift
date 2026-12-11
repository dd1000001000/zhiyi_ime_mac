// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The wiring of the punctuation card and table (App/PunctuationViews.swift), read as text like
// PhraseViewTests.swift. Tests/alerts/ clicks the question and the dialogs' buttons.

import Foundation

@MainActor
func registerPunctuationViewTests() {
    func source(_ name: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + name) }

    TestKit.test("views: the punctuation card, cells and buttons act on their own thing") {
        let text = source("PunctuationViews.swift")
        for wanted in [
            #"Button(text.tr("punct.open")) { Task { await punctuation.open() } }"#,
            #"Text(PunctuationController.status(of: model.document).resolve(text.strings))"#,
            #"Button(text.tr("punct.reset_all")) { punctuation.askResetAll() }"#,
            #".disabled(punctuation.busy || !punctuation.canResetAll)"#,
            #"Button(text.tr("button.cancel")) { punctuation.cancelPressed(byKey: pressedByKey) }"#,
            #"Task { await punctuation.okPressed(byKey: byKey) }"#,
            #"NSApp.currentEvent?.type == .keyDown"#,
            #"ForEach(Punctuation.customKeys, id: \.self)"#,
            #"Button(text.tr("mac.punct.reset_row")) { punctuation.reset(key, nil) }"#,
            #"Button(text.tr("mac.punct.reset_cell")) { punctuation.reset(key, .join) }"#,
            #"Button(text.tr("mac.punct.reset_cell")) { punctuation.reset(key, fullWidth ? .full : .half) }"#,
            #"Button { punctuation.toggleJoin(key) } label: {"#,
            #".disabled(punctuation.isPageKey(key))"#,
            #"Button { punctuation.beginEdit(key, fullWidth: fullWidth) } label: {"#,
            #"valueCell(fullWidth: false)"#, #"valueCell(fullWidth: true)"#,
            #"punctuation.type(new, key: key, fullWidth: fullWidth)"#,
            #".onSubmit { punctuation.endEdit(key: key, fullWidth: fullWidth) }"#,
            #".onKeyPress(keys: [.tab, KeyEquivalent("\u{19}")])"#,
            #"if !now { punctuation.endEdit(key: key, fullWidth: fullWidth) }"#,
            #"Button(text.tr("punct.reset_all"), role: .destructive) { punctuation.resetAll() }"#,
            #"Button(text.tr("button.cancel"), role: .cancel) { punctuation.resetQuestion = nil }"#,
            #"Button(text.tr("button.ok"), role: .cancel) { punctuation.openFailure = nil }"#,
        ] {
            TestKit.expect(text.contains(wanted), "PunctuationViews.swift: \(wanted)")
        }
        // The columns' headers and the hint.
        for key in ["punct.col_key", "punct.col_half", "punct.col_full", "punct.col_join", "punct.table_hint", "punct.hint",
                    "punct.card"] {
            TestKit.expect(text.contains("\"\(key)\""), "\(key) is not shown")
        }
        for word in ["requestJSON", "SocketBackend", "FakeBackend", "FileManager", "Data(", "setPunctuationKeys", "PunctList"] {
            TestKit.expect(!text.contains(word), "PunctuationViews.swift uses \(word)")
        }
    }

    TestKit.test("views: the Advanced page has the punctuation card and its dialogs") {
        let page = source("AdvancedPage.swift")
        TestKit.expect(page.contains("PunctuationSection()"))
        TestKit.expect(page.contains(".modifier(PunctuationDialogs())"))
        TestKit.expect(source("RootView.swift").contains(".environmentObject(files.punctuation)"))
        TestKit.expect(source("SettingsApp.swift").contains("punctuationDefaults: AppResources.punctuationDefaults(arguments: arguments)"))
        let build = readText(TestKit.repositoryRoot + "/mac/package/build_app.sh")
        TestKit.expect(build.contains(#"cp "$root"/data/punctuation.json "$nested/Contents/Resources/ui/""#),
                       "the packaged settings program carries the table of defaults")
    }

    TestKit.test("strings: the punctuation texts of the table and their Mac wording") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for (language, join) in [("zh-CN", "右键单击（或按住 Control 单击）"), ("en-US", "Control-click")] {
            let strings = UIStrings.load(language: language, from: directory)
            TestKit.expect(strings("punct.table_hint").contains(join), "\(language): the Mac hint")
            TestKit.expect(strings("punct.table_hint").contains(strings("punct.join_page_key")),
                           "\(language): the hint says what a page key's cell is")
            for key in ["punct.card", "punct.hint", "punct.reset_all", "punct.reset_all_confirm", "punct.col_key",
                        "punct.col_half", "punct.col_full", "punct.col_join", "punct.join_code", "punct.join_commit",
                        "punct.open", "punct.all_default", "punct.changed", "punct.join_page_key"] {
                TestKit.expectEqual(strings.resolution(of: key).layer, "ui.\(language)", "\(key): the shared text")
            }
        }
    }
}
