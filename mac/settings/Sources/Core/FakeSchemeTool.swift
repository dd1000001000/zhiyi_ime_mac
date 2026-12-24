// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for zhiyi-scheme (--fake-backend, the selftest, the tests): the built-in schemes and
// the packs given to it, in memory, answering the shapes of tools/zhiyi_scheme (manage_mac.cc). It
// reads no pack and writes only the file an export asks for: an import takes the id from the picked
// file's name.

import Foundation

actor FakeSchemeTool: HelperTool {
    struct Pack: Sendable {
        var kind: SchemeKind
        var id: String
        var name: String
        var englishName: String
        var version = ""
        var author = ""
        var license = ""
        var format = ""
        var state = "ok"
        var warnings = 0
        var error = ""
        var folder = ""
        var selectable: Bool { state != "failed" }
    }

    private(set) var packs: [Pack]
    /// Every command, as given.
    private(set) var commands: [[String]] = []
    private var scripted: [HelperOutput?] = []

    init(packs: [Pack] = []) {
        self.packs = packs
    }

    /// The next commands answer these.
    func script(_ answers: [HelperOutput?]) { scripted += answers }
    func set(packs: [Pack]) { self.packs = packs }

    static func answer(_ value: JSONValue, status: Int32 = 0) -> HelperOutput {
        HelperOutput(status: status, output: Data(value.serialized().utf8), message: "")
    }

    private func refuse(_ key: String, _ args: [String] = []) -> HelperOutput {
        Self.answer(.object(["ok": .bool(false), "error_key": .string(key), "error_args": .array(args.map(JSONValue.string))]),
                    status: 1)
    }

    private static func builtInName(_ id: String) -> (String, String) {
        (["xiaohe_shuangpin": ("小鹤双拼", "Xiaohe Shuangpin"), "shoudao_shuangpin": ("首道双拼", "Shoudao Shuangpin"),
          "components": ("部件首字母", "Initials of the parts")])[id] ?? (id, id)
    }

    private func builtIn(_ kind: SchemeKind, _ id: String) -> JSONValue {
        let name = Self.builtInName(id)
        let user = id == "user"
        return .object([
            "ref": .string(id), "id": .string(id), "builtin": .bool(true),
            "label_key": .string(kind == .shuangpin ? ShuangpinChoice.titleKey(for: id) : "advanced.aux_code_scheme_\(id)"),
            "name": .string(name.0), "name_en": .string(name.1), "version": .string(""), "author": .string(""),
            "license": .string(user ? "" : "GPL-3.0-only"), "format": .string(""), "folder": .string("/fake/\(kind.word)/\(id)"),
            "state": .string(user ? "no_data" : "ok"), "warnings": .int(0), "error": .string(""),
            "can_delete": .bool(false), "can_export": .bool(!user), "selectable": .bool(true),
        ])
    }

    private func entry(_ pack: Pack) -> JSONValue {
        .object([
            "ref": .string(SchemeID.customPrefix + pack.id), "id": .string(pack.id), "builtin": .bool(false),
            "label_key": .string(""), "name": .string(pack.name), "name_en": .string(pack.englishName),
            "version": .string(pack.version), "author": .string(pack.author), "license": .string(pack.license),
            "format": .string(pack.format),
            "folder": .string(pack.folder.isEmpty ? "/fake/schemes/\(pack.kind.folder)/\(pack.id)" : pack.folder),
            "state": .string(pack.state), "warnings": .int(pack.warnings), "error": .string(pack.error),
            "can_delete": .bool(true), "can_export": .bool(true), "selectable": .bool(pack.selectable),
        ])
    }

    private func entries(_ kind: SchemeKind) -> JSONValue {
        .array(kind.builtIn.map { builtIn(kind, $0) }
               + packs.filter { $0.kind == kind }.sorted { $0.name < $1.name }.map(entry))
    }

    private func issue(_ key: String, _ args: [String], error: Bool = false) -> JSONValue {
        .object(["error": .bool(error), "key": .string(key), "args": .array(args.map(JSONValue.string)), "where": .string("")])
    }

    func run(_ arguments: [String]) async -> HelperOutput? {
        commands.append(arguments)
        if !scripted.isEmpty { return scripted.removeFirst() }
        var words: [String] = []
        var column: Int?
        var at = 0
        while at < arguments.count {
            if arguments[at] == "--column", at + 1 < arguments.count {
                column = Int(arguments[at + 1])
                at += 2
                continue
            }
            if !arguments[at].hasPrefix("--") { words.append(arguments[at]) }
            at += 1
        }
        let verb = words.first ?? ""
        if verb == "list" {
            return Self.answer(.object(["ok": .bool(true), "shuangpin": entries(.shuangpin), "aux": entries(.aux)]))
        }
        if verb == "import" {
            guard words.count > 1 else { return nil }
            let file = URL(fileURLWithPath: words[1])
            var id = file.deletingPathExtension().lastPathComponent.lowercased()
            // A plain aux-code table (Windows 1.9.1, issue #91): converted; a CSV has two schemes.
            let table = ["txt", "tsv", "csv", "yaml"].contains(file.pathExtension.lowercased())
            if table && id.hasPrefix("bad") {
                return Self.answer(.object(["ok": .bool(false), "kind": .string("aux"), "id": .string(""), "converted": .bool(true),
                                            "error_key": .string("aux_import.err_bad_lines"),
                                            "error_args": .array([.string("9"), .string("10"), .string("3: x y z")])]), status: 1)
            }
            if table && file.pathExtension.lowercased() == "csv" && column == nil {
                return Self.answer(.object(["ok": .bool(false), "kind": .string("aux"), "id": .string(""), "converted": .bool(true),
                                            "needs_column": .bool(true), "columns": .array([.string("xhxm"), .string("zrm")]),
                                            "error_key": .string(""), "error_args": .array([])]), status: 1)
            }
            guard SchemeID.isValid(id) else { return refuse("scheme.err_not_package") }
            let kind: SchemeKind = table || id.hasPrefix("aux") ? .aux : .shuangpin
            var replaced = false, renamed = false
            if packs.contains(where: { $0.kind == kind && $0.id == id }) {
                if arguments.contains("--rename") {
                    id += "-2"
                    renamed = true
                } else if arguments.contains("--replace") {
                    packs.removeAll { $0.kind == kind && $0.id == id }
                    replaced = true
                } else {
                    return Self.answer(.object(["ok": .bool(false), "kind": .string(kind.word), "id": .string(id),
                                                "id_taken": .bool(true), "free_id": .string(id + "-2")]), status: 1)
                }
            }
            packs.append(Pack(kind: kind, id: id, name: id, englishName: id, format: table ? file.pathExtension.lowercased() : ""))
            var done: [String: JSONValue] = [
                "ok": .bool(true), "kind": .string(kind.word), "id": .string(id), "ref": .string(SchemeID.customPrefix + id),
                "id_taken": .bool(false), "replaced": .bool(replaced), "renamed": .bool(renamed), "issues": .array([]),
                "ignored_files": .array([]), "error_key": .string(""), "error_args": .array([]),
            ]
            if table {
                done["converted"] = .bool(true)
                done["format"] = .string(file.pathExtension.lowercased())
                done["encoding"] = .string("UTF-8")
                done["chars"] = .int(3)
                done["skipped"] = .int(1)
                done["skipped_examples"] = .array([.string("4: # x")])
                // A name with "yin": the codes start with the reading (Windows 1.9.3).
                let reading = id.contains("yin")
                done["dropped"] = .int(reading ? 2 : 0)
                done["dropped_examples"] = .array(reading ? [.string("5: x9")] : [])
                done["reading"] = .string(reading ? "general.shuangpin_xiaohe" : "")
                done["no_aux"] = .int(reading ? 7 : 0)
            }
            return Self.answer(.object(done))
        }
        guard words.count > 2 else { return HelperOutput(status: 2, output: Data(), message: "unknown command") }
        let kind: SchemeKind = words[1] == SchemeKind.aux.word ? .aux : .shuangpin
        let ref = words[2]
        let index = packs.firstIndex { $0.kind == kind && SchemeID.customPrefix + $0.id == ref }
        let known = index != nil || kind.builtIn.contains(ref)
        guard known else { return refuse("scheme.err_not_found") }
        switch verb {
        case "export":
            guard words.count > 3, ref != "user" else { return refuse("scheme.err_nothing_to_export") }
            guard FileManager.default.createFile(atPath: words[3], contents: Data("PK".utf8)) else {
                return refuse("scheme.err_export_write")
            }
            return Self.answer(.object(["ok": .bool(true)]))
        case "remove":
            guard let index else { return refuse("scheme.err_builtin_delete") }
            packs.remove(at: index)
            return Self.answer(.object(["ok": .bool(true), "fallback": .string(kind.fallbackRef)]))
        case "check":
            guard let index else { return refuse("scheme.err_not_found") }
            packs[index].state = packs[index].warnings > 0 ? "warnings" : "ok"
            let issues = packs[index].warnings > 0 ? [issue("scheme.warn_unused", ["1", "finals.ue"])] : []
            return Self.answer(.object(["ok": .bool(true), "issues": .array(issues)]))
        case "view":
            if kind == .shuangpin {
                func texts(_ values: [String]) -> JSONValue { .array(values.map(JSONValue.string)) }
                let cells = [("q", ["q"], ["iu"]), ("w", ["w"], ["ei"]), ("e", [], ["e"]), ("u", ["sh"], ["u"])].map {
                    JSONValue.object(["key": .string($0.0), "initials": texts($0.1), "finals": texts($0.2)])
                }
                return Self.answer(.object([
                    "ok": .bool(true), "error": .string(""), "keys": .array(cells),
                    "zero_initials": .array([.array([.string("a"), texts(["aa"])]), .array([.string("ai"), texts(["ai", "ad"])])]),
                    "exceptions": .array([]), "single_key_codes": .array([]), "erhua_key": .string(""),
                ]))
            }
            return Self.answer(.object([
                "ok": .bool(true), "error": .string(""), "lines_read": .int(7000), "skipped": .int(2), "characters": .int(6998),
                "common_total": .int(3500), "common_covered": .int(3465), "max_code_len": .int(2),
                "samples": .array([.array([.string("张"), .array([.string("gc")])]),
                                   .array([.string("林"), .array([.string("mm"), .string("mb")])])]),
            ]))
        default:
            return HelperOutput(status: 2, output: Data(), message: "unknown command")
        }
    }
}
