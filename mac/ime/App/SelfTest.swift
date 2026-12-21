// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// `--selftest`: the bundle starts the engine from its own data, types "nihao" through a session,
// sees candidates, commits one, stops. It proves that the data folder, the Info.plist identity, the
// linked C++ libraries and the bridge work together in this build. It does not run IMK, AppKit
// windows or the adapter.
//
// It never touches the user's data: ZHIYI_HOME is set to a temporary folder unless the caller set
// it, and the folder this run made is removed at the end.

import AppKit
import Foundation
import InputMethodKit
import ZhiyiBridge

@MainActor
final class Reporter {
    private(set) var failures = 0

    func check(_ condition: Bool, _ what: String, detail: String = "") {
        if condition {
            print("selftest: ok   \(what)")
        } else {
            failures += 1
            print("selftest: FAIL \(what)\(detail.isEmpty ? "" : ": \(detail)")")
        }
    }
}

@MainActor
enum SelfTest {
    static func run(identity: Result<ProductIdentity, IdentityError>, dataDirectory: URL?) -> Int32 {
        let report = Reporter()

        guard case .success(let identity) = identity else {
            if case .failure(let error) = identity { report.check(false, "identity", detail: "\(error)") }
            return 1
        }
        report.check(true, "identity \(identity.bundleIdentifier), support folder \(identity.appSupportDirectory)")
        // The input method passes this channel to the engine (main.swift); the self-test does not
        // serve it (ServiceHost.controlChannel stays empty here).
        let channel = identity.controlChannel ?? ""
        report.check(!channel.isEmpty && channel.utf8.count <= 32
                         && channel.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" },
                     "control channel '\(channel)' from the Info.plist")

        let temporaryHome = ScratchHome.makeIfNeeded(prefix: "zhiyi-selftest")
        // The model's loader thread writes into the data folder (its cache): it ends before the folder
        // goes. (A load that hangs past the limit: main.swift's ProcessExit.end ends with _exit.)
        defer {
            if let temporaryHome {
                _ = ZYBService.finishModelLoadsForExit(timeout: ProcessExit.modelLoadLimit)
                temporaryHome.remove()
            }
        }

        let host = ServiceHost(identity: identity, dataDirectory: dataDirectory)
        for name in ["default.json", "themes.json", "punctuation.json", "pinyin.dict.bin", "wubi86.dict.bin"] {
            report.check(FileManager.default.fileExists(atPath: host.dataDirectory.appendingPathComponent(name).path),
                         "data file \(name)")
        }
        guard report.failures == 0 else { return finish(report) }

        guard host.start(backgroundWorkers: true) else {
            report.check(false, "the engine starts", detail: host.startFailure ?? "unknown")
            return finish(report)
        }
        report.check(true, "the engine starts")

        let json = host.runtimeConfigJSON
        let settings = host.appSettings(runtimeJSON: json)
        report.check(JSONValue.parse(json) != nil, "the runtime settings parse")
        report.check(settings.adapter.preeditType == "composition", "preedit type is composition",
                     detail: settings.adapter.preeditType)
        // Context reading and next words follow the model's three switches (issue #95: laya.rank,
        // laya.compose, laya.next_words) of the settings the engine runs with (the package of a
        // build without the model turns all three off).
        let laya = JSONValue.parse(json)?["laya"]
        func on(_ key: String) -> Bool { if case .bool(true)? = laya?[key] { return true } else { return false } }
        let layaOn = on("rank") || on("compose") || on("next_words")
        let nextOn = on("next_words")
        // The package has neither a model plugin nor the offline translator on: the engine wants
        // the text before the caret for the model only.
        report.check(settings.adapter.readsContext == layaOn,
                     "context reading follows laya.rank, laya.compose and laya.next_words (\(layaOn ? "on" : "off"))")
        report.check((settings.adapter.contextReadUnits > 0) == layaOn,
                     "context units are read for the model only",
                     detail: "\(settings.adapter.contextReadUnits)")
        report.check(settings.adapter.showsNextWords == nextOn,
                     "next words follow laya.next_words")

        checkSettingsAndMenuParsing(report)
        // The sessions ask for the refresh after `candidatesDidChange` and for next words
        // (the service runs the workers that answer them: ServiceHost.start), and say that the
        // window draws the expanded panel (issue #69).
        report.check(ServiceHost.clientCapabilities.contains([.segmentedSelection, .segmentedPreeditPresentation,
                                                              .candidateRefresh, .nextWords,
                                                              .auxCode, .longContext, .expandedPanel, .nextWordKeys,
                                                              .compositionOnly]),
                     "the sessions ask for the refresh and the next words, draw the expanded panel and take composition-only answers")
        // ... and the service runs the workers that answer them: without `backgroundRefresh` the
        // bridge drops both bits of every session (usable_capabilities), and next words never come.
        report.check(host.lastConfiguration?.backgroundRefresh == true
                         && host.lastConfiguration?.runsBackgroundWorkers == true,
                     "the service runs the continuation and next-words workers")

        if let status = host.currentStatus() {
            let items = host.menuItems(for: status)
            report.check(items.count >= 10, "the menu has items", detail: "\(items.count)")
            // A language command (the ticked ones: the user's settings may leave Simplified out).
            report.check(items.contains { [.chinese, .traditional, .english].contains($0.command) }
                             && items.contains { $0.command == .exit },
                         "the menu has the mode and exit commands")
        } else {
            report.check(false, "a status can be read")
        }

        if let session = host.makeSession() {
            typeWord(session, report)
            checkLanguages(session, host: host, report)
            session.end()
            report.check(true, "the session ends")
        } else {
            report.check(false, "a session is made")
        }

        host.stop()
        host.stop()  // idempotent
        report.check(host.state == .stopped, "the engine stops, twice without harm")
        report.check(host.makeSession() == nil, "no session after stop")

        checkStartRetry(report, identity: identity, bundledData: host.dataDirectory)
        checkLostEngine(report, identity: identity, bundledData: host.dataDirectory)
        checkMenuBarEngine(report, identity: identity, bundledData: host.dataDirectory)
        checkStartFailureLanguage(report, identity: identity, bundledData: host.dataDirectory)
        return finish(report)
    }

