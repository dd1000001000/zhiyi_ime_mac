// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Export Diagnostics" (Core/Diagnostics*.swift, ZipWriter.swift): what of each file goes in, that
// the user's words, typed text, settings and names do not, the zip, and the card's states. Every
// folder here is made by the test; nothing of the user's is read.

import CryptoKit
import Foundation

/// Words that stand for the user's: none of them may be anywhere in a diagnostics package.
private let secrets = ["SECRETTYPED", "秘密词语", "SECRETPHRASE", "zhangsan", "张三丰", "Zhang-MacBook", "MyDisk Data"]

private let home = "/Users/zhangsan"

private func redactor() -> DiagnosticsRedactor {
    DiagnosticsRedactor(folders: [(home, "~"), ("/Volumes/MyDisk Data/stuff/Zhiyi/", "<data folder>")],
                        names: ["zhangsan", "张三丰", "Zhang-MacBook", "Q"])
}

private func entry(_ bundle: DiagnosticsBundle, _ name: String) -> String {
    bundle.entries.first { $0.name == name }.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
}

private func makeFolder(_ url: URL) {
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

/// A crash report as macOS writes one: a header line, then the body, with slashes escaped.
private func report(process: String, identifier: String, path: String) -> String {
    let header = #"{"app_name":"\#(process)","timestamp":"2026-12-07 21:30:45.00 +0800","app_version":"1.0","bundleID":"\#(identifier)","bug_type":"309","os_version":"macOS 27.0 (26A1)","incident_id":"SECRETINCIDENT","name":"\#(process)"}"#
    let escaped = path.replacingOccurrences(of: "/", with: "\\/")
    let body = """
    {
      "procName" : "\(process)",
      "procPath" : "\(escaped)",
      "captureTime" : "2026-12-07 21:30:45.1234 +0800",
      "userID" : 501,
      "crashReporterKey" : "SECRETKEY",
      "bootSessionUUID" : "SECRETBOOT",
      "sleepWakeUUID" : "SECRETSLEEP",
      "bundleInfo" : {"CFBundleIdentifier":"\(identifier)","CFBundleShortVersionString":"1.0","CFBundleVersion":"7"},
      "exception" : {"type":"EXC_BAD_ACCESS","signal":"SIGSEGV","subtype":"KERN_INVALID_ADDRESS at 0x0000000000000010","codes":"0x1, 0x10","rawCodes":[1,16]},
      "termination" : {"namespace":"SIGNAL","indicator":"Segmentation fault: 11","code":11,"byProc":"exc handler","reasons":["SECRETTYPED"]},
      "faultingThread" : 0,
      "vmRegionInfo" : "SECRETTYPED near 0x10",
      "instructionByteStream" : {"beforePC":"SECRETTYPED"},
      "asi" : {"libsystem_c.dylib":["abort() called"],
               "CoreFoundation":["*** Terminating app due to uncaught exception 'NSRangeException', reason: 'out of bounds: SECRETTYPED'"],
               "libswiftCore.dylib":["ZhiyiDev/Adapter.swift:42: Fatal error: no word 秘密词语"],
               "libc++abi.dylib":["libc++abi: terminating due to uncaught exception of type nlohmann::json_abi::parse_error: SECRETPHRASE"],
               "other.dylib":["SECRETTYPED was the input"]},
      "ktriageinfo" : "SECRETTYPED",
      "threads" : [{"id":1,"name":"zhiyi engine","queue":"com.apple.main-thread","triggered":true,
                    "threadState":{"x":[{"value":1,"symbolLocation":0,"symbol":"SECRETTYPED"}],"flavor":"ARM_THREAD_STATE64"},
                    "frames":[{"imageOffset":100,"symbol":"cxxime::Engine::process_key()","symbolLocation":12,"imageIndex":0,
                               "sourceFile":"\\/Users\\/zhangsan\\/code\\/engine.cc","sourceLine":3,"secret":"SECRETTYPED"}]}],
      "usedImages" : [{"name":"\(process)","path":"\(escaped)","uuid":"1234","base":4294967296,"size":10,"arch":"arm64"},
                      {"name":"plugin","path":"\\/Users\\/zhangsan\\/Library\\/plugin.dylib","uuid":"5678","base":18446744073709551615,"size":0}],
      "unknownNewField" : "SECRETTYPED"
    }
    """
    return header + "\n" + body
}

private struct DiagnosticsFixture {
    let root: URL
    let app: URL
    let data: URL
    let crashes: URL
    let facts: DiagnosticsFacts

    init() {
        root = makeTemporaryDirectory("diag")
        app = root.appendingPathComponent("home/Library/Input Methods/ZhiyiDev.app", isDirectory: true)
        let settings = app.appendingPathComponent("Contents/Helpers/ZhiyiSettings.app", isDirectory: true)
        data = root.appendingPathComponent("home/Library/Application Support/ZhiyiDev", isDirectory: true)
        crashes = root.appendingPathComponent("home/Library/Logs/DiagnosticReports", isDirectory: true)
        for folder in [app.appendingPathComponent("Contents/MacOS"), app.appendingPathComponent("Contents/Resources/data"),
                       settings.appendingPathComponent("Contents/MacOS"), data.appendingPathComponent("logs"),
                       data.appendingPathComponent("phrases"), crashes.appendingPathComponent("Retired")] {
            makeFolder(folder)
        }
        let plist: [String: Any] = ["CFBundleIdentifier": "io.example.zhiyidev", "CFBundleExecutable": "ZhiyiDev",
                                    "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45", "ZhiyiAppSupportDir": "ZhiyiDev"]
        (plist as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true)
        writeFile("the executable", to: app.appendingPathComponent("Contents/MacOS/ZhiyiDev"))
        writeFile("abc", to: app.appendingPathComponent("Contents/Resources/data/pinyin.dict.bin"))
        writeFile("settings", to: settings.appendingPathComponent("Contents/MacOS/ZhiyiSettings"))
        try! FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources/link").path,
                                                   withDestinationPath: data.appendingPathComponent("phrases/phrases.ini").path)
        try! FileManager.default.createSymbolicLink(atPath: app.appendingPathComponent("Contents/Resources/current").path,
                                                   withDestinationPath: "data/pinyin.dict.bin")

        // What must never be in the package.
        writeFile("code,1=SECRETPHRASE\n", to: data.appendingPathComponent("phrases/phrases.ini"))
        writeFile(#"{"punctuation":{"keys":[{"full":"SECRETPHRASE"}]}}"#, to: data.appendingPathComponent("default.json"))
        writeFile("秘密词语\tmimi\n", to: data.appendingPathComponent("user_pinyin.tsv"))
        writeFile(#"{"t":"x","event":"input","committed":"SECRETTYPED"}"# + "\n", to: data.appendingPathComponent("logs/input-20261207.jsonl"))
        writeFile(#"{"input":"SECRETTYPED"}"# + "\n", to: data.appendingPathComponent("logs/server-trace.jsonl"))

        let stamp = "2026-12-07 21:00:00 ZhiyiDev"
        writeFile("""
        \(stamp) [config] cannot write /Users/zhangsan/秘密词语/default.json: Permission denied (13)
        \(stamp) [config] the new settings are not valid JSON: [json.exception.parse_error.101] parse error at line 1, column 20: syntax error; last read: '"SECRETPHRASE'
        \(stamp) [service] A dictionary does not load.
        \(stamp) [config] a message of a later version about SECRETTYPED
        \(stamp) [config] saving the settings failed: Disk quota exceeded (69)
        SECRETTYPED on a line of its own

        """, to: data.appendingPathComponent("logs/problems.log"))
        writeFile("""
        {"t":"2026-12-07T13:00:00Z","event":"start","version":"1.2.3","macos":"27.0","cpu_count":8,"memory_gb":16,"user":"zhangsan"}
        {"t":"2026-12-07T13:00:01Z","event":"config","settings":{"input_style":"pinyin","page_size":9,"theme":"秘密词语","fuzzy_groups":["z_zh","秘密词语"],"switch_keys":{"punct":"Control+period","word":"SECRETTYPED"},"punctuation":"SECRETPHRASE"}}
        {"t":"2026-12-07T13:30:00Z","event":"health","errors":1,"laya":"ready"}
        {"t":"2026-12-07T13:30:01Z","event":"stats","keys":5,"note":"SECRETTYPED"}
        SECRETTYPED

        """, to: data.appendingPathComponent("logs/experience.jsonl"))

        let ours = app.path + "/Contents/MacOS/ZhiyiDev"
        writeFile(report(process: "ZhiyiDev", identifier: "io.example.zhiyidev", path: ours),
                  to: crashes.appendingPathComponent("ZhiyiDev-2026-12-07-213045.ips"))
        writeFile(report(process: "llama-server", identifier: "llama-server",
                         path: "/Users/USER/Library/Input Methods/ZhiyiDev.app/Contents/Helpers/llama-server"),
                  to: crashes.appendingPathComponent("Retired/llama-server-2026-12-06-100000.ips"))
        // Another program of the same name, and other programs: not ours.
        writeFile(report(process: "llama-server", identifier: "llama-server", path: "/opt/homebrew/bin/llama-server"),
                  to: crashes.appendingPathComponent("llama-server-2026-12-05-100000.ips"))
        writeFile(report(process: "SomethingElse", identifier: "x", path: "/Applications/SomethingElse"),
                  to: crashes.appendingPathComponent("SomethingElse-2026-12-05-100000.ips"))
        writeFile("not json", to: crashes.appendingPathComponent("zhiyi-asr-worker-2026-12-05-100000.ips"))

        facts = DiagnosticsFacts(
            homes: [root.appendingPathComponent("home").path, "/Users/zhangsan"], userNames: ["zhangsan", "张三丰"],
            computerNames: ["Zhang-MacBook"], system: ["macos": .string("Version 27.0"), "cpu_count": .int(8)],
            settingsBundle: settings, settingsIdentifier: "io.example.zhiyidev.settings", settingsExecutable: "ZhiyiSettings",
            settingsVersion: "1.2.3", settingsBuild: "45", channel: "dev",
            host: InputMethodHost(url: app, bundleIdentifier: "io.example.zhiyidev", channel: "dev"),
            crashFolders: [crashes, crashes.appendingPathComponent("Retired")], engineLogFolder: nil)
    }

    func input(answered: DataFolderInfo? = nil, pointer: String? = nil) -> DiagnosticsInput {
        DiagnosticsAssembly.input(facts: facts, answered: answered, pointer: pointer, inputSource: .enabled, running: false,
                                  now: Date(timeIntervalSince1970: 1_796_700_000))
    }
}

@MainActor
private final class Gate {
    var open = false
}

/// Runs a program of the system and gives its exit status and output.
private func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    guard (try? process.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

@MainActor
func registerDiagnosticsTests() {

    TestKit.test("diagnostics: paths and names are replaced, and only as whole names") {
        let r = redactor()
        TestKit.expectEqual(r.redact("cannot open /Users/zhangsan/Library/x"), "cannot open ~/Library/x")
        TestKit.expectEqual(r.redact("/Users/zhangsan"), "~")
        TestKit.expectEqual(r.redact("/users/ZhangSan/a"), "~/a", "the file system ignores case")
        TestKit.expectEqual(r.redact("/Users/zhangsanfeng/a"), "/Users/<user>/a", "not the home folder: another account")
        TestKit.expectEqual(r.redact("/Users/lisi/a and /Users/Shared/b and /Users/USER/c"),
                            "/Users/<user>/a and /Users/Shared/b and /Users/USER/c")
        TestKit.expectEqual(r.redact("/System/Volumes/Data/Users/zhangsan/a /System/Volumes/Data/Users/lisi/b"),
                            "~/a /Users/<user>/b")
        TestKit.expectEqual(r.redact("/System/Volumes/Preboot/x"), "/System/Volumes/Preboot/x")
        TestKit.expectEqual(r.redact("/Volumes/MyDisk Data/stuff/Zhiyi/logs"), "<data folder>/logs")
        TestKit.expectEqual(r.redact("on /Volumes/Time Machine 2/x"), "on /Volumes/<volume>/x")
        TestKit.expectEqual(r.redact("owner zhangsan, ZHANGSAN's; 张三丰的电脑; host Zhang-MacBook.local"),
                            "owner <user>, <user>'s; <user>的电脑; host <user>.local")
        TestKit.expectEqual(r.redact("zhangsanfeng Q zhiyi"), "zhangsanfeng Q zhiyi", "parts of words, one letter")
        let generic = DiagnosticsRedactor(folders: [("/Users/mac", "~")], names: ["Mac", "MacBook-Pro", "mac", "localhost", "zhangsan"])
        TestKit.expectEqual(generic.redact("ui.mac.en-US.json on a MacBook-Pro, localhost, /Users/mac/a, zhangsan"),
                            "ui.mac.en-US.json on a MacBook-Pro, localhost, ~/a, <user>", "a name that names nobody stays")
        let json = r.redact(json: ["a": ["/Users/zhangsan/b", 5, true] as [Any], "c": "张三丰"]) as? [String: Any]
        TestKit.expectEqual((json?["a"] as? [Any])?.first as? String, "~/b")
        TestKit.expectEqual(json?["c"] as? String, "<user>")
    }

    TestKit.test("diagnostics: problems.log keeps only what is known, and nothing a message quotes") {
        let r = redactor()
        func message(_ text: String) -> String { DiagnosticsFilters.problemMessage(text, redactor: r) }
        TestKit.expectEqual(message("A dictionary does not load."), "A dictionary does not load.")
        TestKit.expectEqual(message("cannot write /Users/zhangsan/秘密词语/default.json: Permission denied (13)"),
                            "cannot write default.json: Permission denied (13)")
        TestKit.expectEqual(message("cannot write /a: b/default.json: No space left on device (28)"),
                            "cannot write default.json: No space left on device (28)")
        TestKit.expectEqual(message("cannot write /x/秘密词语: Permission denied (13)"), "cannot write <file>: Permission denied (13)")
        TestKit.expectEqual(message("the changes made by hand in /Users/zhangsan/秘密词语/default.json cannot be read as settings"),
                            "the changes made by hand in default.json cannot be read as settings")
        TestKit.expectEqual(message("the new settings are not valid JSON: [json.exception.parse_error.101] parse error; last read: '\"SECRETPHRASE'"),
                            "the new settings are not valid JSON: [json.exception.parse_error.101] (details left out)")
        TestKit.expectEqual(message("the new settings are not valid JSON: SECRETPHRASE"),
                            "the new settings are not valid JSON:  (details left out)")
        TestKit.expectEqual(message("saving the settings failed: Disk quota exceeded (69)"), "saving the settings failed: Disk quota exceeded (69)")
        TestKit.expectEqual(message("saving the settings failed: 秘密词语"), DiagnosticsFilters.messageLeftOut)
        TestKit.expectEqual(message("cannot read the themes /Users/zhangsan/x/themes.json"), "cannot read the themes themes.json")
        TestKit.expectEqual(message("cannot load the spellings of xiaohe-shuangpin"), "cannot load the spellings of xiaohe-shuangpin")
        TestKit.expectEqual(message("dictionary files for full are missing or damaged: missing /Users/zhangsan/a.bin"),
                            "dictionary files for full are missing or damaged: missing ~/a.bin")
        TestKit.expectEqual(message("shuangpin scheme custom:mine cannot be loaded (scheme.err_not_package: no folder /Users/zhangsan/x); using xiaohe_shuangpin"),
                            "shuangpin scheme custom:mine cannot be loaded (scheme.err_not_package, details left out); using xiaohe_shuangpin")
        TestKit.expectEqual(message("shuangpin scheme SECRET TYPED cannot be loaded (scheme.err_field: not a scheme id); using xiaohe_shuangpin"),
                            "shuangpin scheme <scheme> cannot be loaded (scheme.err_field, details left out); using xiaohe_shuangpin")
        TestKit.expectEqual(message("cannot load the skin: SECRETTYPED"), "cannot load the skin: (details left out)")
        // Windows 1.9.0: Traditional Chinese, Cantonese and shape-code tables.
        TestKit.expectEqual(message("the jyutping dictionary cannot be opened"), "the jyutping dictionary cannot be opened")
        TestKit.expectEqual(message("cannot save the user files of table:wubi86"), "cannot save the user files of table:wubi86")
        TestKit.expectEqual(message("cannot save the user files of 秘密 SECRETTYPED"), "cannot save the user files of <table>")
        TestKit.expectEqual(message("my_table cannot be used: cannot open /Users/zhangsan/SECRETTYPED.txt"),
                            "my_table cannot be used: (details left out)")
        TestKit.expectEqual(message("SECRETTYPED 词 cannot be used: x"), "<table> cannot be used: (details left out)")
        // The service of the Playground page (Windows 1.9.3).
        for whole in ["cannot read the package's settings", "ai_changes.json: 3 changes cannot be read",
                      "ai_changes.json cannot be read; the record starts again",
                      "ai_changes.json cannot be written: No space left on device (28)"] {
            TestKit.expectEqual(message(whole), whole)
        }
        TestKit.expectEqual(message("settings_catalog.json: line 3 SECRETTYPED"), "settings_catalog.json: (details left out)")
        for other in ["ai_changes.json: SECRETTYPED changes cannot be read", "ai_changes.json cannot be written: 秘密词语",
                      "change_typing: SECRETTYPED"] {
            TestKit.expectEqual(message(other), DiagnosticsFilters.messageLeftOut, other)
        }
        TestKit.expectEqual(message("anything else SECRETTYPED"), DiagnosticsFilters.messageLeftOut)
        TestKit.expectEqual(message("A dictionary does not load. SECRETTYPED"), DiagnosticsFilters.messageLeftOut)
        TestKit.expectEqual(DiagnosticsFilters.problems("2026-12-07 21:00:00 ZhiyiDev [config] no dictionaries are loaded\r\nSECRETTYPED\n", redactor: r),
                            "2026-12-07 21:00:00 ZhiyiDev [config] no dictionaries are loaded\n(1 lines of another shape left out)\n")
    }

    TestKit.test("diagnostics: every message the sources write to problems.log is known") {
        // The calls of the shared code and the Mac code that runs here (not settings/: Windows only).
        var literals: [(String, String)] = []
        var calls = 0
        for folder in ["server/src", "shared/src", "engine/src", "mac/bridge", "mac/core", "mac/voice", "mac/control"] {
            let root = TestKit.repositoryRoot + "/" + folder
            for name in (try? FileManager.default.subpathsOfDirectory(atPath: root)) ?? []
            where [".cc", ".mm", ".cpp"].contains(where: name.hasSuffix) && !name.contains("test") {
                let reader = SourceReader(readText(root + "/" + name))
                for start in reader.calls("log_problem", prefix: "cxxime::") {
                    let open = start + "cxxime::log_problem".utf8.count
                    guard let end = reader.close(of: open) else { continue }
                    let arguments = reader.text((open + 1)..<(end - 1))
                    calls += 1
                    // The message is what follows the area: literals, or failure->description.
                    let message = arguments.drop { $0 != "," }
                    for match in allMatches(#""((?:[^"\\]|\\.)*)""#, in: String(message)) { literals.append((name, match[1])) }
                }
            }
        }
        // ZYBCore.mm passes failure->description: the descriptions it gives are these.
        let core = readText(TestKit.repositoryRoot + "/mac/bridge/ZYBCore.mm")
        let start = core.components(separatedBy: "cxxime::log_problem(\"service\"")
        TestKit.expect(start.count >= 2, "ZYBCore.mm logs its start failures")
        for segment in start.dropLast() {
            let ours = segment.components(separatedBy: "failure->code =").last ?? ""
            let found = allMatches(#"failure->description = "([^"]+)";"#, in: ours)
            TestKit.expect(!found.isEmpty, "a logged start failure without a description to check")
            for match in found { literals.append(("ZYBCore.mm", match[1])) }
        }
        TestKit.expect(calls >= 15, "the scan found only \(calls) calls")
        let starts = ["the new settings are not valid JSON: ", "saving the settings failed: ", "cannot write ",
                      "cannot read the package settings ", "cannot read the themes ", "cannot load the spellings of ",
                      "dictionary files for ", "shuangpin scheme ", "cannot load the skin: ", "cannot save the user files of ",
                      "settings_catalog.json: ", "ai_changes.json: ", "ai_changes.json cannot be written: ",
                      "notes.json: ", "notes.json cannot be read: ", "notes.json cannot be written: "]
        let pieces: Set<String> = [": ", " are missing or damaged: ", " cannot be loaded (", "); using ", " cannot be used: ", " changes cannot be read", " entries cannot be read",
                                   "the changes made by hand in ", " cannot be read as settings"]
        var unknown: [String] = []
        for (file, literal) in literals
        where !DiagnosticsFilters.fixedMessages.contains(literal) && !starts.contains(literal) && !pieces.contains(literal) {
            unknown.append("\(file): \(literal)")
        }
        TestKit.expectEqual(unknown, [], "add these to DiagnosticsFilters, after checking what they can quote")
    }

    TestKit.test("diagnostics: of the notes only a count and the system's error are kept") {
        for (message, kept) in [("notes.json: 3 entries cannot be read", true), ("notes.json cannot be written: Permission denied (13)", true),
                                ("notes.json: SECRET", false), ("notes.json cannot be read: \u{79D8}\u{5BC6}", false)] {
            TestKit.expectEqual(DiagnosticsFilters.problemMessage(message, redactor: redactor()) == message, kept, message)
        }
    }

    TestKit.test("diagnostics: the experience records keep their listed fields only") {
        let line = #"{"t":"2026-12-07T13:00:01Z","event":"config","extra":"SECRETTYPED","settings":{"theme":"moon_dark","page_size":9,"layout":"秘密词语","fuzzy_groups":["z_zh","秘密词语"],"switch_keys":{"punct":"Control+period","x":"SECRETTYPED"},"user_words":"SECRETTYPED","ui_language":"zhangsan"}}"#
        let out = DiagnosticsFilters.experience(Data((line + "\n" + #"{"event":"input","committed":"SECRETTYPED"}"# + "\nnot json SECRETTYPED\n").utf8),
                                               redactor: redactor())
        TestKit.expectEqual(out, #"{"event":"config","settings":{"fuzzy_groups":["z_zh"],"page_size":9,"switch_keys":{"punct":"Control+period"},"theme":"moon_dark","ui_language":"<user>"},"t":"2026-12-07T13:00:01Z"}"#
                            + "\n(2 other records left out)\n")
        // A record written before 1.9.1 keeps its one "laya" switch (issue #95), and nothing else unlisted.
        let older = #"{"event":"config","settings":{"laya":false,"laya_old":"SECRETTYPED"}}"#
        TestKit.expectEqual(DiagnosticsFilters.experience(Data((older + "\n").utf8), redactor: redactor()),
                            #"{"event":"config","settings":{"laya":false}}"# + "\n")
        TestKit.expect(DiagnosticsFilters.legacySettingKeys.isDisjoint(with: DiagnosticsFilters.settingKeys),
                       "a key the engine still writes is not legacy")
        // Every key engine/src/experience_log.cc writes into "settings" is listed, and no other.
        let engine = readText(TestKit.repositoryRoot + "/engine/src/experience_log.cc")
        TestKit.expectEqual(Set(allMatches(#"\bs\["([a-z_]+)"\] ="#, in: engine).map { $0[1] }), DiagnosticsFilters.settingKeys)
        TestKit.expectEqual(Set(allMatches(#"\bkeys\["([a-z_]+)"\] ="#, in: engine).map { $0[1] }).union(["Shift_L", "Control_L"]),
                            DiagnosticsFilters.switchKeys)
    }

    TestKit.test("diagnostics: a crash report keeps the stacks and drops registers, memory and messages") {
        let text = report(process: "ZhiyiDev", identifier: "io.example.zhiyidev",
                          path: "/Users/zhangsan/Library/Input Methods/ZhiyiDev.app/Contents/MacOS/ZhiyiDev")
        guard let parsed = DiagnosticsFilters.parseReport(Data(text.utf8)),
              let out = DiagnosticsFilters.crashReport(header: parsed.header, body: parsed.body, redactor: redactor()),
              let again = DiagnosticsFilters.parseReport(Data(out.utf8)) else {
            TestKit.fail("the report did not go through")
            return
        }
        for secret in secrets + ["SECRETINCIDENT", "SECRETKEY", "SECRETBOOT", "SECRETSLEEP", "threadState", "userID"] {
            TestKit.expect(!out.contains(secret), "\(secret) is in the report")
        }
        TestKit.expectEqual(again.body["procPath"] as? String, "~/Library/Input Methods/ZhiyiDev.app/Contents/MacOS/ZhiyiDev")
        TestKit.expectEqual((again.body["exception"] as? [String: Any])?["subtype"] as? String, "KERN_INVALID_ADDRESS at 0x0000000000000010")
        let thread = (again.body["threads"] as? [[String: Any]])?.first
        let frame = (thread?["frames"] as? [[String: Any]])?.first
        TestKit.expectEqual(frame?["symbol"] as? String, "cxxime::Engine::process_key()")
        TestKit.expectEqual(frame?["sourceFile"] as? String, "engine.cc")
        TestKit.expectEqual(thread?["queue"] as? String, "com.apple.main-thread")
        let images = again.body["usedImages"] as? [[String: Any]]
        TestKit.expectEqual(images?.count, 2)
        TestKit.expectEqual(images?.last?["path"] as? String, "~/Library/plugin.dylib")
        TestKit.expectEqual((images?.last?["base"] as? NSNumber)?.uint64Value, UInt64.max)
        let asi = again.body["asi"] as? [String: [String]]
        TestKit.expectEqual(asi?["libsystem_c.dylib"], ["abort() called"])
        TestKit.expectEqual(asi?["CoreFoundation"], ["uncaught exception NSRangeException"])
        TestKit.expectEqual(asi?["libswiftCore.dylib"], ["Adapter.swift:42: Fatal error"])
        TestKit.expectEqual(asi?["libc++abi.dylib"], ["uncaught exception of type nlohmann::json_abi::parse_error"])
        TestKit.expectEqual(asi?["other.dylib"], nil)
        // A library that could not be loaded is the reason dyld gives.
        var dyld = parsed.body
        dyld["termination"] = ["namespace": "DYLD", "reasons": ["Library not loaded: /Users/zhangsan/lib/a.dylib"]]
        let loaded = DiagnosticsFilters.crashReport(header: parsed.header, body: dyld, redactor: redactor()) ?? ""
        TestKit.expect(loaded.contains("Library not loaded: ~/lib/a.dylib"), loaded)
        TestKit.expect(DiagnosticsFilters.parseReport(Data("no newline".utf8)) == nil)
        TestKit.expect(DiagnosticsFilters.parseReport(Data("{}\nnot json".utf8)) == nil)
    }

    TestKit.test("diagnostics: which crash reports are the product's") {
        TestKit.expect(DiagnosticsFilters.isReport(fileName: "ZhiyiDev-2026-12-07-213045.ips", of: "ZhiyiDev"))
        TestKit.expect(!DiagnosticsFilters.isReport(fileName: "ZhiyiDev-helper-2026.ips", of: "ZhiyiDev"))
        TestKit.expect(!DiagnosticsFilters.isReport(fileName: "ZhiyiDev_2026_Zhang-MacBook.crash", of: "ZhiyiDev"))
        TestKit.expect(!DiagnosticsFilters.isReport(fileName: "ZhiyiDevX-2026.ips", of: "ZhiyiDev"))
        let owner = DiagnosticsFilters.CrashOwner(process: "llama-server", identifiers: ["io.example.zhiyidev.llama-server"],
                                                  pathPart: "/ZhiyiDev.app/Contents/")
        func belongs(_ header: [String: Any], _ body: [String: Any]) -> Bool { DiagnosticsFilters.belongs(header: header, body: body, to: owner) }
        TestKit.expect(belongs([:], ["procName": "llama-server", "procPath": "/Library/Input Methods/ZhiyiDev.app/Contents/Helpers/llama-server"]))
        TestKit.expect(belongs([:], ["procName": "llama-server", "codeSigningID": "io.example.zhiyidev.llama-server"]))
        TestKit.expect(belongs(["bundleID": "io.example.zhiyidev.llama-server"], ["procName": "llama-server"]))
        TestKit.expect(!belongs([:], ["procName": "llama-server", "procPath": "/opt/homebrew/bin/llama-server"]))
        TestKit.expect(!belongs([:], ["procName": "llama-server", "procPath": "/Library/Input Methods/ZhiyiIME.app/Contents/Helpers/llama-server"]))
        TestKit.expect(!belongs([:], ["procName": "other", "procPath": "/Library/Input Methods/ZhiyiDev.app/Contents/MacOS/other"]))
    }

    TestKit.test("diagnostics: the package of a whole installation, and nothing of the user's in it") {
        let fixture = DiagnosticsFixture()
        let input = fixture.input()
        TestKit.expectEqual(input.crashOwners.map(\.process), ["ZhiyiDev", "ZhiyiSettings", "zhiyi-asr-worker", "llama-server"])
        TestKit.expectEqual(input.crashOwners.last?.identifiers, ["io.example.zhiyidev.llama-server"])
        guard let bundle = try? DiagnosticsCollector.collect(input) else {
            TestKit.fail("nothing was collected")
            return
        }
        TestKit.expectEqual(bundle.entries.map(\.name),
                            ["README.txt", "info.json", "files.txt", "logs/problems.log", "logs/experience.jsonl",
                             "crashes/ZhiyiDev-1.ips", "crashes/llama-server-1.ips"])
        for item in bundle.entries {
            let text = String(decoding: item.data, as: UTF8.self)
            for secret in secrets + [fixture.root.path, "phrases.ini\n", "user_pinyin", "input-20261207"] {
                TestKit.expect(!text.contains(secret), "\(item.name) holds \(secret)")
            }
        }
        let info = entry(bundle, "info.json")
        for expected in [#""input_method_version" : "1.2.3""#, #""input_method_build" : "45""#, #""input_source" : "enabled""#,
                         #""data_folder" : "default""#, #""input_method_running" : false"#, #""collected_at" : "2026-"#] {
            TestKit.expect(info.contains(expected), "info.json lacks \(expected): \(info)")
        }
        let files = entry(bundle, "files.txt")
        let hash = SHA256.hash(data: Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
        TestKit.expectEqual(hash, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        TestKit.expect(files.contains(hash + "  3  Contents/Resources/data/pinyin.dict.bin"), files)
        TestKit.expect(files.contains("Contents/Helpers/ZhiyiSettings.app/Contents/MacOS/ZhiyiSettings"))
        TestKit.expect(files.contains("link  Contents/Resources/link -> (outside)\n"), "a link is named, not followed: \(files)")
        TestKit.expect(files.contains("link  Contents/Resources/current -> data/pinyin.dict.bin\n"), files)
        let problems = entry(bundle, "logs/problems.log")
        TestKit.expect(problems.contains("[service] A dictionary does not load."), problems)
        TestKit.expect(problems.contains("cannot write default.json: Permission denied (13)"), problems)
        TestKit.expect(entry(bundle, "logs/experience.jsonl").contains(#""event":"health""#))
        let readme = entry(bundle, "README.txt")
        for item in bundle.entries.dropFirst() { TestKit.expect(readme.contains(item.name), "README lacks \(item.name)") }
        TestKit.expect(readme.contains("A crash report of zhiyi-asr-worker could not be read"), readme)
    }

    TestKit.test("diagnostics: a log that is a link is not read; a large one is read from its end") {
        let fixture = DiagnosticsFixture()
        let log = fixture.data.appendingPathComponent("logs/problems.log")
        try! FileManager.default.removeItem(at: log)
        try! FileManager.default.createSymbolicLink(at: log, withDestinationURL: fixture.data.appendingPathComponent("phrases/phrases.ini"))
        let bundle = try? DiagnosticsCollector.collect(fixture.input())
        TestKit.expect(bundle?.entries.contains { $0.name == "logs/problems.log" } == false)
        let large = fixture.root.appendingPathComponent("large")
        writeFile("first line\nsecond line\nthird\n", to: large)
        TestKit.expectEqual(DiagnosticsCollector.readTail(large, limit: 10).map { String(decoding: $0, as: UTF8.self) }, "third\n")
        TestKit.expectEqual(DiagnosticsCollector.readTail(large, limit: 18).map { String(decoding: $0, as: UTF8.self) }, "second line\nthird\n")
        TestKit.expectEqual(DiagnosticsCollector.readTail(large, limit: 100)?.count, 29)
    }

    TestKit.test("diagnostics: only the newest reports of a process") {
        let fixture = DiagnosticsFixture()
        let ours = fixture.app.path + "/Contents/MacOS/ZhiyiDev"
        for day in 10...24 {
            let url = fixture.crashes.appendingPathComponent("ZhiyiDev-2026-11-\(day)-000000.ips")
            writeFile(report(process: "ZhiyiDev", identifier: "io.example.zhiyidev", path: ours)
                .replacingOccurrences(of: #""app_version":"1.0""#, with: #""app_version":"day\#(day)""#), to: url)
            try! FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(day) * 1000)], ofItemAtPath: url.path)
        }
        let bundle = try? DiagnosticsCollector.collect(fixture.input())
        let kept = bundle?.entries.filter { $0.name.hasPrefix("crashes/ZhiyiDev-") } ?? []
        TestKit.expectEqual(kept.count, DiagnosticsCollector.reportsPerProcess)
        let all = kept.map { String(decoding: $0.data, as: UTF8.self) }.joined()
        TestKit.expect(all.contains("day24") && !all.contains("day10"), "the newest are kept")
    }

    TestKit.test("diagnostics: a moved data folder is found by the input method's answer or its pointer, and not named") {
        let fixture = DiagnosticsFixture()
        let moved = fixture.root.appendingPathComponent("disk/张三丰的资料/ZhiyiDev", isDirectory: true)
        makeFolder(moved.appendingPathComponent("logs"))
        writeFile("2026-12-07 21:00:00 ZhiyiDev [config] cannot write \(moved.path)/default.json: Permission denied (13)\n",
                  to: moved.appendingPathComponent("logs/problems.log"))
        var answered = DataFolderInfo()
        answered.path = moved.path + "/"
        answered.defaultPath = fixture.data.path + "/"
        for input in [fixture.input(answered: answered), fixture.input(pointer: moved.path + "/")] {
            TestKit.expectEqual(input.logFolders.first?.path, moved.appendingPathComponent("logs").path, "the folder in use first")
            TestKit.expectEqual(input.info["data_folder"], .string("moved"))
            TestKit.expectEqual(input.redactor.redact(moved.path + "/logs"), "<data folder>/logs")
            let bundle = try? DiagnosticsCollector.collect(input)
            let names = bundle?.entries.map(\.name) ?? []
            TestKit.expect(names.contains("logs/problems.log") && names.contains("logs/folder-2/problems.log"), "\(names)")
            for item in bundle?.entries ?? [] {
                TestKit.expect(!String(decoding: item.data, as: UTF8.self).contains("张三丰"), item.name)
            }
        }
        TestKit.expectEqual(DiagnosticsAssembly.pointerKey(folderName: "ZhiyiDev"), "UserDataFolder.ZhiyiDev")
        let bridge = readText(TestKit.repositoryRoot + "/mac/bridge/ZYBDataMove.mm")
        TestKit.expect(bridge.contains(#"return "UserDataFolder." + name;"#), "the bridge's pointer key")
        // Outside an input method: no data folder is guessed, only this program is asked about.
        var alone = fixture.facts
        alone.host = nil
        let input = DiagnosticsAssembly.input(facts: alone, answered: nil, pointer: nil, inputSource: .unknown, running: nil, now: Date())
        TestKit.expectEqual(input.logFolders, [])
        TestKit.expectEqual(input.crashOwners.map(\.process), ["ZhiyiSettings"])
        TestKit.expectEqual(input.appBundle, alone.settingsBundle)
        TestKit.expectEqual(input.info["data_folder"], .string("unknown"))
    }

    TestKit.test("diagnostics: the helpers' names and identifiers are packaging's") {
        let build = readText(TestKit.repositoryRoot + "/mac/package/build_app.sh")
        for (name, suffix) in DiagnosticsAssembly.helpers {
            TestKit.expect(build.contains("Contents/Helpers/\(name)\n"), "build_app.sh puts \(name) elsewhere")
            TestKit.expect(build.contains("=\"$BUNDLE_ID\(suffix)\""), "build_app.sh signs \(name) otherwise")
        }
    }

    TestKit.test("diagnostics: the zip is read by unzip and by the program's own reader") {
        let folder = makeTemporaryDirectory("zip")
        let entries: [(name: String, data: Data)] = [
            ("README.txt", Data("short".utf8)),
            ("logs/problems.log", Data(String(repeating: "the same line\n", count: 500).utf8)),
            ("crashes/空.ips", Data()),
            ("bytes.bin", Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 13) })),
        ]
        TestKit.expectEqual(ZipWriter.crc32(Data("123456789".utf8)), 0xCBF4_3926)
        guard let data = ZipWriter.archive(entries, date: Date(timeIntervalSince1970: 1_796_700_000),
                                           timeZone: TimeZone(identifier: "UTC")!) else {
            TestKit.fail("no archive")
            return
        }
        TestKit.expect(data.count < 7000, "the repeated text is deflated: \(data.count)")
        let zip = folder.appendingPathComponent("a.zip")
        try! data.write(to: zip)
        let check = run("/usr/bin/unzip", ["-t", zip.path])
        TestKit.expectEqual(check.status, 0, check.output)
        let out = folder.appendingPathComponent("out")
        TestKit.expectEqual(run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]).status, 0)
        for item in entries {
            TestKit.expectEqual(try? Data(contentsOf: out.appendingPathComponent(item.name)), item.data, item.name)
        }
        guard let reader = try? ZipReader(zip) else {
            TestKit.fail("ZipReader does not open it")
            return
        }
        for item in entries {
            TestKit.expectEqual(try? reader.readSmall(item.name, limit: 1 << 20), item.data, item.name)
        }
    }

    TestKit.test("diagnostics: collect, show the list, save exactly that; cancel and a failed save") {
        let fixture = DiagnosticsFixture()
        let controller = DiagnosticsController(gather: { fixture.input() })
        controller.timeZone = TimeZone(identifier: "UTC")!
        controller.now = { Date(timeIntervalSince1970: 1_796_700_000) }
        TestKit.expect(controller.isAvailable)
        TestKit.expectEqual(controller.proposedName(), "zhiyi-diagnostics-20261208-0320.zip")
        let folder = makeTemporaryDirectory("save")
        await controller.save(to: folder.appendingPathComponent("early.zip"))
        TestKit.expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("early.zip").path),
                       "nothing is written before the list was shown")
        await controller.prepare()
        guard case let .ready(bundle) = controller.state else {
            TestKit.fail("not ready: \(controller.state)")
            return
        }
        TestKit.expectEqual((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"], [], "preparing writes nothing")
        // What changes after the list was shown is not in the file.
        writeFile("2026-12-07 21:00:00 ZhiyiDev [config] no dictionaries are loaded\n",
                  to: fixture.data.appendingPathComponent("logs/problems.log"))
        await controller.save(to: folder.appendingPathComponent("no/such/folder.zip"))
        TestKit.expectEqual(controller.failure?.key, ErrorMessages.message(for: .fileWrite(path: "x")).key)
        TestKit.expectEqual(controller.state, .ready(bundle), "the list stays after a failed save")
        let zip = folder.appendingPathComponent("d.zip")
        await controller.save(to: zip)
        TestKit.expectEqual(controller.state, .saved(zip.path))
        TestKit.expect(controller.failure == nil)
        if let reader = try? ZipReader(zip) {
            for item in bundle.entries {
                TestKit.expectEqual(try? reader.readSmall(item.name, limit: 1 << 22), item.data, item.name)
            }
        } else {
            TestKit.fail("no zip at \(zip.path)")
        }
        let listed = run("/usr/bin/unzip", ["-Z1", zip.path]).output.split(separator: "\n").map(String.init)
        TestKit.expectEqual(listed, bundle.entries.map(\.name), "the zip holds the listed files and no other")
        controller.cancel()
        TestKit.expectEqual(controller.state, .idle)
        // Cancelled while gathering: the late answer is dropped.
        let gate = Gate()
        let slow = DiagnosticsController(gather: {
            while !gate.open { try? await Task.sleep(nanoseconds: 1_000_000) }
            return fixture.input()
        })
        let task = Task { await slow.prepare() }
        TestKit.expect(await eventually { slow.state == .collecting })
        slow.cancel()
        gate.open = true
        await task.value
        TestKit.expectEqual(slow.state, .idle)
        let none = DiagnosticsController()
        TestKit.expect(!none.isAvailable)
        await none.prepare()
        TestKit.expectEqual(none.state, .idle)
    }

    TestKit.test("diagnostics: the card is on the About page, lists before it saves, and the app gives it the system's facts") {
        let sources = TestKit.repositoryRoot + "/mac/settings/Sources/"
        TestKit.expect(readText(sources + "App/AboutPage.swift").contains("DiagnosticsSection()"))
        TestKit.expect(readText(sources + "App/RootView.swift").contains(".environmentObject(files.diagnostics)"))
        let views = readText(sources + "App/DiagnosticsViews.swift")
        TestKit.expect(views.contains("ForEach(bundle.entries, id: \\.name)"), "every file is listed")
        TestKit.expect(views.contains("text.tr(entry.kind.textKey)") && views.contains(#"text.tr("mac.diag.never")"#))
        TestKit.expectEqual(SourceReader(views).calls("chooseFile").count, 2, "its definition and the one Save button")
        let ready = views.components(separatedBy: "case let .ready(bundle):").last?
            .components(separatedBy: "case let .saved(path):").first ?? ""
        TestKit.expect(ready.contains("chooseFile()"), "Save is offered only with the list")
        let app = readText(sources + "App/SettingsApp.swift")
        TestKit.expect(app.contains("DiagnosticsController(gather: fake != nil ? nil :"), "nothing is read with the fake backend")
        for kind in DiagnosticsEntry.Kind.allCases {
            for language in ["zh-CN", "en-US"] {
                let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
                TestKit.expect(strings.resolution(of: kind.textKey).layer != nil, "\(kind.textKey) in \(language)")
            }
        }
    }
}
