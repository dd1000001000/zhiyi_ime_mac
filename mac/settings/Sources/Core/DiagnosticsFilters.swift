// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What of the user's logs and crash reports may go into the diagnostics. None of these files is added
// as it was found: each is rewritten from the parts listed here, chosen so that typed text, the
// user's words and settings that hold such words stay out; names and paths are then taken out
// (DiagnosticsRedactor). What is not recognised is left out; the two logs say how much.
//
//  * problems.log (shared/src/problem_log.cc): the messages the program writes are listed here
//    (DiagnosticsTests reads the log_problem calls of the sources and fails when one is not). One of
//    them can carry typed settings: "the new settings are not valid JSON: <what()>" quotes the text
//    last read, which may be a quick phrase or custom punctuation; only the exception's number stays.
//  * experience.jsonl (engine/src/experience_log.cc, first tier): the start, config and health
//    records, key by key. The input log (input-*.jsonl) and the developer traces (*-trace.jsonl),
//    which hold what was typed, are never read.
//  * crash reports (.ips): the stacks and the loaded images. Not the registers or memory around the
//    fault (Swift keeps short strings in registers). Of the messages the libraries add: "abort()
//    called", the type of an uncaught exception without its text, and the place of a Swift trap
//    without its message.

import Foundation

enum DiagnosticsFilters {
    static func fullMatch(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: "\\A(?:" + pattern + ")\\z"),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
    }

    // MARK: problems.log

    static let messageLeftOut = "(message left out: not one this version knows)"

    /// Messages with nothing variable in them (server/src, mac/bridge).
    static let fixedMessages: Set<String> = [
        "the new settings are not a JSON object",
        "the new settings were not accepted",
        "the settings file path is not valid UTF-8",
        "input_state.json is not valid JSON; defaults used",
        "no dictionaries are loaded",
        "Traditional user data could not be saved; dictionaries kept open",
        "the input engine cannot be set up with these settings",
        "the dictionaries were reloaded meanwhile (saving again works)",
        "the prepared settings could not be applied",
        "The user's settings file (default.json) cannot be read or is not valid.",
        "The themes file (themes.json) cannot be read or is not valid.",
        "The package settings (default.json) cannot be read or are not valid.",
        "A dictionary does not load.",
        "cannot write skin_status.json",
        "the Traditional pinyin dictionary cannot be opened",
        "the jyutping dictionary cannot be opened",
        "the jyutping spellings cannot be loaded",
        // The changes AI made (server/src/mcp_service.cc, Windows 1.9.3).
        "cannot read the package's settings",
        "ai_changes.json cannot be read; the record starts again",
        // The notes of the advanced model (server/src/memory_store.cc).
        "notes.json is damaged; kept as another file",
        "notes.json is damaged and cannot be renamed",
    ]

    /// A system's error text ("Permission denied (13)").
    private static let errorText = #"[A-Za-z0-9 ,.'/()_-]{0,120}"#
    private static let fileName = #"[A-Za-z0-9._-]{1,64}"#
    private static let schemeName = #"[A-Za-z0-9_-]{1,48}"#

    /// The message as it goes into the diagnostics.
    static func problemMessage(_ message: String, redactor: DiagnosticsRedactor) -> String {
        if fixedMessages.contains(message) { return message }
        if message.hasPrefix("the new settings are not valid JSON: ") {
            let tag = fullMatch(#"[^\[]*(\[json\.exception\.[a-z_]+\.[0-9]+\]).*"#, message)?[1] ?? ""
            return "the new settings are not valid JSON: " + tag + " (details left out)"
        }
        if let parts = fullMatch("saving the settings failed: (" + errorText + ")", message) {
            return "saving the settings failed: " + parts[1]
        }
        // The path (the user's folder, maybe one of their choosing) is left out but for the file's name.
        if let parts = fullMatch(#"cannot write (.*): ("# + errorText + ")", message) {
            return "cannot write " + lastName(parts[1]) + ": " + parts[2]
        }
        if let parts = fullMatch("the changes made by hand in (.*) cannot be read as settings", message) {
            return "the changes made by hand in " + lastName(parts[1]) + " cannot be read as settings"
        }
        for start in ["cannot read the package settings ", "cannot read the themes "] where message.hasPrefix(start) {
            return start + lastName(String(message.dropFirst(start.count)))
        }
        if fullMatch("cannot load the spellings of " + schemeName, message) != nil { return message }
        // The reason can name a folder or quote the user's scheme pack or skin: only its code stays.
        if let parts = fullMatch(#"shuangpin scheme (.*?) cannot be loaded \((scheme\.err_[a-z_]+).*\); using ("# + schemeName + ")", message) {
            let name = fullMatch("(?:custom:)?" + schemeName, parts[1]) != nil ? parts[1] : "<scheme>"
            return "shuangpin scheme \(name) cannot be loaded (\(parts[2]), details left out); using \(parts[3])"
        }
        if message.hasPrefix("cannot load the skin: ") { return "cannot load the skin: (details left out)" }
        // A shape-code table (session_manager.cc): its name is the user's; the reason can quote a path.
        if message.hasPrefix("cannot save the user files of ") {
            return "cannot save the user files of " + tableName(String(message.dropFirst("cannot save the user files of ".count)))
        }
        if let parts = fullMatch(#"(.*?) cannot be used: (.*)"#, message) {
            return tableName(parts[1]) + " cannot be used: (details left out)"
        }
        // The reason is about the package's own dictionary files (shared/src/dictionary_manifest.cc).
        if let parts = fullMatch("(dictionary files for " + schemeName + " are missing or damaged: )(.{0,400})", message) {
            return parts[1] + redactor.redact(parts[2])
        }
        // The service of the Playground page (mcp_service.cc): only its own files' names and a count.
        // What it logs of a failed call of an AI app is not one of these, and stays out.
        if message.hasPrefix("settings_catalog.json: ") { return "settings_catalog.json: (details left out)" }
        if fullMatch("ai_changes\\.json: [0-9]{1,6} changes cannot be read", message) != nil { return message }
        if fullMatch("ai_changes\\.json cannot be written: " + errorText, message) != nil { return message }
        // The notes: a count or the system's error, never a note.
        if fullMatch("notes\\.json: [0-9]{1,6} entries cannot be read", message) != nil { return message }
        if fullMatch("notes\\.json cannot be (?:read|written): " + errorText, message) != nil { return message }
        return messageLeftOut
    }

    /// A table's id as the program names them ("wubi86", "table:my_table"), else "<table>".
    private static func tableName(_ name: String) -> String {
        fullMatch(#"(?:table:)?"# + schemeName, name) != nil ? name : "<table>"
    }

    private static func lastName(_ path: String) -> String {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        return fullMatch(fileName, name) != nil ? name : "<file>"
    }

    /// problems.log line by line: "<date> <time> <process> [<area>] <message>". A line of another
    /// shape (the rest of a message of several lines, a damaged file) is left out and counted.
    static func problems(_ text: String, redactor: DiagnosticsRedactor) -> String {
        var lines: [String] = []
        var dropped = 0
        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let parts = fullMatch(#"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) ([A-Za-z0-9_.() -]{1,64}) \[([a-z_]{1,32})\] (.*)"#, line) else {
                dropped += 1
                continue
            }
            lines.append("\(parts[1]) \(redactor.redact(parts[2])) [\(parts[3])] \(problemMessage(parts[4], redactor: redactor))")
        }
        if dropped > 0 { lines.append("(\(dropped) lines of another shape left out)") }
        return lines.map { $0 + "\n" }.joined()
    }

    // MARK: experience.jsonl

    /// The keys of `settings_of` (engine/src/experience_log.cc). Since Windows 1.9.1 (issue #95) the
    /// three switches laya_rank, laya_compose and laya_next_words replace the one "laya".
    static let settingKeys: Set<String> = [
        "input_style", "pinyin_scheme", "shuangpin_scheme", "fuzzy_pinyin", "fuzzy_groups", "candidate_learning",
        "page_size", "font_size", "theme", "ui_language", "laya_rank", "laya_compose", "laya_next_words",
        "english_correction", "english_words",
        "render_backend", "layout", "collect_input", "update_notify", "switch_keys",
    ]
    /// Keys that older engines wrote and this one no longer does, kept so a record from before the
    /// update still exports them: "laya" was the one switch laya.enable before 1.9.1 (issue #95).
    static let legacySettingKeys: Set<String> = ["laya"]
    static let switchKeys: Set<String> = ["ascii_toggle", "style", "punct", "shape", "Shift_L", "Control_L"]
    static let recordKeys: [String: [String]] = [
        "start": ["t", "event", "version", "macos", "cpu_count", "memory_gb"],
        "health": ["t", "event", "errors", "laya"],
        "config": ["t", "event", "settings"],
    ]

    /// A number, a boolean, or a short name made of ASCII letters, digits and key punctuation.
    private static func plain(_ value: Any) -> Any? {
        if value is NSNumber { return value }
        if let text = value as? String { return fullMatch(#"[A-Za-z0-9 _.,;:+=/'`\[\]\\-]{0,48}"#, text) != nil ? text : nil }
        return nil
    }

    private static func settings(_ value: Any) -> [String: Any]? {
        guard let object = value as? [String: Any] else { return nil }
        var kept: [String: Any] = [:]
        for (key, item) in object where settingKeys.contains(key) || legacySettingKeys.contains(key) {
            if key == "switch_keys" {
                guard let keys = item as? [String: Any] else { continue }
                kept[key] = keys.filter { switchKeys.contains($0.key) }.compactMapValues(plain)
            } else if key == "fuzzy_groups" {
                guard let list = item as? [Any] else { continue }
                kept[key] = list.compactMap(plain)
            } else if let simple = plain(item) {
                kept[key] = simple
            }
        }
        return kept
    }

    /// One record a line; records of another kind and keys that are not listed are left out.
    static func experience(_ data: Data, redactor: DiagnosticsRedactor) -> String {
        var lines: [String] = []
        var dropped = 0
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let record = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let event = record["event"] as? String, let keys = recordKeys[event] else {
                dropped += 1
                continue
            }
            var kept: [String: Any] = [:]
            for key in keys {
                guard let value = record[key] else { continue }
                if key == "settings" {
                    kept[key] = settings(value)
                } else if let simple = plain(value) {
                    kept[key] = simple
                }
            }
            let safe = redactor.redact(json: kept)
            guard let encoded = json(safe, pretty: false) else {
                dropped += 1
                continue
            }
            lines.append(encoded)
        }
        if dropped > 0 { lines.append("(\(dropped) other records left out)") }
        return lines.map { $0 + "\n" }.joined()
    }

    static func json(_ object: Any, pretty: Bool) -> String? {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: options) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    // MARK: Crash reports

    /// A process of this product whose crash reports are wanted.
    struct CrashOwner: Equatable, Sendable {
        /// The executable's name (procName; the report's file name starts with it).
        var process: String
        /// Bundle or signing identifiers that are this product's.
        var identifiers: Set<String>
        /// "/<app>.app/Contents/": where its executable is inside the input method.
        var pathPart: String?
    }

    /// "<process>-<date and time>.ips".
    static func isReport(fileName: String, of process: String) -> Bool {
        guard fileName.hasSuffix(".ips"), fileName.hasPrefix(process + "-") else { return false }
        return fileName.dropFirst(process.count + 1).first?.isNumber == true
    }

    /// An .ips file is a header (one line of JSON) and a body (JSON).
    static func parseReport(_ data: Data) -> (header: [String: Any], body: [String: Any])? {
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")),
              let header = (try? JSONSerialization.jsonObject(with: Data(data[data.startIndex..<newline]))) as? [String: Any],
              let body = (try? JSONSerialization.jsonObject(with: Data(data[(newline + 1)...]))) as? [String: Any] else { return nil }
        return (header, body)
    }

    /// Whether the report is of `owner`: the process's name, and the product's identifier or a path
    /// inside the input method (another program may be called llama-server).
    static func belongs(header: [String: Any], body: [String: Any], to owner: CrashOwner) -> Bool {
        guard body["procName"] as? String == owner.process else { return false }
        let identifiers = [header["bundleID"] as? String, body["codeSigningID"] as? String,
                           (body["bundleInfo"] as? [String: Any])?["CFBundleIdentifier"] as? String]
        if identifiers.contains(where: { $0.map(owner.identifiers.contains) ?? false }) { return true }
        guard let part = owner.pathPart, let path = body["procPath"] as? String else { return false }
        return path.contains(part)
    }

    private static func pick(_ object: Any?, _ keys: [String]) -> [String: Any]? {
        guard let object = object as? [String: Any] else { return nil }
        var kept: [String: Any] = [:]
        for key in keys {
            let value = object[key]
            if value is String || value is NSNumber { kept[key] = value }
            if let list = value as? [Any], list.allSatisfy({ $0 is NSNumber || $0 is String }), key == "rawCodes" { kept[key] = list }
        }
        return kept
    }

    private static func frames(_ value: Any?) -> [[String: Any]]? {
        (value as? [Any])?.compactMap { item in
            var frame = pick(item, ["imageOffset", "imageIndex", "symbol", "symbolLocation", "sourceLine", "sourceFile", "inline"])
            // The folder a source file was built in is not wanted.
            if let file = frame?["sourceFile"] as? String { frame?["sourceFile"] = (file as NSString).lastPathComponent }
            return frame
        }
    }

    /// The library messages ("asi") hold whatever the code that failed put into them. Kept: the
    /// fixed ones, an exception's type without its text, a Swift trap's place without its message.
    static func libraryMessage(_ message: String) -> String? {
        let line = message.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if line == "abort() called" { return line }
        if let parts = fullMatch(#".*uncaught exception '([A-Za-z0-9_]{1,80})'.*"#, line) { return "uncaught exception " + parts[1] }
        if let parts = fullMatch(#"(?:libc\+\+abi: )?terminating (?:due to|with) uncaught exception of type ([A-Za-z0-9_]{1,80}(?:::[A-Za-z0-9_]{1,80}){0,8}).*"#, line) {
            return "uncaught exception of type " + parts[1]
        }
        // "<module>/<file>.swift:12: Fatal error: <message>"
        if let parts = fullMatch(#"(?:[A-Za-z0-9_]+/)?([A-Za-z0-9_+.]{1,80}\.swift:[0-9]+): (Fatal error|Assertion failed|Precondition failed).*"#, line) {
            return parts[1] + ": " + parts[2]
        }
        return nil
    }

    /// The report rewritten from the parts listed here; nil when it cannot be written.
    static func crashReport(header: [String: Any], body: [String: Any], redactor: DiagnosticsRedactor) -> String? {
        let head = pick(header, ["app_name", "timestamp", "app_version", "build_version", "bundleID", "os_version",
                                 "bug_type", "name", "platform"]) ?? [:]
        var kept = pick(body, ["uptime", "procName", "procPath", "procRole", "cpuType", "captureTime", "procLaunch",
                               "parentProc", "translated", "modelCode", "faultingThread", "codeSigningID"]) ?? [:]
        kept["osVersion"] = pick(body["osVersion"], ["train", "build", "releaseType"])
        kept["bundleInfo"] = pick(body["bundleInfo"], ["CFBundleShortVersionString", "CFBundleVersion", "CFBundleIdentifier"])
        kept["exception"] = pick(body["exception"], ["type", "signal", "subtype", "codes", "rawCodes"])
        let termination = body["termination"] as? [String: Any]
        var end = pick(termination, ["namespace", "indicator", "code", "flags", "byProc"])
        // dyld's reasons name the library that could not be loaded.
        if termination?["namespace"] as? String == "DYLD", let reasons = termination?["reasons"] as? [String] {
            end?["reasons"] = reasons
        }
        kept["termination"] = end
        if let threads = body["threads"] as? [Any] {
            kept["threads"] = threads.map { item -> [String: Any] in
                var thread = pick(item, ["id", "name", "queue", "triggered"]) ?? [:]
                thread["frames"] = frames((item as? [String: Any])?["frames"])
                return thread
            }
        }
        kept["lastExceptionBacktrace"] = frames(body["lastExceptionBacktrace"])
        if let images = body["usedImages"] as? [Any] {
            kept["usedImages"] = images.compactMap {
                pick($0, ["name", "path", "uuid", "base", "size", "arch", "source", "CFBundleIdentifier",
                          "CFBundleShortVersionString", "CFBundleVersion"])
            }
        }
        if let messages = body["asi"] as? [String: Any] {
            var safe: [String: [String]] = [:]
            for (library, list) in messages {
                let lines = (list as? [Any])?.compactMap { ($0 as? String).flatMap(libraryMessage) } ?? []
                if !lines.isEmpty { safe[library] = lines }
            }
            if !safe.isEmpty { kept["asi"] = safe }
        }
        guard let first = json(redactor.redact(json: head), pretty: false),
              let rest = json(redactor.redact(json: kept), pretty: true) else { return nil }
        return first + "\n" + rest + "\n"
    }
}
