// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Models page does (settings/web_api_models.cc), without a view: the five rows and what
// choosing in them does, the consent asked of the input method before a plugin is chosen, a
// built-in model that is not downloaded yet, and the installed plugins (import, replace or keep
// both, delete, reload, their status). The rules are ModelRules.swift, the requests
// PluginClient.swift; the downloads are PackController's, with VoiceController and
// LearningController for the voice and translation models. The views are App/ModelsPage.swift and
// App/ModelsViews.swift.
//
// Not like Windows: the input method does the plugins' file work and shows the consent question in a
// window of its own (this program cannot answer it); a choice is saved at once, without Apply.

import Combine
import Darwin
import Foundation

/// An entry of a row's menu.
struct RoleItem: Identifiable, Equatable, Sendable {
    var value: String
    var title: LocalText
    var id: String { value }
}

/// A row of "Installed models".
struct InstalledModelRow: Identifiable, Equatable, Sendable {
    var id: String
    var name: LocalText
    var version: String
    var isInvalid: Bool
    var capabilities: [LocalText]
    var usedFor: [LocalText]
    /// What stands where nothing uses it.
    var unused: LocalText
}

struct ModelsQuestion: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// The row's choice is a model that is not downloaded.
        case download(ModelRole, String)
        /// An import found the plugin there already.
        case exists(job: Int, id: String)
        case delete(String)
    }
    var kind: Kind
    var title: LocalText?
    var text: LocalText
    var id: Kind.ID { kind }
}

extension ModelsQuestion.Kind: Hashable { typealias ID = Self }

@MainActor
final class ModelsController: ObservableObject {
    /// The first row of "Installed models".
    nonisolated static let builtinID = "@builtin"

    let model: ConfigModel
    let packs: PackController
    let voice: VoiceController
    let client: PluginClient
    /// false: the input method around this program has no translation program (the voice
    /// controller knows the same of the recognition program). Their models are not offered then.
    private let hasTranslator: Bool
    private let locator: any PhraseFolderLocator
    private let openFolder: @MainActor (URL) -> Bool
    /// Between two looks at a job.
    private let pollInterval: Duration

    @Published private(set) var plugins: [PluginRow] = []
    @Published private(set) var service = PluginService.unknown
    /// Why the list of plugins could not be read.
    @Published private(set) var problem: LocalText?
    @Published private(set) var loaded = false
    @Published private(set) var selected = ModelsController.builtinID
    /// A job is running (a confirmation, an import, a deletion).
    @Published private(set) var busy = false
    /// The input method shows its question.
    @Published private(set) var waiting = false
    /// Bytes copied while a plugin is unpacked; nil: no import.
    @Published private(set) var importing: (done: Int, total: Int)?
    /// What the last operation has to say.
    @Published private(set) var note: LocalText?
    @Published private(set) var noteIsError = false
    @Published private(set) var question: ModelsQuestion?
    /// Something that did not work, to be acknowledged.
    @Published var failure: LocalText?
    @Published private(set) var details: PluginDetails?
    /// The plugins that have a data folder.
    @Published private(set) var dataFolders: [String: String] = [:]
    /// The rows whose chosen model is on its way: they show it, the setting stays until it is here.
    @Published private(set) var pending: [ModelRole: String] = [:]

    private var listing = 0
    /// The last operation started by a control (the tests wait for it).
    private(set) var work: Task<Void, Never>?

    /// After VoiceController, whose `packs.events` this one passes every event on to.
    init(model: ConfigModel, packs: PackController, voice: VoiceController, hasTranslator: Bool,
         requester: any ControlRequester,
         locator: any PhraseFolderLocator, openFolder: @escaping @MainActor (URL) -> Bool = { _ in false },
         pollInterval: Duration = .milliseconds(300)) {
        self.model = model
        self.packs = packs
        self.voice = voice
        self.hasTranslator = hasTranslator
        client = PluginClient(requester: requester)
        self.locator = locator
        self.openFolder = openFolder
        self.pollInterval = pollInterval
        model.shownRole = { [weak self, weak model] role in
            self?.shown(role) ?? ModelRules.value(role, in: model?.document ?? .object([:]))
        }
        model.chooseRole = { [weak self] role, value in self?.choose(role, value) }
        model.modelsBusy = { [weak self] in self?.busy == true }
        let before = packs.events
        packs.events = { [weak self] event in
            before?(event)
            self?.handle(event)
        }
    }

