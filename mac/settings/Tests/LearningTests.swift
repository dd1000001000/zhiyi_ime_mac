// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Learning page: its keys and the rules by which they move together (Core/SchemaLearning.swift),
// its menus, preview, events and translator controls (Core/LearningLogic.swift), and the preview's
// pack reader (Core/GlossaryReader.swift), also against the engine's own (Tests/interop/pack_oracle.cc).

import Darwin
import Foundation

/// A pack file as engine/include/cxxime/glossary.h describes it. `senses` are (part of speech,
/// translation); the entries are sorted by their key's bytes, as the pack builder does.
private func pack(_ source: String, _ target: String,
                  _ entries: [(key: String, primary: Bool, senses: [(UInt8, String)])]) -> Data {
    func le(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    func code(_ text: String) -> [UInt8] { Array(text.utf8) + [UInt8](repeating: 0, count: 8 - text.utf8.count) }
    let sorted = entries.sorted { Array($0.key.utf8).lexicographicallyPrecedes(Array($1.key.utf8)) }
    var blob: [UInt8] = []
    var index: [UInt8] = []
    for entry in sorted {
        index += le(blob.count, 4)
        blob += Array(entry.key.utf8) + [0]
        index += le(blob.count, 4)
        blob.append(entry.primary ? 1 : 0)
        for (pos, text) in entry.senses { blob += [pos] + Array(text.utf8) + [0] }
        blob.append(0xFF)
    }
    var out: [UInt8] = Array("ZYGLOSS\0".utf8)
    out += le(1, 2) + le(0, 2) + le(3, 4)
    out += code(source) + code(target)
    out += le(sorted.count, 4) + le(20261208, 4)
    out += [UInt8](repeating: 0, count: 32)
    out += le(96, 4) + le(96 + index.count, 4) + le(blob.count, 4)
    out += [UInt8](repeating: 0, count: 96 - out.count)
    return Data(out + index + blob)
}

private let chineseSample = pack("zh", "en", [
    ("时间\tshi:jian", true, [(1, "time"), (1, "period"), (2, "to time"), (3, "a fourth is not read")]),
    ("事件\tshi:jian", true, [(1, "event")]),
    // Two readings: the second in byte order is the common one.
    ("行\thang", false, [(1, "row")]),
    ("行\txing", true, [(2, "to walk"), (0, "OK")]),
    // No common reading: the first.
    ("重\tchong", false, [(7, "again")]),
    ("重\tzhong", false, [(3, "heavy")]),
    ("时间表\tshi:jian:biao", true, [(1, "timetable")]),
    ("odd\tx", true, [(200, "unknown part of speech")]),
])

private let englishSample = pack("en", "zh", [
    ("light", true, [(1, "光"), (3, "轻的")]), ("lights", true, [(1, "灯光")]), ("lighting", true, [(1, "照明")]),
    ("straße", true, [(0, "街道")]), ("café", true, [(1, "咖啡馆")]),
])

private let chineseQueries: [(String, String)] = [
    ("时间", "shi:jian"), ("时间", ""), ("时间", "shi:jian:x"), ("事件", "shi:jian"), ("行", "hang"), ("行", "xing"),
    ("行", ""), ("行", "hen"), ("重", ""), ("重", "zhong"), ("时", ""), ("时间表", ""), ("没有", ""), ("", ""),
    ("odd", "x"), ("时间\tshi:jian", ""), ("龟", ""),
]

private let englishQueries: [(String, String)] = [
    ("light", ""), ("LIGHT", ""), ("Lights", ""), ("lighting", ""), ("ligh", ""), ("lightss", ""), ("straße", ""),
    ("STRAßE", ""), ("STRAẞE", ""), ("café", ""), ("CAFÉ", ""), ("zzz", ""), ("a", ""), ("", ""), ("light", "any"),
]

/// What the reader says, written as the oracle writes it (--lookup).
private func answers(_ data: Data, _ queries: [(String, String)]) -> String {
    guard let reader = GlossaryReader(data) else { return "closed\n" }
    var out = "open \(reader.source) \(reader.target)\n"
    for (text, syllables) in queries {
        let line = reader.lookup(text, syllables: syllables)
            .map { "\($0.pos):" + $0.text.utf8.map { String(format: "%02x", $0) }.joined() }.joined(separator: " ")
        out += (line.isEmpty ? "-" : line) + "\n"
    }
    return out
}

/// The oracle's answers, each translation decoded as the reader decodes it (bytes that are not
/// UTF-8 become U+FFFD there).
private func oracleAnswers(_ oracle: String, _ file: URL, _ queries: [(String, String)]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: oracle)
    process.arguments = ["--lookup", file.path]
    // The queries in a file beside the pack: their bytes reach the program as they are.
    let input = file.deletingLastPathComponent().appendingPathComponent("queries")
    writeData(Data(queries.map { $0.0 + "\n" + $0.1 + "\n" }.joined().utf8), to: input)
    guard let handle = try? FileHandle(forReadingFrom: input) else { return "no queries" }
    defer { try? handle.close() }
    process.standardInput = handle
    let pipe = Pipe()
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return "could not run" }
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    if process.terminationStatus != 0 { return "status \(process.terminationStatus)" }
    func decoded(_ sense: Substring) -> String {
        guard let colon = sense.firstIndex(of: ":") else { return String(sense) }
        let hex = Array(sense[sense.index(after: colon)...].utf8)
        let bytes = stride(from: 0, to: hex.count - 1, by: 2).map {
            UInt8(String(decoding: hex[$0..<$0 + 2], as: UTF8.self), radix: 16) ?? 0
        }
        return String(sense[...colon]) + String(decoding: bytes, as: UTF8.self).utf8.map { String(format: "%02x", $0) }.joined()
    }
    return output.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { number, line in
        number == 0 || line == "-" ? String(line) : line.split(separator: " ").map(decoded).joined(separator: " ")
    }.joined(separator: "\n")
}

