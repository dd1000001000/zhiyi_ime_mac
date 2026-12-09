// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the diagnostics are made from (the folders and the processes of the input method around this
// program), and what the card of the About page does: collect, show the list, save where the user
// chooses (App/DiagnosticsViews.swift). The system's facts come in as values (App/SystemFacts.swift),
// so the tests give their own and read nothing of the user's.

import Combine
import Foundation

struct DiagnosticsFacts: Sendable {
    /// The home folder ($HOME) and others that stand for it (the account's own).
    var homes: [String]
    var userNames: [String]
    var computerNames: [String]
    /// macOS, the machine, the languages.
    var system: [String: JSONValue]
    var settingsBundle: URL
    var settingsIdentifier: String
    var settingsExecutable: String
    var settingsVersion: String
    var settingsBuild: String
    var channel: String
    /// The input method around this program (nil: a build directory).
    var host: InputMethodHost?
    var crashFolders: [URL]
    /// Where the engine logs before it knows the data folder (~/Library/Logs/ZhiyiIME).
    var engineLogFolder: URL?
}

enum DiagnosticsAssembly {
    /// The processes the input method starts from its Contents/Helpers (mac/package/build_app.sh),
    /// with the end of their signing identifiers.
    static let helpers = [("zhiyi-asr-worker", ".asr-worker"), ("llama-server", ".llama-server")]
    /// The key of the data folder's pointer in the input method's preferences (ZYBDataMove.mm).
    static func pointerKey(folderName: String) -> String { "UserDataFolder." + folderName }

    /// The input method's Info.plist, read now (an update replaces the app under a running program).
    static func info(of bundle: URL) -> [String: Any] {
        NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
    }

    /// `answered`: what the running input method says of its data folder (nil: it does not answer);
    /// `pointer`: the folder its preferences point to (a moved data folder).
    static func input(facts: DiagnosticsFacts, answered: DataFolderInfo?, pointer: String?,
                      inputSource: InputSourceState, running: Bool?, now: Date) -> DiagnosticsInput {
        let hostInfo = facts.host.map { info(of: $0.url) } ?? [:]
        let folderName = hostInfo["ZhiyiAppSupportDir"] as? String ?? ""
        let defaultFolder = folderName.isEmpty || folderName.contains("/") || folderName == ".." ? nil
            : facts.homes.first.map { $0 + "/Library/Application Support/" + folderName }

        // The folder in use first.
        var dataFolders: [String] = []
        for path in [answered?.path, answered?.pointedPath, pointer, answered?.defaultPath, defaultFolder] {
            if let path, let folder = ExperienceRecords.normalized(path), !dataFolders.contains(folder) {
                dataFolders.append(folder)
            }
        }
        var logFolders = dataFolders.map {
            URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(ExperienceRecords.logFolderName, isDirectory: true)
        }
        if facts.host != nil, let engine = facts.engineLogFolder { logFolders.append(engine) }

        let moved: String
        if let answered, !answered.path.isEmpty {
            moved = answered.isDefault ? "default" : "moved"
        } else if facts.host != nil {
            moved = (pointer ?? "").isEmpty ? "default" : "moved"
        } else {
            moved = "unknown"
        }

        var values = facts.system
        values["settings_version"] = .string(facts.settingsVersion)
        values["settings_build"] = .string(facts.settingsBuild)
        values["settings_identifier"] = .string(facts.settingsIdentifier)
        values["channel"] = .string(facts.channel)
        values["input_source"] = .string(inputSource.rawValue)
        values["data_folder"] = .string(moved)
        if let running { values["input_method_running"] = .bool(running) }
        values["input_method_answered"] = .bool(answered != nil)

        var owners: [DiagnosticsFilters.CrashOwner] = []
        let pathPart = facts.host.map { "/" + $0.url.lastPathComponent + "/Contents/" }
        if let host = facts.host {
            values["input_method_identifier"] = .string(host.bundleIdentifier)
            values["input_method_version"] = .string(hostInfo["CFBundleShortVersionString"] as? String ?? "")
            values["input_method_build"] = .string(hostInfo["CFBundleVersion"] as? String ?? "")
            values["input_method_folder"] = .string(host.url.deletingLastPathComponent().path)
            if let executable = hostInfo["CFBundleExecutable"] as? String, !executable.isEmpty, !executable.contains("/") {
                owners.append(.init(process: executable, identifiers: [host.bundleIdentifier], pathPart: pathPart))
            }
        }
        if !facts.settingsExecutable.isEmpty {
            owners.append(.init(process: facts.settingsExecutable,
                                identifiers: facts.settingsIdentifier.isEmpty ? [] : [facts.settingsIdentifier], pathPart: pathPart))
        }
        if let host = facts.host {
            for (name, suffix) in helpers {
                owners.append(.init(process: name, identifiers: [host.bundleIdentifier + suffix], pathPart: pathPart))
            }
        }

        var replaced: [(String, String)] = []
        for path in [answered?.path, answered?.pointedPath, pointer] {
            // The default folder is named as what it is under the home folder.
            if let path, !path.isEmpty, ExperienceRecords.normalized(path) != defaultFolder.flatMap(ExperienceRecords.normalized) {
                replaced.append((path, "<data folder>"))
            }
        }
        replaced += facts.homes.map { ($0, "~") }
        let names = facts.userNames + facts.homes.map { ($0 as NSString).lastPathComponent } + facts.computerNames

        return DiagnosticsInput(appBundle: facts.host?.url ?? facts.settingsBundle, logFolders: logFolders,
                                crashFolders: facts.crashFolders, crashOwners: owners, info: values,
                                redactor: DiagnosticsRedactor(folders: replaced, names: names), now: now)
    }
}