    // MARK: The rows

    func shown(_ role: ModelRole) -> String { pending[role] ?? ModelRules.value(role, in: model.document) }

    private func card(_ subject: PackSubject) -> ModelCard? { packs.card(subject) }
    private func canRun(_ role: ModelRole) -> Bool {
        role == .translate ? hasTranslator : role == .voice ? voice.available : true
    }
    private func isInstalled(_ subject: PackSubject) -> Bool { packs.ready && card(subject)?.installed != nil }

    /// The name of the plugin `id`; two of one name are told apart by their ids.
    func label(_ id: String) -> LocalText {
        guard let row = plugins.first(where: { $0.id == id }) else {
            return loaded ? .key("plugins.missing", args: [id]) : .literal(id)
        }
        let name = row.valid && !row.name.isEmpty ? row.name : row.id
        let twins = plugins.filter { $0.id != id && $0.valid && $0.name == name }
        return .literal(twins.isEmpty ? name : "\(name) (\(id))")
    }

    private func builtinItem(_ value: String, _ titleKey: String, _ subject: PackSubject) -> RoleItem {
        var title = LocalText.key(titleKey)
        if packs.ready, let card = card(subject) {
            let state: LocalText
            if let installed = card.installed {
                if card.hasUpdate, let remote = card.remoteVersion {
                    state = .key("models.row_update", args: [String(installed.version), String(remote)])
                } else {
                    state = .key("models.row_installed", args: [String(installed.version)])
                }
            } else {
                state = .key("models.row_missing")
            }
            title = .joined([title, state], separator: " · ")
        }
        return RoleItem(value: value, title: title)
    }

    /// The menu of a row: the built-in choices, then the plugins that can serve it, then the chosen
    /// one even when it cannot (it stays shown). None where this input method runs no plugins.
    func items(_ role: ModelRole) -> [RoleItem] {
        var out: [RoleItem]
        switch role {
        case .rank, .compose, .next:
            out = [RoleItem(value: RoleValue.builtin, title: .key("models.builtin"))]
        case .translate:
            out = [RoleItem(value: RoleValue.off, title: .key("models.row_off"))]
            let translator = builtinItem(RoleValue.translator, "models.row_translator", .translator)
            if canRun(role) || shown(role) == translator.value { out.append(translator) }
        case .voice:
            out = [RoleItem(value: RoleValue.off, title: .key("models.row_off"))]
            let builtin = [builtinItem(RoleValue.senseVoice, "models.row_sensevoice", .voice(.senseVoice)),
                           builtinItem(RoleValue.qwen, "models.row_qwen", .voice(.qwen))]
            out += builtin.filter { canRun(role) || shown(role) == $0.value }
        }
        if service.available {
            out += plugins.filter { $0.valid && $0.declares.contains(role.rawValue) }
                .map { RoleItem(value: $0.id, title: label($0.id)) }
        }
        let chosen = shown(role)
        if !out.contains(where: { $0.value == chosen }) { out.append(RoleItem(value: chosen, title: label(chosen))) }
        return out
    }

    /// The row's explanation, and what its number does.
    func rowNotes(_ role: ModelRole) -> [LocalText] {
        var out: [LocalText] = [.key(role.hintKey)]
        // Why a built-in model is not offered (the model's own part says it while it is shown).
        if !canRun(role) && !showsModel(role) {
            out.append(.key(role == .voice ? "mac.voice.no_recognizer" : "mac.learning.no_translator"))
        }
        if let key = role.contextKey,
           let note = ModelRules.contextNote(role, number: model.value(key).intValue ?? 0,
                                             hasPlugin: ModelRules.plugin(role, in: model.document) != nil) {
            out.append(note)
        }
        return out
    }

