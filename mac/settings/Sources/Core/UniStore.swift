// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The files of 高级模型 in the data folder (install_uni and remove_uni of settings/models_install.cc,
// shared/include/cxxime/uni_files.h):
//
//   uni/uni.json   {"version", "dir": "v1", "base": {"version", "file"}, "loras": [{"id", "base", "file", "can"}]}
//                  (uni-1.7b/uni.json and so on for the 1.7B)
//   uni/v<N>/      the base, the LoRA of each function that was wanted, LICENSE-*.txt
//   uni/download/<first 16 of the SHA-256>/   what an install that did not finish has fetched
//
// There is no runtime folder: llama-server is part of the application. The input method finds the
// model as find_installed of engine/src/uni_model.cc; Tests/UniOracleTests.swift compares the two.

import Darwin
import Foundation

struct InstalledUni: Equatable, Sendable {
    struct Lora: Equatable, Sendable {
        var id: String
        var file: String
        var can: [String] = []
    }
    var version: UInt32
    var folder: URL
    var baseVersion: String
    var baseFile: String
    /// The LoRAs that are there, and that this program knows.
    var loras: [Lora]
    /// Everything in the folder.
    var bytes: UInt64 = 0

    func has(_ id: String) -> Bool { loras.contains { $0.id == id } }
    var megabytes: Int { Int(bytes >> 20) }

    /// The base and every function of `manifest`, this version's, are there with their sizes.
    func isWhole(_ manifest: UniManifest) -> Bool {
        ([manifest.base] + manifest.loras.map(\.file)).allSatisfy {
            PackFiles.size(of: folder.appendingPathComponent($0.file)) == $0.size
        } && manifest.loras.allSatisfy { has($0.id) }
    }

    /// The license files, for the page to open.
    var licenses: [URL] {
        PackFiles.names(in: folder).filter { $0.hasPrefix("LICENSE-") && $0.hasSuffix(".txt") }.sorted()
            .map(folder.appendingPathComponent)
    }
}

struct UniStore: Sendable {
    static let recordName = "uni.json"

    let dataFolder: URL
    var kind = UniModelKind.small

    var root: URL { dataFolder.appendingPathComponent(kind.folderName, isDirectory: true) }
    var recordFile: URL { root.appendingPathComponent(Self.recordName) }
    var downloads: URL { root.appendingPathComponent("download", isDirectory: true) }

    // MARK: Reading

    private func readRecord() -> InstalledUni? {
        guard let data = (try? PackFiles.readSmall(recordFile, limit: 1 << 16)) ?? nil,
              let record = (try? JSONValue.parse(data))?.objectValue,
              let dir = record["dir"]?.stringValue, PackManifests.isSafeName(dir, limit: 32), !dir.contains(".."),
              let base = record["base"]?.objectValue, let file = base["file"]?.stringValue, PackManifests.isSafeName(file)
        else { return nil }
        var version: UInt32 = 0
        if case let .int(value)? = record["version"] { version = UInt32(exactly: value) ?? 0 }
        let baseVersion = base["version"]?.stringValue ?? ""
        var loras: [InstalledUni.Lora] = []
        for item in record["loras"]?.arrayValue ?? [] {
            guard let members = item.objectValue, let id = members["id"]?.stringValue, UniManifest.knownLoras.contains(id),
                  !loras.contains(where: { $0.id == id }), members["base"]?.stringValue == baseVersion,
                  let name = members["file"]?.stringValue, PackManifests.isSafeName(name) else { continue }
            loras.append(InstalledUni.Lora(id: id, file: name, can: (members["can"]?.arrayValue ?? []).compactMap(\.stringValue)))
        }
        return InstalledUni(version: version, folder: root.appendingPathComponent(dir, isDirectory: true),
                            baseVersion: baseVersion, baseFile: file, loras: loras)
    }

    /// What the input method would run; nil without the base.
    func installed() -> InstalledUni? {
        guard var found = readRecord(),
              PackFiles.size(of: found.folder.appendingPathComponent(found.baseFile)) != nil else { return nil }
        found.loras.removeAll { PackFiles.size(of: found.folder.appendingPathComponent($0.file)) == nil }
        found.bytes = PackFiles.names(in: found.folder)
            .reduce(0) { $0 &+ (PackFiles.size(of: found.folder.appendingPathComponent($1)) ?? 0) }
        return found
    }

    // MARK: Installing