    /// Issue #62 / #76: the language requests on the real engine, with the user's settings: the
    /// languages the menu offers are the ticked (and installed) ones, and the checks follow them
    /// (the package's defaults tick Simplified and English, not Traditional; a user may tick
    /// Traditional, or leave English out). SET_LANGUAGE commits the letters typed, a language that
    /// is not offered changes nothing, a table this build does not know fails.
    private static func checkLanguages(_ session: BridgeSession, host: ServiceHost, _ report: Reporter) {
        _ = session.focusIn()
        let offered = host.currentStatus().map { Set(host.menuItems(for: $0).map(\.command)) } ?? []
        let hasEnglish = offered.contains(.english)
        let hasTraditional = offered.contains(.traditional)
        let hasSimplified = offered.contains(.chinese)
        let initial = session.status().imeStatus.language
        if hasSimplified { _ = session.setLanguage(.simplified) }
        for letter in "NI".unicodeScalars {
            _ = session.processKey(EngineKey(virtualKey: letter.value))
        }
        let english = session.setLanguage(.english)
        if hasEnglish {
            // In Simplified the letters are "ni"; another language's method may have made other
            // text of them (zhuyin's symbols).
            report.check(english.status == .ok && !english.commitText.isEmpty
                             && (!hasSimplified || english.commitText == "ni") && !english.composing
                             && english.imeStatus.language == .english,
                         "languages: English commits the letters typed", detail: english.commitText)
        } else {
            report.check(english.status == .ok && english.imeStatus.language != .english,
                         "languages: English, not ticked, changes nothing")
            _ = session.clearComposition()
        }
        let before = session.status().imeStatus.language
        let traditional = session.setLanguage(.traditional)
        if hasTraditional {
            report.check(traditional.status == .ok && traditional.imeStatus.language == .traditional,
                         "languages: Traditional, ticked, is switched to")
        } else {
            report.check(traditional.status == .ok && traditional.imeStatus.language == before,
                         "languages: Traditional, not ticked, changes nothing")
        }
        let next = session.setLanguage(.next)
        report.check(next.status == .ok, "languages: the next ticked one")
        report.check(session.setTraditionalTable(TableNumber.count).status != .ok,
                     "languages: a table this build does not know fails")
        if let status = host.currentStatus() {
            let commands = host.menuItems(for: status).map(\.command)
            report.check(commands.contains(.english) == hasEnglish
                             && commands.contains(.traditional) == hasTraditional
                             && (hasTraditional || !commands.contains(.zhuyin)),
                         "languages: the menu offers the ticked languages only")
        }
        // Back to the language the user had (the language is shared and saved).
        if session.status().imeStatus.language != initial { _ = session.setLanguage(initial) }
        _ = session.focusOut()
    }