    /// "A row with a plugin does not switch to the built-in model": nil without a plugin.
    var fallbackText: LocalText? {
        let parts = ModelRole.allCases.filter { ModelRules.plugin($0, in: model.document) != nil }
            .map { LocalText.key($0.fallbackKey) }
        guard !parts.isEmpty else { return nil }
        var all: [LocalText] = [.key("models.fallback_head")]
        for (index, part) in parts.enumerated() {
            if index > 0 { all.append(.key("models.fallback_sep")) }
            all.append(part)
        }
        all.append(.key("models.fallback_end"))
        return .joined(all, separator: "")
    }

    var translateProvider: LocalText? {
        ModelRules.plugin(.translate, in: model.document).map { .filled("models.plugin_provides_translate", [label($0)]) }
    }
    /// The plugin, whether it recognizes while the person speaks, and its limit when that is
    /// shorter than the longest recording (web_api_models.cc voice_view).
    var voiceProvider: LocalText? {
        guard let id = ModelRules.plugin(.voice, in: model.document) else { return nil }
        let row = plugins.first { $0.id == id && $0.valid }
        let mode = LocalText.key(row?.voiceStream == true ? "models.voice_mode_stream" : "models.voice_mode_final")
        let line = LocalText.filled("models.plugin_provides_voice", [label(id), mode])
        let longest = model.document.value(at: ["voice", "max_seconds"])?.intValue ?? 60
        guard let limit = row?.voiceMaxSeconds, limit < longest else { return line }
        return .joined([line, .filled("models.voice_plugin_max", [.literal(String(limit))])], separator: " ")
    }

    /// Whether the translation and voice parts are shown under their rows: the row is used, or
    /// something is being done with the model, or there are files to remove.
    func showsModel(_ role: ModelRole) -> Bool {
        if shown(role) != RoleValue.off { return true }
        let cards: [ModelCard?] = role == .translate ? [packs.translator] : VoiceModelKind.allCases.map { packs.voices[$0] }
        return cards.contains { $0.map { $0.activity != .idle || $0.canRemove } ?? false }
            || packs.importing.contains(role == .translate ? .translator : .voice)
    }

    // MARK: Choosing

    /// A row was changed. A built-in model that is here, and "not used", are written at once; one
    /// that is not downloaded is asked about; a plugin is confirmed by the person first.
    func choose(_ role: ModelRole, _ value: String) {
        guard model.loadState == .ready, !busy, question == nil else { return }
        if RoleValue.subject(of: value) != nil && !canRun(role) { return }
        say(nil)
        if pending[role] != nil {
            // Something else was chosen while the model is on its way: its arrival changes nothing.
            dropPending(role)
            model.recordSwitchOff(role)
        }
        guard value != ModelRules.value(role, in: model.document) else { return }
        if let id = RoleValue.plugin(of: value) {
            // Marked busy here, so a second choice does not start before the first has asked.
            busy = true
            work = Task { await self.choosePlugin(role, id) }
        } else if let subject = RoleValue.subject(of: value), !isInstalled(subject) {
            guard packs.ready else {
                failure = packs.problem ?? .key("mac.models.packs_unread")
                return
            }
            let name = items(role).first { $0.value == value }?.title ?? .literal(value)
            question = ModelsQuestion(kind: .download(role, value), text: .filled("models.download_ask", [name]))
        } else {
            write(role, value, installed: RoleValue.subject(of: value) != nil)
        }
    }

    private func write(_ role: ModelRole, _ value: String, installed: Bool) {
        model.writeModelChoice(ModelRules.changes(choosing: value, for: role, in: model.document, installed: installed))
    }

    private func dropPending(_ role: ModelRole) {
        pending[role] = nil
        if role == .voice { voice.pending = nil }
    }

    /// The answer to "download it now?": no keeps the previous choice.
    @discardableResult
    func answerDownload(download: Bool) -> Task<Void, Never>? {
        guard let asked = takeDownload(), download else { return nil }
        return fetch(asked.role, asked.value, file: nil)
    }

    /// The question leaves the screen (a button of its alert must move on before it returns, and
    /// the file panel of an offline package comes after): what it was about.
    func takeDownload() -> (role: ModelRole, value: String)? {
        guard case let .download(role, value)? = question?.kind else { return nil }
        question = nil
        return (role, value)
    }

