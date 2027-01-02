// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The wiring of the views, read from App/<Name>Page.swift (the views are not built into the tests):
// every control's title goes with its own configuration key (two swapped bindings fail), a control
// is greyed out exactly by the rule of its key (ControlRules), each confirmation dialog does what
// its question says (the right destructive action; the input log is turned on only from its own
// dialog), and the window shows each page for its own sidebar entry.

import Foundation

/// Reads Swift source: balanced brackets, skipping string literals and line comments. Enough for
/// the shape the page files keep (see the note at the top of GeneralPage.swift).
struct SourceReader {
    let bytes: [UInt8]
    init(_ text: String) { bytes = Array(text.utf8) }

    func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

    /// The index after the bracket that closes the one at `open`.
    func close(of open: Int) -> Int? {
        var depth = 0
        var i = open
        var inString = false
        while i < bytes.count {
            let c = bytes[i]
            if inString {
                if c == UInt8(ascii: "\\") { i += 2; continue }
                if c == UInt8(ascii: "\"") { inString = false }
            } else if c == UInt8(ascii: "\"") {
                inString = true
            } else if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                while i < bytes.count, bytes[i] != UInt8(ascii: "\n") { i += 1 }
                continue
            } else if c == UInt8(ascii: "(") || c == UInt8(ascii: "{") || c == UInt8(ascii: "[") {
                depth += 1
            } else if c == UInt8(ascii: ")") || c == UInt8(ascii: "}") || c == UInt8(ascii: "]") {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return nil
    }

    func skipSpace(_ i: Int) -> Int {
        var i = i
        while i < bytes.count, [UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\t")].contains(bytes[i]) { i += 1 }
        return i
    }

    static func isIdentifier(_ c: UInt8) -> Bool {
        (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z")) || (c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z"))
            || (c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9")) || c == UInt8(ascii: "_")
    }

    /// Where `name(` starts as a whole word (not the end of a longer name, not inside a string).
    func calls(_ name: String, prefix: String = "") -> [Int] {
        let needle = Array((prefix + name + "(").utf8)
        var found: [Int] = []
        var i = 0
        var inString = false
        while i + needle.count <= bytes.count {
            let c = bytes[i]
            if inString {
                if c == UInt8(ascii: "\\") { i += 2; continue }
                if c == UInt8(ascii: "\"") { inString = false }
                i += 1
                continue
            }
            if c == UInt8(ascii: "\"") { inString = true; i += 1; continue }
            if c == UInt8(ascii: "/"), i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "/") {
                while i < bytes.count, bytes[i] != UInt8(ascii: "\n") { i += 1 }
                continue
            }
            if Array(bytes[i..<(i + needle.count)]) == needle,
               i == 0 || !SourceReader.isIdentifier(bytes[i - 1]) || !prefix.isEmpty {
                found.append(i)
            }
            i += 1
        }
        return found
    }

    /// The modifiers right after `end` (`.name(args)` chains, after an optional trailing closure).
    func modifiers(after end: Int) -> (trailingClosure: String?, modifiers: [(name: String, args: String)]) {
        var i = skipSpace(end)
        var trailing: String?
        if i < bytes.count, bytes[i] == UInt8(ascii: "{"), let closed = close(of: i) {
            trailing = text(i..<closed)
            i = closed
        }
        var result: [(String, String)] = []
        while true {
            i = skipSpace(i)
            guard i < bytes.count, bytes[i] == UInt8(ascii: ".") else { break }
            var j = i + 1
            while j < bytes.count, SourceReader.isIdentifier(bytes[j]) { j += 1 }
            guard j < bytes.count, bytes[j] == UInt8(ascii: "("), let closed = close(of: j) else { break }
            result.append((text((i + 1)..<j), text((j + 1)..<(closed - 1))))
            i = closed
            let next = skipSpace(i)
            if next < bytes.count, bytes[next] == UInt8(ascii: "{"), let after = close(of: next) {
                // A modifier with a trailing closure (confirmationDialog { buttons }).
                result[result.count - 1].1 += " " + text(next..<after)
                i = after
            }
        }
        return (trailing, result)
    }
}

struct ScannedControl {
    let title: String
    let key: String?
    let bindingText: String
    let disabled: [String]
}

struct ScannedDialog {
    let title: String
    let presented: String
    let content: String
}

func firstMatch(_ pattern: String, in text: String) -> [String]? {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    guard let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<match.numberOfRanges).map { index in
        Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
    }
}

