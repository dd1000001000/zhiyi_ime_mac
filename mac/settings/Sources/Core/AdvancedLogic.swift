// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 on the Playground page (settings/web_api_uni.cc): the model's files, where it runs, and its
// functions. A function works with the downloaded model or, since Windows 1.9.4, with a plugin the user
// chose for it (ModelRole.advanced, ModelsController); turning one on downloads what it needs unless a
// plugin serves it. The main switch downloads and tests nothing.
//
// Since Windows 1.9.5 there are two models, 0.5B and 1.7B (playground.uni.model, for all functions). Each
// is downloaded, updated and removed by itself; the page shows the chosen one, and what it does is done to
// that one. The switches stay when another is chosen, and a function that is on without its LoRA stays on
// too: its row says so, and the next download brings the LoRA. Removing the last model switches off what
// needs it, and so does a device the model does not run on; choosing the other model takes that back.
// The files are UniStore's; ending the server and the speed test are the input method's (UniService).
// The views: App/AdvancedViews.swift.

import Foundation

/// A function of the model, each with its switch.
enum AdvancedFunction: String, CaseIterable, Sendable {
    case mixed, correct, memory
    /// 自动记忆, a choice of three under 记忆: on when the model may add.
    case modelAccess
    case choice, predict

    /// The LoRA it needs; nil: none.
    var lora: String? {
        switch self {
        case .mixed: return "compose"
        case .correct: return "correct"
        case .memory: return nil
        case .modelAccess: return "memory"
        case .choice: return "choice"
        case .predict: return "predict"
        }
    }

    /// Where a plugin is chosen for it (plugins.<role>); nil: nowhere.
    var role: ModelRole? {
        switch self {
        case .mixed: return .convert
        case .correct: return .correct
        case .memory: return nil
        case .modelAccess: return .remember
        case .choice: return .advancedRank
        case .predict: return .advancedNext
        }
    }

    /// Its switch in the file; 混输's is "mixed" in languages.cycle.
    var key: ConfigKey? {
        switch self {
        case .mixed: return nil
        case .correct: return AdvancedKeys.correct
        case .memory: return AdvancedKeys.memory
        case .modelAccess: return AdvancedKeys.modelAccess
        case .choice: return AdvancedKeys.choice
        case .predict: return AdvancedKeys.predict
        }
    }

    var titleKey: String { "playground.uni." + (self == .modelAccess ? "memory_auto" : rawValue) }
    var descriptionKey: String { titleKey + "_desc" }
    var searchAnchor: String { self == .modelAccess ? "uni-memory-auto" : "uni-" + rawValue }

    /// The switch that must be on first, and its title.
    var needs: (key: ConfigKey, titleKey: String)? {
        switch self {
        case .modelAccess: return (AdvancedKeys.memory, "playground.uni.memory")
        case .choice: return (ConfigKey("laya.rank"), "general.laya_rank")
        case .predict: return (ConfigKey("laya.next_words"), "general.next_words")
        case .mixed, .correct, .memory: return nil
        }
    }

    /// The page advises against the function when the speed line is slower than this.
    var slowKey: ConfigKey? {
        self == .correct ? AdvancedKeys.correctSlow : self == .choice ? AdvancedKeys.choiceSlow : nil
    }
}

/// The sub-pages of the Playground page.
enum AdvancedPlace: String, CaseIterable, Sendable {
    case model, mixed, memory

    var parent: AdvancedPlace? { self == .model ? nil : .model }
    var titleKey: String { self == .model ? "playground.uni.title" : "playground.uni." + rawValue }

    /// The sub-page a search result is on; nil: the page itself.
    static func of(anchor: String) -> AdvancedPlace? {
        guard anchor.hasPrefix("uni-") else { return nil }
        if anchor.hasPrefix("uni-mixed-") { return .mixed }
        if anchor.hasPrefix("uni-memory-") { return .memory }
        return .model
    }
}

@MainActor
final class AdvancedController: ObservableObject {
    enum Busy: Equatable, Sendable {
        case none, checking, testing, removing
        case downloading(done: UInt64, total: UInt64)

        var isDownloading: Bool { if case .downloading = self { return true } else { return false } }
    }

    struct Hint: Equatable, Sendable {
        var text: LocalText
        var warns = false
    }