    /// Brings the model of `value` here, by download or from `file`; the row shows it meanwhile.
    @discardableResult
    func fetch(_ role: ModelRole, _ value: String, file: URL?) -> Task<Void, Never>? {
        guard let subject = RoleValue.subject(of: value) else { return nil }
        pending[role] = value
        if case let .voice(kind) = subject { voice.pending = kind }
        let running: Task<Void, Never>?
        if let file {
            running = packs.importPackage(file, from: role == .voice ? .voice : .translator)
        } else {
            running = packs.press(subject)
        }
        let task = Task { [weak self] in
            await running?.value
            // Still there: it did not arrive (failed, called off, or another model was imported).
            if self?.pending[role] == value { self?.dropPending(role) }
        }
        work = task
        return task
    }

    /// The downloaded model arrived: the row that waited for it uses it (choosing something else in
    /// the row meanwhile took the wait away).
    private func handle(_ event: PackEvent) {
        guard case let .installed(subject) = event else { return }
        for (role, value) in pending where RoleValue.subject(of: value) == subject {
            dropPending(role)
            write(role, value, installed: true)
            if subject == .voice(.senseVoice) { voice.modelArrived() }
        }
    }

    private func choosePlugin(_ role: ModelRole, _ id: String) async {
        defer { busy = false; waiting = false }
        busy = true
        do {
            let job = try await finish(client.start("confirm", ["id": .string(id)]))
            guard succeeded(job, "confirm", id) else {
                await refresh()
                return
            }
            // The second question, for the microphone: when voice input is the plugin's (or becomes).
            if job.result.value(at: ["voice_ack_needed"]) == .bool(true),
               role == .voice || ModelRules.plugin(.voice, in: model.document) == id {
                let voiceJob = try await finish(client.start("confirm_voice", ["id": .string(id)]))
                if !succeeded(voiceJob, "confirm_voice", id) && role == .voice {
                    await refresh()
                    return
                }
            }
            write(role, id, installed: false)
        } catch {
            report(error, "confirm", id)
        }
        await refresh()
    }

    // MARK: Jobs

    /// Watches the job until it is over (or holds a package that waits for an answer).
    private func finish(_ number: Int) async throws -> PluginJob {
        while true {
            let job = try await client.job(number)
            waiting = job.state == "waiting"
            if importing != nil, job.totalBytes > 0 { importing = (job.doneBytes, job.totalBytes) }
            if job.state != "running" && job.state != "waiting" { return job }
            try await Task.sleep(for: pollInterval)
        }
    }

    private func succeeded(_ job: PluginJob, _ operation: String, _ id: String) -> Bool {
        if job.state == "done" { return true }
        report(job.error ?? PluginError(code: "failed"), operation, id)
        return false
    }

    private func report(_ error: Error, _ operation: String, _ id: String) {
        if let refused = error as? PluginError {
            let name = id.isEmpty ? "" : label(id).resolveName
            if let message = ModelRules.message(for: refused, operation: operation, name: name) { failure = message }
        } else if !(error is CancellationError) {
            failure = .failure(ConfigModel.settingsError(error))
        }
    }

    private func say(_ text: LocalText?, error: Bool = false) {
        note = text
        noteIsError = error
    }

    // MARK: The installed plugins

    /// The list and the host's states again (the page appears, the program is activated, after a job).
    func refresh() async {
        listing += 1
        let ticket = listing
        do {
            let service = try await client.status()
            let plugins = try await client.list()
            let data = try? await locator.dataFolder()
            guard ticket == listing else { return }
            self.service = service
            self.plugins = plugins
            problem = nil
            loaded = true
            var folders: [String: String] = [:]
            if let data {
                for plugin in plugins {
                    let url = data.appendingPathComponent("local/plugin-data/" + plugin.id, isDirectory: true)
                    var directory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue {
                        folders[plugin.id] = url.path
                    }
                }
            }
            dataFolders = folders
            if selected != Self.builtinID && !plugins.contains(where: { $0.id == selected }) { selected = Self.builtinID }
            if let details, !plugins.contains(where: { $0.id == details.id }) { self.details = nil }
        } catch {
            guard ticket == listing else { return }
            if let refused = error as? PluginError {
                problem = ModelRules.message(for: refused, operation: "list", name: "")
            } else {
                problem = .failure(ConfigModel.settingsError(error))
            }
        }
    }

