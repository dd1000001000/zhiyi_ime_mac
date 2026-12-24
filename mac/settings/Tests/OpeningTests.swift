// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Windows settings program does around its window that the pages' own tests do not cover:
// the language pack check when it opens (editor_app.cc), the light or dark window (editor_theme.cc),
// the links' context menu (editor_about_panel.cc), the question about missing language packs after
// an import (editor_backup.cc) and the progress of a move of the data (editor_data_folder.cc).

import Combine
import Darwin
import Foundation

/// A data folder with the zh-en pack installed (or not), a release, and the packs' controller.
@MainActor
private final class OpeningBench {
    let release = TestRelease()
    let data = PackFolder()
    let packs: PackController

    init(installed: Bool = true) {
        if installed {
            writeData(testGlossary("zh", "en", version: 1), to: data.current.appendingPathComponent("glossary/zh-en.gloss"))
        }
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
        packs.downloader.retryDelay = .milliseconds(1)
        packs.downloader.idleTimeout = 5
    }

    deinit { release.server.stop() }

    func publish() {
        let pack = testGlossary("zh", "en", version: 2)
        release.publish(glossaryManifest([glossaryItem("zh", "en", version: 2, data: pack)]), at: "glossary/glossary.json")
    }

    var asked: [String] { release.server.requests.map(\.path) }
}

private func notifying(_ on: Bool) -> JSONValue {
    ConfigSchema.defaultDocument().setting(["update", "notify"], to: .bool(on))
}