    /// One model's files.
    private struct Files {
        var installed: InstalledUni?
        /// Files are left although the model is not installed.
        var hasLeftovers = false
        /// What the last check found.
        var checked: UniManifest?
        var remoteVersion: UInt32?
    }

    /// 混输's: what the button brings with the base, and what the speed is measured with.
    static let withTheBase = "compose"

    /// The sub-page that is open; nil: the page's list.
    @Published var place: AdvancedPlace?
    @Published private var files: [UniModelKind: Files] = [:]
    /// The data folder was read: before that nothing is said about the files.
    @Published private(set) var ready = false
    @Published private(set) var busy = Busy.none
    /// Why the last check, download or removal did not work.
    @Published private(set) var note: LocalText?
    /// The last test's result.
    @Published private(set) var hint: Hint?
    /// The last test's time on the device in use; 0: none.
    @Published private(set) var speedMs = 0
    @Published private(set) var question: PackQuestion?
    @Published var notice: PackNotice?
    /// A package the user chose is being opened.
    @Published private(set) var opening = false

    /// The input method around the program has llama-server; without it nothing can run.
    let available: Bool
    private let model: ConfigModel
    private let packs: PackController
    private let input: InputController
    private let service: UniService
    private let appVersion: String
    private let trust: PackTrust
    private weak var models: ModelsController?
    let processors: Int

    /// The running download, import, check, test or removal (the tests wait for it).
    private(set) var job: Task<Void, Never>?
    private var importing = false
    private var token = 0
    /// Whose switch started the download: switched off again, it is cancelled. nil: the button did.
    private(set) var forFunction: AdvancedFunction?
    /// The page's Cancel was pressed.
    private var stopped = false
    /// Functions that are off since the model did not run, with 自动记忆's choice: on again with the other model.
    private var failedFunctions: [(function: AdvancedFunction, access: String)] = []
    private var pendingPackage: (package: OfflinePackage, questionID: UUID)?

    init(model: ConfigModel, packs: PackController, input: InputController, service: UniService, available: Bool = true,
         appVersion: String = "", trust: PackTrust = .product, processors: Int = ProcessInfo.processInfo.processorCount) {
        self.model = model
        self.packs = packs
        self.input = input
        self.service = service
        self.available = available
        self.appVersion = appVersion
        self.trust = trust
        self.processors = processors
    }

    /// Which model serves a function is chosen through `models`; what follows from it is done here.
    func follow(_ models: ModelsController) {
        self.models = models
        input.isGone = { [weak models] in models?.isGone($0) ?? false }
        models.ownModelChosen = { [weak self] role in self?.ownModelChosen(role) }
        models.ownModelGone = { [weak self] in await self?.ownModelGone($0) }
    }

    // MARK: Values

    private func on(_ key: ConfigKey) -> Bool { model.value(key).boolValue ?? false }

    /// The main switch, whatever is there: the functions say what they lack.
    var switchedOn: Bool { on(AdvancedKeys.enable) }

    /// The chosen model, which the page shows.
    var kind: UniModelKind { UniModelKind.named(model.value(AdvancedKeys.model).stringValue) }
    var installed: InstalledUni? { files[kind]?.installed }
    var hasLeftovers: Bool { files[kind]?.hasLeftovers ?? false }
    var remoteVersion: UInt32? { files[kind]?.remoteVersion }

    /// A plugin is chosen for the function.
    func isOwn(_ function: AdvancedFunction) -> Bool {
        function.role.map { ModelRules.plugin($0, in: model.document) != nil } ?? false
    }

    /// That plugin serves it. While it is not on this Mac, the downloaded model does.
    private func ownServes(_ function: AdvancedFunction) -> Bool {
        guard let id = function.role.flatMap({ ModelRules.plugin($0, in: model.document) }) else { return false }
        return models?.isGone(id) != true
    }

    /// The switch in the file, whether or not its files are there.
    private func stored(_ function: AdvancedFunction) -> Bool {
        switch function {
        case .mixed: return InputRules.mixedTicked(input.state.methods)
        case .modelAccess: return model.value(AdvancedKeys.modelAccess).stringValue != "read"
        default: return function.key.map(on) ?? false
        }
    }

