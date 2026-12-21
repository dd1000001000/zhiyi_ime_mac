// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What is installed in the user data folder, and installing and removing it. The layout is the one
// the input method reads (engine/include/cxxime/glossary.h, machine_translation.h, voice_files.h;
// the input method gives the engine its data folder, whose caches are <data>/local/):
//
//   <data>/glossary/<source>-<target>.gloss   a language pack, mapped by the input method
//   <data>/glossary/state.json                {"removed": [ids]}: built-in packs not copied back
//   <data>/translator/translator.json         {"version", "dir": "v<N>", "model", "prompt", "name"}
//   <data>/translator/v<N>/<model>.gguf
//   <data>/local/voice/voice.json             {"version", "dir": "v<N>"}   (SenseVoice)
//   <data>/local/voice/v<N>/...
//   <data>/local/voice-qwen3-asr/...          the same for Qwen3-ASR
//
// (settings/glossary_packs.cc, and the install() of editor_translator.cc and editor_voice_panel.cc.)
// Every file the input method may be reading is replaced by a rename, never written in place. The
// data folder itself is never made. In a model's folder only what this program makes there is
// removed: version folders, "download" and the record.

import Darwin
import Foundation

struct GlossaryHeader: Equatable, Sendable {
    var format: UInt16
    var version: UInt32
    var source: String
    var target: String
    var entries: UInt32

    static let size = 96
    private static let magic = Array("ZYGLOSS\0".utf8)

    /// The header of a pack file, whatever its format; nil when it is not a pack at all.
    static func peek(_ url: URL) -> GlossaryHeader? { read(url, wholeFile: false, anyFormat: true) }

    /// nil when this program cannot read the pack. `wholeFile`: the index and the texts must lie in
    /// the file too (Glossary::open), for a file about to be installed.
    static func read(_ url: URL, wholeFile: Bool = false, anyFormat: Bool = false) -> GlossaryHeader? {
        guard let descriptor = PackFiles.openRegular(url) else { return nil }
        defer { close(descriptor) }
        var b = [UInt8](repeating: 0, count: size)
        guard b.withUnsafeMutableBytes({ pread(descriptor, $0.baseAddress, size, 0) }) == size,
              b.starts(with: magic) else { return nil }
        func u32(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[at + $1]) << (8 * $1) } }
        func code(_ at: Int) -> String { String(decoding: b[at..<at + 8].prefix { $0 != 0 }, as: UTF8.self) }
        let header = GlossaryHeader(format: UInt16(b[8]) | UInt16(b[9]) << 8, version: u32(12),
                                    source: code(16), target: code(24), entries: u32(32))
        if !anyFormat && header.format != GlossaryCatalog.formatVersion { return nil }
        if wholeFile {
            var info = stat()
            guard fstat(descriptor, &info) == 0 else { return nil }
            let length = UInt64(info.st_size)
            guard u32(72) >= UInt32(size), UInt64(u32(72)) + UInt64(header.entries) * 8 <= length,
                  UInt64(u32(76)) + UInt64(u32(80)) <= length else { return nil }
        }
        return header
    }
}

struct InstalledGlossary: Equatable, Sendable {
    var version: UInt32
    var entries: UInt32
    var size: UInt64
}

struct InstalledModelRecord: Equatable, Sendable {
    var version: UInt32
    var name: String  // translator only; "": the version number
    var folder: URL   // v<N>

    var shownVersion: String { name.isEmpty ? String(version) : name }
}

/// Where the built-in packs, llama-server and the speech recognition are: in the input method's
/// application, which holds the settings program in Contents/Helpers.
struct PackApplication: Sendable {
    var builtinGlossaries: URL?
    /// The aux-code packs the program carries (Core/SchemeChoices.swift).
    var builtinAuxCodes: URL?
    /// The engine's table of characters and their readings: pinyin for the search of the settings
    /// (Core/SettingsSearch.swift).
    var characterReadings: URL?
    var translatorServer: URL?
    /// The recognition program (mac/voice/remote_recognizer.cc starts it) and the ONNX Runtime it
    /// loads.
    var voiceWorker: URL?
    var onnxRuntime: URL?

