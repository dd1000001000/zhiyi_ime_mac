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
            #"Button(text.tr("punct.edit")) {"#,
            #"Task { await punctuation.open(language, copySources: sources) }"#,
            #"Text(PunctuationController.status(of: model.document, language: language).resolve(text.strings))"#,
            // Traditional's presets are written at once; "Copy from…" fills the table's draft.
            #"Task { await punctuation.choosePreset(chosen) }"#,
            #"Button(text.tr(InputNames.language(source))) { Task { await punctuation.copy(from: source) } }"#,
            #"text.tr(language == .english ? "punct.col_half_plain" : "punct.col_half")"#,
            #"text.tr(language == .english ? "punct.col_full_plain" : "punct.col_full")"#,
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
        // The columns' headers and the hint (Windows 1.9.0: the row's own words, input_panels.js; the
        // table of Simplified Chinese has no line of its own, punct_drawer.js).
        for key in ["punct.col_key", "punct.col_half", "punct.col_full", "punct.col_join", "punct.table_hint", "input.punct",
                    "input.punct_zh_hans_hint", "punct.card", "input.punct_zh_hant_hint", "input.punct_en_hint", "punct.hint_en",
                    "punct.hint_zh_hant", "punct.copy_from", "input.hant_punct_preset", "input.hant_punct_preset_hint",
                    "input.hant_punct_corner_marks", "input.hant_punct_curly_marks", "input.hant_punct_custom"] {
            TestKit.expect(text.contains("\"\(key)\""), "\(key) is not shown")
        }
        for word in ["requestJSON", "SocketBackend", "FakeBackend", "FileManager", "Data(", "setPunctuationKeys", "PunctList"] {
            TestKit.expect(!text.contains(word), "PunctuationViews.swift uses \(word)")
        }
    }

    // Windows 1.9.0: each language's panel of the Languages & input page has its own punctuation.
    TestKit.test("views: the Languages & input page has the punctuation card and its dialogs") {
        let panels = source("InputPanels.swift")
        TestKit.expect(panels.contains("case .hans:\n            PunctuationSection(language: .hans)"))
        TestKit.expect(panels.contains("PunctuationSection(language: .hant)"))
        TestKit.expect(panels.contains("case .english:\n            PunctuationSection(language: .english)"))
        TestKit.expect(!panels.contains("mac.input.punct_later"), "no placeholder is left")
        TestKit.expect(source("InputPage.swift").contains(".modifier(PunctuationDialogs())"))
        TestKit.expect(!source("AdvancedPage.swift").contains("Punctuation"))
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