private func senses(_ data: Data, _ text: String, _ syllables: String = "") -> String {
    GlossSense.line(GlossaryReader(data)?.lookup(text, syllables: syllables) ?? [])
}

/// A data folder with the packs given, and the page's two objects over it.
@MainActor
private struct Page {
    let fixture: Fixture
    let data: URL
    let packs: PackController
    let learning: LearningController
    var model: ConfigModel { fixture.model }

    static func make(_ files: [(String, Data)] = [], hasTranslator: Bool = true, translatorInstalled: Bool = false,
                     initial: JSONValue = ConfigSchema.defaultDocument(), load: Bool = true) async -> Page {
        let fixture = await Fixture.make(initial: initial)
        let data = makeTemporaryDirectory("learning")
        for (id, bytes) in files { writeData(bytes, to: data.appendingPathComponent("glossary/\(id).gloss")) }
        if translatorInstalled {
            writeData(Data(#"{"version":5,"dir":"v5","model":"m.gguf","prompt":"zhiyi-mt-1"}"#.utf8),
                      to: data.appendingPathComponent("translator/translator.json"))
            writeData(Data("model".utf8), to: data.appendingPathComponent("translator/v5/m.gguf"))
        }
        let packs = PackController(folder: PackFolder(data), application: PackApplication(), appVersion: "1.7.4")
        let learning = LearningController(model: fixture.model, packs: packs, hasTranslator: hasTranslator)
        if load { await packs.load() }
        return Page(fixture: fixture, data: data, packs: packs, learning: learning)
    }

    func string(_ key: String) -> String { model.string(key) }
    func bool(_ key: String) -> Bool { model.bool(key) }
    /// The patches sent so far.
    func sent() async -> [String] {
        await fixture.settle()
        return await fixture.patches()
    }
}

@MainActor
func registerLearningTests() {
    TestKit.test("learning: the translator for everything needs no language pack (Windows 1.9.5, #125)") {
        let on: JSONValue = ConfigSchema.defaultDocument()
        let none = await Page.make()
        TestKit.expect(!none.model.isEnabled("learning.translator_only"))
        TestKit.expectEqual(none.learning.translatorOnlyHint, "learning.translator_only_needs_model")
        let page = await Page.make(translatorInstalled: true, initial: on)
        TestKit.expectEqual(page.learning.translatorOnlyHint, "learning.translator_only_needs_on")
        TestKit.expect(!page.model.isEnabled("learning.translator_only"))
        TestKit.expectEqual(page.learning.targetHint, .key("learning.need_lang_pack"))
        page.model.set("learning.translator", .bool(true))
        page.model.set("learning.translator_device", .string("cpu"))
        TestKit.expect(page.model.isEnabled("learning.translator_only") && page.learning.translatorOnlyHint == "learning.translator_only_desc")
        TestKit.expect(!page.learning.translatorHasAll)
        let binding = page.model.translatorOnlyBinding("learning.translator_only")
        binding.wrappedValue = true
        TestKit.expect(page.learning.translatorHasAll && binding.wrappedValue)
        // Every language can be chosen, without a mark; nothing asks for a pack.
        @MainActor func menu() -> [LanguageChoice] {
            LearningMenus.languages(source: "zh", selected: "", installed: page.packs.installedTargets(of: "zh"), ready: true,
                                    byTranslator: page.learning.translatorHasAll, translationOff: !page.learning.translationOn)
        }
        TestKit.expect(menu().allSatisfy(\.enabled) && menu()[1].title == .joined([.key("lang.en")], separator: ""), "\(menu())")
        TestKit.expectEqual(page.learning.targetHint, .key("learning.need_target"))
        page.model.set("learning.chinese_target", .string("ja"))
        page.model.set("learning.digits_type_translation", .bool(true))
        TestKit.expect(page.learning.missingPacks.isEmpty && page.learning.targetHint == nil)
        // A removed pack takes nothing away.
        page.learning.handle(.removed(.glossary("zh-ja")))
        TestKit.expectEqual(page.string("learning.chinese_target"), "ja")
        // Translation off: it reads as off, its languages stay, marked so.
        page.model.set("learning.translator", .bool(false))
        TestKit.expect(!binding.wrappedValue && page.bool("learning.translator_only") && page.learning.translatorHasAll)
        TestKit.expectEqual(menu()[1].title, .joined([.key("lang.en"), .key("learning.target_translate_off")], separator: ""))
        page.model.set("learning.translator", .bool(true))
        // Off: a language without its pack goes, and the number keys with it.
        binding.wrappedValue = false
        TestKit.expectEqual(page.string("learning.chinese_target"), "")
        TestKit.expect(!page.bool("learning.digits_type_translation"))
        // One with its pack stays.
        let packed = await Page.make([("zh-en", chineseSample)], translatorInstalled: true, initial: on)
        packed.model.set("learning.translator", .bool(true))
        packed.model.set("learning.chinese_target", .string("en"))
        packed.model.translatorOnlyBinding("learning.translator_only").wrappedValue = true
        packed.model.translatorOnlyBinding("learning.translator_only").wrappedValue = false
        TestKit.expectEqual(packed.string("learning.chinese_target"), "en")
    }

    TestKit.test("learning: the languages, devices and names are the engine's and the Windows program's") {
        let engine = readText(TestKit.repositoryRoot + "/engine/src/glossary.cc")
        for (source, name, targets) in [("zh", "chinese", ConfigSchema.chineseTargets), ("en", "english", ConfigSchema.englishTargets)] {
            let list = firstMatch("std::vector<std::string> \(name) = \\{([^}]*)\\}", in: engine)?[1] ?? ""
            TestKit.expectEqual(targets, [""] + allMatches(#""([a-z]+)""#, in: list).map { $0[1] }, "targets of \(source)")
        }
        let header = readText(TestKit.repositoryRoot + "/engine/include/cxxime/machine_translation.h")
        TestKit.expectEqual(ConfigSchema.translatorDevices,
                            ["kMetalDevice", "kCpuDevice"].map { firstMatch("\($0)\\[\\] = \"([a-z]+)\"", in: header)?[1] ?? "?" })
        // The parts of speech, as the engine labels them.
        let order = allMatches(#"\n    k(\w+)( = 0)?,"#, in: readText(TestKit.repositoryRoot + "/engine/include/cxxime/glossary.h")).map { $0[1] }
        let labels = Dictionary(allMatches(#"case GlossPos::k(\w+): return "([a-z.]+)";"#, in: engine).map { ($0[1], $0[2]) },
                                uniquingKeysWith: { a, _ in a })
        TestKit.expectEqual(order.count, 14, "\(order)")
        TestKit.expectEqual((0..<15).map { GlossSense(pos: UInt8($0), text: "").label }, order.map { labels[$0] ?? "" } + [""])
        // The names in their own writing (native_name; the file is UTF-8).
        let windows = readText(TestKit.repositoryRoot + "/settings/editor_learning_panel.cc")
        let names = allMatches(#"code == "([a-z]+)"\) return L"([^"]+)";"#, in: windows)
        TestKit.expect(names.count >= 7, "\(names)")
        for name in names { TestKit.expectEqual(LearningMenus.nativeName(name[1]), name[2], name[1]) }
        for code in ConfigSchema.chineseTargets + ConfigSchema.englishTargets where !code.isEmpty {
            TestKit.expect(!LearningMenus.nativeName(code).isEmpty, code)
        }
    }

    // Windows 1.8.2 dropped "a language makes the window vertical" (config.cc load, learning.js):
    // the horizontal window shows the translations under the candidates now, so the layout stays.
    TestKit.test("learning: the horizontal preview keeps a part of speech and ' · ' with their words") {
        let nbsp = "\u{00A0}"
        TestKit.expectEqual(GlossPreview.keptTogether("n. time · v. to time"),
                            "n.\(nbsp)time\(nbsp)· v.\(nbsp)to time")
        TestKit.expectEqual(GlossPreview.keptTogether("time"), "time")
        TestKit.expectEqual(GlossPreview.keptTogether("时间 · 时候"), "时间\(nbsp)· 时候")
    }

    TestKit.test("learning: choosing a language leaves the layout as it is") {
        let initial = ConfigSchema.defaultDocument().setting(["style", "layout"], to: .string("horizontal"))
        let page = await Page.make(initial: initial)
        page.model.set("learning.chinese_target", .string("en"))
        TestKit.expectEqual(page.string("style.layout"), "horizontal")
        TestKit.expectEqual(await page.sent(), [#"{"learning":{"chinese_target":"en"}}"#])
        page.model.set("learning.chinese_target", .string(""))
        TestKit.expectEqual(await page.sent().last, #"{"learning":{"chinese_target":""}}"#)
        // The engine no longer makes the layout vertical when it reads a language (config.cc).
        let loader = readText(TestKit.repositoryRoot + "/engine/src/config.cc")
        TestKit.expect(!loader.isEmpty && !loader.contains(#"config.layout = "vertical""#), "config.cc")
    }

    TestKit.test("learning: the digits option goes off when neither language is translated, and only then") {
        let page = await Page.make()
        TestKit.expect(!page.model.isEnabled("learning.digits_type_translation"), "nothing to type")
        page.model.set("learning.chinese_target", .string("en"))
        page.model.set("learning.english_target", .string("zh"))
        TestKit.expect(page.model.isEnabled("learning.digits_type_translation"))
        page.model.set("learning.digits_type_translation", .bool(true))
        page.model.set("learning.chinese_target", .string(""))
        TestKit.expect(page.bool("learning.digits_type_translation"), "English is still translated")
        TestKit.expect(page.model.isEnabled("learning.digits_type_translation"))
        page.model.set("learning.english_target", .string(""))
        TestKit.expect(!page.bool("learning.digits_type_translation"))
        TestKit.expect(!page.model.isEnabled("learning.digits_type_translation"))
        // A stored combination is left as it is until a language is chosen.
        let stored = await Page.make(initial: ConfigSchema.defaultDocument().setting(["learning", "digits_type_translation"], to: .bool(true)))
        stored.model.set("learning.chinese_target", .string(""))
        TestKit.expect(stored.bool("learning.digits_type_translation"))
        TestKit.expectEqual(await stored.sent(), [])
    }

    TestKit.test("learning: turning the translator on names a device this Mac has; a named one stays") {
        for (device, expected) in [("", "metal"), ("NVIDIA GeForce RTX 3060", "metal"), ("cpu", "cpu"), ("metal", "metal")] {
            var initial = ConfigSchema.defaultDocument()
            initial = initial.setting(["learning", "translator_device"], to: .string(device))
            let page = await Page.make(translatorInstalled: true, initial: initial)
            // Nothing is changed by loading: a Windows card name stays in the file.
            TestKit.expectEqual(page.string("learning.translator_device"), device)
            TestKit.expectEqual(await page.sent(), [], device)
            page.model.set("learning.translator", .bool(true))
            TestKit.expectEqual(page.string("learning.translator_device"), expected, device)
            let patch = device == expected ? #"{"learning":{"translator":true}}"#
                : #"{"learning":{"translator":true,"translator_device":"metal"}}"#
            TestKit.expectEqual(await page.sent(), [patch], device)
            page.model.set("learning.translator", .bool(false))
            TestKit.expectEqual(page.string("learning.translator_device"), expected, "turning it off keeps the device")
        }
    }

    TestKit.test("learning: the translator's switch and device are usable with a model and the program, and not else") {
        for (hasTranslator, installed) in [(true, true), (true, false), (false, true), (false, false)] {
            let page = await Page.make(hasTranslator: hasTranslator, translatorInstalled: installed)
            let usable = hasTranslator && installed
            TestKit.expectEqual(page.model.translatorCheck(), usable, "\(hasTranslator) \(installed)")
            TestKit.expect(!page.model.isEnabled("learning.translator_device"), "the switch is off")
            page.model.set("learning.translator", .bool(true))
            TestKit.expectEqual(page.model.isEnabled("learning.translator_device"), usable, "\(hasTranslator) \(installed)")
            TestKit.expectEqual(page.learning.translatorNote, hasTranslator ? nil : .key("mac.learning.no_translator"))
            TestKit.expect(page.learning.canImport, "a language pack can come without the program")
            TestKit.expectEqual(page.learning.canPressTranslator, hasTranslator, "download or check")
            TestKit.expectEqual(page.learning.canRemoveTranslator, installed, "what was downloaded can always go")
        }
        // A switch that is on with a device from elsewhere: the card says why nothing is translated.
        var initial = ConfigSchema.defaultDocument()
        initial = initial.setting(["learning", "translator"], to: .bool(true))
            .setting(["learning", "translator_device"], to: .string("Radeon"))
        let page = await Page.make(translatorInstalled: true, initial: initial)
        TestKit.expectEqual(page.learning.translatorNote, .key("mac.learning.device_needed"))
        page.model.set("learning.translator_device", .string("cpu"))
        TestKit.expectEqual(page.learning.translatorNote, nil)
        // Before the packs are read nothing is known to be installed.
        let unread = await Page.make(translatorInstalled: true, load: false)
        TestKit.expect(!unread.model.translatorCheck())
    }

    TestKit.test("learning: whether the input method around the program has the translator") {
        let root = makeTemporaryDirectory("host").appendingPathComponent("Zhiyi.app", isDirectory: true)
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let settings = contents.appendingPathComponent("Helpers/ZhiyiSettings.app", isDirectory: true)
        writeData(Data("x".utf8), to: settings.appendingPathComponent("Contents/x"))
        let host = InputMethodHost(url: root, bundleIdentifier: "test.ime", channel: "")
        let application = PackApplication(settingsBundle: settings)
        TestKit.expectEqual(application.builtinGlossaries?.standardizedFileURL.path,
                            contents.appendingPathComponent("Resources/data/glossary").standardizedFileURL.path)
        TestKit.expect(!LearningController.hasTranslator(host: host, application: application), "no llama-server")
        let server = contents.appendingPathComponent("Helpers/llama-server")
        writeData(Data("#!/bin/sh\n".utf8), to: server)
        chmod(server.path, 0o644)
        TestKit.expect(!LearningController.hasTranslator(host: host, application: application), "not executable")
        chmod(server.path, 0o755)
        TestKit.expect(LearningController.hasTranslator(host: host, application: application))
        // Not inside an input method: it cannot tell, and does not grey.
        TestKit.expect(LearningController.hasTranslator(host: nil, application: PackApplication()))
    }

    TestKit.test("learning views: the buttons are greyed by the controller's rules, and the page reads the packs") {
        // SwiftUI draws these buttons itself: no test can click them or ask whether they are greyed.
        let app = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        let views = readText(app + "LearningViews.swift")
        for (what, rule) in [("download and check", ".disabled(!learning.canPressTranslator)"),
                             ("remove", ".disabled(!learning.canRemoveTranslator)"),
                             ("the one import of the page", ".disabled(!packs.ready || !learning.canImport)"),
                             ("check all", ".disabled(!packs.ready || !packs.canCheckAll)"),
                             ("a row that is checking or waits for a package", ".disabled(!packs.canPress(row))")] {
            TestKit.expectEqual(views.components(separatedBy: rule).count, 2, what)
        }
        for call in ["packs.press(.glossary(row.id))", "packs.askRemove(.glossary(row.id))", "packs.press(.translator)",
                     "packs.askRemove(.translator)", "packs.checkAllPacks()", "chooseOfflinePackage(.learning,"] {
            TestKit.expectEqual(views.components(separatedBy: call).count, 2, call)
        }
        let page = readText(app + "LearningPage.swift")
        // The built-in translator's card is on the Learning page since Windows 1.8.2 (learning.js), with
        // the translation switch, which goes through the Models page's rules (R3, R7).
        for part in ["LanguagePackSection()", "GlossPreviewView()", "LearningNotes()", "TranslatorModelRows()",
                     "model.featureBinding(\"learning.translator\")", ".disabled(!model.isEnabled(\"learning.translator\"))",
                     "ModelUsingLine(role: .translate)", ".modifier(LearningAlerts())", ".task { await packs.load() }"] {
            TestKit.expect(page.contains(part), part)
        }
        TestKit.expect(!readText(app + "ModelsPage.swift").contains("TranslatorModelRows()"), "not on the Models page any more")
        // The data folder is not moved while something is being fetched into it.
        TestKit.expectEqual(readText(app + "DataFolderCard.swift").components(separatedBy: ".disabled(!flow.canChange || packs.isBusy)").count, 2)
        let window = readText(app + "SettingsApp.swift")
        TestKit.expect(window.contains("await context.files.packs.load()"), "the built-in packs are seeded when the program opens")
        TestKit.expect(window.contains("LearningController.hasTranslator(host:"), "the real window asks for the translator")
        TestKit.expect(window.contains("PackApplication(settingsBundle:"), "the packs of the application")
    }

    TestKit.test("learning menus: a language without its pack is greyed, and a stored choice stays chosen") {
        func list(_ selected: String, _ installed: [String], _ ready: Bool) -> [String] {
            LearningMenus.languages(source: "zh", selected: selected, installed: installed, ready: ready)
                .map { "\($0.code)\($0.enabled ? "+" : "-")" }
        }
        TestKit.expectEqual(list("", ["en", "ja"], true), ["+", "en+", "ja+", "ko-", "fr-", "de-", "es-", "ru-"])
        TestKit.expectEqual(list("ko", ["en"], true), ["+", "en+", "ja-", "ko-", "fr-", "de-", "es-", "ru-"], "ko stays listed")
        TestKit.expectEqual(list("en", ["en"], false), ["+", "en-", "ja-", "ko-", "fr-", "de-", "es-", "ru-"])
        TestKit.expectEqual(list("xx", [], true).last, "xx-", "a value from elsewhere has an entry")
        let ready = LearningMenus.languages(source: "en", selected: "", installed: ["zh"], ready: true)
        TestKit.expectEqual(ready.map(\.code), ConfigSchema.englishTargets)
        TestKit.expectEqual(ready[0].title, .key("learning.off"))
        TestKit.expectEqual(ready[1].title, .key("lang.zh"))
        TestKit.expectEqual(ready[2].title, .joined([.key("lang.ja"), .key("learning.not_downloaded")], separator: ""))
        TestKit.expectEqual(LearningMenus.languages(source: "en", selected: "", installed: [], ready: false)[2].title,
                            .key("lang.ja"), "nothing is said to be missing before the folder is read")

        TestKit.expectEqual(LearningMenus.devices(selected: "metal").map(\.value), ["metal", "cpu"])
        TestKit.expectEqual(LearningMenus.devices(selected: "cpu").map(\.value), ["metal", "cpu"])
        TestKit.expectEqual(LearningMenus.devices(selected: "").map(\.value), ["", "metal", "cpu"])
        TestKit.expectEqual(LearningMenus.devices(selected: "")[0].title, .key("mac.learning.device_none"))
        let card = LearningMenus.devices(selected: "Intel(R) Arc")
        TestKit.expectEqual(card.map(\.value), ["Intel(R) Arc", "metal", "cpu"])
        TestKit.expectEqual(card[0].title, .key("mac.learning.device_other", args: ["Intel(R) Arc"]))
    }

    TestKit.test("learning events: what a download or removal changes in the settings") {
        let page = await Page.make()
        page.model.set("learning.chinese_target", .string("ja"))
        page.model.set("learning.english_target", .string("zh"))
        for event in [PackEvent.installed(.glossary("zh-en")), .removed(.glossary("zh-en")), .removed(.glossary("en-ja")),
                      .removed(.voice(.senseVoice)), .installed(.voice(.qwen))] {
            page.learning.handle(event)
        }
        TestKit.expectEqual(page.string("learning.chinese_target"), "ja")
        TestKit.expectEqual(page.string("learning.english_target"), "zh")
        TestKit.expect(!page.bool("learning.translator"))
        page.learning.handle(.removed(.glossary("zh-ja")))
        TestKit.expectEqual(page.string("learning.chinese_target"), "")
        TestKit.expectEqual(page.string("learning.english_target"), "zh", "the other direction stays")
        page.learning.handle(.removed(.glossary("en-zh")))
        TestKit.expectEqual(page.string("learning.english_target"), "")

        // Windows 1.8.2 (R5): a download turns nothing on and chooses nothing; a removed model is the
        // Models page's rule (R6, ModelsTests).
        let before = await page.sent()
        page.learning.handle(.installed(.translator))
        page.learning.handle(.removed(.translator))
        TestKit.expect(!page.bool("learning.translator"))
        TestKit.expectEqual(page.string("learning.translator_device"), "")
        TestKit.expectEqual(await page.sent(), before)

        let without = await Page.make(hasTranslator: false)
        without.learning.handle(.installed(.translator))
        TestKit.expect(!without.bool("learning.translator"))
        TestKit.expectEqual(await without.sent(), [])
    }

    // Windows 1.8.2 (R5, web_api_models.cc): a downloaded or imported model is not turned on; the
    // switch stays as it was (the 1.8.0 rule "downloaded to be used" and its switch-off memory are gone).
    TestKit.test("learning events: a downloaded or imported model leaves the switch as it was") {
        let release = TestRelease()
        defer { release.server.stop() }
        let bytes = testBytes(4000)
        @MainActor func publish(_ version: Int) {
            release.publish(translatorManifest(version: version, model: packFile("m\(version).gguf", bytes)),
                            at: "translator/translator.json")
            release.server.put("translator/m\(version).gguf", bytes)
        }
        @MainActor func package(_ version: Int) -> URL {
            release.package(translatorManifest(version: version, model: packFile("m\(version).gguf", bytes)),
                            name: "translator.json", files: [("m\(version).gguf", bytes)])
        }
        for imported in [false, true] {
            let fixture = await Fixture.make()
            let data = PackFolder()
            let packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
            let learning = LearningController(model: fixture.model, packs: packs, hasTranslator: true)
            await packs.load()
            let what = imported ? "import" : "download"
            for version in [1, 2] {
                if imported {
                    await packs.importPackage(package(version), from: .learning)?.value
                } else {
                    publish(version)
                    if packs.translator.installed != nil { await packs.press(.translator)?.value }
                    await packs.press(.translator)?.value
                }
                TestKit.expectEqual(packs.translator.installed?.version, UInt32(version), what)
                TestKit.expect(!fixture.model.bool("learning.translator"), "\(what) \(version): nothing turned on")
            }
            await fixture.settle()
            TestKit.expectEqual(await fixture.patches(), [], what)
            _ = learning
            try? FileManager.default.removeItem(at: data.current.appendingPathComponent("translator"))
        }
    }

    TestKit.test("learning: while a package of the model is being opened, only Cancel can be pressed") {
        let page = await Page.make()
        TestKit.expect(page.learning.canPressTranslator && page.packs.canCheckAll)
        TestKit.expect(page.packs.canPress(page.packs.row("zh-en")!))
        let nothing = makeTemporaryDirectory("no package")
        let model = page.packs.importPackage(nothing, from: .translator)
        TestKit.expectEqual(page.packs.translator.button, .download)
        TestKit.expect(!page.learning.canPressTranslator, "Download while the package is opened")
        TestKit.expect(page.packs.canPress(page.packs.row("zh-en")!) && page.packs.canCheckAll, "the language packs are another place")
        await model?.value
        TestKit.expect(page.learning.canPressTranslator)
        let packs = page.packs.importPackage(nothing, from: .glossary)
        TestKit.expectEqual(page.packs.row("zh-en")?.button, .download)
        TestKit.expect(!page.packs.canPress(page.packs.row("zh-en")!), "a row while a package of packs is opened")
        TestKit.expect(!page.packs.canCheckAll)
        TestKit.expect(page.learning.canPressTranslator)
        var busy = page.packs.row("zh-en")!
        busy.activity = .importing(done: 0, total: 1)
        TestKit.expect(page.packs.canPress(busy), "Cancel")
        await packs?.value
        TestKit.expect(page.packs.canPress(page.packs.row("zh-en")!) && page.packs.canCheckAll)
        // The page's one import may bring either: both wait (offline.import_auto).
        let either = page.packs.importPackage(nothing, from: .learning)
        TestKit.expect(!page.learning.canPressTranslator && !page.packs.canCheckAll && !page.learning.canImport)
        TestKit.expect(!page.packs.canPress(page.packs.row("zh-en")!))
        await either?.value
        TestKit.expect(page.learning.canPressTranslator && page.packs.canCheckAll && page.learning.canImport)
    }

    TestKit.test("learning events: removing a pack and the model through the controller reaches the settings") {
        let page = await Page.make([("zh-en", chineseSample), ("en-zh", englishSample)], translatorInstalled: true)
        page.model.set("learning.chinese_target", .string("en"))
        page.model.set("learning.english_target", .string("zh"))
        page.model.set("learning.translator", .bool(true))
        page.packs.askRemove(.glossary("zh-en"))
        TestKit.expectEqual(page.string("learning.chinese_target"), "en", "only asked")
        await page.packs.answer(false)?.value
        TestKit.expectEqual(page.string("learning.chinese_target"), "en")
        page.packs.askRemove(.glossary("zh-en"))
        await page.packs.answer(true)?.value
        TestKit.expectEqual(page.string("learning.chinese_target"), "")
        TestKit.expectEqual(page.string("learning.english_target"), "zh")
        page.packs.askRemove(.translator)
        await page.packs.answer(true)?.value
        TestKit.expect(!page.model.translatorCheck(), "no model any more")
        // What the switch does then is the Models page's fallback (R6, ModelsTests).
    }

    TestKit.test("learning: the question of an older model's import waits until an open question is answered") {
        let release = TestRelease()
        defer { release.server.stop() }
        let data = makeTemporaryDirectory("older")
        writeData(chineseSample, to: data.appendingPathComponent("glossary/zh-en.gloss"))
        writeData(Data(#"{"version":5,"dir":"v5","model":"m.gguf","prompt":"zhiyi-mt-1"}"#.utf8),
                  to: data.appendingPathComponent("translator/translator.json"))
        writeData(Data("model".utf8), to: data.appendingPathComponent("translator/v5/m.gguf"))
        let packs = PackController(folder: PackFolder(data), application: PackApplication(), appVersion: "1.7.4",
                                   trust: release.trust)
        await packs.load()
        let model = testBytes(100)
        let older = release.package(translatorManifest(version: 4, model: packFile("m.gguf", model)), name: "translator.json",
                                    files: [("m.gguf", model)])
        let importing = packs.importPackage(older, from: .translator)
        packs.askRemove(.glossary("zh-en"))
        let remove = packs.question
        TestKit.expect(remove != nil)
        // Time enough for the package to be read: its question must not have taken the place.
        try? await Task.sleep(nanoseconds: 400_000_000)
        TestKit.expectEqual(packs.question, remove)
        TestKit.expect(packs.importing.contains(.translator), "the import is waiting")
        await packs.answer(false)?.value
        await importing?.value
        TestKit.expectEqual(packs.question?.kind, .importOlder(.translator))
        TestKit.expect(readData(data.appendingPathComponent("glossary/zh-en.gloss")) != nil, "Cancel kept the pack")
        await packs.answer(false)?.value
    }

    TestKit.test("learning preview: the chosen language's pack, read from the data folder") {
        let page = await Page.make([("zh-en", chineseSample), ("en-zh", englishSample)])
        var preview = page.learning.preview()
        TestKit.expectEqual(preview.source, "zh")
        TestKit.expectEqual(preview.target, "")
        TestKit.expectEqual(preview.typed, "shijian")
        TestKit.expectEqual(preview.rows.map(\.text), ["时间", "事件", "实践"])
        TestKit.expectEqual(preview.rows.map(\.gloss), ["", "", ""], "Off: no translations")
        page.model.set("learning.chinese_target", .string("en"))
        preview = page.learning.preview()
        TestKit.expectEqual(preview.rows.map(\.gloss), ["n. time · n. period · v. to time", "n. event", ""])
        // The file replaced (an update): the new one is read.
        writeData(pack("zh", "en", [("实践\tshi:jian", true, [(1, "practice")])]),
                  to: page.data.appendingPathComponent("glossary/zh-en.gloss"))
        TestKit.expectEqual(page.learning.preview().rows.map(\.gloss), ["", "", "n. practice"])
        // Chinese off, English on: English candidates.
        page.model.set("learning.english_target", .string("zh"))
        TestKit.expectEqual(page.learning.preview().source, "zh", "Chinese while it is translated")
        page.model.set("learning.chinese_target", .string(""))
        preview = page.learning.preview()
        TestKit.expectEqual(preview.source, "en")
        TestKit.expectEqual(preview.typed, "light")
        TestKit.expectEqual(preview.rows.map(\.gloss), ["n. 光 · adj. 轻的", "n. 灯光", "n. 照明"])
        // A chosen language without its pack: no translations, and the page says which.
        TestKit.expectEqual(page.learning.missingPacks, [])
        page.model.set("learning.english_target", .string("ja"))
        page.model.set("learning.chinese_target", .string("ja"))
        TestKit.expectEqual(page.learning.missingPacks, ["ja"], "said once")
        TestKit.expectEqual(page.learning.preview().rows.map(\.gloss), ["", "", ""])
        page.model.set("learning.chinese_target", .string("ko"))
        TestKit.expectEqual(page.learning.missingPacks, ["ko", "ja"])
        TestKit.expectEqual(page.string("learning.chinese_target"), "ko", "reading changes nothing")

        // A file whose header is another pair is not used, as in the input method.
        TestKit.expectEqual(GlossPreview(source: "zh", target: "ja", glossary: GlossaryReader(chineseSample)).rows.map(\.gloss), ["", "", ""])
        // Before the folder is read there is nothing to say.
        let unread = await Page.make([("zh-en", chineseSample)], load: false)
        unread.model.set("learning.chinese_target", .string("en"))
        TestKit.expectEqual(unread.learning.preview().target, "")
        TestKit.expectEqual(unread.learning.missingPacks, [])
        await unread.packs.load()
        TestKit.expectEqual(unread.learning.preview().target, "en")
    }

    TestKit.test("glossary reader: readings, cases, parts of speech") {
        TestKit.expectEqual(senses(chineseSample, "行", "hang"), "n. row")
        TestKit.expectEqual(senses(chineseSample, "行"), "v. to walk · OK", "the common reading")
        TestKit.expectEqual(senses(chineseSample, "行", "hen"), "v. to walk · OK", "a reading the pack does not have")
        TestKit.expectEqual(senses(chineseSample, "重"), "adv. again", "no common one: the first")
        TestKit.expectEqual(senses(chineseSample, "时"), "", "a text, not a prefix of texts")
        TestKit.expectEqual(senses(chineseSample, "odd", "x"), "unknown part of speech")
        TestKit.expectEqual(senses(englishSample, "LIGHT"), "n. 光 · adj. 轻的")
        TestKit.expectEqual(senses(englishSample, "ligh"), "")
        TestKit.expectEqual(GlossaryReader(chineseSample)?.source, "zh")
        TestKit.expectEqual(GlossaryReader(chineseSample)?.target, "en")
        // What the other tests of this program install is read too.
        TestKit.expectEqual(senses(testGlossary("en", "zh", version: 1, key: "hello", translation: "你好"), "Hello"), "n. 你好")
    }

    TestKit.test("glossary reader: what is not a pack is refused, and a damaged one is read without harm") {
        TestKit.expect(GlossaryReader(Data()) == nil)
        TestKit.expect(GlossaryReader(chineseSample.prefix(95)) == nil)
        for at in [0, 8, 9] {
            var changed = chineseSample
            changed[at] ^= 0x40
            TestKit.expect(GlossaryReader(changed) == nil, "byte \(at)")
        }
        for at in [32, 72, 76, 80] {  // count, index, blob, blob size: far past the end
            var changed = chineseSample
            changed[at + 3] = 0x7F
            TestKit.expect(GlossaryReader(changed) == nil, "field at \(at)")
        }
        // Every truncation, and every single byte after the header set to 0xFF or 0: no crash.
        for length in 96...chineseSample.count { _ = answers(Data(chineseSample.prefix(length)), chineseQueries) }
        for at in 96..<chineseSample.count {
            for value: UInt8 in [0, 0xFF] {
                var changed = chineseSample
                changed[at] = value
                _ = answers(changed, chineseQueries)
            }
        }
        TestKit.expect(GlossaryReader(contentsOf: makeTemporaryDirectory("none").appendingPathComponent("zh-en.gloss")) == nil)
    }
}

/// The reader against the engine's own, which the pack oracle runs.
@MainActor
func registerGlossaryOracleTests(oracle: String, downloads: String?) {
    TestKit.test("glossary oracle: the reader finds what the engine finds, also in damaged files") {
        let file = makeTemporaryDirectory("glossary oracle").appendingPathComponent("x.gloss")
        @MainActor func compare(_ data: Data, _ queries: [(String, String)], _ what: String) -> Bool {
            writeData(data, to: file)
            let engine = oracleAnswers(oracle, file, queries), here = answers(data, queries)
            if engine == here { return true }
            TestKit.fail("\(what): the engine says\n\(engine)\nthe reader says\n\(here)")
            return false
        }
        TestKit.expect(compare(chineseSample, chineseQueries, "Chinese"))
        TestKit.expect(compare(englishSample, englishQueries, "English"))
        TestKit.expect(answers(chineseSample, chineseQueries).contains(":74696d65"), "something is found")
        TestKit.expect(compare(Data("not a pack".utf8), chineseQueries, "text"))
        // Damage that is the same every run: a few bytes after the language codes, and truncation.
        var state: UInt64 = 0x1234_5678_9ABC_DEF1
        func random(_ below: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(below))
        }
        var opened = 0
        for round in 0..<300 {
            let (sample, queries) = round % 2 == 0 ? (chineseSample, chineseQueries) : (englishSample, englishQueries)
            var changed = sample
            for _ in 0..<(1 + random(3)) {
                let at = random(10) == 0 ? 32 + random(64) : 96 + random(sample.count - 96)
                changed[at] = random(4) == 0 ? 0 : UInt8(random(256))
            }
            if random(8) == 0 { changed = Data(changed.prefix(96 + random(changed.count - 96))) }
            if GlossaryReader(changed) != nil { opened += 1 }
            if !compare(changed, queries, "round \(round)") { break }
        }
        TestKit.expect(opened > 150, "only \(opened) damaged files opened: the comparison says little")
    }

    guard let downloads else { return }
    TestKit.test("glossary oracle: the published packs, entries from one end to the other") {
        for (name, source) in [("zh-en.v2.gloss", "zh"), ("en-zh.v2.gloss", "en")] {
            let file = URL(fileURLWithPath: downloads).appendingPathComponent("m6/packs/" + name)
            guard let data = readData(file), let reader = GlossaryReader(data) else {
                TestKit.fail("\(name) cannot be read")
                continue
            }
            TestKit.expectEqual(reader.source, source)
            let bytes = [UInt8](data)
            func u32(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
            let count = u32(32), index = u32(72), blob = u32(76)
            TestKit.expect(count > 10_000, "\(count) entries")
            var queries: [(String, String)] = [("时间", "shi:jian"), ("现在", ""), ("light", ""), ("Develop", "")]
            for number in stride(from: 0, to: count, by: max(1, count / 400)) + [count - 1] {
                let start = blob + u32(index + number * 8)
                guard let end = bytes[start...].firstIndex(of: 0) else { continue }
                let key = String(decoding: bytes[start..<end], as: UTF8.self)
                let parts = key.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                queries.append((parts[0], parts.count > 1 ? parts[1] : ""))
                queries.append((source == "en" ? parts[0].uppercased() : parts[0], ""))
            }
            let here = answers(data, queries)
            // A link in a folder of the test: the queries are written beside the pack.
            let link = makeTemporaryDirectory("published glossary").appendingPathComponent(name)
            try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            TestKit.expectEqual(oracleAnswers(oracle, link, queries), here, name)
            let found = here.split(separator: "\n").dropFirst().filter { $0 != "-" }.count
            TestKit.expect(found > queries.count / 2, "\(name): \(found) of \(queries.count) found")
        }
    }
}
