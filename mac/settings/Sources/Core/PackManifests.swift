// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The signed manifests of the downloadable parts, as update/src/update_manifest.cc reads them:
//   glossary.json                      learning mode's language packs
//   translator.json                    the offline translation model. Its "runtime" entry (a Windows
//                                      llama.cpp) is not read here: llama-server is part of the
//                                      macOS application (mac/core/tests/translation/README.md)
//   voice.json, voice-qwen3-asr.json   voice input's two models
//   voice-own.json                     the speaker model of "only my own voice", in the same format
//   advanced-mac.json                  高级模型 0.5B: the base, a LoRA for each function, the licenses.
//   advanced-mac-1.7b.json             The 1.7B in the same format, with versions of its own. The macOS
//                                      application's own two: Windows' advanced.json and
//                                      advanced-1.7b.json are not read
// and the version order of the program (installer/src/installer_version.cc), for "min_app".
// A manifest with anything unsafe or missing is refused as a whole.

import Foundation

/// One file a manifest lists: a plain name, its size and its SHA-256 (lowercase hex).
struct PackFile: Equatable, Sendable {
    var file: String
    var size: UInt64
    var sha256: String
}

struct GlossaryPackInfo: Equatable, Sendable {
    var id: String  // <source>-<target>
    var source: String
    var target: String
    var version: UInt32
    var format: UInt32
    var minApp: String  // "": any
    var file: String
    var size: UInt64
    var sha256: String
    var entries: UInt32
    /// The source this manifest was fetched from; nil: not fetched from one of two.
    var checkedFrom: PackSource? = nil

    var packFile: PackFile { PackFile(file: file, size: size, sha256: sha256) }

    /// This program reads it (usable() of editor_learning_panel.cc).
    func isUsable(appVersion: String) -> Bool {
        format <= UInt32(GlossaryCatalog.formatVersion)
            && (minApp.isEmpty || !ReleaseVersion.isNewerRelease(minApp, than: appVersion))
    }
}

struct TranslatorManifest: Equatable, Sendable {
    var version: UInt32
    var name: String    // the version as shown after "v"; "": `version`
    var minApp: String
    var prompt: String  // how the model is asked; "": Hy-MT2's way
    var model: PackFile
    var checkedFrom: PackSource? = nil

    var shownVersion: String { name.isEmpty ? String(version) : name }
}

/// voice.model and what belongs to each (engine/include/cxxime/voice_files.h).
enum VoiceModelKind: String, CaseIterable, Sendable {
    case senseVoice = "sensevoice"
    case qwen = "qwen3-asr"

    /// The folder under <data folder>/local/.
    var folderName: String { self == .qwen ? "voice-qwen3-asr" : "voice" }
    var manifestName: String { self == .qwen ? "voice-qwen3-asr.json" : "voice.json" }
    var requiredFiles: [String] {
        self == .qwen
            ? ["qwen3-asr-encoder.onnx", "qwen3-asr-decoder.onnx", "qwen3-asr-tokens.txt", "qwen3-asr-mel.bin",
               "qwen3-asr.json", "silero_vad.onnx"]
            : ["model.int8.onnx", "tokens.txt", "silero_vad.onnx"]
    }
}

/// The speaker model of "only my own voice" (voice_files.h kOwnVoiceDir): packed, downloaded and
/// installed as voice input's models, but no choice of voice.model.
enum SpeakerModel {
    static let folderName = "voice-own"
    static let manifestName = "voice-own.json"
    static let requiredFiles = ["model_quantized.onnx", "model_quantized.onnx_data"]
}

struct VoiceManifest: Equatable, Sendable {
    var version: UInt32
    var minApp: String
    var files: [PackFile]
    var checkedFrom: PackSource? = nil

    var totalSize: UInt64 { files.reduce(0) { $0 &+ $1.size } }
}

/// The LoRA of one function of 高级模型 (engine/include/cxxime/uni_model.h).
struct UniLora: Equatable, Sendable {
    var id: String
    var file: PackFile
    /// What this file learned that the first of its kind had not.
    var can: [String] = []
}