    init(builtinGlossaries: URL? = nil, translatorServer: URL? = nil, voiceWorker: URL? = nil, onnxRuntime: URL? = nil,
         builtinAuxCodes: URL? = nil, characterReadings: URL? = nil) {
        self.characterReadings = characterReadings
        self.builtinGlossaries = builtinGlossaries
        self.builtinAuxCodes = builtinAuxCodes
        self.translatorServer = translatorServer
        self.voiceWorker = voiceWorker
        self.onnxRuntime = onnxRuntime
    }

    /// From the settings program's bundle; empty when it is not inside an application's Helpers.
    init(settingsBundle: URL) {
        let helpers = settingsBundle.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents",
              app.pathExtension == "app" else {
            self.init()
            return
        }
        let data = InputMethodHost.dataDirectory(ofInputMethodAt: app)
        self.init(builtinGlossaries: data.appendingPathComponent("glossary", isDirectory: true),
                  translatorServer: helpers.appendingPathComponent("llama-server"),
                  voiceWorker: helpers.appendingPathComponent("zhiyi-asr-worker"),
                  onnxRuntime: contents.appendingPathComponent("Frameworks/libonnxruntime.dylib"),
                  builtinAuxCodes: data.appendingPathComponent("auxcode", isDirectory: true),
                  characterReadings: data.appendingPathComponent("uv_chars.tsv"))
    }

    private static func isProgram(_ url: URL?) -> Bool {
        url.map { PackFiles.size(of: $0) != nil && access($0.path, X_OK) == 0 } ?? false
    }

    var translatorServerAvailable: Bool { Self.isProgram(translatorServer) }

    /// The recognition program and its runtime are both there.
    var voiceAvailable: Bool { Self.isProgram(voiceWorker) && onnxRuntime.flatMap(PackFiles.size(of:)) != nil }
}

/// The language packs of one data folder.
struct GlossaryStore: Sendable {
    var dataFolder: URL
    var builtinFolder: URL?

    var directory: URL { dataFolder.appendingPathComponent("glossary", isDirectory: true) }
    var stateFile: URL { directory.appendingPathComponent("state.json") }

    func path(_ source: String, _ target: String) -> URL {
        directory.appendingPathComponent(GlossaryCatalog.id(source, target) + ".gloss")
    }

    /// Where a pack is downloaded or unpacked before it is installed.
    func downloadPath(_ pack: GlossaryPackInfo) -> URL { directory.appendingPathComponent(pack.file + ".download") }

    func prepare() throws {
        guard PackFiles.isDirectory(dataFolder) else { throw PackError.disk(ENOENT) }
        try PackFiles.makeDirectory(directory)
    }

    func installed(_ source: String, _ target: String) -> InstalledGlossary? {
        let url = path(source, target)
        guard let header = GlossaryHeader.read(url), header.source == source, header.target == target,
              let size = PackFiles.size(of: url) else { return nil }
        return InstalledGlossary(version: header.version, entries: header.entries, size: size)
    }

    private func builtin(_ source: String, _ target: String) -> (url: URL, version: UInt32)? {
        guard let url = builtinFolder?.appendingPathComponent(GlossaryCatalog.id(source, target) + ".gloss"),
              let header = GlossaryHeader.read(url, wholeFile: true),
              header.source == source, header.target == target, header.version != 0 else { return nil }
        return (url, header.version)
    }

    func builtinVersion(_ source: String, _ target: String) -> UInt32? { builtin(source, target)?.version }

    // MARK: state.json

    private func readState() throws -> [String: JSONValue] {
        let data: Data?
        do { data = try PackFiles.readSmall(stateFile, limit: 1 << 20) }
        catch { throw PackError.stateUnreadable(path: stateFile.path) }
        guard let data else { return [:] }
        guard let members = (try? JSONValue.parse(data))?.objectValue,
              members["removed"] == nil || members["removed"]?.arrayValue != nil else {
            throw PackError.stateUnreadable(path: stateFile.path)
        }
        return members
    }

    /// One change of state.json at a time in this program, which alone writes it. Not a lock of the
    /// file system: not every volume a data folder can be on has those.
    private static let stateLock = NSLock()

