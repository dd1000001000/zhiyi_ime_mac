// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The context recommendation switches of the General page, the two record buttons of the Privacy
// page (Core/ExperienceRecords.swift, on real files in temporary folders), the input method around
// the program and starting it (Core/InputMethodHost.swift: nothing is opened here, the opener is a
// closure), the progress line of a data folder move and the About page's licence.

import Combine
import Darwin
import Foundation

/// FakeBackend plus data folder answers from a script.
private final class DataFolderBackend: SettingsBackend, DataFolderTransport, @unchecked Sendable {
    let fake = FakeBackend()
    let transport: ScriptedDataFolderTransport
    init(_ script: [Result<String, SettingsError>]) { transport = ScriptedDataFolderTransport(script) }
    func loadConfig() async throws -> JSONValue { try await fake.loadConfig() }
    func applyPatch(_ patch: JSONValue) async throws -> JSONValue { try await fake.applyPatch(patch) }
    func info() async throws -> BackendInfo { try await fake.info() }
    func perform(_ action: SettingsAction) async throws { try await fake.perform(action) }
    func changes() async -> AsyncStream<JSONValue> { await fake.changes() }
    func dataFolderRequest(_ payload: [UInt8], timeout: TimeInterval) async throws -> [UInt8] {
        try await transport.dataFolderRequest(payload, timeout: timeout)
    }
}

private func queryAnswer(path: String, defaultPath: String = "", pointed: String = "", state: String = "none") -> String {
    #"{"succeeded":true,"path":"\#(path)","default_path":"\#(defaultPath)","pointed_path":"\#(pointed)","movable":true,"last_move":{"id":1,"state":"\#(state)"}}"#
}

/// Every file and link under `folder`, relative, sorted.
private func tree(_ folder: URL) -> [String] {
    var found: [String] = []
    func walk(_ path: String, _ prefix: String) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            var info = stat()
            guard lstat(path + "/" + name, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                found.append(prefix + name + "/")
                walk(path + "/" + name, prefix + name + "/")
            } else {
                found.append(prefix + name)
            }
        }
    }
    walk(folder.path, "")
    return found.sorted()
}