    /// Puts the base, the LoRAs `loras` and those installed already in place. The same version again
    /// only adds the LoRAs that are missing or of another size to its folder. A new one is put together
    /// in v<N>.new out of the installed files that did not change and what `fetch` brings, then renamed;
    /// the servers that run are ended first. A failure leaves the installed version as it was and keeps
    /// what was fetched. `beforeCommit` may refuse (the data folder moved meanwhile).
    func install(_ manifest: UniManifest, loras wanted: [String], progress: PackProgressHandler? = nil,
                 fetch: @Sendable (PackFile, URL, @escaping PackProgressHandler) async throws -> Void,
                 beforeCommit: @Sendable () async throws -> Void = {},
                 endServers: @Sendable () async -> Void) async throws {
        guard wanted.allSatisfy({ id in manifest.loras.contains { $0.id == id } }) else { throw PackError.invalid }
        guard PackFiles.isDirectory(dataFolder) else { throw PackError.disk(ENOENT) }
        try PackFiles.makeDirectory(root)
        let lock = try PackFiles.lock(root)
        defer { close(lock) }

        let old = readRecord()
        func inOld(_ name: String) -> URL? { old?.folder.appendingPathComponent(name) }
        // The same version, and whole: the base is not hashed again.
        let same = old?.version == manifest.version && old?.baseVersion == manifest.baseVersion
            && old?.baseFile == manifest.base.file && inOld(manifest.base.file).flatMap(PackFiles.size) == manifest.base.size
        let name = same ? old!.folder.lastPathComponent : "v\(manifest.version)"
        let final = root.appendingPathComponent(name, isDirectory: true)

        struct Item { var file: PackFile; var old: URL? }
        var items: [Item] = []
        if !same {
            items.append(Item(file: manifest.base, old: old.map { $0.folder.appendingPathComponent($0.baseFile) }))
            items += manifest.licenses.map { Item(file: $0, old: inOld($0.file)) }
        }
        var record: [JSONValue] = []
        var replaces = false
        for lora in manifest.loras {
            let before = old?.loras.first { $0.id == lora.id }
            guard before != nil || wanted.contains(lora.id) else { continue }
            var entry: [String: JSONValue] = ["id": .string(lora.id), "base": .string(manifest.baseVersion),
                                              "file": .string(lora.file.file)]
            if !lora.can.isEmpty { entry["can"] = .array(lora.can.map(JSONValue.string)) }
            record.append(.object(entry))
            let there = before.flatMap { inOld($0.file) }
            if same, before != nil, PackFiles.size(of: final.appendingPathComponent(lora.file.file)) == lora.file.size { continue }
            replaces = replaces || before != nil
            items.append(Item(file: lora.file, old: there))
        }

        let target = same ? final : root.appendingPathComponent(name + ".new", isDirectory: true)
        try PackFiles.makeDirectory(downloads)
        if !same {
            guard PackFiles.remove(target) else { throw PackError.disk(EACCES) }
            try PackFiles.makeDirectory(target)
        }
        // Only links and copies: after a failure nothing in it is needed.
        defer { if !same { PackFiles.remove(target) } }

        let total = items.reduce(UInt64(0)) { $0 &+ $1.file.size }
        var base: UInt64 = 0
        var fetched: [(URL, URL)] = []
        for item in items {
            let before = base
            let report: PackProgressHandler = { done, _ in progress?(before &+ done, total) }
            var source = item.old
            if try source.map({ try !PackFiles.matches($0, item.file) }) ?? true {
                // Under its SHA-256: a partial file of another version is never continued.
                let folder = downloads.appendingPathComponent(String(item.file.sha256.prefix(16)), isDirectory: true)
                try PackFiles.makeDirectory(folder)
                let download = folder.appendingPathComponent(item.file.file)
                if try !PackFiles.matches(download, item.file) { try await fetch(item.file, download, report) }
                source = download
            }
            fetched.append((source!, target.appendingPathComponent(item.file.file)))
            base &+= item.file.size
            progress?(base, total)
        }
        if Task.isCancelled { throw PackError.cancelled }
        try await beforeCommit()

        for (source, place) in fetched where source.path != place.path {
            // Beside it and renamed over: the folder of the version in use never holds half a file.
            let part = URL(fileURLWithPath: place.path + ".part")
            unlink(part.path)
            try PackFiles.link(source, part)
            try PackFiles.rename(part, to: place)
        }
        if !same {
            await endServers()
            let aside = root.appendingPathComponent(name + ".old", isDirectory: true)
            guard PackFiles.remove(aside) else { throw PackError.disk(EACCES) }
            let replacing = PackFiles.exists(final)
            if replacing { try PackFiles.rename(final, to: aside) }
            do {
                try PackFiles.rename(target, to: final)
            } catch {
                if replacing { try? PackFiles.rename(aside, to: final) }
                throw error
            }
        } else if replaces {
            await endServers()
        }
        let whole = JSONValue.object([
            "version": .int(Int(manifest.version)), "dir": .string(name),
            "base": .object(["version": .string(manifest.baseVersion), "file": .string(manifest.base.file)]),
            "loras": .array(record),
        ])
        try PackFiles.writeAtomically(Data((whole.serialized() + "\n").utf8), to: recordFile)
        // One may have been started again with the old files until now.
        if !same { await endServers() }
        PackFiles.remove(downloads)
        for other in PackFiles.names(in: root) where other != name && ModelStore.isVersionFolder(other) {
            PackFiles.remove(root.appendingPathComponent(other))
        }
    }

    // MARK: Removing

    /// An install that did not finish, or a removal that could not delete everything, left something.
    var hasLeftovers: Bool {
        installed() == nil && PackFiles.names(in: root).contains { $0 == "download" || ModelStore.isVersionFolder($0) }
    }

    /// uni.json first, so that nothing starts the model again; then the files, in a few tries: the
    /// input method may just have started one. False when something stayed.
    func remove(endServers: @Sendable () async -> Void, pause: Duration = .milliseconds(200)) async throws -> Bool {
        guard PackFiles.isDirectory(root) else { return true }
        let lock = try PackFiles.lock(root)
        defer { close(lock) }
        if unlink(recordFile.path) != 0 && errno != ENOENT { return false }
        for attempt in 0..<5 {
            if attempt > 0 { try? await Task.sleep(for: pause) }
            await endServers()
            var all = PackFiles.remove(downloads)
            for name in PackFiles.names(in: root) where ModelStore.isVersionFolder(name) {
                if !PackFiles.remove(root.appendingPathComponent(name)) { all = false }
            }
            if all {
                rmdir(root.path)  // only when nothing is left
                return true
            }
        }
        return false
    }
}