    /// Adds or takes away one id; what else the file says stays. A file that cannot be read is
    /// left as it is (the error says so). Packs are removed and installed side by side, and each
    /// change reads the list before it writes it.
    private func record(_ id: String, removed: Bool) throws {
        Self.stateLock.lock()
        defer { Self.stateLock.unlock() }
        var state = try readState()
        var ids = state["removed"]?.arrayValue ?? []
        guard ids.contains(.string(id)) != removed else { return }
        if removed { ids.append(.string(id)) } else { ids.removeAll { $0 == .string(id) } }
        state["removed"] = .array(ids)
        try prepare()
        try PackFiles.writeAtomically(Data(JSONValue.object(state).serialized().utf8), to: stateFile)
    }

    func removedBuiltins() throws -> Set<String> {
        Set((try readState())["removed"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    }

    // MARK: Changes

    /// Copies the built-in packs that are not there yet or are older than the application's, except
    /// the ones the user removed (seed_builtin_packs) and those of `busy` (something is changing
    /// them now). Returns the ids copied. With a state.json that
    /// cannot be read, no missing pack is brought back (it may have been removed) and the error is
    /// thrown after the updates.
    @discardableResult
    func seedBuiltins(excluding busy: Set<String> = []) throws -> [String] {
        guard builtinFolder != nil else { return [] }
        try prepare()
        var removed = Set<String>()
        var stateError: Error?
        do { removed = try removedBuiltins() } catch { stateError = error }
        var seeded: [String] = []
        for (source, target) in GlossaryCatalog.pairs {
            let id = GlossaryCatalog.id(source, target)
            guard let pack = builtin(source, target), !removed.contains(id), !busy.contains(id) else { continue }
            let destination = path(source, target)
            if stateError != nil && !PackFiles.exists(destination) { continue }
            // A pack of a newer format (a newer version of the program put it there) stays.
            if let present = GlossaryHeader.peek(destination), present.format > GlossaryCatalog.formatVersion { continue }
            if let present = installed(source, target), present.version >= pack.version { continue }
            try place(copyOf: pack.url, at: destination)
            seeded.append(id)
        }
        if let stateError { throw stateError }
        return seeded
    }

    private func place(copyOf source: URL, at destination: URL) throws {
        let temporary = URL(fileURLWithPath: destination.path + ".new")
        try PackFiles.copy(source, to: temporary)
        do { try PackFiles.rename(temporary, to: destination) }
        catch {
            unlink(temporary.path)
            throw error
        }
    }

    /// Puts a downloaded or unpacked (and checked) pack in place.
    func install(_ downloaded: URL, source: String, target: String) throws {
        guard let header = GlossaryHeader.read(downloaded, wholeFile: true),
              header.source == source, header.target == target else {
            unlink(downloaded.path)
            throw PackError.invalid
        }
        try PackFiles.rename(downloaded, to: path(source, target))
        // An unreadable state.json stays; the pack is installed either way.
        try? record(GlossaryCatalog.id(source, target), removed: false)
    }

    /// Copies the built-in pack back (after a removal).
    func restoreBuiltin(source: String, target: String) throws {
        guard let pack = builtin(source, target) else { throw PackError.notFound }
        try prepare()
        try place(copyOf: pack.url, at: path(source, target))
        try? record(GlossaryCatalog.id(source, target), removed: false)
    }

    func remove(source: String, target: String) throws {
        let id = GlossaryCatalog.id(source, target)
        let isBuiltin = builtin(source, target) != nil
        // Recorded first: without the record the pack would be back at the next start.
        if isBuiltin { try record(id, removed: true) }
        if unlink(path(source, target).path) != 0 && errno != ENOENT {
            let code = errno
            if isBuiltin { try? record(id, removed: false) }
            throw PackError.disk(code)
        }
    }
}

/// The translation model or one of the voice models of one data folder.
struct ModelStore: Sendable {
    enum Subject: Hashable, Sendable {
        case translator
        case voice(VoiceModelKind)
    }

    /// The one way the translation model is asked that this program knows
    /// (machine_translation.cc kStudentPrompt); "" is Hy-MT2's own.
    static let knownPrompt = "zhiyi-mt-1"

    var dataFolder: URL
    var subject: Subject

    var root: URL {
        switch subject {
        case .translator: return dataFolder.appendingPathComponent("translator", isDirectory: true)
        case let .voice(kind):
            return dataFolder.appendingPathComponent("local/" + kind.folderName, isDirectory: true)
        }
    }

    var recordFile: URL {
        root.appendingPathComponent(subject == .translator ? "translator.json" : "voice.json")
    }

    var downloads: URL { root.appendingPathComponent("download", isDirectory: true) }

    private static func isSafeFolder(_ name: String) -> Bool {
        PackManifests.isSafeName(name, limit: 32) && !name.contains("..")
    }

    private func readRecord() -> [String: JSONValue]? {
        guard let data = (try? PackFiles.readSmall(recordFile, limit: 1 << 16)) ?? nil else { return nil }
        return (try? JSONValue.parse(data))?.objectValue
    }

    /// As the input method finds it (find_installed of voice_files.cc and machine_translation.cc);
    /// nil when anything is missing. "version" is a whole number of 32 bits or is not there (0). Any
    /// other value makes a voice model's record no record; the translator's is then version 0.
    func installed() -> InstalledModelRecord? {
        guard let record = readRecord(), let dir = record["dir"]?.stringValue, Self.isSafeFolder(dir) else { return nil }
        let folder = root.appendingPathComponent(dir, isDirectory: true)
        var number: UInt32?
        if case let .int(value)? = record["version"] { number = UInt32(exactly: value) }
        if case .voice = subject, record["version"] != nil, number == nil { return nil }
        let version = number ?? 0
        let required: [String]
        switch subject {
        case .translator:
            guard let model = record["model"]?.stringValue, PackManifests.isSafeName(model) else { return nil }
            if let prompt = record["prompt"]?.stringValue, prompt != Self.knownPrompt { return nil }
            required = [model]
        case let .voice(kind):
            required = kind.requiredFiles
        }
        guard required.allSatisfy({ PackFiles.size(of: folder.appendingPathComponent($0)) != nil }) else { return nil }
        let name = subject == .translator ? (record["name"]?.stringValue ?? "") : ""
        return InstalledModelRecord(version: version, name: name, folder: folder)
    }

    /// The installed translation model's file and the prompt it is asked with ("": its own), which
    /// the trial run needs; nil as `installed` is.
    func translatorModel() -> (model: URL, prompt: String)? {
        guard subject == .translator, let found = installed(), let record = readRecord(),
              let model = record["model"]?.stringValue else { return nil }
        return (found.folder.appendingPathComponent(model), record["prompt"]?.stringValue ?? "")
    }

    private func makeRoot() throws {
        guard PackFiles.isDirectory(dataFolder) else { throw PackError.disk(ENOENT) }
        if case .voice = subject {
            try PackFiles.makeDirectory(dataFolder.appendingPathComponent("local", isDirectory: true))
        }
        try PackFiles.makeDirectory(root)
    }

    /// Installs version `version`: the files are brought by `fetch` (a download or an offline
    /// package) into download/, except the ones the installed version already has (linked), put
    /// together in v<N>.new, renamed to v<N>, and only then named by the record. A failure leaves
    /// the installed version as it was, takes v<N>.new away again and keeps what was fetched for the
    /// next try.
    /// `beforeCommit` may refuse (the data folder moved meanwhile).
    func install(version: UInt32, files: [PackFile], extra: [String: JSONValue],
                 progress: PackProgressHandler? = nil,
                 fetch: @Sendable (PackFile, URL, @escaping PackProgressHandler) async throws -> Void,
                 beforeCommit: @Sendable () async throws -> Void = {}) async throws {
        try makeRoot()
        let lock = try lockRoot()
        defer { close(lock) }

        let name = "v\(version)"
        let staging = root.appendingPathComponent(name + ".new", isDirectory: true)
        let final = root.appendingPathComponent(name, isDirectory: true)
        let aside = root.appendingPathComponent(name + ".old", isDirectory: true)
        try PackFiles.makeDirectory(downloads)
        guard PackFiles.remove(staging) else { throw PackError.disk(EACCES) }
        try PackFiles.makeDirectory(staging)
        // Only links and copies: after a failure nothing in it is needed. Renamed away when all went well.
        defer { PackFiles.remove(staging) }

        let present = installed()
        let total = files.reduce(UInt64(0)) { $0 &+ $1.size }
        var base: UInt64 = 0
        for file in files {
            guard PackManifests.isSafeName(file.file) else { throw PackError.invalid }
            let target = staging.appendingPathComponent(file.file)
            let before = base
            let report: PackProgressHandler = { done, _ in progress?(before &+ done, total) }
            if let old = present?.folder.appendingPathComponent(file.file), try PackFiles.matches(old, file) {
                try link(old, target)
            } else {
                // Under its SHA-256: a partial file of another version is never continued.
                let folder = downloads.appendingPathComponent(String(file.sha256.prefix(16)), isDirectory: true)
                try PackFiles.makeDirectory(folder)
                let download = folder.appendingPathComponent(file.file)
                if try !PackFiles.matches(download, file) {
                    try await fetch(file, download, report)
                }
                try link(download, target)
            }
            base &+= file.size
            progress?(base, total)
        }
        if Task.isCancelled { throw PackError.cancelled }
        try await beforeCommit()

        guard PackFiles.remove(aside) else { throw PackError.disk(EACCES) }
        let replacing = PackFiles.exists(final)
        if replacing { try PackFiles.rename(final, to: aside) }
        do {
            try PackFiles.rename(staging, to: final)
        } catch {
            if replacing { try? PackFiles.rename(aside, to: final) }
            throw error
        }
        // A record this program cannot read is kept beside the new one.
        if PackFiles.exists(recordFile) && readRecord()?["dir"]?.stringValue == nil {
            _ = Darwin.rename(recordFile.path, recordFile.path + ".unreadable")
        }
        var record = extra
        record["version"] = .int(Int(version))
        record["dir"] = .string(name)
        try PackFiles.writeAtomically(Data((JSONValue.object(record).serialized() + "\n").utf8), to: recordFile)
        removeVersions(except: name)
        PackFiles.remove(downloads)
    }

    /// One change of a model at a time, also from another window: the lock is held until the
    /// returned descriptor is closed.
    private func lockRoot() throws -> Int32 {
        let lock = open(root.path, O_RDONLY | O_CLOEXEC)
        if lock < 0 { throw PackError.disk(errno) }
        if flock(lock, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            close(lock)
            throw code == EWOULDBLOCK ? PackError.busy : PackError.disk(code)
        }
        return lock
    }

    private func link(_ source: URL, _ destination: URL) throws {
        if Darwin.link(source.path, destination.path) != 0 { try PackFiles.copy(source, to: destination) }
    }

    /// "v<digits>", also ".new" and ".old": the folders this program makes here.
    static func isVersionFolder(_ name: String) -> Bool {
        var text = Substring(name)
        for suffix in [".new", ".old"] where text.hasSuffix(suffix) { text = text.dropLast(suffix.count) }
        return text.hasPrefix("v") && text.count > 1 && text.dropFirst().allSatisfy { $0 >= "0" && $0 <= "9" }
    }

    @discardableResult
    private func removeVersions(except keep: String?) -> Bool {
        var all = true
        for name in PackFiles.names(in: root) where name != keep && Self.isVersionFolder(name) {
            if !PackFiles.remove(root.appendingPathComponent(name)) { all = false }
        }
        return all
    }

    /// v<N>.new: a version that was being put together.
    private static func isStagingFolder(_ name: String) -> Bool { name.hasSuffix(".new") && isVersionFolder(name) }

    /// An install that did not finish left something here: download/, or a v<N>.new.
    var hasLeftovers: Bool {
        PackFiles.exists(downloads) || PackFiles.names(in: root).contains(where: Self.isStagingFolder)
    }

    /// Removes what an unfinished install left and nothing else: no version folder, not the record.
    func removeLeftovers() throws {
        guard PackFiles.isDirectory(root) else { return }
        let lock = try lockRoot()
        defer { close(lock) }
        var all = PackFiles.remove(downloads)
        for name in PackFiles.names(in: root) where Self.isStagingFolder(name) {
            if !PackFiles.remove(root.appendingPathComponent(name)) { all = false }
        }
        rmdir(root.path)  // only when nothing is left
        if !all { throw PackError.disk(EACCES) }
    }

    /// Removes the record first (the input method then finds no model), then the files. What else
    /// is in the folder stays.
    func remove() throws {
        guard PackFiles.isDirectory(root) else { return }
        if unlink(recordFile.path) != 0 && errno != ENOENT { throw PackError.disk(errno) }
        let versions = removeVersions(except: nil)
        let partial = PackFiles.remove(downloads)
        rmdir(root.path)  // only when nothing is left
        if !versions || !partial { throw PackError.disk(EACCES) }
    }
}