    private func hasLora(_ function: AdvancedFunction, in kind: UniModelKind) -> Bool {
        function.lora.map { files[kind]?.installed?.has($0) == true } ?? true
    }
    /// In the chosen model.
    func hasLora(_ function: AdvancedFunction) -> Bool { hasLora(function, in: kind) }
    private func hasLoraInAny(_ function: AdvancedFunction) -> Bool {
        UniModelKind.allCases.contains { hasLora(function, in: $0) }
    }

    private func isDownloading(_ function: AdvancedFunction) -> Bool { busy.isDownloading && forFunction == function }

    /// What the function works with is there, or on its way.
    private func supplied(_ function: AdvancedFunction) -> Bool {
        isOwn(function) || hasLoraInAny(function) || isDownloading(function)
    }

    /// Also without its files: the row says what is missing.
    func isOn(_ function: AdvancedFunction) -> Bool { switchedOn && stored(function) }

    /// What 自动记忆 may do, as the page shows it.
    var modelAccess: String { isOn(.modelAccess) ? model.value(AdvancedKeys.modelAccess).stringValue ?? "read" : "read" }

    /// The first of the list until one is chosen.
    var device: String {
        let chosen = model.value(AdvancedKeys.device).stringValue ?? ""
        return ConfigSchema.uniDevices.contains(chosen) ? chosen : ConfigSchema.uniDevices[0]
    }

    /// As config.cc takes it: at most half the processors.
    var threads: Int { min(max(model.value(AdvancedKeys.threads).intValue ?? 4, 1), threadLimit) }
    var threadLimit: Int { min(max(processors / 2, 1), 64) }

    static let idleChoices = [60, 300, 900, 1800, 3600]
    /// What the menu offers: with the number of the file when it is another.
    var idleMenu: [Int] { Set(Self.idleChoices + [idleSeconds]).sorted() }
    static func idleText(_ seconds: Int) -> LocalText {
        seconds % 60 == 0 ? .key("mac.uni.idle_minutes", args: [String(seconds / 60)])
            : .key("mac.uni.idle_seconds", args: [String(seconds)])
    }
    var idleSeconds: Int { min(max(model.value(AdvancedKeys.idleSeconds).intValue ?? 300, 10), 86400) }

    // MARK: What can be used

    private var loaded: Bool { ready && model.loadState == .ready }

    var canSwitch: Bool { loaded }

    func canSwitch(_ function: AdvancedFunction) -> Bool {
        guard loaded, switchedOn, blocking(function) == nil else { return false }
        if ownServes(function) || function.lora == nil || isOn(function) { return true }
        return available && (supplied(function) || (busy == .none && !opening))
    }

    /// Whether another model can be chosen for the function now.
    func canChooseModel(_ function: AdvancedFunction) -> Bool {
        loaded && switchedOn && !isDownloading(function) && models.map { !$0.busy && $0.question == nil } ?? false
    }

    var canChooseKind: Bool { loaded && busy == .none && !opening }
    var canChooseDevice: Bool { loaded && busy == .none && installed != nil && available }
    var canImport: Bool { loaded && busy == .none && !opening && available }
    var showsRemove: Bool { (installed != nil || hasLeftovers) && (busy == .none || busy == .testing) }
    var canRemove: Bool { busy == .none && !opening }

    var canPress: Bool {
        switch busy {
        case .downloading: return true
        case .none: return loaded && available && !opening
        case .checking, .testing, .removing: return false
        }
    }

    /// The title of the switch that must be on first.
    private func blocking(_ function: AdvancedFunction) -> String? {
        function.needs.flatMap { on($0.key) ? nil : $0.titleKey }
    }

    // MARK: What the page says

    var hasUpdate: Bool { installed.map { (remoteVersion ?? 0) > $0.version } ?? false }

    var button: PackButton {
        switch busy {
        case .downloading: return .cancel
        case .checking: return .checking
        case .none, .testing, .removing:
            if installed == nil { return .download }
            if hasUpdate { return .update(version: String(remoteVersion ?? 0)) }
            return switchedOn && !missingLoras(kind).isEmpty ? .download : .check
        }
    }

    /// For the progress bar.
    var activity: PackActivity {
        guard case let .downloading(done, total) = busy else { return .idle }
        return importing ? .importing(done: done, total: total) : .downloading(done: done, total: total)
    }

    private func progressText(_ done: UInt64, _ total: UInt64) -> LocalText {
        .key(importing ? "learning.importing" : "learning.downloading", args: [String(done >> 20), String(total >> 20)])
    }