    func select(_ id: String) {
        guard id != selected else { return }
        selected = id
        details = nil
    }

    private var selectedPlugin: PluginRow? { plugins.first { $0.id == selected } }

    var installedRows: [InstalledModelRow] {
        let document = model.document
        let running = model.bool("laya.enable")
        let builtinUses = ModelRole.allCases.filter { role in
            let value = ModelRules.value(role, in: document)
            if role.hasBuiltinModels { return RoleValue.subject(of: value) != nil }
            return value == RoleValue.builtin && running
        }
        var out = [InstalledModelRow(id: Self.builtinID, name: .key("models.builtin"), version: "", isInvalid: false,
                                     capabilities: ModelRole.allCases.map { .key($0.titleKey) },
                                     usedFor: builtinUses.map { .key($0.titleKey) },
                                     unused: running ? .literal("—") : .key("models.used_not_running"))]
        for plugin in plugins {
            let capabilities = ModelRole.allCases.filter { plugin.valid && plugin.declares.contains($0.rawValue) }
            let uses = ModelRole.allCases.filter { ModelRules.plugin($0, in: document) == plugin.id }
            out.append(InstalledModelRow(id: plugin.id, name: label(plugin.id), version: SkinRules.oneLine(plugin.version),
                                         isInvalid: !plugin.valid, capabilities: capabilities.map { .key($0.titleKey) },
                                         usedFor: uses.map { .key($0.titleKey) }, unused: .literal("—")))
        }
        return out
    }

    var canImport: Bool { service.available && !busy && question == nil }
    var canDelete: Bool { selectedPlugin != nil && !busy && question == nil }
    var canReload: Bool { !busy && question == nil }
    var canInspect: Bool { selectedPlugin != nil && !busy && question == nil }
    var canOpenData: Bool { dataFolders[selected] != nil }

    /// The "Confirm voice" button: the selected plugin lacks only that confirmation.
    var needsVoiceConfirmation: Bool {
        guard let plugin = selectedPlugin, service.available else { return false }
        if service.plugins.value(at: [plugin.id, "needs_voice_ack"]) == .bool(true) { return true }
        return ModelRules.plugin(.voice, in: model.document) == plugin.id && plugin.recorded && !plugin.voiceRecorded
    }

    // MARK: Status

    /// The lines under the table (status_lines of web_api_models.cc).
    var statusLines: [LocalText] {
        let document = model.document
        var ids: [String] = []
        for role in ModelRole.allCases {
            if let id = ModelRules.plugin(role, in: document), !ids.contains(id) { ids.append(id) }
        }
        if selected != Self.builtinID && !ids.contains(selected) { ids.insert(selected, at: 0) }
        let idle = !model.bool("laya.enable")
        var lines: [LocalText] = []
        if selected == Self.builtinID {
            var parts: [LocalText] = [.key("models.status_builtin")]
            if idle { parts.append(.key("models.builtin_not_running")) }
            lines.append(.joined(parts, separator: " "))
        }
        if loaded { lines += ids.map(statusLine) }
        if lines.isEmpty {
            lines.append(.key(idle ? "models.builtin_not_running" : "plugins.status_builtin"))
        } else {
            let builtinServes = [ModelRole.rank, .compose, .next].contains { ModelRules.plugin($0, in: document) == nil }
            if idle && builtinServes && selected != Self.builtinID { lines.append(.key("models.builtin_not_running")) }
            if ModelRules.plugin(.next, in: document) != nil && !model.bool("laya.next_words") {
                lines.append(.key("plugins.next_words_off"))
            }
        }
        return lines
    }