@MainActor
final class DiagnosticsController: ObservableObject {
    enum State: Equatable {
        case idle
        case collecting
        /// The list is shown; nothing is written yet.
        case ready(DiagnosticsBundle)
        case saved(String)
    }

    @Published private(set) var state: State = .idle
    /// Why the last "Save…" wrote nothing (the list stays, to be saved elsewhere).
    @Published private(set) var failure: LocalText?
    @Published private(set) var saving = false

    private let gather: (@MainActor () async -> DiagnosticsInput)?
    var now: () -> Date = { Date() }
    var timeZone = TimeZone.current
    private var work: Task<DiagnosticsBundle, Error>?
    private var generation = 0

    /// `gather` nil: nothing to collect (the fake backend).
    init(gather: (@MainActor () async -> DiagnosticsInput)? = nil) {
        self.gather = gather
    }

    var isAvailable: Bool { gather != nil }

    /// "Export Diagnostics…": collects what would be saved.
    func prepare() async {
        guard let gather, state != .collecting, !saving else { return }
        generation += 1
        let mine = generation
        state = .collecting
        failure = nil
        let input = await gather()
        guard mine == generation else { return }
        // Hashing the app's files takes a while: not on the main thread.
        let task = Task.detached(priority: .userInitiated) { try DiagnosticsCollector.collect(input) }
        work = task
        let result = await task.result
        guard mine == generation else { return }
        work = nil
        switch result {
        case let .success(bundle): state = .ready(bundle)
        case .failure: state = .idle  // only a cancellation
        }
    }

    func cancel() {
        generation += 1
        work?.cancel()
        work = nil
        state = .idle
        failure = nil
    }

    /// "zhiyi-diagnostics-20261208-1430.zip".
    func proposedName() -> String {
        "zhiyi-diagnostics-" + BackupNaming.stamp(now(), timeZone: timeZone) + ".zip"
    }

    /// Writes the listed files to `url`, replacing a file there (the save dialog asked).
    func save(to url: URL) async {
        guard case let .ready(bundle) = state, !saving else { return }
        saving = true
        failure = nil
        let mine = generation
        let zone = timeZone
        let written = await Task.detached(priority: .userInitiated) { () -> Bool in
            guard let data = ZipWriter.archive(bundle.entries.map { ($0.name, $0.data) }, date: bundle.madeAt, timeZone: zone) else {
                return false
            }
            return (try? data.write(to: url, options: .atomic)) != nil
        }.value
        saving = false
        guard mine == generation else { return }
        if written {
            state = .saved(url.path)
        } else {
            failure = .failure(.fileWrite(path: url.path))
        }
    }
}