    static func absent(_ megabytes: Int) -> LocalText { .key("learning.status_absent_size", args: [String(megabytes)]) }

    /// The state of the files.
    var status: LocalText {
        var parts: [LocalText]
        switch busy {
        case .checking: return .key("learning.checking")
        case .removing: return .key("playground.uni.removing")
        case let .downloading(done, total): return progressText(done, total)
        case .none, .testing:
            if let installed {
                parts = [.key("playground.uni.installed", args: [String(installed.megabytes)])]
                if hasUpdate {
                    parts.append(.key("learning.has_update", args: [String(remoteVersion ?? 0)]))
                } else if remoteVersion != nil {
                    parts.append(.key("learning.latest"))
                }
            } else {
                parts = [Self.absent(downloadMB(nil))]
                if hasLeftovers && note == nil { parts.append(.key("mac.packs.partial")) }
            }
        }
        if busy == .none, let note { parts.append(note) }
        return .joined(parts, separator: " · ")
    }

    /// The line under the title: what is typed stays on this Mac, unless a plugin serves a function.
    var descriptionKey: String {
        AdvancedFunction.allCases.contains(where: ownServes) ? "playground.uni.desc_own" : "playground.uni.desc"
    }

    /// Under the device: the test, or its result.
    var deviceHint: Hint? { busy == .testing ? Hint(text: .key("playground.uni.testing")) : hint }

    /// After a function's description: why it cannot be switched on, how large its files are, or what is
    /// wrong with its plugin.
    func hint(_ function: AdvancedFunction) -> Hint? {
        if let other = blocking(function) {
            return Hint(text: .filled("playground.uni.needs_switch", [.key(other)]))
        }
        if isDownloading(function), case let .downloading(done, total) = busy { return Hint(text: progressText(done, total)) }
        let problem = isOwn(function) ? function.role.flatMap { models?.ownProblem($0) } : nil
        if ownServes(function) {  // neither a download nor this computer's speed
            return problem.map { Hint(text: $0, warns: true) }
        }
        if ready && !hasLora(function) {
            let size = Self.absent(downloadMB(function))
            // On, and it does nothing.
            return Hint(text: problem.map { .joined([$0, size], separator: " · ") } ?? size,
                        warns: problem != nil || isOn(function))
        }
        if let problem { return Hint(text: problem, warns: true) }
        if let slow = function.slowKey.flatMap({ model.value($0).intValue }), slow > 0, speedMs > slow {
            return Hint(text: .key("playground.uni.slow"), warns: true)
        }
        return nil
    }

    /// The LoRAs `kind` lacks of the functions that are on.
    private func missingLoras(_ kind: UniModelKind) -> [String] {
        AdvancedFunction.allCases.filter { stored($0) && !ownServes($0) && !hasLora($0, in: kind) }.compactMap(\.lora)
    }

    /// What a download brings: the LoRA of `function` (nil: the speed line's) and the missing ones.
    private func lorasToGet(_ kind: UniModelKind, _ function: AdvancedFunction?) -> [String] {
        let first = function?.lora ?? Self.withTheBase
        return [first] + missingLoras(kind).filter { $0 != first }
    }

    /// About how much a download of the chosen model brings now, for `function` or by the button.
    private func downloadMB(_ function: AdvancedFunction?) -> Int {
        let loras = lorasToGet(kind, function).count
        return installed == nil ? kind.firstDownloadMB + (loras - 1) * kind.loraMB : loras * kind.loraMB
    }

    static func text(for error: Error, importing: Bool) -> LocalText {
        switch error {
        case PackError.disk: return .key("playground.uni.failed_disk")
        case let PackError.needsApp(version): return .key("playground.uni.needs_app", args: [version])
        default: return PackController.text(for: error, subject: .translator, importing: importing)
        }
    }

    // MARK: Reading

    private func read() async {
        do {
            let data = try await packs.folder()
            let found = await packOffMainUnthrown {
                UniModelKind.allCases.map { kind in
                    let store = UniStore(dataFolder: data, kind: kind)
                    return (kind, store.installed(), store.hasLeftovers)
                }
            }
            for (kind, installed, hasLeftovers) in found {
                files[kind, default: Files()].installed = installed
                files[kind, default: Files()].hasLeftovers = hasLeftovers
            }
            ready = true
        } catch {
            for kind in UniModelKind.allCases {
                files[kind]?.installed = nil
                files[kind]?.hasLeftovers = false
            }
            ready = false
            note = Self.text(for: error, importing: false)
        }
        input.hasMixedModel = hasLora(.mixed)
    }