    func statusLine(_ id: String) -> LocalText {
        let plugin = plugins.first { $0.id == id }
        let entry = service.plugins.value(at: [id])
        let hostState = entry?.value(at: ["state"])?.stringValue ?? ""
        var calls: [LocalText] = []
        if let count = entry?.value(at: ["calls"])?.intValue, count > 0 {
            var milliseconds = entry?.value(at: ["p50_ms"])?.intValue ?? 0
            if case let .double(median)? = entry?.value(at: ["p50_ms"]), median.isFinite, abs(median) < 1e12 {
                milliseconds = Int(median.rounded())
            }
            calls = [.key("plugins.status_calls", args: [String(count), String(milliseconds)])]
        }
        var detail = ""
        let state: [LocalText]
        switch ModelRules.lineState(valid: plugin?.valid == true, granted: plugin?.recorded == true,
                                    chosen: ModelRules.uses(id, in: model.document),
                                    withdrawn: entry?.value(at: ["consent_withdrawn"]) == .bool(true), hostState: hostState,
                                    needsVoiceAck: entry?.value(at: ["needs_voice_ack"]) == .bool(true)) {
        case .invalid:
            state = [.key("plugins.state_invalid")]
            detail = plugin?.error ?? ""
        case .notUsed: state = [.key("models.state_not_used")]
        case .needsConsent: state = [.key("plugins.state_needs_consent")]
        case .needsVoiceAck: state = [.key("plugins.state_needs_voice_ack")] + calls
        case .consentWithdrawn: state = [.key("plugins.state_consent_withdrawn")] + calls
        case let .host(name):
            let known = ["idle", "starting", "running", "stopping", "restarting", "disabled"]
            state = [.key(known.contains(name) ? "plugins.state_" + name : "plugins.state_none")] + calls
            detail = entry?.value(at: ["last_error"])?.stringValue ?? ""
        }
        var line: [LocalText] = [.filled("plugins.status_line", [.literal(id), .joined(state, separator: "")])]
        if plugin == nil { line.append(.joined([.literal(" ("), .key("models.folder_gone"), .literal(")")], separator: "")) }
        let short = String(SkinRules.oneLine(detail).prefix(120))
        if !short.isEmpty { line.append(.literal(" (\(short))")) }
        return .joined(line, separator: "")
    }

    // MARK: Import

    /// The name the picked zip gets in plugins/.incoming: its own (the plugin's id comes from it),
    /// without a leading dot, at most 255 bytes.
    nonisolated static func incomingName(_ picked: String) -> String {
        var name = String(picked.drop { $0 == "." })
        if name.isEmpty { name = "plugin.zip" }
        if name.utf8.count > 255 {
            var stem = (name as NSString).deletingPathExtension
            while stem.utf8.count > 251 { stem.removeLast() }
            name = stem + ".zip"
        }
        return name
    }

    /// "Import…": the zip is copied into the data folder's plugins/.incoming, and the input method
    /// is asked to unpack it (and removes it, whatever becomes of it).
    func importPlugin(_ url: URL) async {
        guard canImport else { return }
        busy = true
        say(nil)
        importing = (0, 0)
        defer { busy = false; waiting = false; importing = nil }
        do {
            let plugins = try await locator.dataFolder().appendingPathComponent("plugins", isDirectory: true)
            let incoming = plugins.appendingPathComponent(".incoming", isDirectory: true)
            let name = Self.incomingName(url.lastPathComponent)
            let target = incoming.path + "/" + name
            try await Task.detached {
                try Self.prepare(incoming)
                unlink(target)  // what an import that never reached the input method left
                try StagingArea.copyData(from: url.path, to: target)
            }.value
            let number: Int
            do {
                number = try await client.start("import", ["file": .string(name)])
            } catch {
                unlink(target)
                throw error
            }
            let job = try await finish(number)
            if job.state == "exists" {
                askExists(number, job.result)
            } else if succeeded(job, "import", "") {
                await imported(job.result.value(at: ["id"])?.stringValue ?? "")
            }
        } catch {
            report(error, "import", "")
        }
        await refresh()
    }

    private nonisolated static func prepare(_ incoming: URL) throws {
        try FileManager.default.createDirectory(at: incoming.deletingLastPathComponent(), withIntermediateDirectories: true)
        if mkdir(incoming.path, 0o700) != 0 && errno != EEXIST { throw SettingsError.errno(errno, path: incoming.path) }
        var info = stat()
        if lstat(incoming.path, &info) != 0 { throw SettingsError.errno(errno, path: incoming.path) }
        if info.st_mode & S_IFMT != S_IFDIR { throw SettingsError.errno(ENOTDIR, path: incoming.path) }
    }