/// The two models of 高级模型 (playground.uni.model): each has a manifest, versions and a folder of its
/// own, and is downloaded, updated and removed by itself (uni_files.h).
enum UniModelKind: String, CaseIterable, Sendable {
    case small = "0.5b"
    case large = "1.7b"

    /// As config.h large_model(): anything but "1.7b" is the 0.5B.
    static func named(_ value: String?) -> UniModelKind { value == large.rawValue ? .large : .small }

    /// In the release "advanced", beside Windows' two.
    var manifestName: String { self == .large ? "advanced-mac-1.7b.json" : "advanced-mac.json" }
    var windowsManifestName: String { self == .large ? "advanced-1.7b.json" : "advanced.json" }
    /// The folder of the mirror; each version of the files is in a folder of its own there.
    var mirrorFolder: String { self == .large ? "advanced-mac-1.7b" : "advanced-mac" }
    /// The folder in the data folder (kUniDir, kUniLargeDir).
    var folderName: String { self == .large ? "uni-1.7b" : "uni" }
    var titleKey: String { self == .large ? "playground.uni.model_large" : "playground.uni.model_small" }

    /// About what is downloaded: the base (with the licenses) and the first LoRA, and one LoRA, in MB.
    /// The exact sizes are in the manifest, which is only read then. No runtime: llama-server is part of
    /// the application.
    var firstDownloadMB: Int { self == .large ? 1475 : 681 }
    var loraMB: Int { self == .large ? 71 : 37 }
    /// On the disk with every function, in GB of 1000 MB as the Finder counts (docs/settings-guide.md).
    var diskGB: String { self == .large ? "1.8" : "0.9" }
}

struct UniManifest: Equatable, Sendable {
    /// Windows' manifests, whose packages are not for the Mac.
    static let windowsFileNames = UniModelKind.allCases.map(\.windowsManifestName)

    var version: UInt32
    var minApp: String
    var baseVersion: String
    var base: PackFile
    /// Those this program knows.
    var loras: [UniLora]
    var licenses: [PackFile]
    var checkedFrom: PackSource? = nil

    /// lora_id() of uni_model.h.
    static let knownLoras = ["choice", "predict", "compose", "correct", "memory"]

    func refusal(appVersion: String) -> PackError? {
        !minApp.isEmpty && ReleaseVersion.isNewerRelease(minApp, than: appVersion) ? .needsApp(minApp) : nil
    }
}

/// The packs there are (engine/include/cxxime/glossary.h).
enum GlossaryCatalog {
    static let formatVersion: UInt16 = 1
    static let sources = ["zh", "en"]

    static func targets(of source: String) -> [String] {
        switch source {
        case "zh": return ["en", "ja", "ko", "fr", "de", "es", "ru"]
        case "en": return ["zh", "ja", "ko", "fr", "de", "es", "ru"]
        default: return []
        }
    }

    static func id(_ source: String, _ target: String) -> String { source + "-" + target }

    static var pairs: [(source: String, target: String)] {
        sources.flatMap { source in targets(of: source).map { (source, $0) } }
    }
}

enum ReleaseVersion {
    private struct Parsed {
        var core: [UInt64]
        var prerelease: [Substring]
    }

    private static func number(_ text: Substring) -> UInt64? {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt64(text)
    }

    private static func parse(_ text: String) -> Parsed? {
        guard !text.isEmpty, !text.utf8.contains(UInt8(ascii: "+")) else { return nil }
        let dash = text.firstIndex(of: "-")
        let parts = text[..<(dash ?? text.endIndex)].split(separator: ".", omittingEmptySubsequences: false)
        let core = parts.compactMap(number)
        guard parts.count == 3, core.count == 3 else { return nil }
        var prerelease: [Substring] = []
        if let dash {
            prerelease = text[text.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false)
            for identifier in prerelease {
                guard !identifier.isEmpty, identifier.utf8.allSatisfy({ isAlphanumeric($0) || $0 == UInt8(ascii: "-") }) else {
                    return nil
                }
            }
        }
        return Parsed(core: core, prerelease: prerelease)
    }

    static func isRelease(_ text: String) -> Bool { parse(text) != nil }