    /// When the window opens, the page is entered and the app comes to the front: another program may
    /// have changed the files.
    func refresh() async {
        if !ready { note = nil }
        await Task { await self.read() }.value
        // The input method takes the name in the file as it is: one from another computer would not start.
        if model.loadState == .ready, switchedOn, !ConfigSchema.uniDevices.contains(model.value(AdvancedKeys.device).stringValue ?? "") {
            model.set(AdvancedKeys.device, .string(device))
        }
    }

    /// A backup was imported, maybe from a computer with more of the models than this one, and with a device
    /// this Mac does not have: `refresh` replaces that one. The functions stay as they are in the backup.
    func imported() async {
        failedFunctions = []
        await refresh()
    }

    // MARK: The switches

    private func store(_ function: AdvancedFunction, _ isOn: Bool) {
        switch function {
        case .mixed:
            let before = input.state
            var state = before
            InputRules.tickMixed(&state, isOn)
            model.writeInput(state, before: before)
        case .modelAccess:
            model.set(AdvancedKeys.modelAccess, .string(isOn ? "add" : "read"))
        default:
            if let key = function.key { model.set(key, .bool(isOn)) }
        }
    }

    /// 改错's key gives way to one that has the same meanwhile.
    private func giveWay() { model.setSwitchKeys(SwitchKeys(document: model.document).givingWay()) }

    /// The main switch: the model is downloaded and tested by its functions and its button.
    func turn(_ isOn: Bool) {
        guard canSwitch, isOn != switchedOn else { return }
        if isOn { model.set(AdvancedKeys.device, .string(device)) }
        model.set(AdvancedKeys.enable, .bool(isOn))
        if isOn { giveWay() } else if forFunction != nil { job?.cancel() }
    }

    func turn(_ function: AdvancedFunction, _ isOn: Bool) {
        if function == .modelAccess { return setModelAccess(isOn ? "add" : "read") }
        guard canSwitch(function) else { return }
        store(function, isOn)
        turned(function)
    }

    func setModelAccess(_ access: String) {
        guard canSwitch(.modelAccess), ConfigSchema.uniModelAccess.contains(access) else { return }
        model.set(AdvancedKeys.modelAccess, .string(access))
        turned(.modelAccess)
    }

    private func turned(_ function: AdvancedFunction) {
        failedFunctions.removeAll { $0.function == function }  // the user's word counts now
        if isDownloading(function) { stopped = false }
        if !stored(function) {
            if isDownloading(function) { job?.cancel() }
        } else if ownServes(function) {
            // nothing to download
        } else if !hasLora(function) && busy == .none {
            forFunction = function
            startJob()
        } else if function.lora != nil && hint == Self.deviceFailed {
            startTest()  // the user tries again
        }
        giveWay()
    }

    /// Chooses the model of a function ("" the downloaded one), after the consent for a plugin.
    func chooseModel(_ function: AdvancedFunction, _ value: String) {
        guard let role = function.role, canChooseModel(function) else { return }
        models?.choose(role, value)
    }

    /// The function of `role` has got another model. With a plugin it is switched on at once, unless
    /// another switch must be on first; back on the downloaded one, it stays on only with its files.
    private func ownModelChosen(_ role: ModelRole) {
        guard let function = AdvancedFunction.allCases.first(where: { $0.role == role }) else { return }
        if !isOwn(function) {
            if ready && !supplied(function) && stored(function) { store(function, false) }
        } else if blocking(function) == nil && !stored(function) {
            store(function, true)
            giveWay()
        }
    }

    /// The plugin that served `roles` is gone: they go on only with files.
    private func ownModelGone(_ roles: [ModelRole]) async {
        if !ready { await read() }
        guard ready, model.loadState == .ready else { return }
        switchOffEverywhere(withoutLora.filter { $0.role.map(roles.contains) ?? false })
    }