func allMatches(_ pattern: String, in text: String) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
    return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
        (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }
}

func scanControls(_ source: String) -> [ScannedControl] {
    let reader = SourceReader(source)
    var controls: [ScannedControl] = []
    for name in ["Toggle", "HintedToggle", "Picker", "LanguagePicker"] {
        for start in reader.calls(name) {
            let open = start + name.utf8.count
            guard let end = reader.close(of: open) else { continue }
            let args = reader.text((open + 1)..<(end - 1))
            let title = firstMatch(#"^\s*(?:title:\s*)?text\.tr\("([^"]+)"\)"#, in: args)?[1]
                ?? args.prefix { $0 != "(" && $0 != "," }.trimmingCharacters(in: .whitespacesAndNewlines)
            let bindings = allMatches(#"(?:bool|choice|inputStyle|fuzzyRegion|int|member|fontSize|settingsTheme|role|feature|translatorOnly|trace)Binding\("([^"]+)""#, in: args)
            let after = reader.modifiers(after: end)
            controls.append(ScannedControl(title: title, key: bindings.count == 1 ? bindings[0][1] : nil, bindingText: args,
                                           disabled: after.modifiers.filter { $0.name == "disabled" }.map(\.args)))
        }
    }
    return controls
}

func scanDialogs(_ source: String) -> [ScannedDialog] {
    let reader = SourceReader(source)
    var dialogs: [ScannedDialog] = []
    for start in reader.calls("confirmationDialog", prefix: ".") {
        let open = start + ".confirmationDialog".utf8.count
        guard let end = reader.close(of: open) else { continue }
        let args = reader.text((open + 1)..<(end - 1))
        let content = reader.modifiers(after: end).trailingClosure ?? ""
        dialogs.append(ScannedDialog(title: firstMatch(#"^\s*text\.tr\("([^"]+)"\)"#, in: args)?[1] ?? "?",
                                     presented: firstMatch(#"isPresented:\s*\$(\w+)"#, in: args)?[1] ?? "?",
                                     content: content))
    }
    return dialogs
}

/// The page files of App/ (<Name>Page.swift), by the name of their struct.
@MainActor
func pageSources() -> [String: String] {
    let directory = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
    var sources: [String: String] = [:]
    for file in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where file.hasSuffix("Page.swift") {
        sources[String(file.dropLast(".swift".count))] = readText(directory + file)
    }
    return sources
}

/// Each page's struct (from `struct ` on).
@MainActor
func pageBodies() -> [String: String] {
    var bodies: [String: String] = [:]
    for source in pageSources().values {
        for part in source.components(separatedBy: "\nstruct ").dropFirst() {
            let name = String(part.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
            bodies[name] = part
        }
    }
    return bodies
}

/// The section views a page shows that hold controls of the page's own keys, by page: file and
/// struct (the built-in translator's card, with its device, is LearningViews.swift's). The Languages
/// & input page's parts (InputPanels.swift) bind the paths of its rules, not keys: InputPage holds
/// none of their controls.
let pageSections: [String: [(file: String, name: String)]] = [
    "LearningPage": [("LearningViews.swift", "TranslatorModelRows")],
    // Windows 1.9.5, issue #118.
    "VoicePage": [("OwnVoiceViews.swift", "OwnVoiceSection")],
]

/// The struct `name` of App/`file`, up to the next struct.
@MainActor
func sectionBody(_ file: String, _ name: String) -> String {
    let source = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + file)
    guard let start = source.range(of: "\nstruct \(name)") else { return "" }
    let rest = source[start.upperBound...]
    let end = rest.range(of: "\nstruct ")?.lowerBound ?? rest.endIndex
    return String(rest[..<end])
}

/// A page's struct and the section views of its own keys (pageSections).
@MainActor
func pageControlBodies() -> [String: String] {
    var bodies = pageBodies()
    for (page, sections) in pageSections {
        bodies[page, default: ""] += sections.map { "\n" + sectionBody($0.file, $0.name) }.joined()
    }
    return bodies
}

/// All page files, one after the other.
@MainActor
func allPageSources() -> String {
    pageSources().sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
}

@MainActor
func registerViewWiringTests() {

    /// Title (text key, or the expression of a title that is not a text) -> configuration key, per page.
    let expected: [String: [String: String]] = [
        // Windows 1.9.0: the input methods and their settings are on the Languages & input page; the
        // auto-pair switch moved here from the punctuation card.
        "InputPage": [:],
        "GeneralPage": ["general.emoji_candidates": "engine.emoji_candidates", "general.slash_symbols": "engine.slash_symbols",
                        "punct.auto_pair": "punctuation.auto_pair",
                        "general.settings_theme": "ui.settings_theme", "general.language": "ui.language",
                        // Windows 1.9.1 (issue #95): three switches and where the pick goes.
                        "general.laya_rank": "laya.rank", "general.promote_position": "laya.promote_position",
                        "general.laya_compose": "laya.compose", "general.exact_pinyin": "laya.exact_pinyin_first",
                        "general.next_words": "laya.next_words",
                        // Windows 1.9.5.
                        "general.language_notice": "style.language_notice", "general.private_plugins": "plugins.in_private_boxes"],
        "SkinPage": ["general.font_size": "style.font_point", "general.layout": "style.layout",
                     "skin.pinyin_in_box": "style.pinyin_in_candidates", "skin.expand_on_down": "style.expand_on_down",
                     "mac.general.page_size": "engine.page_size"],
        // The voice key and how it is pressed moved to the Voice input page (Windows 1.8.2).
        "KeysPage": ["keys.page_up": "shortcuts.page_up", "keys.page_down": "shortcuts.page_down",
                     "keys.select": "shortcuts.select_second_third"],
        "VoicePage": ["voice.enable": "voice.enable", "keys.voice": "voice.key_mode", "voice.language": "voice.language",
                      "voice.itn": "voice.itn", "voice.text_in_box": "voice.text_in_box", "voice.own": "voice.own_voice"],
        "DictionaryPage": ["dictionary.learning": "engine.candidate_learning"],
        "WordListsPage": [:],
        "PhrasesPage": ["phrases.enable": "phrases.enable", "phrases.builtin_date": "phrases.builtin_date",
                        "phrases.builtin_time": "phrases.builtin_time", "phrases.builtin_week": "phrases.builtin_week"],
        "AdvancedPage": ["advanced.u_mode": "advanced.u_mode", "advanced.v_mode": "advanced.v_mode",
                         // Windows 1.9.6: from the Playground page.
                         "playground.mcp.title": "playground.mcp.enable"],
        "PrivacyPage": ["privacy.experience": "privacy.experience_program", "privacy.collect_input": "privacy.collect_input",
                        "profile.enabled": "profile.enabled",
                        // Windows 1.9.3: the diagnostic log's switch over its mode.
                        "privacy.trace": "diagnostics.trace_mode"],
        // Windows 1.9.3; the methods' switches are McpMethodRow (PlaygroundTests).
        "PlaygroundPage": [:],
        "ProfilePage": [:],
        "AboutPage": [:],
        "LearningPage": ["learning.chinese": "learning.chinese_target", "learning.english": "learning.english_target",
                         "learning.digits_translation": "learning.digits_type_translation",
                         "learning.translator_only": "learning.translator_only",
                         "learning.translator_switch": "learning.translator", "learning.translator_device": "learning.translator_device"],
        // Windows 1.8.2 (models.js paintRow): a row is a menu, the one choice's name, or "No usable
        // model", so the five rows are one view of their own (ModelRoleRow, checked below).
        "ModelsPage": [:],
        "UpdatePage": ["update.notify": "update.notify"],
        // The guide's privacy switches are in GuideViews.swift (GuideTests): the keys stay the
        // Privacy page's.
        "GuidePage": [:],
    ]

    TestKit.test("views: the reader of the page files finds controls, modifiers and dialogs (it is not vacuous)") {
        let sample = """
        struct X: View {
            var body: some View {
                // a comment with a ) and a "
                HintedToggle(title: text.tr("a.b"), hint: text.tr("a.c"), isOn: model.boolBinding("k.one"))
                    .disabled(!model.isEnabled("k.one"))
                Picker(text.tr("a.d"), selection: model.choiceBinding("k.two")) {
                    Text(")(").tag("x")
                }
                .disabled(true)
                .padding()
                Toggle(Label.x(for: y), isOn: model.memberBinding("k.three", member: y))
                Toggle(text.tr("a.e"), isOn: flag)
            }
            .confirmationDialog(text.tr("a.f"), isPresented: $ask, titleVisibility: .visible) {
                Button(text.tr("ok")) { Task { _ = await model.perform(.clearLearningData) } }
            }
        }
        """
        let controls = scanControls(sample)
        TestKit.expectEqual(controls.count, 4)
        let byTitle = Dictionary(controls.map { ($0.title, $0) }, uniquingKeysWith: { a, _ in a })
        TestKit.expectEqual(byTitle["a.b"]?.key, "k.one")
        TestKit.expectEqual(byTitle["a.b"]?.disabled ?? [], [#"!model.isEnabled("k.one")"#])
        TestKit.expectEqual(byTitle["a.d"]?.key, "k.two")
        TestKit.expectEqual(byTitle["a.d"]?.disabled ?? [], ["true"], "after a trailing closure")
        TestKit.expectEqual(byTitle["Label.x"]?.key, "k.three")
        TestKit.expect(byTitle["a.e"] != nil && byTitle["a.e"]?.key == nil, "a binding that is not a call with a key")
        let dialogs = scanDialogs(sample)
        TestKit.expectEqual(dialogs.count, 1)
        TestKit.expectEqual(dialogs.first?.title, "a.f")
        TestKit.expectEqual(dialogs.first?.presented, "ask")
        TestKit.expect(dialogs.first?.content.contains("perform(.clearLearningData)") == true)
    }

    TestKit.test("views: each page is a file of its own, named after it") {
        TestKit.expectEqual(pageSources().keys.sorted(), expected.keys.sorted(), "one file per sidebar page")
        for (name, source) in pageSources() {
            let structs = allMatches(#"\nstruct (\w+)"#, in: source).map { $0[1] }
            TestKit.expectEqual(structs, [name], "\(name).swift holds its page only")
        }
        TestKit.expect(!FileManager.default.fileExists(atPath: TestKit.repositoryRoot + "/mac/settings/Sources/App/Pages.swift"))
    }

    TestKit.test("views: every control's title goes with its own key, and each binds the key literally") {
        let bodies = pageControlBodies()
        for (page, sections) in pageSections {
            for section in sections {
                TestKit.expect(!sectionBody(section.file, section.name).isEmpty, "\(section.file) has \(section.name)")
                TestKit.expect(pageBodies()[page]?.contains("\(section.name)(") == true, "\(page) shows \(section.name)")
            }
        }
        for (name, pairs) in expected {
            guard let body = bodies[name] else {
                TestKit.fail("no struct \(name) in \(name).swift")
                continue
            }
            var found: [String: String] = [:]
            for control in scanControls(body) {
                guard let key = control.key else {
                    TestKit.fail("\(name): the control \"\(control.title)\" has no binding call with a key literal: \(control.bindingText)")
                    continue
                }
                TestKit.expect(found[control.title] == nil, "\(name): two controls titled \(control.title)")
                found[control.title] = key
            }
            TestKit.expectEqual(found, pairs, "title -> key of the controls of \(name)")
            // Two controls of a page never read the same ("Candidates:" twice was a bug of the General page).
            for language in ["zh-CN", "en-US"] {
                let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
                let texts = found.keys.filter { $0.contains(".") && !$0.hasPrefix("FuzzyLayout") }.map { strings($0) }
                TestKit.expectEqual(Set(texts).count, texts.count, "\(name): two controls have the same title in \(language): \(texts.sorted())")
            }
        }
        TestKit.expectEqual(expected.count, PageRegistry.sidebar.count, "every sidebar page is checked")
        // Not a control of its own: the rows of the Models page (ModelRoleRow over each role's
        // plugins.<role> key, and what a choice writes with it: plugins.enable and the paused keys,
        // ModelsTests), the menu of the text before the caret (ContextMenu); the advanced roles' rows are on the Playground page (OwnModelRow); "Use this" of a voice model
        // (voice.model, ModelsController.useVoiceModel). The skin list writes `theme` with a
        // built-in look (SkinLogic.swift, Windows 1.8.3 has no control for it).
        let byRows = ["ModelsPage": ["plugins.enable", "plugins.translate_paused", "plugins.voice_paused"]
            + ModelRole.allCases.map(\.pluginKey.description) + ModelRole.modelsPage.compactMap { $0.contextKey?.description },
                      "VoicePage": ["voice.model"],
                      "SkinPage": ["theme"],
                      // 高级模型: through AdvancedController (AdvancedTests).
                      "AdvancedPage": ConfigSchema.mcpMethods.map(\.key.description),
                      "PlaygroundPage": ConfigSchema.uniSpecs.map(\.key.description),
                      // Written through the page's rules (ConfigModel.writeInput) and, for the saved fuzzy
                      // presets, by "Save as preset" / "Delete preset" of InputPanels.swift.
                      "InputPage": ConfigSchema.inputPageKeys.map(\.description)]
        // The table covers every key a page edits, on its page.
        for info in PageRegistry.sidebar {
            let name = expected.keys.first { $0.lowercased().hasPrefix(info.page.rawValue) } ?? "?"
            TestKit.expectEqual(Set(expected[name]?.values.map { $0 } ?? []).union(byRows[name] ?? []),
                                Set(info.configKeys.map(\.description)),
                                "keys of \(info.page)")
        }
    }

    TestKit.test("views: a control is greyed out exactly by the rule of its key") {
        let source = allPageSources()
        // The section views' controls follow the same rule; their other buttons are not checked here.
        let sections = pageSections.values.flatMap { $0 }.map { "\n" + sectionBody($0.file, $0.name) }.joined()
        var guardedControls = 0
        var guardedInSections = 0
        for control in scanControls(sections) {
            guard let key = control.key else { continue }
            if ControlRules.canBeGreyed(ConfigKey(key)) {
                guardedInSections += 1
                TestKit.expectEqual(control.disabled, [#"!model.isEnabled("\#(key)")"#], "\(control.title) (\(key))")
            } else {
                TestKit.expectEqual(control.disabled, [], "\(control.title) (\(key)) is never greyed out")
            }
        }
        TestKit.expectEqual(guardedInSections, 1, "the translator's device")
        for control in scanControls(source) {
            guard let key = control.key else { continue }
            if ControlRules.canBeGreyed(ConfigKey(key)) {
                guardedControls += 1
                TestKit.expectEqual(control.disabled, [#"!model.isEnabled("\#(key)")"#], "\(control.title) (\(key))")
            } else {
                TestKit.expectEqual(control.disabled, [], "\(control.title) (\(key)) is never greyed out")
            }
        }
        TestKit.expectEqual(guardedControls, 15,
                            "Down expands (horizontal only), three phrases, the five recommendation controls, "
                            + "digits type the translation, the translation and voice switches (R3), no language packs (1.9.5), the language and digits of voice input")
        // The model rows: each binds its own key and is greyed by its rule (ControlRules.isModelRow).
        let row = sectionBody("ModelsViews.swift", "ModelRoleRow")
        TestKit.expect(row.contains("Picker(text.tr(role.titleKey), selection: model.roleBinding(role.pluginKey.description))"), row)
        TestKit.expect(row.contains(".disabled(!model.isEnabled(role.pluginKey.description))"))
        let context = sectionBody("ModelsViews.swift", "ContextMenu")
        TestKit.expect(context.contains("models.choosesContext(role)") && context.contains("model.contextBinding(key)"), context)
        TestKit.expect(ModelRole.allCases.allSatisfy { ControlRules.canBeGreyed($0.pluginKey) })
        // No other `.disabled` (a container greyed out by hand) and no direct reads of a guard key for it.
        TestKit.expectEqual(SourceReader(source).calls("disabled", prefix: ".").count, guardedControls, "every .disabled is a control's")
    }

    TestKit.test("views: each confirmation dialog does what it asks, and nothing else does it") {
        let bodies = pageBodies()
        let source = allPageSources()
        struct Expect { let page: String; let performs: [String]; let turnsOnInputLog: Bool }
        let dialogs: [String: Expect] = [
            "dictionary.clear_confirm": Expect(page: "DictionaryPage", performs: [".clearLearningData"], turnsOnInputLog: false),
            "privacy.delete_confirm": Expect(page: "PrivacyPage", performs: [".deleteExperienceRecords"], turnsOnInputLog: false),
            "privacy.input_confirm": Expect(page: "PrivacyPage", performs: [], turnsOnInputLog: true),
            "privacy.clear_profile_confirm": Expect(page: "PrivacyPage", performs: [".clearProfileStats"], turnsOnInputLog: false),
        ]
        let turnOn = #"model.set("privacy.collect_input", .bool(true))"#
        var seen: Set<String> = []
        for (name, body) in bodies {
            for dialog in scanDialogs(body) {
                guard let want = dialogs[dialog.title] else {
                    TestKit.fail("\(name): a dialog nobody expects: \(dialog.title)")
                    continue
                }
                seen.insert(dialog.title)
                TestKit.expectEqual(name, want.page, "the page of \(dialog.title)")
                TestKit.expectEqual(allMatches(#"perform\((\.\w+)\)"#, in: dialog.content).map { $0[1] }, want.performs,
                                    "what \(dialog.title) performs")
                TestKit.expectEqual(dialog.content.contains(turnOn), want.turnsOnInputLog, "\(dialog.title) and the input log")
                // The dialog is opened by its page.
                TestKit.expect(body.contains("\(dialog.presented) = true"), "\(name): nothing opens \(dialog.title)")
                if want.turnsOnInputLog {
                    let toggle = scanControls(body).first { $0.key == "privacy.collect_input" }
                    TestKit.expect(toggle?.bindingText.contains("confirm: { \(dialog.presented) = true }") == true,
                                   "the input log switch opens \(dialog.title) instead of turning itself on")
                }
            }
        }
        TestKit.expectEqual(seen, Set(dialogs.keys), "every dialog is there")
        // Nothing outside the dialogs performs an action, writes a key directly or talks to the backend.
        TestKit.expectEqual(SourceReader(source).calls("perform").count, 3, "the three actions, each in its dialog")
        TestKit.expectEqual(SourceReader(source).calls("set", prefix: "model.").count, 1, "the input log, in its dialog")
        TestKit.expect(!source.contains("backend."), "a page goes through the model (it reports failures)")
    }

    TestKit.test("views: the import dialogs choose files only, as on Windows") {
        // The models' packages are imported on the Learning and Voice input pages (one dialog,
        // LearningViews.swift); the Models page imports plugins.
        for (file, types) in [("SkinViews.swift", "[.zip]"), ("LearningViews.swift", "[.zip, .json]"),
                              ("ModelsViews.swift", "[.zip]")] {
            let source = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/" + file)
            let panels = source.components(separatedBy: "NSOpenPanel()").dropFirst()
                .map { $0.components(separatedBy: "runModal()")[0] }
                .filter { $0.contains("allowedContentTypes = \(types)\n") }
            TestKit.expectEqual(panels.count, 1, "\(file): one dialog for \(types)")
            TestKit.expect(panels.allSatisfy { $0.contains("canChooseDirectories = false") }, "\(file): no folders")
        }
    }

    TestKit.test("views: the window shows each page for its own sidebar entry") {
        let root = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/RootView.swift")
        for (page, name) in [("input", "InputPage"), ("general", "GeneralPage"), ("skin", "SkinPage"), ("keys", "KeysPage"),
                             ("dictionary", "DictionaryPage"), ("wordlists", "WordListsPage"), ("phrases", "PhrasesPage"),
                             ("advanced", "AdvancedPage"), ("privacy", "PrivacyPage"), ("about", "AboutPage"),
                             ("learning", "LearningPage"), ("models", "ModelsPage"), ("voice", "VoicePage"), ("update", "UpdatePage"),
                             ("guide", "GuidePage"), ("playground", "PlaygroundPage"), ("profile", "ProfilePage")] {
            TestKit.expect(root.contains("case .\(page): \(name)()"), "RootView shows \(name) for .\(page)")
        }
        TestKit.expect(root.contains("case .ready: pageView(router.selection)"), "the ready window shows the selected page")
    }
}