    private func imported(_ id: String) async {
        await refresh()
        select(id)
        say(.filled("models.imported_note", [label(id)]))
    }

    private func askExists(_ job: Int, _ result: JSONValue) {
        let id = result.value(at: ["id"])?.stringValue ?? ""
        func version(_ key: String) -> LocalText {
            let text = result.value(at: [key])?.stringValue ?? ""
            return text.isEmpty ? .key("models.version_none") : .literal(text)
        }
        let other = result.value(at: ["keep_both_id"])?.stringValue ?? ""
        question = ModelsQuestion(kind: .exists(job: job, id: id), title: .filled("models.exists_title", [label(id)]),
                                  text: .joined([.filled("models.exists_text", [version("installed_version"), version("version")]),
                                                 .key("models.exists_replace"), .key("models.exists_save_as", args: [other])],
                                                separator: "\n\n"))
    }

    /// "replace", "keep_both", or nil for neither.
    @discardableResult
    func answerExists(_ mode: String?) -> Task<Void, Never>? {
        guard case let .exists(job, id)? = question?.kind, !busy else { return nil }
        question = nil
        busy = true
        let task = Task { await self.commit(job, id, mode) }
        work = task
        return task
    }

    private func commit(_ job: Int, _ id: String, _ mode: String?) async {
        defer { busy = false; waiting = false; importing = nil }
        do {
            guard let mode else {
                try await client.ask("import_cancel", ["job": .int(job)])
                return
            }
            // The input method takes the plugin out of the settings and puts it back: nothing of
            // this window's may be on its way then.
            await model.flush()
            let wasUsed = ModelRules.uses(id, in: model.document)
            let name = label(id).resolveName
            importing = (0, 0)
            try await client.ask("import_commit", ["job": .int(job), "mode": .string(mode)])
            let done = try await finish(job)
            importing = nil
            if done.state != "done" {
                report(done.error ?? PluginError(code: "failed"), "import", id)
                if !name.isEmpty, done.error?.code == "replace_failed" {
                    failure = .key("models.replace_failed", args: [name, done.error?.detail ?? ""])
                }
            } else if mode == "replace" {
                await model.reload()
                await replaced(id, done.result, wasUsed: wasUsed)
            } else {
                await imported(done.result.value(at: ["id"])?.stringValue ?? "")
            }
        } catch {
            report(error, "import", id)
        }
        await refresh()
    }

    /// The new files are in place: what used the plugin is asked about them again, and goes back to
    /// the built-in model without that yes.
    private func replaced(_ id: String, _ result: JSONValue, wasUsed: Bool) async {
        await refresh()
        select(id)
        let name = label(id)
        let left = result.value(at: ["left_at"])?.stringValue ?? ""
        say(left.isEmpty ? .filled("models.replaced_note", [name])
                         : .filled("models.replaced_old_left", [name, .literal(left)]), error: !left.isEmpty)
        guard wasUsed, service.available else { return }
        do {
            let job = try await finish(client.start("confirm", ["id": .string(id)]))
            var confirmed = succeeded(job, "confirm", id)
            if confirmed && job.result.value(at: ["voice_ack_needed"]) == .bool(true)
                && ModelRules.plugin(.voice, in: model.document) == id {
                let voiceJob = try await finish(client.start("confirm_voice", ["id": .string(id)]))
                if !succeeded(voiceJob, "confirm_voice", id) {
                    write(.voice, RoleValue.off, installed: false)
                    say(.filled("models.replaced_declined", [name]), error: true)
                }
            }
            confirmed = confirmed || job.error?.code != "declined"
            if !confirmed {
                for role in ModelRole.allCases where ModelRules.plugin(role, in: model.document) == id {
                    write(role, role.hasBuiltinModels ? RoleValue.off : RoleValue.builtin, installed: false)
                }
                say(.filled("models.replaced_declined", [name]), error: true)
            }
        } catch {
            report(error, "confirm", id)
        }
    }

    // MARK: Delete, reload, confirm voice, look