    /// Chooses the 0.5B or the 1.7B for all functions; it is tried when it is there.
    func choose(_ chosen: UniModelKind) {
        guard canChooseKind, chosen != kind, model.set(AdvancedKeys.model, .string(chosen.rawValue)) else { return }
        note = nil
        hint = nil
        speedMs = 0
        input.hasMixedModel = hasLora(.mixed)
        let again = failedFunctions
        failedFunctions = []
        for (function, access) in again where !stored(function) {
            if function == .modelAccess { model.set(AdvancedKeys.modelAccess, .string(access)) } else { store(function, true) }
        }
        if !again.isEmpty { giveWay() }
        startTest()
    }

    func setDevice(_ device: String) {
        guard canChooseDevice, ConfigSchema.uniDevices.contains(device),
              model.set(AdvancedKeys.device, .string(device)) else { return }
        hint = nil
        speedMs = 0
        startTest()  // it must run there
    }

    func setThreads(_ count: Int) {
        guard canChooseDevice, (1...threadLimit).contains(count), model.set(AdvancedKeys.threads, .int(count)) else { return }
        startTest()
    }

    func setIdleSeconds(_ seconds: Int) { model.set(AdvancedKeys.idleSeconds, .int(seconds)) }

    /// The functions neither model has the LoRA of.
    private var withoutLora: [AdvancedFunction] { AdvancedFunction.allCases.filter { !hasLoraInAny($0) && !isDownloading($0) } }

    /// The page switches functions off by itself, but for those a plugin serves. Nothing is written that
    /// is off already.
    private func switchOffEverywhere(_ functions: [AdvancedFunction]) {
        for function in functions where stored(function) && !isOwn(function) { store(function, false) }
    }

    // MARK: Check, download, import

    /// Download, update, check or cancel.
    func press() {
        guard canPress else { return }
        switch button {
        case .cancel: cancel()
        case .download, .update: startJob()
        case .check: check()
        case .checking: break
        }
    }

    /// The page's Cancel: the function that asked for the download is off again, unless the other model has it.
    func cancel() {
        guard busy.isDownloading else { return }
        stopped = true
        if let forFunction, !hasLoraInAny(forFunction) { switchOffEverywhere([forFunction]) }
        job?.cancel()
    }

    private func check() {
        setBusy(.checking)
        note = nil
        let kind = self.kind
        files[kind]?.checked = nil
        let downloader = packs.downloader
        job = Task { [weak self] in
            let result: Result<UniManifest, Error>
            do { result = .success(try await packOffMain { try await downloader.checkUni(kind) }) } catch { result = .failure(error) }
            guard let self else { return }
            self.setBusy(.none)
            switch result {
            case let .success(manifest):
                self.files[kind, default: Files()].checked = manifest
                self.files[kind, default: Files()].remoteVersion = manifest.version
            case let .failure(error):
                self.note = .key((error as? PackError) == .invalid ? "learning.failed_invalid" : "learning.failed_network")
            }
        }
    }

    private func setBusy(_ now: Busy) {
        busy = now
        packs.otherBusy = now.isDownloading || now == .removing
    }