    /// A start that failed (the data folder was not there at launch) is tried again by the next
    /// `makeSession()` after the retry interval, not on every key, and typing works once it
    /// succeeds.
    private static func checkStartRetry(_ report: Reporter, identity: ProductIdentity, bundledData: URL) {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("zhiyi-retry-\(getpid())", isDirectory: true)
        let missing = folder.appendingPathComponent("data", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        final class Clock { var now: TimeInterval = 100 }
        let time = Clock()
        let host = ServiceHost(identity: identity, dataDirectory: missing, retryInterval: 10, clock: { time.now })
        var started = 0
        var retriesFailed = 0
        host.onStarted = { started += 1 }
        host.onRetryFailed = { retriesFailed += 1 }
        // The box of the Windows server, as the input method wires it (collected, not shown).
        var boxes: [String] = []
        AppDelegate.reportStartFailures(of: host, title: "title") { _, message in boxes.append(message) }
        report.check(!host.start(), "retry: the first start fails without the data folder")
        report.check(boxes.count == 1 && boxes.first?.contains("Dict: \(missing.path)/pinyin.dict.bin") == true
                         && boxes.first?.contains("Data dir: \(missing.path)/") == true,
                     "retry: the box names the dictionary and the folders")
        report.check(host.state == .failed && host.takeFailureNotice(), "retry: failed, with a notice due")
        report.check(host.makeSession() == nil && host.startAttempts == 1,
                     "retry: no new attempt on the next key")
        time.now += 9
        report.check(host.makeSession() == nil && host.startAttempts == 1,
                     "retry: none before the interval is over")
        time.now += 2
        report.check(host.makeSession() == nil && host.startAttempts == 2 && retriesFailed == 1,
                     "retry: one attempt after the interval, still failing, and said so")
        report.check(host.takeFailureNotice(), "retry: the notice is due again")
        report.check(boxes.count == 1, "retry: the same box does not come again")
        report.check(host.makeSession() == nil && host.startAttempts == 2, "retry: the interval starts again")

        // The data appears (a link to the bundle's data: nothing is copied or written there).
        try? FileManager.default.createSymbolicLink(at: missing, withDestinationURL: bundledData)
        time.now += 11
        let session = host.makeSession()
        report.check(session != nil && host.state == .running && started == 1,
                     "retry: the engine starts once the data is there")
        report.check(host.startAttempts == 3 && host.lastConfiguration?.backgroundRefresh == true,
                     "retry: the retry keeps the next-words workers")
        if let session { typeWord(session, report) }
        session?.end()
        host.stop()
    }

    /// An engine lost while the host says running (a data folder move after which it started
    /// neither on the new folder nor on the old one) is started again by the next `makeSession()`
    /// at once; when that fails too it is a failed start like any other.
    private static func checkLostEngine(_ report: Reporter, identity: ProductIdentity, bundledData: URL) {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("zhiyi-lost-\(getpid())", isDirectory: true)
        let data = folder.appendingPathComponent("data", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.createSymbolicLink(at: data, withDestinationURL: bundledData)

        final class Clock { var now: TimeInterval = 100 }
        let time = Clock()
        let host = ServiceHost(identity: identity, dataDirectory: data, retryInterval: 10, clock: { time.now })
        var started = 0
        var retriesFailed = 0
        host.onStarted = { started += 1 }
        host.onRetryFailed = { retriesFailed += 1 }
        report.check(host.start() && started == 1, "lost engine: the first start works")

        host.loseEngineForTesting()
        let again = host.makeSession()
        report.check(again != nil && host.state == .running && host.startAttempts == 2 && started == 2,
                     "lost engine: the next session starts it again at once")
        again?.end()

        try? FileManager.default.removeItem(at: data)  // the next start fails
        host.loseEngineForTesting()
        report.check(host.makeSession() == nil && host.state == .failed && host.startAttempts == 3
                         && retriesFailed == 1,
                     "lost engine: a start that fails is said")
        report.check(host.takeFailureNotice(), "lost engine: the notice is due")
        report.check(host.makeSession() == nil && host.startAttempts == 3, "lost engine: not on every key")
        try? FileManager.default.createSymbolicLink(at: data, withDestinationURL: bundledData)
        time.now += 11
        let later = host.makeSession()
        report.check(later != nil && host.state == .running && host.startAttempts == 4,
                     "lost engine: tried again after the interval")
        if let later { typeWord(later, report) }
        later?.end()
        host.stop()
    }

    /// What the menu bar button asks of the engine (Adapter/MenuBarIndicator.swift has the rest).
    private static func checkMenuBarEngine(_ report: Reporter, identity: ProductIdentity, bundledData: URL) {
        let host = ServiceHost(identity: identity, dataDirectory: bundledData)
        let engine = BridgeMenuBarEngine(host: host)
        report.check(engine.status() == nil && host.startAttempts == 0,
                     "menu bar: no states before the engine, and none is started for them")
        guard host.start() else {
            report.check(false, "menu bar: the engine starts")
            return
        }
        guard let before = engine.status(), let other = host.makeSession() else {
            report.check(false, "menu bar: the states can be read")
            host.stop()
            return
        }
        let chinese = engine.uiLanguageIsChinese
        report.check(engine.summary().components(separatedBy: " · ").count == 4,
                     "menu bar: the tooltip names all four states", detail: engine.summary())
        _ = other.toggleChinese()
        report.check(engine.status()?.chineseMode == !before.chineseMode,
                     "menu bar: a switch made through another session is seen")
        // Windows 1.9.0 (ime_menu_items): the ticked languages, the ticked methods of the language
        // in use (here English, after the switch above: words / letters; in Chinese its pinyin,
        // Wubi, shuangpin, tables...), then the fixed items. 1.8.3's fixed list of pinyin, Wubi and
        // shuangpin is gone (intended 1.9.0 behaviour); which methods are ticked is the settings'.
        let entries = InputMethodMenu.withSettings(engine.menuEntries(), chinese: chinese)
        let commands = entries.map { MenuCommand(rawValue: $0.tag) }
        let tail: [MenuCommand] = [.chinesePunct, .englishPunct, .halfShape, .fullShape, .settings, .about, .exit]
        let languageCommands: [MenuCommand] = [.chinese, .english, .traditional]
        let languagesShown = commands.prefix { $0.map(languageCommands.contains) ?? false }
        let methods = commands.dropFirst(languagesShown.count).dropLast(tail.count)
        let inEnglish = engine.status()?.chineseMode == false
        let methodsOfLanguage = methods.allSatisfy { command in
            guard let command else { return false }
            let english = command == .englishWords || command == .englishLetters
            return english == inEnglish && !languageCommands.contains(command) && !tail.contains(command)
        }
        report.check(!languagesShown.isEmpty && !methods.isEmpty && methodsOfLanguage
                         && Array(commands.suffix(tail.count)) == tail.map { Optional($0) },
                     "menu bar: the Windows menu's items, in its order",
                     detail: entries.map { String($0.tag) }.joined(separator: " "))
        report.check(entries.filter(\.checked).count == 4, "menu bar: one choice of each group is marked")
        _ = other.toggleChinese()
        // The button's switch leaves what is typed with the engine (the Windows button's).
        _ = other.focusIn()
        for letter in "NI".unicodeScalars {
            _ = other.processKey(EngineKey(virtualKey: letter.value))
        }
        let typed = other.refreshCandidates()
        _ = other.toggleChinese()
        let kept = other.refreshCandidates()
        report.check(typed.composing && kept.composing && kept.displayPreedit.text == typed.displayPreedit.text,
                     "menu bar: switching the mode keeps the composition",
                     detail: "\(typed.displayPreedit.text) / \(kept.displayPreedit.text)")
        _ = other.toggleChinese()
        _ = other.clearComposition()
        report.check(engine.syncCapsLock(true)?.capsLock == true
                         && engine.summary().hasPrefix(chinese ? "大写锁定" : "Caps Lock"),
                     "menu bar: the engine is told of the Caps Lock")
        _ = engine.syncCapsLock(false)
        other.end()
        engine.end()
        report.check(engine.status() != nil, "menu bar: the states are read again after an end")
        host.loseEngineForTesting()
        report.check(engine.status() == nil && host.startAttempts == 1,
                     "menu bar: a lost engine gives no states and is not started for them")
        host.stop()
        report.check(engine.status() == nil, "menu bar: none after the engine stopped")
        engine.end()
    }

    /// A failed start Windows has no box for is said in the system's language, as the input method
    /// wires it: a user folder that cannot be made (its place is a file).
    private static func checkStartFailureLanguage(_ report: Reporter, identity: ProductIdentity, bundledData: URL) {
        let file = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("zhiyi-file-\(getpid())", isDirectory: false)
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        let host = ServiceHost(identity: identity, dataDirectory: bundledData)
        var failure: StartFailure?
        host.onStartFailed = { failure = $0 }
        report.check(!host.start(userDataDirectory: file.path + "/user/"), "start failure: no user folder")
        report.check(failure?.step == .other && failure?.message(chinese: true) == "无法创建用户数据文件夹。"
                         && failure?.message(chinese: false) == "The user data folder cannot be created.",
                     "start failure: said in Chinese on a Chinese system",
                     detail: failure?.message(chinese: true) ?? "no failure")
        host.stop()
    }

    /// The pure parts of the shell on made-up input: the settings document and the IMK sender of a
    /// menu command.
    private static func checkSettingsAndMenuParsing(_ report: Reporter) {
        let sample = """
        {"style": {"preedit_type": "preview", "font_face": "Test Font", "font_point": 20, "layout": "horizontal"},
         "privacy": {"collect_input": true}}
        """
        let parsed = AppSettings(runtimeJSON: sample, uiLanguageIsChinese: false)
        report.check(parsed.adapter.preeditType == "preview", "settings: preview preedit type")
        report.check(parsed.adapter.reportsInputTarget, "settings: collect_input")
        report.check(!parsed.adapter.uiLanguageIsChinese, "settings: interface language")
        report.check(parsed.style.fontName == "Test Font" && parsed.style.fontSize == 20
                         && parsed.style.orientation == .horizontal, "settings: candidate style")
        report.check(!parsed.adapter.readsContext && !parsed.adapter.showsNextWords,
                     "settings: no laya, no context and no next words")
        let laya = AppSettings(runtimeJSON: "{\"laya\": {\"rank\": true, \"next_words\": true}}",
                               uiLanguageIsChinese: true)
        report.check(laya.adapter.readsContext && laya.adapter.showsNextWords,
                     "settings: laya.rank reads the context, laya.next_words shows next words")
        let layaNoNext = AppSettings(runtimeJSON: "{\"laya\": {\"rank\": true, \"next_words\": false}}",
                                     uiLanguageIsChinese: true)
        report.check(layaNoNext.adapter.readsContext && !layaNoNext.adapter.showsNextWords,
                     "settings: laya.next_words off")
        let broken = AppSettings(runtimeJSON: "{not json", uiLanguageIsChinese: true)
        report.check(broken.adapter == AdapterSettings() || broken.adapter.uiLanguageIsChinese,
                     "settings: a broken document keeps the defaults")
        let wrongType = AppSettings(runtimeJSON: "{\"style\": {\"preedit_type\": 3}}", uiLanguageIsChinese: true)
        report.check(wrongType.adapter.preeditType == "composition", "settings: a wrong type keeps the default")

        let item = NSMenuItem(title: "x", action: nil, keyEquivalent: "")
        item.tag = MenuCommand.fullShape.rawValue
        report.check(InputMethodMenu.command(from: item) == .fullShape, "menu: command from an item")
        let info: [AnyHashable: Any] = [kIMKCommandMenuItemName: item]
        report.check(InputMethodMenu.command(from: info) == .fullShape, "menu: command from the IMK dictionary")
        report.check(InputMethodMenu.command(from: "something else") == nil, "menu: no command from other senders")
        item.tag = 9999
        report.check(InputMethodMenu.command(from: item) == nil, "menu: unknown tag")
    }

    private static func finish(_ report: Reporter) -> Int32 {
        print(report.failures == 0 ? "selftest: PASSED" : "selftest: FAILED (\(report.failures))")
        return report.failures == 0 ? 0 : 1
    }

    /// n i h a o, then Space: the keys as the adapter sends them (a key up first, then the key
    /// down with the state of the window).
    static func typeWord(_ session: BridgeSession, _ report: Reporter) {
        report.check(session.focusIn().status == .ok, "focus in")
        var last = KeyOutput()
        for letter in "NIHAO".unicodeScalars {
            let code = letter.value
            _ = session.processKey(EngineKey(virtualKey: code, isKeyUp: true))
            var key = EngineKey(virtualKey: code)
            key.wasComposing = last.composing
            key.candidateWindowVisible = last.composing && !last.page.input.items.isEmpty
            key.visibleCandidateCount = last.page.input.items.count
            last = session.processKey(key)
            report.check(last.status == .ok && last.eaten, "key \(letter) is taken", detail: "status \(last.status)")
        }
        report.check(last.composing, "composing after nihao")
        report.check(last.displayPreedit.text.contains("ni"), "the preedit shows the typed pinyin")
        report.check(!last.page.input.items.isEmpty, "candidates come back",
                     detail: "\(last.page.input.items.count)")
        report.check(last.page.input.highlighted == 0, "the first candidate is highlighted")

        var space = EngineKey(virtualKey: VK.space)
        space.wasComposing = true
        space.candidateWindowVisible = true
        space.visibleCandidateCount = last.page.input.items.count
        _ = session.processKey(EngineKey(virtualKey: VK.space, isKeyUp: true))
        let committed = session.processKey(space)
        report.check(!committed.commitText.isEmpty, "Space commits the first candidate")
        report.check(committed.eaten, "Space is taken")
        _ = session.focusOut()
    }
}

/// A temporary ZHIYI_HOME for a run that has none: the user data of a test never lands in the real
/// home folder. The caller's own ZHIYI_HOME (the tests set it) is left alone and never removed.
struct ScratchHome {
    let url: URL

    /// nil when ZHIYI_HOME is already set.
    static func makeIfNeeded(prefix: String) -> ScratchHome? {
        guard ProcessInfo.processInfo.environment["ZHIYI_HOME"] == nil else { return nil }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("\(prefix)-\(getpid())", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        setenv("ZHIYI_HOME", folder.path, 1)
        return ScratchHome(url: folder)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