    func askDelete() {
        guard canDelete, let plugin = selectedPlugin else { return }
        var parts: [LocalText] = [.filled("models.delete_confirm", [label(plugin.id)])]
        if let folder = dataFolders[plugin.id] { parts.append(.key("models.delete_confirm_data", args: [folder])) }
        question = ModelsQuestion(kind: .delete(plugin.id), text: .joined(parts, separator: "\n\n"))
    }

    @discardableResult
    func answerDelete(_ yes: Bool) -> Task<Void, Never>? {
        guard case let .delete(id)? = question?.kind else { return nil }
        question = nil
        guard yes, !busy else { return nil }
        busy = true
        let task = Task { await self.delete(id) }
        work = task
        return task
    }

    private func delete(_ id: String) async {
        defer { busy = false }
        say(nil)
        let name = label(id)
        do {
            await model.flush()
            let job = try await finish(client.start("delete", ["id": .string(id)]))
            if succeeded(job, "delete", id) {
                let data = job.result.value(at: ["data_left_at"])?.stringValue ?? ""
                if data.isEmpty {
                    say(.filled("models.deleted_note", [name]))
                } else {
                    say(.key("models.data_folder_kept", args: [data]), error: true)
                }
                selected = Self.builtinID
                details = nil
            }
        } catch {
            report(error, "delete", id)
        }
        await model.reload()
        await refresh()
    }

    /// "Reload": every chosen plugin whose files changed is asked about again, then the input method
    /// reads them all and starts them again.
    func reloadPlugins() async {
        guard canReload else { return }
        busy = true
        defer { busy = false; waiting = false }
        say(nil)
        do {
            var ids: [String] = []
            for role in ModelRole.allCases {
                if let id = ModelRules.plugin(role, in: model.document), !ids.contains(id) { ids.append(id) }
            }
            for id in ids where service.available && plugins.contains(where: { $0.id == id && $0.valid }) {
                let job = try await finish(client.start("confirm", ["id": .string(id)]))
                guard succeeded(job, "confirm", id) else { continue }
                if job.result.value(at: ["voice_ack_needed"]) == .bool(true) && ModelRules.plugin(.voice, in: model.document) == id {
                    _ = succeeded(try await finish(client.start("confirm_voice", ["id": .string(id)])), "confirm_voice", id)
                }
            }
            try await client.ask("reload")
        } catch {
            report(error, "reload", "")
        }
        await refresh()
    }

    func confirmVoice() async {
        guard needsVoiceConfirmation, !busy, let plugin = selectedPlugin else { return }
        busy = true
        defer { busy = false; waiting = false }
        say(nil)
        do {
            _ = succeeded(try await finish(client.start("confirm_voice", ["id": .string(plugin.id)])), "confirm_voice", plugin.id)
        } catch {
            report(error, "confirm_voice", plugin.id)
        }
        await refresh()
    }

    /// "Details": what the plugin would run, its files and its code signature, read by the input
    /// method now (it reads every file of the plugin).
    func showDetails() async {
        guard canInspect, let plugin = selectedPlugin else { return }
        busy = true
        defer { busy = false }
        do {
            let job = try await finish(client.start("inspect", ["id": .string(plugin.id)]))
            if succeeded(job, "inspect", plugin.id) { details = PluginDetails(job.result) }
        } catch {
            report(error, "inspect", plugin.id)
        }
    }

    func hideDetails() { details = nil }

    func openPluginsFolder() async {
        do {
            let folder = try await locator.dataFolder().appendingPathComponent("plugins", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !openFolder(folder) { failure = .key("mac.error.cannot_open", args: [folder.path]) }
        } catch {
            failure = .failure(ConfigModel.settingsError(error))
        }
    }

    func openDataFolder() {
        guard let path = dataFolders[selected] else { return }
        if !openFolder(URL(fileURLWithPath: path, isDirectory: true)) { failure = .key("mac.error.cannot_open", args: [path]) }
    }
}

extension LocalText {
    /// A plugin's name inside another text: the name itself, or its id when it is gone.
    var resolveName: String {
        switch self {
        case let .literal(text): return text
        case let .key(_, args, _): return args.first ?? ""
        default: return ""
        }
    }
}