    /// -1, 0 or 1; nil when either is not a version.
    static func compare(_ left: String, _ right: String) -> Int? {
        guard let a = parse(left), let b = parse(right) else { return nil }
        for (x, y) in zip(a.core, b.core) where x != y { return x < y ? -1 : 1 }
        if a.prerelease.isEmpty != b.prerelease.isEmpty { return a.prerelease.isEmpty ? 1 : -1 }
        for (x, y) in zip(a.prerelease, b.prerelease) {
            let order: Int
            switch (number(x), number(y)) {
            case let (m?, n?): order = m < n ? -1 : (m > n ? 1 : 0)
            case (_?, nil): order = -1
            case (nil, _?): order = 1
            default: order = x.utf8.lexicographicallyPrecedes(y.utf8) ? -1 : (x == y ? 0 : 1)
            }
            if order != 0 { return order }
        }
        return a.prerelease.count < b.prerelease.count ? -1 : (a.prerelease.count > b.prerelease.count ? 1 : 0)
    }

    /// `candidate` is a release (not a pre-release) newer than `current`.
    static func isNewerRelease(_ candidate: String, than current: String) -> Bool {
        !candidate.contains("-") && compare(candidate, current) == 1
    }
}

private func isAlphanumeric(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
}

enum PackManifests {
    /// Letters, digits, '.', '-', '_' only, and not hidden: a name that stays in its folder.
    static func isSafeName(_ name: String, limit: Int = 128) -> Bool {
        let bytes = name.utf8
        guard !bytes.isEmpty, bytes.count <= limit, bytes.first != UInt8(ascii: ".") else { return false }
        return bytes.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_") }
    }

