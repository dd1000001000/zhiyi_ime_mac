// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A stand-in for zhiyi-skin (--fake-backend, the selftest, the tests): the built-in light and dark
// and the skins given to it, in memory, answering the shapes of tools/zhiyi_skin. It reads and
// writes no skin: an import takes the id from the picked file's name.

import Foundation

actor FakeSkinTool: HelperTool {
    struct Skin: Sendable {
        var id: String
        var name: String
        var englishName: String
        var base = "moon_light"
        var author = ""
        var version = ""
        var summary = ""
        var ok = true
        var warnings: [(chinese: String, english: String, pointer: String)] = []
        var builtIn = false
        var look = ["#fbf7ef", "#d9cdb4", "#3a3226", "#b5772a", "#ffffff"]
    }

    private(set) var skins: [Skin]
    /// Every command, as given.
    private(set) var commands: [[String]] = []
    /// The skin the settings name (the list says which is missing).
    var configured = ""
    private var scripted: [HelperOutput?] = []
    private let folder: String

    init(skins: [Skin] = [], folder: String = FileManager.default.temporaryDirectory.path + "/zhiyi-fake-skins") {
        self.skins = skins
        self.folder = folder
    }

    /// The next commands answer these.
    func script(_ answers: [HelperOutput?]) { scripted += answers }
    func set(skins: [Skin], configured: String = "") {
        self.skins = skins
        self.configured = configured
    }

    private func reply(_ value: JSONValue, status: Int32 = 0) -> HelperOutput {
        HelperOutput(status: status, output: Data(value.serialized().utf8), message: "")
    }

    private func message(_ chinese: String, _ english: String, _ pointer: String = "") -> JSONValue {
        .object(["zh": .string(chinese), "en": .string(english), "pointer": .string(pointer)])
    }

    private func entry(_ skin: Skin) -> JSONValue {
        let colors = ["background", "border", "text", "highlight_background", "highlight_text"]
        var object: [String: JSONValue] = [
            "id": .string(skin.id), "name": .string(skin.name), "name_en": .string(skin.englishName),
            "origin": .string(skin.builtIn ? "built-in" : "user"), "ok": .bool(skin.ok), "base": .string(skin.base),
            "warnings": .int(skin.warnings.count), "in_use": .bool(skin.id == configured),
            "author": .string(skin.author), "version": .string(skin.version), "description": .string(skin.summary),
            "renamable": .bool(!skin.builtIn && skin.ok), "deletable": .bool(!skin.builtIn),
            "look": .object(Dictionary(uniqueKeysWithValues: zip(colors, skin.look.map(JSONValue.string)))),
            "patch": .object(["skin": .string(skin.id), "theme": .string(skin.base)]),
        ]
        if !skin.ok { object["problem"] = message("skin.json 读不出来", "skin.json cannot be read") }
        return .object(object)
    }

    private func look(_ id: String, _ theme: String, _ colors: [String]) -> JSONValue {
        let names = ["background", "border", "text", "highlight_background", "highlight_text"]
        return .object([
            "id": .string(id), "name": .string(id), "name_en": .string(id), "origin": .string("look"), "ok": .bool(true),
            "renamable": .bool(false), "deletable": .bool(false), "following_system": .bool(false),
            "look": .object(Dictionary(uniqueKeysWithValues: zip(names, colors.map(JSONValue.string)))),
            "patch": .object(["skin": .string(""), "theme": .string(theme), "theme_follow_system": .bool(false)]),
        ])
    }

    func run(_ arguments: [String]) async -> HelperOutput? {
        commands.append(arguments)
        if !scripted.isEmpty { return scripted.removeFirst() }
        let words = arguments.filter { !$0.hasPrefix("--") }
        let verb = words.first ?? ""
        let target = words.count > 1 ? words[1] : ""
        let index = skins.firstIndex { $0.id == target }
        switch verb {
        case "list":
            var list = [look("@light", "moon_light", ["#ffffff", "#c8c8c8", "#1f1f1f", "#2f6fd0", "#ffffff"]),
                        look("@dark", "moon_dark", ["#242424", "#4a4a4a", "#eeeeee", "#3d7fe0", "#ffffff"])]
            list += skins.map(entry)
            if !configured.isEmpty && !skins.contains(where: { $0.id == configured }) {
                list.append(.object(["id": .string(configured), "origin": .string("user"), "ok": .bool(false),
                                     "missing": .bool(true), "name": .string(configured), "name_en": .string(configured)]))
            }
            return reply(.array(list))
        case "validate":
            guard let index else { return reply(.object(["ok": .bool(false)]), status: 1) }
            let skin = skins[index]
            return reply(.object([
                "ok": .bool(skin.ok), "id": .string(skin.id),
                "errors": .array(skin.ok ? [] : [message("skin.json 读不出来", "skin.json cannot be read")]),
                "warnings": .array(skin.warnings.map { message($0.chinese, $0.english, $0.pointer) }),
            ]))
        case "import":
            var id = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent.lowercased()
            if id == "skin" { id = URL(fileURLWithPath: target).deletingLastPathComponent().lastPathComponent.lowercased() }
            guard SchemeID.isValid(id) else {
                return reply(.object(["ok": .bool(false), "errors": .array([message("不是皮肤包", "not a skin package")])]), status: 1)
            }
            var replaced = false
            if skins.contains(where: { $0.id == id }) {
                if arguments.contains("--rename") {
                    id += "-2"
                } else if arguments.contains("--replace") {
                    skins.removeAll { $0.id == id }
                    replaced = true
                } else {
                    return reply(.object(["ok": .bool(false), "id_taken": .bool(true), "id": .string(id),
                                          "suggested_id": .string(id + "-2")]), status: 2)
                }
            }
            skins.append(Skin(id: id, name: id, englishName: id))
            return reply(.object(["ok": .bool(true), "id": .string(id), "replaced": .bool(replaced), "warnings": .array([]),
                                  "errors": .array([])]))
        case "rename":
            guard let index, words.count > 2 else { return reply(.object(["ok": .bool(false)]), status: 1) }
            skins[index].name = words[2]
            skins[index].englishName = words[2]
            return reply(.object(["ok": .bool(true), "id": .string(target)]))
        case "remove":
            guard index != nil else {
                return reply(.object(["ok": .bool(false), "error": message("没有这个皮肤", "no such skin")]), status: 1)
            }
            skins.removeAll { $0.id == target }
            return reply(.object(["ok": .bool(true), "id": .string(target), "in_use": .bool(target == configured)]))
        case "where":
            return HelperOutput(status: 0, output: Data((folder + "\n").utf8), message: "")
        default:
            return HelperOutput(status: 2, output: Data(), message: "unknown command")
        }
    }
}