    /// Of the chosen model, or what `package` has.
    private func startJob(from package: OfflinePackage? = nil) {
        var kind = self.kind
        if case let .uni(packed)? = package?.kind { kind = packed }
        importing = package != nil
        stopped = false
        note = nil
        token += 1
        let mine = token
        setBusy(.downloading(done: 0, total: 0))
        let wanted = lorasToGet(kind, forFunction)
        // Update installs what the check found, whichever source answers first later.
        let here = files[kind] ?? Files()
        let oldest = here.installed?.version ?? 0  // one more function never brings an older one: a source may be behind
        let known = package?.uni ?? here.checked.flatMap { here.installed != nil && $0.version > oldest ? $0 : nil }
        let downloader = packs.downloader
        let appVersion = self.appVersion
        let service = self.service
        let report: PackProgressHandler = { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.token == mine, self.busy.isDownloading else { return }
                self.busy = .downloading(done: done, total: total)
            }
        }
        job = Task { [weak self, kind] in
            var failure: Error?
            do {
                guard let self else { return }
                let data = try await self.packs.folder()
                let unchanged = self.packs.sameFolder(data)
                try await packOffMain {
                    var plan = known
                    if plan == nil { plan = try await downloader.checkUni(kind, atLeast: oldest) }
                    guard let plan else { throw PackError.invalid }
                    if let refusal = plan.refusal(appVersion: appVersion) { throw refusal }
                    // An offline package brings every function it holds.
                    let packed = plan.loras.map(\.id)
                    let loras = package == nil ? wanted.filter { $0 == wanted.first || packed.contains($0) } : packed
                    try await UniStore(dataFolder: data, kind: kind).install(plan, loras: loras, progress: report, fetch: { file, destination, progress in
                        if let package {
                            try package.extract(file, to: destination, progress: progress, freeBytes: downloader.freeBytes)
                        } else {
                            try await downloader.download("advanced/" + file.file, file, to: destination,
                                                          mirror: "\(kind.mirrorFolder)/v\(plan.version)/" + file.file,
                                                          checkedFrom: plan.checkedFrom, progress: progress)
                        }
                    }, beforeCommit: unchanged, endServers: service.endServers)
                }
            } catch {
                failure = error
            }
            let cancelled = Task.isCancelled
            await self?.finished(mine, kind, failure, cancelled: cancelled)
        }
    }

    private func finished(_ mine: Int, _ kind: UniModelKind, _ failure: Error?, cancelled: Bool) async {
        guard token == mine else { return }
        let wanted = !stopped && forFunction.map { switchedOn && stored($0) && !ownServes($0) } ?? false
        if failure != nil && cancelled && wanted {
            // Off, and on again before the download had ended: it goes on with what has come.
            return startJob()
        }
        token += 1
        let tested = files[kind]?.installed?.loras.isEmpty == false
        await Task { await self.read() }.value
        if failure == nil { await filesChanged() }
        let byImport = importing
        let function = forFunction
        forFunction = nil
        setBusy(.none)
        files[kind]?.checked = nil
        if let failure {
            note = Self.text(for: cancelled ? PackError.cancelled : failure, importing: byImport)
            // One that the other model has stays as it is.
            if let function, !hasLoraInAny(function) { switchOffEverywhere([function]) }
        } else {
            files[kind]?.remoteVersion = nil
            if byImport { choose(kind) }
            // Also shows that it runs.
            if function == nil || !tested || function == .mixed { startTest() }
        }
    }

    /// The input method looks at the files again.
    private func filesChanged() async {
        if model.loadState == .ready { await model.reloadFiles() }
    }

    /// The package the user chose with "Import from file…". It brings its own model and chooses it.
    @discardableResult
    func importPackage(_ url: URL) -> Task<Void, Never>? {
        guard canImport else { return nil }
        opening = true
        let trust = self.trust
        return Task { [weak self] in
            let package: OfflinePackage
            do {
                package = try await packOffMain { try OfflinePackage.open(url, trust: trust) }
            } catch {
                self?.opening = false
                switch error {
                case PackError.unreadable: self?.say(.key("offline.unreadable"))
                case PackError.ambiguous: self?.say(.key("mac.packs.pick_manifest"))
                case PackError.otherSystem: self?.say(.key("mac.packs.not_for_mac"))
                default: self?.say(.key("offline.invalid"))
                }
                return
            }
            await self?.opened(package)
        }
    }

    private func say(_ text: LocalText) { notice = PackNotice(text: text) }

    private func opened(_ package: OfflinePackage) async {
        defer { opening = false }
        guard let manifest = package.uni, case let .uni(packed) = package.kind else { return say(PackController.wrongKind(package.kind.place)) }
        if let refusal = manifest.refusal(appVersion: appVersion) { return say(Self.text(for: refusal, importing: true)) }
        await refresh()
        guard ready else { return say(note ?? .key("mac.packs.busy")) }
        guard busy == .none else { return say(.key("mac.packs.busy")) }
        if let installed = files[packed]?.installed {
            // The same version again brings what is missing or damaged.
            if installed.version == manifest.version && installed.isWhole(manifest) {
                if packed != kind {  // nothing to install: only chosen
                    opening = false
                    return choose(packed)
                }
                return say(.key("offline.same", args: [String(manifest.version)]))
            }
            if installed.version > manifest.version {
                let asked = PackQuestion(kind: .importOlder(.translator), text: .key("offline.older", args: [
                    String(manifest.version), String(installed.version)]))
                pendingPackage = (package, asked.id)
                question = asked
                return
            }
        }
        startJob(from: package)
    }

    // MARK: Removing

    func askRemove() {
        guard showsRemove, canRemove else { return }
        pendingPackage = nil
        question = installed == nil
            ? PackQuestion(kind: .removeLeftovers(.translator), text: .key("mac.packs.remove_partial_confirm"))
            : PackQuestion(kind: .remove(.translator), text: .filled("playground.uni.remove_confirm", [.key(kind.titleKey)]))
    }

    /// The answer to `question`.
    func answer(_ yes: Bool) {
        guard let asked = question else { return }
        question = nil
        let pending = pendingPackage
        pendingPackage = nil
        guard yes, busy == .none else { return }
        if case .importOlder = asked.kind {
            if let pending, pending.questionID == asked.id { startJob(from: pending.package) }
        } else {
            remove()
        }
    }

    private func remove() {
        setBusy(.removing)
        note = nil
        hint = nil
        let service = self.service
        let kind = self.kind
        job = Task { [weak self] in
            guard let self else { return }
            var left: LocalText?
            do {
                let data = try await self.packs.folder()
                let gone = try await packOffMain { try await UniStore(dataFolder: data, kind: kind).remove(endServers: service.endServers) }
                if !gone { left = .key("playground.uni.remove_left") }
            } catch {
                left = Self.text(for: error, importing: false)
            }
            await Task { await self.read() }.value
            if self.ready && self.files[kind]?.installed == nil { self.switchOffEverywhere(self.withoutLora) }
            await self.filesChanged()
            self.setBusy(.none)
            self.note = left
            self.files[kind]?.remoteVersion = nil
            self.files[kind]?.checked = nil
            self.speedMs = 0
        }
    }

    // MARK: The speed line

    private static let deviceFailed = Hint(text: .key("playground.uni.device_failed"), warns: true)

    private func startTest() {
        guard busy == .none, installed?.loras.isEmpty == false, available else { return }
        setBusy(.testing)
        hint = nil
        speedMs = 0
        let asked = UniTestRequest(kind: kind, device: device, threads: threads,
                                   contextTokens: model.value(AdvancedKeys.contextTokens).intValue ?? 6144)
        let service = self.service
        job = Task { [weak self] in
            let result: Result<UniTrial, Error>
            do { result = .success(try await service.test(asked)) } catch { result = .failure(error) }
            self?.tested(result, asked)
        }
    }

    private func tested(_ result: Result<UniTrial, Error>, _ asked: UniTestRequest) {
        setBusy(.none)
        guard case let .success(trial) = result else {
            // Not tried: the input method does not answer. The switches stay.
            if case let .failure(error) = result, !(error is CancellationError) {
                hint = Hint(text: .key("mac.uni.not_tested"), warns: true)
            }
            return
        }
        guard trial.works else {
            // Never to the processor by itself: the page says why, and the user chooses. Another device or
            // model chosen elsewhere meanwhile was not the one that failed.
            if device == asked.device && kind == asked.kind {
                let failed = AdvancedFunction.allCases.filter { $0.lora != nil && stored($0) && !isOwn($0) }
                let access = model.value(AdvancedKeys.modelAccess).stringValue ?? "read"
                failedFunctions += failed.map { ($0, access) }
                switchOffEverywhere(failed)
            }
            hint = Self.deviceFailed
            return
        }
        // Without 混输's LoRA the test only shows that the model starts (ZYBUni.mm measure_model).
        guard hasLora(.mixed) else { return }
        speedMs = trial.deviceMs > 0 ? trial.deviceMs : trial.cpuMs
        let times = [String(trial.deviceMs), String(trial.cpuMs)]
        if trial.deviceMs == 0 {
            hint = Hint(text: .key("playground.uni.speed_cpu", args: [times[1]]))
        } else if trial.cpuMs > 0 {
            let slower = trial.deviceMs > trial.cpuMs
            hint = Hint(text: .key(slower ? "playground.uni.speed_slower" : "playground.uni.speed", args: times), warns: slower)
        } else {
            hint = Hint(text: .key("playground.uni.speed_gpu", args: [times[0]]))
        }
    }

    // MARK: The sub-pages

    /// Opens `place`, or its parent when it cannot be shown.
    func show(_ place: AdvancedPlace?) { self.place = place }
    func back() { place = place?.parent }

    /// A search result: its sub-page opens.
    func reveal(_ anchor: String) { place = AdvancedPlace.of(anchor: anchor) }
}

/// `packOffMain` for work that cannot fail.
func packOffMainUnthrown<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await Task.detached(priority: .userInitiated) { work() }.value
}