    private static func isSHA256(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    private static func object(_ data: Data) -> [String: JSONValue]? {
        (try? JSONValue.parse(data))?.objectValue
    }

    // As nlohmann's is_number_unsigned: a whole number written without '.' or exponent, not negative.
    private static func unsigned(_ value: JSONValue?) -> UInt64? {
        if case let .int(number)? = value, number >= 0 { return UInt64(number) }
        return nil
    }

    private static func unsigned32(_ value: JSONValue?) -> UInt32? { unsigned(value).flatMap { UInt32(exactly: $0) } }

    private static func file(_ item: JSONValue?) -> PackFile? {
        guard let members = item?.objectValue, let name = members["file"]?.stringValue,
              let sha = members["sha256"]?.stringValue, let size = unsigned(members["size"]),
              isSHA256(sha), size > 0 else { return nil }
        return PackFile(file: name, size: size, sha256: sha)
    }

    /// The oldest program that may use this, for macOS.
    /// "min_app_mac", when present, is the macOS program's own limit and takes the place of "min_app":
    /// the two programs share these manifests and their version numbers but not every feature, so a
    /// part only Windows can use carries a "min_app_mac" no released macOS program reaches. It must
    /// be a string: "" is "any", anything else must be a version; any other value refuses the entry,
    /// so that a limit meant for macOS is never read as "any". Older macOS programs ignore it and
    /// keep to "min_app".
    /// "min_app": absent (or not a string) is "any"; a string must be a version.
    private static func minApp(_ members: [String: JSONValue]) -> String? {
        if let mac = members["min_app_mac"] {
            guard let text = mac.stringValue else { return nil }
            return text.isEmpty || ReleaseVersion.isRelease(text) ? text : nil
        }
        let text = members["min_app"]?.stringValue ?? ""
        return text.isEmpty || ReleaseVersion.isRelease(text) ? text : nil
    }

    static func glossary(_ data: Data) -> [GlossaryPackInfo]? {
        guard let items = object(data)?["packs"]?.arrayValue else { return nil }
        func isLanguage(_ code: String) -> Bool {
            code.utf8.count == 2 && code.utf8.allSatisfy { $0 >= 0x61 && $0 <= 0x7A }
        }
        var packs: [GlossaryPackInfo] = []
        for item in items {
            guard let members = item.objectValue,
                  let source = members["source"]?.stringValue, let target = members["target"]?.stringValue,
                  let id = members["id"]?.stringValue, let name = members["file"]?.stringValue,
                  let sha = members["sha256"]?.stringValue, let version = unsigned32(members["version"]),
                  let format = unsigned32(members["format"]), let size = unsigned(members["size"]),
                  let oldest = minApp(members) else { return nil }
            // <source>-<target>.v<version>.gloss: a safe file name made of known parts.
            guard isLanguage(source), isLanguage(target), id == source + "-" + target, version != 0,
                  name == "\(id).v\(version).gloss", isSHA256(sha), size > 0 else { return nil }
            packs.append(GlossaryPackInfo(id: id, source: source, target: target, version: version, format: format,
                                          minApp: oldest, file: name, size: size, sha256: sha,
                                          entries: unsigned32(members["entries"]) ?? 0))
        }
        return packs
    }

    static func translator(_ data: Data) -> TranslatorManifest? {
        guard let members = object(data), let version = unsigned32(members["version"]), version != 0,
              let oldest = minApp(members), let model = file(members["model"]),
              isSafeName(model.file), model.file.hasSuffix(".gguf"), model.file.utf8.count > 5 else { return nil }
        var name = members["name"]?.stringValue ?? ""
        if name.utf8.count > 32 { name = "" }
        return TranslatorManifest(version: version, name: name, minApp: oldest,
                                  prompt: members["prompt"]?.stringValue ?? "", model: model)
    }

    /// parse_uni_manifest without "runtime": llama-server is part of the application.
    static func uni(_ data: Data) -> UniManifest? {
        guard let members = object(data), let version = unsigned32(members["version"]), version != 0,
              let oldest = minApp(members), let baseItem = members["base"]?.objectValue,
              let loraItems = members["loras"]?.arrayValue, loraItems.count <= 16,
              let licenseItems = members["licenses"]?.arrayValue, licenseItems.count <= 16 else { return nil }
        var names: Set<String> = []
        func read(_ item: JSONValue?, _ ending: String) -> PackFile? {
            guard let entry = file(item), isSafeName(entry.file), entry.file.hasSuffix(ending),
                  entry.file.utf8.count > ending.utf8.count, names.insert(entry.file.lowercased()).inserted else { return nil }
            return entry
        }
        guard let base = read(members["base"], ".gguf"), let baseVersion = baseItem["version"]?.stringValue,
              !baseVersion.isEmpty else { return nil }
        var ids: Set<String> = []
        var loras: [UniLora] = []
        for item in loraItems {
            guard let entry = read(item, ".gguf"), let id = item.objectValue?["id"]?.stringValue, !id.isEmpty,
                  ids.insert(id).inserted, item.objectValue?["base"]?.stringValue == baseVersion else { return nil }
            guard UniManifest.knownLoras.contains(id) else { continue }
            let can = (item.objectValue?["can"]?.arrayValue ?? []).compactMap(\.stringValue)
            loras.append(UniLora(id: id, file: entry, can: can))
        }
        var licenses: [PackFile] = []
        for item in licenseItems {
            guard let entry = read(item, ".txt"), entry.file.hasPrefix("LICENSE-") else { return nil }
            licenses.append(entry)
        }
        return UniManifest(version: version, minApp: oldest, baseVersion: baseVersion, base: base, loras: loras, licenses: licenses)
    }

    static func voice(_ data: Data, kind: VoiceModelKind) -> VoiceManifest? { voice(data, required: kind.requiredFiles) }

    static func speaker(_ data: Data) -> VoiceManifest? { voice(data, required: SpeakerModel.requiredFiles) }

    /// The model's files by name, and licenses: nothing else.
    private static func voice(_ data: Data, required: [String]) -> VoiceManifest? {
        guard let members = object(data), let version = unsigned32(members["version"]), version != 0,
              let oldest = minApp(members), let items = members["files"]?.arrayValue, items.count <= 16 else { return nil }
        var files: [PackFile] = []
        var models = 0
        for item in items {
            guard let entry = file(item) else { return nil }
            let license = entry.file.hasPrefix("LICENSE-") && entry.file.hasSuffix(".txt") && isSafeName(entry.file, limit: 64)
            guard required.contains(entry.file) || license, !files.contains(where: { $0.file == entry.file }) else { return nil }
            if !license { models += 1 }
            files.append(entry)
        }
        guard models == required.count else { return nil }
        return VoiceManifest(version: version, minApp: oldest, files: files)
    }
}