/// Everything in `folder`, itself included, with what a write would change.
private func snapshot(_ folder: URL) -> [String] {
    ([""] + packTree(folder)).map { name in
        var info = stat()
        guard lstat(folder.path + "/" + name, &info) == 0 else { return name + " gone" }
        return "\(name) \(info.st_ino) \(info.st_size) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }
}

/// A wait for something another task does.
@MainActor
private func waitFor(_ what: String, timeout: TimeInterval = 5, _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !done() {
        if Date() > end { return TestKit.fail("waited in vain for \(what)") }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
}

/// Answers a data folder flow: the check and the move at once, then nothing (the input method is
/// stopped while it copies) until `finish`.
private final class MovingTransport: DataFolderTransport, @unchecked Sendable {
    private let lock = NSLock()
    /// nil: no move was asked for yet, and the input method says where the data is.
    private var finished: Bool?
    private var queries = 0
    let target: String
    let total: Int
    /// A move another window started: the first answer to `query` says it is copying.
    let underWay: Bool
    /// Zhiyi data is in the target already.
    let existing: Bool

    init(target: String, total: Int, underWay: Bool = false, existing: Bool = false) {
        self.target = target
        self.total = total
        self.underWay = underWay
        self.existing = existing
    }

    func finish() { lock.withLock { finished = true } }
    var asked: Int { lock.withLock { queries } }

    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        let operation = (try? JSONValue.parse(Data(payload)))?.value(at: ["operation"])?.stringValue ?? ""
        let (done, number) = lock.withLock { () -> (Bool?, Int) in
            if operation == "query" { queries += 1 }
            if operation == "move" { finished = false }
            return (finished, queries)
        }
        let answer: String
        switch operation {
        case "check": answer = #"{"succeeded":true,"ok":true,"existing":\#(existing),"target":"\#(target)","size_bytes":\#(total)}"#
        case "move": answer = #"{"succeeded":true,"accepted":true,"move_id":7,"target":"\#(target)"}"#
        default:
            let move = #""id":7,"mode":"copy","to":"\#(target)","total_bytes":\#(total)"#
            if done == nil && !underWay {
                answer = #"{"succeeded":true,"path":"/a/","movable":true}"#
            } else if done == true {
                answer = #"{"succeeded":true,"path":"\#(target)","movable":true,"last_move":{\#(move),"state":"done"}}"#
            } else if underWay && number == 1 {
                answer = #"{"succeeded":true,"path":"/a/","movable":true,"last_move":{\#(move),"state":"copying"}}"#
            } else {
                throw SettingsError.serverUnavailable
            }
        }
        return Array(answer.utf8)
    }
}

@MainActor
func registerOpeningTests() {
    func source(_ path: String) -> String { readText(TestKit.repositoryRoot + "/" + path) }

    // MARK: The language packs when the window opens

    TestKit.test("opening: with update.notify on the installed language packs are checked, once") {
        TestKit.expect(firstMatch(#"if \(a->config_\.update_notify\) \{[^}]*start_pack_check\(-1\);"#,
                                  in: source("settings/editor_app.cc")) != nil, "what Windows does when it opens")
        let bench = OpeningBench()
        bench.publish()
        let fixture = await Fixture.make(initial: notifying(true))
        bench.packs.checkWhenOpened(fixture.model)
        await bench.packs.openingTask?.value
        TestKit.expectEqual(bench.asked, ["/glossary/glossary.json", "/glossary/glossary.json.sig"])
        TestKit.expectEqual(bench.packs.row("zh-en")?.note, .key("learning.has_update", args: ["2"]))
        await fixture.model.load()  // read again: not opened again
        await bench.packs.openingTask?.value
        TestKit.expectEqual(bench.asked.count, 2)
        TestKit.expect(source("mac/settings/Sources/App/SettingsApp.swift")
            .contains("context.files.packs.checkWhenOpened(context.model)"))
    }

    TestKit.test("opening: with the setting off, or no pack installed, nothing is asked") {
        for (installed, notify) in [(true, false), (false, true)] {
            let bench = OpeningBench(installed: installed)
            bench.publish()
            let fixture = await Fixture.make(initial: notifying(notify))
            bench.packs.checkWhenOpened(fixture.model)
            TestKit.expect(bench.packs.openingTask != nil, "decided")
            await bench.packs.openingTask?.value
            TestKit.expectEqual(bench.asked, [], "installed \(installed), notify \(notify)")
        }
    }

    TestKit.test("opening: a check that fails says so in the row and nowhere else") {
        let bench = OpeningBench()  // nothing published
        let fixture = await Fixture.make(initial: notifying(true))
        bench.packs.checkWhenOpened(fixture.model)
        await bench.packs.openingTask?.value
        TestKit.expect(!bench.asked.isEmpty)
        TestKit.expectEqual(bench.packs.row("zh-en")?.note, .key("learning.not_found"))
        TestKit.expect(bench.packs.notice == nil && bench.packs.question == nil && bench.packs.problem == nil)
    }

    TestKit.test("opening: the check waits for a configuration that arrives later") {
        let bench = OpeningBench()
        bench.publish()
        let fixture = await Fixture.make(load: false)
        bench.packs.checkWhenOpened(fixture.model)
        TestKit.expect(bench.packs.openingTask == nil && bench.asked.isEmpty)
        fixture.model.receive(external: notifying(true))
        await bench.packs.openingTask?.value
        TestKit.expectEqual(bench.asked.count, 2)
    }

    TestKit.test("opening: the switch that decides it is there in a build without releases of its own") {
        let page = source("mac/settings/Sources/App/UpdatePage.swift")
        TestKit.expect(page.contains("if model.loadState == .ready {") && !page.contains("isAvailable"), page)
        let controller = UpdateController(feed: nil, currentVersion: "1.7.4", folders: nil, openInstaller: { _ in true })
        TestKit.expectEqual(controller.notifyHint, .key("mac.update.notify_hint_packs"))
        for name in ["ui.mac.zh-CN.json", "ui.mac.en-US.json"] {
            TestKit.expect(source("mac/settings/Resources/" + name).contains(#""mac.update.notify_hint_packs": ""#), name)
        }
    }

    TestKit.test("opening: the window the installer opens checks nothing; every other start does") {
        for (arguments, checks) in [(["app", "--guide"], false), (["app", "--page", "update", "--guide"], false),
                                    (["app"], true), (["app", "--page", "update"], true)] {
            let bench = OpeningBench()
            bench.publish()
            // As at installation, the input method may answer only later.
            let fixture = await Fixture.make(load: false)
            bench.packs.opened(arguments: arguments)
            bench.packs.checkWhenOpened(fixture.model)
            fixture.model.receive(external: notifying(true))
            TestKit.expectEqual(bench.packs.openingTask != nil, checks, "\(arguments)")
            await bench.packs.openingTask?.value
            await bench.packs.load()
            TestKit.expectEqual(bench.asked.count, checks ? 2 : 0, "\(arguments)")
            // What the user asks for is asked.
            bench.release.server.forgetRequests()
            await bench.packs.checkAllPacks()?.value
            TestKit.expectEqual(bench.asked.count, 2, "by hand, \(arguments)")
        }
        // The app tells it before the window can ask for the check.
        let app = source("mac/settings/Sources/App/SettingsApp.swift")
        let told = app.range(of: "files.packs.opened(arguments: arguments)")
        let asks = app.range(of: "context.files.packs.checkWhenOpened(context.model)")
        TestKit.expect(told != nil && asks != nil && told!.lowerBound < asks!.lowerBound)
    }

    TestKit.test("opening: the check's requests carry the program's version and not the system's languages") {
        let bench = OpeningBench()
        bench.publish()
        let fixture = await Fixture.make(initial: notifying(true))
        bench.packs.checkWhenOpened(fixture.model)
        await bench.packs.openingTask?.value
        TestKit.expectEqual(bench.release.server.requests.count, 2)
        for request in bench.release.server.requests {
            TestKit.expectEqual(request.headers["accept-language"], "*", request.path)
            TestKit.expectEqual(request.headers["user-agent"], "ZhiyiIME-Update/1.7.4", request.path)
        }
    }

    TestKit.test("opening: the reminder switch and its line say what a build can check") {
        let directory = URL(fileURLWithPath: TestKit.stagedStringsDirectory)
        for (language, newVersion, packs) in [("zh-CN", "新版本", "语言包"), ("en-US", "new version", "language packs")] {
            let strings = UIStrings.load(language: language, from: directory)
            // Also the title of a build that cannot tell of a new version.
            TestKit.expect(!strings("update.notify").contains(newVersion), strings("update.notify"))
            for key in ["update.notify_hint", "mac.update.notify_hint_host", "mac.update.notify_hint_packs"] {
                let hint = strings(key)
                TestKit.expect(hint.contains("GitHub") && hint.contains(packs), "\(language) \(key): \(hint)")
            }
        }
    }

    // MARK: Moving the data meanwhile

    TestKit.test("data folder: a check for updates writes nothing there and does not hold up a move") {
        TestKit.expect(source("settings/editor_data_folder.cc").contains("EnableWindow(hDataChange_, !data_moving_);"),
                       "Windows waits for no check")
        let bench = OpeningBench()  // zh-en is installed
        let data = bench.data.current
        writeData(Data("model".utf8), to: data.appendingPathComponent("translator/v5/m.gguf"))
        writeData(Data(#"{"version":5,"dir":"v5","model":"m.gguf"}"#.utf8),
                  to: data.appendingPathComponent("translator/translator.json"))
        for (name, bytes) in voiceFiles(.senseVoice, size: 100) {
            writeData(bytes, to: data.appendingPathComponent("local/voice/v1/" + name))
        }
        writeData(Data(#"{"version":1,"dir":"v1"}"#.utf8), to: data.appendingPathComponent("local/voice/voice.json"))
        await bench.packs.load()
        let voice = PackSubject.voice(.senseVoice)
        TestKit.expect(bench.packs.translator.installed != nil && bench.packs.card(voice)?.installed != nil)
        let manifests = ["glossary/glossary.json", "translator/translator.json",
                         "voice/" + VoiceModelKind.senseVoice.manifestName]
        let before = snapshot(data)
        // A check is not even told where the folder is: asked now, the question would fail.
        bench.data.fail(PackError.moving)
        @MainActor func checkAll() -> [Task<Void, Never>] {
            [bench.packs.checkAllPacks(), bench.packs.press(.translator), bench.packs.press(voice)].compactMap { $0 }
        }

        // While the server does not answer.
        for path in manifests { bench.release.server.put(path, ServedFile(body: Data(count: 10), stallAfter: 0)) }
        let waiting = checkAll()
        TestKit.expectEqual(waiting.count, 3)
        await waitFor("the three questions") { bench.asked.count == 3 }
        TestKit.expect(bench.packs.row("zh-en")?.activity == .checking && bench.packs.translator.activity == .checking
                       && bench.packs.card(voice)?.activity == .checking)
        TestKit.expect(!bench.packs.isBusy, "checks only")
        for subject in [PackSubject.glossary("zh-en"), .translator, voice] { bench.packs.cancel(subject) }
        for task in waiting { await task.value }

        // And one that is answered.
        bench.publish()
        bench.release.publish(translatorManifest(version: 6, model: packFile("m6.gguf", Data("new".utf8))), at: manifests[1])
        bench.release.publish(voiceManifest(version: 2, files: voiceFiles(.senseVoice).map { packFile($0.0, $0.1) }),
                              at: manifests[2])
        for task in checkAll() { await task.value }
        TestKit.expect(bench.packs.row("zh-en")?.hasUpdate == true && bench.packs.translator.hasUpdate
                       && bench.packs.card(voice)?.hasUpdate == true)
        TestKit.expectEqual(snapshot(data), before, "nothing was written")

        // What writes holds the move up, also beside a check.
        bench.data.fail(nil)
        bench.release.server.put(manifests[1], ServedFile(body: Data(count: 10), stallAfter: 0))
        bench.release.server.put("glossary/zh-en.v2.gloss", ServedFile(body: testGlossary("zh", "en", version: 2), stallAfter: 0))
        let download = bench.packs.press(.glossary("zh-en"))
        TestKit.expect(bench.packs.isBusy, "a download")
        bench.packs.cancel(.glossary("zh-en"))
        await download?.value
        TestKit.expect(!bench.packs.isBusy)
    }

    TestKit.test("data folder: the copying of the built-in packs holds up a move") {
        let builtin = makeTemporaryDirectory("builtin")
        writeData(testGlossary("zh", "en", version: 1), to: builtin.appendingPathComponent("zh-en.gloss"))
        let data = PackFolder()
        let release = TestRelease()
        defer { release.server.stop() }
        let packs = PackController(folder: data, application: PackApplication(builtinGlossaries: builtin),
                                   appVersion: "1.7.4", trust: release.trust)
        let hold = DispatchSemaphore(value: 0)
        packs.beforeSeeding = { _ = hold.wait(timeout: .now() + 10) }
        var changes = 0
        let watch = packs.objectWillChange.sink { changes += 1 }
        defer { watch.cancel() }
        TestKit.expect(!packs.isBusy)
        let loading = Task { await packs.load() }
        await waitFor("the copying") { packs.isBusy }
        let told = changes
        hold.signal()
        await loading.value
        TestKit.expect(!packs.isBusy)
        TestKit.expect(changes > told, "the card hears that it ended")
    }

    // MARK: Light and dark

    TestKit.test("theme: the window is light or dark as its own setting says, whatever the candidate box looks like") {
        let fixture = await Fixture.make(load: false)
        TestKit.expectEqual(fixture.model.windowLook, .system)
        await fixture.model.load()
        TestKit.expectEqual(fixture.model.windowLook, .system, "a file that never chose follows the system")
        for (value, look) in [("light", WindowLook.light), ("dark", .dark), ("system", .system)] {
            TestKit.expect(fixture.model.set("ui.settings_theme", .string(value)))
            TestKit.expectEqual(fixture.model.windowLook, look, value)
        }
        fixture.model.set("theme", .string("moon_dark"))
        TestKit.expectEqual(fixture.model.windowLook, .system, "the candidate box's colors are not the window's")
        fixture.model.set("ui.settings_theme", .string("light"))
        TestKit.expectEqual(fixture.model.windowLook, .light)
        TestKit.expect(!fixture.model.set("ui.settings_theme", .string("blue")), "not a value of the key")
        // Applied to the whole program; clicked through in Tests/alerts/.
        TestKit.expect(source("mac/settings/Sources/App/RootView.swift")
            .contains(".onChange(of: model.windowLook, initial: true)"))
    }

    // MARK: Links

    TestKit.test("links: every web link offers to copy its address") {
        let folder = TestKit.repositoryRoot + "/mac/settings/Sources/App/"
        var plain: [String] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            for _ in allMatches(#"(?<![A-Za-z])Link\("#, in: readText(folder + name)) { plain.append(name) }
        }
        TestKit.expectEqual(plain, ["Components.swift"], "only WebLink makes a Link")
        let link = firstMatch(#"struct WebLink: View \{.*?\n\}"#, in: source("mac/settings/Sources/App/Components.swift"))?[0] ?? ""
        TestKit.expect(link.contains(".contextMenu") && link.contains(#"text.tr("about.copy_link")"#))
        TestKit.expect(link.contains("Self.copy(url, to: .general)") && link.contains(#"text.tr("about.copy_failed")"#))
        // The links the Windows program gives that menu.
        // About: the program's links, and the Traditional data's source and licence (Windows 1.9.0).
        for (file, count) in [("AboutPage", 3), ("PrivacyPage", 1), ("UpdateViews", 1), ("LearningViews", 1),
                              ("ModelsViews", 1)] {
            TestKit.expectEqual(allMatches(#"WebLink\("#, in: source("mac/settings/Sources/App/\(file).swift")).count, count, file)
        }
    }

    // MARK: Language packs missing after an import

    TestKit.test("backup: translations without their language packs are asked about after the import") {
        let windows = source("settings/editor_backup.cc")
        TestKit.expect(windows.contains(#"tr("backup.packs_missing")"#) && windows.contains(#"missing += L"、";"#))
        let bench = OpeningBench()  // zh-en is installed
        let backend = FakeBackend(config: ConfigSchema.defaultDocument()
            .setting(["learning", "chinese_target"], to: .string("ja"))
            .setting(["learning", "english_target"], to: .string("zh")))
        let model = ConfigModel(backend: backend)
        await model.load()
        let files = UserFiles(requester: backend, staging: StagingArea(root: makeTemporaryDirectory("staging")),
                              folders: InMemoryFolderMemory(),
                              model: model, phraseFolder: bench.data)
        TestKit.expect(files.backup.packs === files.packs, "the app's controller can look")
        let backup = BackupController(requester: backend, staging: files.staging, folders: files.backup.folders, model: model)
        backup.packs = bench.packs
        @MainActor func asked() async -> BackupController.Prompt? {
            backup.prompt = nil
            backup.askForMissingPacks()
            await backup.packsCheck?.value
            return backup.prompt
        }
        func pair(_ source: String, _ target: String) -> LocalText {
            .joined([.key("lang." + source), .key("lang." + target)], separator: " → ")
        }
        func question(_ pairs: [LocalText]) -> BackupController.Prompt {
            .packsMissing(.key("backup.packs_missing", named: ["packs": .joined(pairs, separator: "、")]))
        }
        TestKit.expectEqual(await asked(), question([pair("zh", "ja"), pair("en", "zh")]))
        // Only the missing ones.
        model.set("learning.chinese_target", .string("en"))
        TestKit.expectEqual(await asked(), question([pair("en", "zh")]))
        // Nothing missing, nothing translated, or nothing to look in: no question.
        writeData(testGlossary("en", "zh", version: 1), to: bench.data.current.appendingPathComponent("glossary/en-zh.gloss"))
        TestKit.expect(await asked() == nil)
        model.set("learning.chinese_target", .string("ja"))
        bench.data.fail(PackError.moving)
        TestKit.expect(await asked() == nil)
        bench.data.fail(nil)
        model.set("learning.chinese_target", .string(""))
        model.set("learning.english_target", .string(""))
        TestKit.expect(await asked() == nil)
        // A question asked meanwhile stays.
        model.set("learning.chinese_target", .string("ja"))
        backup.prompt = nil
        backup.askForMissingPacks()
        backup.prompt = .imported
        await backup.packsCheck?.value
        TestKit.expectEqual(backup.prompt, .imported)
    }

    // MARK: The progress of a move

    TestKit.test("data folder: while the input method copies, what has arrived is counted and shown") {
        let marker = firstMatch(#"kIncompleteMarker\[\] = "([^"]+)""#, in: source("mac/bridge/ZYBDataMove.mm"))?[1]
        TestKit.expectEqual(marker, DataFolderMeasure.incompleteMarker)
        let target = makeTemporaryDirectory("target").appendingPathComponent("Zhiyi", isDirectory: true)
        // A folder with other data in it, not yet marked: nothing of it is counted.
        writeData(Data(count: 1 << 20), to: target.appendingPathComponent("old.bin"))
        let started = MovingTransport(target: target.path + "/", total: 4 << 20, underWay: true)
        let following = DataFolderFlow(client: DataFolderClient(transport: started), pollInterval: 0.002, measureInterval: 0.002)
        let task = Task { await following.refresh() }  // another window started the move
        await waitFor("some questions") { started.asked > 5 }
        TestKit.expectEqual(following.progress, ErrorMessage(key: "general.data_moving"))
        try? FileManager.default.removeItem(at: target.appendingPathComponent("old.bin"))
        writeData(Data(), to: target.appendingPathComponent(DataFolderMeasure.incompleteMarker))
        writeData(Data(count: 2 << 20), to: target.appendingPathComponent("db/words.bin"))
        writeData(Data(count: 1 << 20), to: target.appendingPathComponent(".DS_Store"))
        _ = symlink("db/words.bin", target.appendingPathComponent("link").path)
        await waitFor("2 of 4 MB") { following.progress == ErrorMessage(key: "general.data_progress", args: ["2", "4"]) }
        // The unanswered questions meanwhile do not take the count away.
        let before = started.asked
        await waitFor("more questions") { started.asked > before + 5 }
        TestKit.expectEqual(following.progress, ErrorMessage(key: "general.data_progress", args: ["2", "4"]))
        writeData(Data(count: 3 << 19), to: target.appendingPathComponent("more.bin"))
        await waitFor("3 of 4 MB") { following.progress == ErrorMessage(key: "general.data_progress", args: ["3", "4"]) }
        // The copy is whole: the last count stays until the input method answers.
        try? FileManager.default.removeItem(at: target.appendingPathComponent(DataFolderMeasure.incompleteMarker))
        let whole = started.asked
        await waitFor("more questions") { started.asked > whole + 5 }
        TestKit.expectEqual(following.progress, ErrorMessage(key: "general.data_progress", args: ["3", "4"]))
        started.finish()
        await task.value
        TestKit.expect(!following.isMoving && following.notice == nil)
    }

    TestKit.test("data folder: other files that were in the target before are not counted as copied") {
        let source = makeTemporaryDirectory("source"), target = makeTemporaryDirectory("target")
        writeData(Data(count: 5000), to: source.appendingPathComponent("db/words.bin"))
        writeData(Data(), to: target.appendingPathComponent(DataFolderMeasure.incompleteMarker))
        writeData(Data(count: 700), to: target.appendingPathComponent("holiday/photo.jpg"))
        TestKit.expectEqual(DataFolderMeasure.copied(into: target, from: source), 0)
        writeData(Data(count: 3000), to: target.appendingPathComponent("db/words.bin"))
        TestKit.expectEqual(DataFolderMeasure.copied(into: target, from: source), 3000)
        TestKit.expectEqual(DataFolderMeasure.copied(into: target), 3700, "a source that is not known: all of it")
    }

    TestKit.test("data folder: a move this window starts is counted too; using the data there copies nothing") {
        for (mode, counted) in [(DataFolderMode.copy, true), (.replace, true), (.useExisting, false)] {
            let target = makeTemporaryDirectory("target").appendingPathComponent("Zhiyi", isDirectory: true)
            writeData(Data(), to: target.appendingPathComponent(DataFolderMeasure.incompleteMarker))
            writeData(Data(count: 1 << 20), to: target.appendingPathComponent("words.bin"))
            let transport = MovingTransport(target: target.path + "/", total: 4 << 20, existing: mode != .copy)
            let flow = DataFolderFlow(client: DataFolderClient(transport: transport), pollInterval: 0.002,
                                      measureInterval: 0.002)
            await flow.refresh()
            await flow.choose(folder: target.deletingLastPathComponent().path)
            if mode != .copy { flow.chooseMode(mode) }
            let task = Task { await flow.confirm() }
            await waitFor("questions") { transport.asked > 8 }
            let expected = counted ? ErrorMessage(key: "general.data_progress", args: ["1", "4"])
                                   : ErrorMessage(key: "general.data_moving")
            if counted { await waitFor("the count") { flow.progress == expected } }
            TestKit.expectEqual(flow.progress, expected, mode.rawValue)
            transport.finish()
            await task.value
            TestKit.expect(!flow.isMoving, mode.rawValue)
        }
    }
}