private func makeFolder(_ url: URL) {
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// The records of both tiers, as the engine names them.
private let records = ["experience.jsonl", "experience.1.jsonl", "input-20261201.jsonl", "input-20261208.jsonl", "input-.jsonl",
                       "server-trace.jsonl", "server-trace.jsonl.1", "Server-Trace.JSONL.12", "tsf-4312-trace.jsonl", "tsf-4312-trace.jsonl.2",
                       "host-notes_1.jsonl", "host-a-b.jsonl.1"]
/// What is in a log folder (or looks close to a record) and must stay.
private let others = ["problems.log", "problems.log.1", "server-trace.jsonl.bak", "server-trace.jsonl.", "my-server-trace.jsonl",
                      "server-trace.json", "tsf-trace.jsonl", "tsf--trace.jsonl", "tsf-x1-trace.jsonl", "tsf-1-trace.jsonl.x",
                      "host-.jsonl", "host-a.jsonl.2", "host-a.b.jsonl", "host-a b.jsonl", "experience.2.jsonl", "experience.jsonl.bak",
                      "input.jsonl", "input-20261201.json", "input-20261201.jsonl.bak", "my-input-20261201.jsonl", "notes.txt"]

/// <folder>/logs/ with records and other files, and files beside logs/ that are not the engine's.
private func fillDataFolder(_ folder: URL) {
    let logs = folder.appendingPathComponent("logs", isDirectory: true)
    makeFolder(logs)
    for name in records + others { writeFile(name, to: logs.appendingPathComponent(name)) }
    writeFile("{}", to: folder.appendingPathComponent("default.json"))
    writeFile("not in logs", to: folder.appendingPathComponent("experience.jsonl"))
    writeFile("not in logs", to: folder.appendingPathComponent("input-20261201.jsonl"))
}

private let filledAfterDeleting: [String] = (others.map { "logs/" + $0 }
    + ["logs/", "default.json", "experience.jsonl", "input-20261201.jsonl"]).sorted()

private func thrownError(_ work: () throws -> Void) -> SettingsError? {
    do { try work(); return nil } catch { return error as? SettingsError }
}

/// A fake input method bundle with its nested settings program.
private func makeHost(identifier: String = "io.test.inputmethod.zhiyi", channel: String = "dev",
                      connection: Bool = true, helpers: String = "Contents/Helpers") -> (host: URL, settings: URL) {
    let host = makeTemporaryDirectory("host").appendingPathComponent("Test.app", isDirectory: true)
    let settings = host.appendingPathComponent(helpers + "/ZhiyiSettings.app", isDirectory: true)
    makeFolder(settings)
    makeFolder(host.appendingPathComponent("Contents"))
    var info: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL", "ZhiyiControlChannel": channel]
    if connection { info["InputMethodConnectionName"] = identifier + "_Connection" }
    (info as NSDictionary).write(to: host.appendingPathComponent("Contents/Info.plist"), atomically: true)
    return (host, settings)
}

private func addFiles(_ host: URL, _ relative: [String]) {
    for path in relative {
        let url = host.appendingPathComponent("Contents/" + path)
        makeFolder(url.deletingLastPathComponent())
        writeFile("x", to: url)
    }
}

@MainActor
func registerGeneralPrivacyTests() {
    func source(_ relative: String) -> String { readText(TestKit.repositoryRoot + "/" + relative) }

    // MARK: General page

    TestKit.test("general: the recommendation controls grey out as on Windows 1.9.1, and without a model all of them") {
        // settings_view_model.h is v1.9.1's, byte for byte (build_settings.sh, the input oracle).
        let windows = source("settings/settings_view_model.h")
        TestKit.expect(windows.contains("laya.exact_pinyin_first needs laya.rank or laya.compose,")
                       && windows.contains("laya.promote_position needs laya.rank. The three switches themselves never gray"),
                       "the Windows rule is the one ported")
        let switches = ["laya.rank", "laya.compose", "laya.next_words"]
        let keys = switches + ["laya.promote_position", "laya.exact_pinyin_first"]
        for key in keys {
            TestKit.expectEqual(PageRegistry.page(editing: ConfigKey(key)), .general, key)
            TestKit.expect(ControlRules.needsContextModel(ConfigKey(key)) && ControlRules.canBeGreyed(ConfigKey(key)), key)
        }
        TestKit.expect(!ControlRules.needsContextModel(ConfigKey("engine.emoji_candidates")))
        TestKit.expect(ConfigSchema.spec(for: ConfigKey("laya.enable")) == nil, "the master switch of before 1.9.1 is gone")
        var on = ConfigSchema.defaultDocument()
        for key in switches { on = on.setting(ConfigKey(key).path, to: .bool(true)) }
        let f = await Fixture.make(initial: on)
        TestKit.expect(f.model.hasContextModel, "unknown counts as there: nothing is greyed out")
        for key in keys { TestKit.expect(f.model.isEnabled(key), "\(key) usable with the model and the switches on") }
        TestKit.expect(f.model.set("laya.exact_pinyin_first", .bool(true)))
        TestKit.expect(f.model.set("laya.promote_position", .int(2)))
        // Word choice off: where its pick goes greys, the rest stays.
        TestKit.expect(f.model.set("laya.rank", .bool(false)))
        TestKit.expect(!f.model.isEnabled("laya.promote_position"))
        TestKit.expectEqual(f.model.int("laya.promote_position"), 2, "greyed, the value is kept")
        for key in switches + ["laya.exact_pinyin_first"] { TestKit.expect(f.model.isEnabled(key), "\(key) with word choice off") }
        // Sentences off too: exact pinyin first greys; next words never depends on them.
        TestKit.expect(f.model.set("laya.compose", .bool(false)))
        TestKit.expect(!f.model.isEnabled("laya.exact_pinyin_first") && f.model.bool("laya.exact_pinyin_first"), "greyed, kept")
        TestKit.expect(f.model.isEnabled("laya.next_words"))
        TestKit.expect(f.model.set("laya.next_words", .bool(false)))
        for key in switches { TestKit.expect(f.model.isEnabled(key), "\(key): no switch greys another") }
        TestKit.expect(f.model.set("laya.compose", .bool(true)))
        TestKit.expect(f.model.isEnabled("laya.exact_pinyin_first") && !f.model.isEnabled("laya.promote_position"),
                       "sentences alone are enough for exact pinyin first")
        // Where the pick goes is 1 or 2 (settings_view_model.cc Kind::kPosition).
        for bad in [JSONValue.int(0), .int(3), .string("2"), .bool(true)] {
            TestKit.expect(!f.model.set("laya.promote_position", bad), "\(bad)")
        }
        await f.settle()
        let saved = await f.backend.config
        TestKit.expectEqual(saved.value(at: ["laya", "rank"]), .bool(false))
        TestKit.expectEqual(saved.value(at: ["laya", "compose"]), .bool(true))
        TestKit.expectEqual(saved.value(at: ["laya", "next_words"]), .bool(false))
        TestKit.expectEqual(saved.value(at: ["laya", "promote_position"]), .int(2))
        TestKit.expectEqual(saved.value(at: ["laya", "exact_pinyin_first"]), .bool(true))
        TestKit.expectEqual(saved.value(at: ["laya", "enable"]), nil, "the old key is never written")
        TestKit.expect(!(await f.patches()).contains { $0.contains("\"enable\"") && $0.contains("laya") }, "nor sent")

        var asked: [[String?]] = []
        f.model.contextModelCheck = { asked.append([$0, $1]); return false }
        TestKit.expect(f.model.set("laya.rank", .bool(true)))
        for key in keys { TestKit.expect(!f.model.isEnabled(key), "\(key) greyed out without a model") }
        TestKit.expect(f.model.isEnabled("engine.emoji_candidates"), "and nothing else")
        let named = await Fixture.make(initial: on.setting(["laya", "model_dir"], to: .string("m"))
            .setting(["laya", "onnx"], to: .string("g.onnx")))
        var seen: [String?] = []
        named.model.contextModelCheck = { seen = [$0, $1]; return true }
        TestKit.expect(named.model.hasContextModel)
        TestKit.expectEqual(seen, ["m", "g.onnx"], "the model the configuration names is looked for")
    }

    TestKit.test("general: the input method around the program is found only where all of it says so") {
        let good = makeHost()
        let found = InputMethodHost.locate(settingsBundle: good.settings, settingsIdentifier: "io.test.inputmethod.zhiyi.settings")
        TestKit.expectEqual(found?.url.path, good.host.resolvingSymlinksInPath().path)
        TestKit.expectEqual(found?.bundleIdentifier, "io.test.inputmethod.zhiyi")
        TestKit.expectEqual(found?.channel, "dev")
        func refused(_ pair: (host: URL, settings: URL), _ identifier: String?) -> Bool {
            InputMethodHost.locate(settingsBundle: pair.settings, settingsIdentifier: identifier) == nil
        }
        TestKit.expect(refused(good, "io.test.inputmethod.zhiyidev.settings"), "another program's settings")
        TestKit.expect(refused(good, nil))
        TestKit.expect(refused(makeHost(connection: false), "io.test.inputmethod.zhiyi.settings"), "not an input method")
        TestKit.expect(refused(makeHost(helpers: "Contents/Resources"), "io.test.inputmethod.zhiyi.settings"), "not in Helpers")
        let alone = makeTemporaryDirectory("alone").appendingPathComponent("ZhiyiSettings.app", isDirectory: true)
        makeFolder(alone)
        TestKit.expect(InputMethodHost.locate(settingsBundle: alone, settingsIdentifier: "x.settings") == nil, "a build folder")
        // Where build_app.sh puts the program and how it names it.
        let package = source("mac/package/build_app.sh")
        TestKit.expect(package.contains("SETTINGS_REL=\"Contents/Helpers/$SETTINGS_NAME.app\""))
        TestKit.expect(source("mac/settings/build_settings.sh").contains(")\(InputMethodHost.settingsIdentifierSuffix)\""))
    }

    TestKit.test("general: a model is there only with the files the engine asks for, and ONNX Runtime") {
        let dylib = "Frameworks/libonnxruntime.dylib"
        func has(_ files: [String], directory: String? = nil, graph: String? = nil) -> Bool {
            let made = makeHost()
            addFiles(made.host, files)
            return InputMethodHost(url: made.host, bundleIdentifier: "x", channel: "dev")
                .hasContextModel(modelDirectory: directory, wholeGraph: graph)
        }
        // What build_app.sh puts into an app with a model.
        let package = source("mac/package/build_app.sh")
        guard let list = firstMatch(#"\nLAYA_FILES="([^"]+)""#, in: package)?[1] else { return TestKit.fail("no LAYA_FILES") }
        let packaged = list.split(separator: " ").map { "Resources/laya/" + $0 }
        TestKit.expect(has(packaged + [dylib]), "a packaged model")
        TestKit.expect(has(packaged + [dylib], directory: "", graph: ""), "empty names are the defaults")
        TestKit.expect(!has([]), "an app without a model")
        TestKit.expect(!has(packaged), "no ONNX Runtime")
        TestKit.expect(!has([dylib]))
        for missing in ["tokenizer.json", "laya.feather.onnx", "unified_vocab.json"] {
            TestKit.expect(!has(packaged.filter { !$0.hasSuffix("/" + missing) } + [dylib]), "without \(missing)")
        }
        TestKit.expect(has(["Resources/laya/tokenizer.json", "Resources/laya/laya.int8g.onnx", dylib]), "the whole graph")
        TestKit.expect(has(["Resources/other/tokenizer.json", "Resources/other/g.onnx", dylib], directory: "other", graph: "g.onnx"))
        TestKit.expect(!has(packaged + [dylib], directory: "other"), "the configured folder is the one looked into")
        TestKit.expect(!has(["Resources/laya/tokenizer.json/x", "Resources/laya/laya.int8g.onnx", dylib]), "a folder is not a file")
        let elsewhere = makeTemporaryDirectory("model")
        writeFile("x", to: elsewhere.appendingPathComponent("tokenizer.json"))
        writeFile("x", to: elsewhere.appendingPathComponent("laya.int8g.onnx"))
        TestKit.expect(has([dylib], directory: elsewhere.path), "an absolute model folder")
        // The engine's own lists and defaults.
        let reranker = source("engine/src/laya/reranker.cpp")
        let graphs = firstMatch(#"kOneGraphFiles\[kOneGraphFileCount\] = \{(.*?)\}"#, in: reranker)?[1] ?? ""
        TestKit.expectEqual(allMatches(#""([^"]+)""#, in: graphs).map { $0[1] }, InputMethodHost.oneGraphModelFiles)
        let header = source("engine/include/cxxime/config.h")
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "LayaConfig", member: "model_dir"),
                            .string(InputMethodHost.defaultModelDirectory))
        TestKit.expectEqual(engineCodeDefault(header: header, structName: "LayaConfig", member: "onnx"),
                            .string(InputMethodHost.defaultWholeGraph))
    }

    TestKit.test("start: the input method is opened only when it is not running, and once at a time") {
        let host = InputMethodHost(url: URL(fileURLWithPath: "/x/Test.app"), bundleIdentifier: "x", channel: "dev")
        @MainActor final class System { var running = true; var opened: [URL] = []; var answer: String?; var waits = 0 }
        let system = System()
        let starter = InputMethodStarter(host: host, isRunning: { system.running },
                                         open: { system.opened.append($0); return system.answer },
                                         answerTime: { system.waits += 1 })
        TestKit.expect(starter.message == nil && starter.canStart)
        await starter.start()
        TestKit.expectEqual(starter.state, .alreadyRunning)
        TestKit.expect(system.opened.isEmpty, "a running input method is left alone")
        system.running = false
        system.answer = "no such application"
        await starter.start()
        TestKit.expectEqual(starter.state, .failed("no such application"))
        TestKit.expectEqual(starter.message, ErrorMessage(key: "mac.not_running.start_failed", args: ["no such application"]))
        TestKit.expectEqual(system.waits, 0)
        system.answer = nil
        await starter.start()
        TestKit.expectEqual(starter.state, .noAnswer)
        TestKit.expectEqual(system.opened, [host.url, host.url])
        TestKit.expectEqual(system.waits, 1)

        @MainActor final class Gate { var open = false; var count = 0 }
        let gate = Gate()
        let slow = InputMethodStarter(host: host, isRunning: { false }, open: { _ in gate.count += 1; return nil },
                                      answerTime: { while !gate.open { try? await Task.sleep(nanoseconds: 1_000_000) } })
        let first = Task { await slow.start() }
        TestKit.expect(await eventually { slow.state == .starting && gate.count == 1 })
        TestKit.expect(!slow.canStart, "the button waits")
        await slow.start()
        TestKit.expectEqual(gate.count, 1, "not opened twice")
        gate.open = true
        await first.value
        TestKit.expect(slow.canStart)

        let strings = UIStrings.load(language: "zh-CN", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        for state in [starter.message, slow.message] {
            TestKit.expect(state.map { strings.resolution(of: $0.key).layer != nil } == true)
        }
    }

    TestKit.test("start: offered only for the socket the surrounding input method serves") {
        let made = makeHost(channel: "dev")
        func offered(_ arguments: [String], channel: String? = "dev") -> Bool {
            InputMethodStarter.host(for: arguments, settingsBundle: made.settings,
                                    settingsIdentifier: "io.test.inputmethod.zhiyi.settings", channel: channel) != nil
        }
        TestKit.expect(offered(["app"]))
        TestKit.expect(offered(["app", "--page", "about"]))
        TestKit.expect(!offered(["app", "--control-socket", "/x.sock"]))
        TestKit.expect(!offered(["app", "--channel", "dev"]))
        TestKit.expect(!offered(["app"], channel: "release"), "another channel")
        TestKit.expect(!offered(["app"], channel: nil))
        // The pane offers it only when there is one, and does not load the window itself.
        let root = source("mac/settings/Sources/App/RootView.swift")
        TestKit.expect(root.contains("case .failed(.serverUnavailable): NotRunningView(starter: inputMethod)"))
        TestKit.expect(root.contains("if let starter { StartInputMethodButton(starter: starter) }"))
        let app = source("mac/settings/Sources/App/SettingsApp.swift")
        TestKit.expect(app.contains("inputMethod: context.inputMethod"))
        TestKit.expect(app.contains("createsNewApplicationInstance = false"), "never a second input method")
        TestKit.expect(app.contains("model.contextModelCheck = { host.hasContextModel(modelDirectory: $0, wholeGraph: $1) }"))
    }

    // MARK: Records

    TestKit.test("records: the names are the ones of the engine's delete_all_logs") {
        let engine = source("engine/src/experience_log.cc")
        let files = ["kExperienceFile", "kExperienceOldFile"].map { name in
            firstMatch(#"constexpr wchar_t \#(name)\[\] = L"([^"]+)";"#, in: engine)?[1] ?? "?"
        }
        TestKit.expectEqual(files, ExperienceRecords.experienceFiles)
        TestKit.expectEqual(firstMatch(#"constexpr wchar_t kInputPrefix\[\] = L"([^"]+)";"#, in: engine)?[1],
                            ExperienceRecords.inputPrefix)
        TestKit.expect(engine.contains("const std::string suffix = \"\(ExperienceRecords.inputSuffix)\";"))
        let all = engine.components(separatedBy: "bool ExperienceLog::delete_all_logs").last ?? ""
        let body = all.components(separatedBy: "#else").last?.components(separatedBy: "#endif").first ?? ""
        TestKit.expect(body.contains(#"{dir + L"/" + kExperienceFile, dir + L"/" + kExperienceOldFile}"#)
                       && body.contains("input_files(dir)") && body.contains("trace_files(dir)"),
                       "delete_all_logs still deletes these three sets")
        TestKit.expectEqual(allMatches(#"paths"#, in: body).count, 3, "and no other")
        // The names of the diagnostic log are is_trace_log_filename's.
        let traces = source("shared/src/diagnostic_log_maintenance.cc").components(separatedBy: "bool is_trace_log_filename(").last ?? ""
        TestKit.expect(traces.contains(#"L"server-trace.jsonl""#) && traces.contains(#"L"tsf-""#)
                       && traces.contains(#"L"-trace.jsonl""#) && traces.contains("return is_host_trace_filename(lower);"))
        for name in others { TestKit.expect(!ExperienceRecords.isTraceLog(Array(name.utf8)), name) }
        for name in records { TestKit.expectEqual(ExperienceRecords.isTraceLog(Array(name.utf8)), !name.hasPrefix("experience") && !name.hasPrefix("input"), name) }
        TestKit.expect(source("shared/src/diagnostic_log_path.cc").contains("user_dir + \"\(ExperienceRecords.logFolderName)\""),
                       "the logs of macOS are in <user data folder>/logs")
        for name in records.filter({ $0.hasPrefix("input") }) { TestKit.expect(ExperienceRecords.isInputLog(Array(name.utf8)), name) }
        for name in others + ["Input-1.jsonl", "input-1.JSONL", "input-", ".jsonl"] {
            TestKit.expect(!ExperienceRecords.isInputLog(Array(name.utf8)), name)
        }
    }

    TestKit.test("records: only the experience, input and diagnostic logs are deleted") {
        let data = makeTemporaryDirectory("记录 data")
        fillDataFolder(data)
        let logs = data.appendingPathComponent("logs", isDirectory: true)
        // A folder that only looks like a log, and logs of a subfolder: both stay.
        makeFolder(logs.appendingPathComponent("input-folder.jsonl"))
        makeFolder(logs.appendingPathComponent("server-trace.jsonl.7"))
        writeFile("kept", to: logs.appendingPathComponent("input-folder.jsonl/input-1.jsonl"))
        // A link named like a log goes; what it points to stays.
        let target = data.appendingPathComponent("target.txt")
        writeFile("kept", to: target)
        symlink(target.path, logs.appendingPathComponent("input-link.jsonl").path)
        symlink("/nowhere/at/all", logs.appendingPathComponent("input-broken.jsonl").path)
        // A link to a folder is a link: it goes too, and nothing in the folder does.
        let linked = makeTemporaryDirectory("linked-folder")
        writeFile("kept", to: linked.appendingPathComponent("input-2.jsonl"))
        let folderLink = logs.appendingPathComponent("input-folderlink.jsonl").path
        symlink(linked.path, folderLink)
        TestKit.expectEqual(thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [data.path])) }, nil)
        TestKit.expectEqual(tree(data), (filledAfterDeleting + ["logs/input-folder.jsonl/", "logs/input-folder.jsonl/input-1.jsonl",
                                                                "logs/server-trace.jsonl.7/",
                                                                "target.txt"]).sorted())
        TestKit.expectEqual(readText(target.path), "kept")
        var info = stat()
        TestKit.expect(lstat(folderLink, &info) != 0, "the link to a folder stayed")
        TestKit.expectEqual(readText(linked.appendingPathComponent("input-2.jsonl").path), "kept")
        TestKit.expectEqual(thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [data.path])) }, nil,
                            "nothing left to delete is not a failure")
        let bare = makeTemporaryDirectory("bare")
        TestKit.expectEqual(thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [bare.path])) }, nil)
        TestKit.expectEqual(tree(bare), [], "no logs folder is made")
        TestKit.expectEqual(thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [bare.path + "/gone"])) },
                            .errno(ENOENT, path: bare.path + "/gone"), "a data folder that is not there is not 'deleted'")
    }

    TestKit.test("records: what cannot be deleted is reported, and the rest is still deleted") {
        let data = makeTemporaryDirectory("locked")
        fillDataFolder(data)
        let logs = data.path + "/logs"
        let stuck = logs + "/experience.jsonl"
        TestKit.expectEqual(chflags(stuck, UInt32(UF_IMMUTABLE)), 0)
        let error = thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [data.path])) }
        TestKit.expectEqual(error, .errno(EPERM, path: stuck))
        TestKit.expectEqual(chflags(stuck, 0), 0)
        TestKit.expectEqual(tree(data), (filledAfterDeleting + ["logs/experience.jsonl"]).sorted(), "all the others went")
        // A log folder that cannot be listed or changed.
        let closed = makeTemporaryDirectory("closed")
        fillDataFolder(closed)
        chmod(closed.path + "/logs", 0)
        let refused = thrownError { try ExperienceRecords.delete(ExperienceRecords.Folders(dataFolders: [closed.path])) }
        chmod(closed.path + "/logs", 0o700)
        if case .errno(EACCES, _)? = refused {} else { TestKit.fail("expected EACCES, got \(String(describing: refused))") }
        TestKit.expect(tree(closed).contains("logs/input-20261201.jsonl"))
    }

    TestKit.test("records: the data folder in use, the default one and a chosen one are all cleared") {
        let root = makeTemporaryDirectory("folders")
        let moved = root.appendingPathComponent("moved/ZhiyiDev", isDirectory: true)
        let standard = root.appendingPathComponent("default/ZhiyiDev", isDirectory: true)
        fillDataFolder(moved)
        fillDataFolder(standard)
        func info(path: String, defaultPath: String, pointed: String, state: String = "none") async -> DataFolderInfo? {
            let transport = ScriptedDataFolderTransport([.success(queryAnswer(path: path, defaultPath: defaultPath,
                                                                              pointed: pointed, state: state))])
            return try? await DataFolderClient(transport: transport).query()
        }
        // Moved: the folder in use is the chosen one; the default has records of an earlier time.
        guard let usual = await info(path: moved.path + "/", defaultPath: standard.path + "/", pointed: moved.path + "/") else {
            return TestKit.fail("no info")
        }
        let folders = try? ExperienceRecords.folders(of: usual)
        TestKit.expectEqual(folders, ExperienceRecords.Folders(dataFolders: [moved.path, standard.path], unreachable: nil))
        if let folders { TestKit.expectEqual(thrownError { try ExperienceRecords.delete(folders) }, nil) }
        TestKit.expectEqual(tree(moved), filledAfterDeleting)
        TestKit.expectEqual(tree(standard), filledAfterDeleting)
        // The chosen folder is not there: the default is in use, and the failure names the other.
        fillDataFolder(standard)
        let away = root.path + "/unplugged/ZhiyiDev"
        guard let fallback = await info(path: standard.path + "/", defaultPath: standard.path + "/", pointed: away + "/") else {
            return TestKit.fail("no info")
        }
        let partly = try? ExperienceRecords.folders(of: fallback)
        TestKit.expectEqual(partly, ExperienceRecords.Folders(dataFolders: [standard.path], unreachable: away))
        if let partly { TestKit.expectEqual(thrownError { try ExperienceRecords.delete(partly) }, .recordsUnreachable(path: away)) }
        TestKit.expectEqual(tree(standard), filledAfterDeleting, "what can be reached is deleted")
        // The chosen folder is back but the default is still in use (until a restart): cleared too.
        fillDataFolder(standard)
        fillDataFolder(moved)
        if let back = await info(path: standard.path, defaultPath: standard.path, pointed: moved.path),
           let both = try? ExperienceRecords.folders(of: back) {
            TestKit.expectEqual(thrownError { try ExperienceRecords.delete(both) }, nil)
            TestKit.expectEqual(tree(moved), filledAfterDeleting)
        } else {
            TestKit.fail("no folders")
        }
        // While the data is copied nothing is deleted; no folder in the answer is refused.
        for state in ["scheduled", "stopping", "copying", "starting", "somethingnew"] {
            if let busy = await info(path: moved.path, defaultPath: "", pointed: "", state: state) {
                TestKit.expectEqual(thrownError { _ = try ExperienceRecords.folders(of: busy) }, .errno(EBUSY, path: moved.path), state)
            }
        }
        for state in ["none", "done", "failed", "deleting_old"] {
            if let free = await info(path: moved.path, defaultPath: "", pointed: "", state: state) {
                TestKit.expectEqual(thrownError { _ = try ExperienceRecords.folders(of: free) }, nil, state)
            }
        }
        for path in ["", "relative/folder", "/", "///"] {
            if let odd = await info(path: path, defaultPath: standard.path, pointed: "") {
                TestKit.expectEqual(thrownError { _ = try ExperienceRecords.folders(of: odd) }, .malformedReply("no data folder"), path)
            }
        }
        let strings = UIStrings.load(language: "en-US", from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
        TestKit.expect(ErrorMessages.text(for: SettingsError.recordsUnreachable(path: away), strings: strings).contains(away))
        TestKit.expect(ErrorMessages.text(for: SettingsError.cannotOpen(path: away), strings: strings).contains(away))
    }

    TestKit.test("records: \"Delete all records\" over the socket asks for the data folder and deletes there") {
        guard let s = DataFolderSocket.session() else { return }
        defer { s.close() }
        let data = makeTemporaryDirectory("socket-data")
        fillDataFolder(data)
        let work = Task { try await s.backend.perform(.deleteExperienceRecords) }
        let taken = await DataFolderSocket.serve(s.server, "query", queryAnswer(path: data.path + "/"))
        TestKit.expectEqual(taken?.type, ControlMessageType.dataFolderRequest.rawValue)
        do { try await work.value } catch { TestKit.fail("\(error)") }
        TestKit.expectEqual(tree(data), filledAfterDeleting)
        // Nobody to ask: nothing is guessed and nothing deleted.
        fillDataFolder(data)
        s.server.shutdownListener()
        do {
            try await s.backend.perform(.deleteExperienceRecords)
            TestKit.fail("done without an answer")
        } catch {
            TestKit.expectEqual(error as? SettingsError, .serverUnavailable)
        }
        TestKit.expect(tree(data).contains("logs/experience.jsonl"))
    }

    TestKit.test("records: \"Open log folder\" opens <data folder>/logs, making it when it is missing") {
        let data = makeTemporaryDirectory("open-data")
        @MainActor func attempt(_ answer: Result<String, SettingsError>, opens: Bool = true) async -> (Bool, [String], SettingsError?) {
            let model = ConfigModel(backend: DataFolderBackend([answer]), scheduler: ManualScheduler())
            var opened: [String] = []
            let done = await model.openLogFolder { opened.append($0.path); return opens }
            return (done, opened, model.failure?.error)
        }
        let first = await attempt(.success(queryAnswer(path: data.path + "/")))
        TestKit.expectEqual(first.0, true)
        TestKit.expectEqual(first.1, [data.path + "/logs"])
        TestKit.expectEqual(first.2, nil)
        var info = stat()
        TestKit.expect(stat(data.path + "/logs", &info) == 0 && info.st_mode & 0o777 == 0o700, "private to the user")
        let again = await attempt(.success(queryAnswer(path: data.path)), opens: false)
        TestKit.expectEqual(again.2, .cannotOpen(path: data.path + "/logs"))
        let gone = await attempt(.success(queryAnswer(path: data.path + "/no/such")))
        TestKit.expect(gone.1.isEmpty && gone.2 == .errno(ENOENT, path: data.path + "/no/such"))
        TestKit.expect(!FileManager.default.fileExists(atPath: data.path + "/no"), "the data folder is not made here")
        let odd = makeTemporaryDirectory("file-logs")
        writeFile("a file", to: odd.appendingPathComponent("logs"))
        let file = await attempt(.success(queryAnswer(path: odd.path)))
        TestKit.expect(file.1.isEmpty, "a file is never handed to the system to open")
        TestKit.expectEqual(file.2, .errno(ENOTDIR, path: odd.path + "/logs"))
        let away = await attempt(.failure(.serverUnavailable))
        TestKit.expect(away.0 == false && away.1.isEmpty && away.2 == .serverUnavailable)
        let fake = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        TestKit.expect(!(await fake.openLogFolder { _ in TestKit.fail("opened"); return true }))
        let page = source("mac/settings/Sources/App/PrivacyPage.swift")
        TestKit.expect(page.contains("Button(text.tr(\"privacy.open_logs\")) {")
                       && page.contains("await model.openLogFolder { NSWorkspace.shared.open($0) }"))
        TestKit.expect(page.contains("if await model.perform(.deleteExperienceRecords) { deletedNotice = true } else { deleteFailed = true }")
                       && page.contains(#"if deleteFailed { HintText(text.tr("privacy.delete_failed")) }"#), "a failure is said on the page")
    }

    // MARK: Data folder progress, About, versions

    TestKit.test("data folder: the progress line says what the input method says") {
        func status(_ state: DataFolderMoveStatus.State, copied: UInt64 = 0, total: UInt64 = 0) -> DataFolderMoveStatus {
            var status = DataFolderMoveStatus()
            status.state = state
            status.copiedBytes = copied
            status.totalBytes = total
            return status
        }
        let moving = ErrorMessage(key: "general.data_moving")
        TestKit.expectEqual(DataFolderText.progress(nil), moving)
        TestKit.expectEqual(DataFolderText.progress(status(.stopping, total: 5_000_000)), moving)
        TestKit.expectEqual(DataFolderText.progress(status(.copying, total: 5_000_000)), moving, "no bytes yet")
        TestKit.expectEqual(DataFolderText.progress(status(.copying, copied: 2_097_152, total: 5_242_880)),
                            ErrorMessage(key: "general.data_progress", args: ["2", "5"]))
        TestKit.expectEqual(DataFolderText.progress(status(.deletingOld)), ErrorMessage(key: "mac.general.data_deleting_old"))
    }

    TestKit.test("data folder: the flow publishes the progress while it follows a move") {
        func answer(_ state: String, copied: Int = 0) -> Result<String, SettingsError> {
            .success(#"{"succeeded":true,"path":"/a/","movable":true,"last_move":{"id":4,"state":"\#(state)","copied_bytes":\#(copied),"total_bytes":3145728}}"#)
        }
        let transport = ScriptedDataFolderTransport([answer("copying", copied: 1_048_576), answer("copying", copied: 2_097_152),
                                                     .failure(.serverUnavailable), answer("deleting_old"), answer("done")])
        let flow = DataFolderFlow(client: DataFolderClient(transport: transport), pollInterval: 0.001, pause: { _ in })
        var seen: [ErrorMessage] = []
        let watching = flow.$progress.sink { seen.append($0) }
        defer { watching.cancel() }
        await flow.refresh()   // opened while a move runs: follows it to its end
        TestKit.expectEqual(seen.dropFirst().map { [$0.key] + $0.args },
                            [["general.data_progress", "1", "3"], ["general.data_progress", "2", "3"], ["general.data_moving"],
                             ["mac.general.data_deleting_old"]])
        TestKit.expect(!flow.isMoving)
        TestKit.expect(source("mac/settings/Sources/App/DataFolderCard.swift")
            .contains("Text(text.format(flow.progress.key, flow.progress.args))"))
    }

    TestKit.test("about: the licence beside the version is the one Windows shows and the repository has") {
        TestKit.expect(source("settings/editor_about_panel.cc").contains("L\" \" CXXIME_VERSION_WSTRING L\" · \(AboutLinks.licence)\""))
        TestKit.expect(source("LICENSE").contains("GNU GENERAL PUBLIC LICENSE") && source("LICENSE").contains("Version 3"))
        let about = source("mac/settings/Sources/App/AboutPage.swift")
        TestKit.expect(about.contains(#"text.tr("about.version") + " " + (model.info.version.isEmpty ? updates.currentVersion : model.info.version)"#))
        TestKit.expect(about.contains(#"+ " · " + AboutLinks.licence)"#))
    }

    TestKit.test("about: the QQ group is the one of the READMEs") {
        let about = source("mac/settings/Sources/App/AboutPage.swift")
        TestKit.expect(about.contains("Text(verbatim: AboutLinks.group).textSelection(.enabled)"))
        TestKit.expect(source("README.md").contains("群号 **\(AboutLinks.group)**"))
        TestKit.expect(source("README_EN.md").contains("number **\(AboutLinks.group)**"))
    }

    TestKit.test("about: a window that loaded from a pushed configuration has the version too") {
        let model = ConfigModel(backend: StreamBackend(config: .object([:])), scheduler: ManualScheduler())
        model.receive(external: ConfigSchema.defaultDocument())
        TestKit.expect(await eventually { model.info.version == "stream" })
    }
}
