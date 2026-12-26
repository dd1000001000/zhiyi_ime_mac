// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 on the Playground page (settings/web_api_uni.cc): the model's files, where it runs, and its
// functions. Turning the model, or a function whose LoRA is missing, on downloads what it needs; what
// has no files counts as off. The files are UniStore's; ending the server and the speed test are the
// input method's (UniService). The views: App/AdvancedViews.swift.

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

    /// The base (with the licenses) and the first LoRA, and one LoRA, in MB.
    static let firstDownloadMB = 681
    static let loraMB = 37
    static let withTheBase = ["compose"]

    /// The sub-page that is open; nil: the page's list.
    @Published var place: AdvancedPlace?
    @Published private(set) var installed: InstalledUni?
    /// The data folder was read: before that nothing is said about the files.
    @Published private(set) var ready = false
    @Published private(set) var busy = Busy.none
    /// What the last check found.
    @Published private(set) var remoteVersion: UInt32?
    /// Why the last check, download or removal did not work.
    @Published private(set) var note: LocalText?
    /// The last test's result.
    @Published private(set) var hint: Hint?
    /// The last test's time on the device in use; 0: none.
    @Published private(set) var speedMs = 0
    @Published private(set) var question: PackQuestion?
    @Published var notice: PackNotice?
    /// Files are left although the model is not installed.
    @Published private(set) var hasLeftovers = false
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
    let processors: Int

    /// The running download, import, check, test or removal (the tests wait for it).
    private(set) var job: Task<Void, Never>?
    private var importing = false
    private var token = 0
    /// The switch started the download: switched off again, it is cancelled. The same for a function's.
    private var forSwitch = false
    private(set) var forFunction: AdvancedFunction?
    /// The device before the switch chose one.
    private var deviceBefore: String?
    private var checked: UniManifest?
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

    // MARK: Values

    private func on(_ key: ConfigKey) -> Bool { model.value(key).boolValue ?? false }

    /// The main switch: what has no files counts as off.
    var switchedOn: Bool { on(AdvancedKeys.enable) && (installed != nil || busy.isDownloading) }
    /// On and there: without it no function can be switched.
    var usable: Bool { on(AdvancedKeys.enable) && installed != nil }

    /// The switch in the file, whether or not its files are there.
    private func stored(_ function: AdvancedFunction) -> Bool {
        switch function {
        case .mixed: return InputRules.mixedTicked(input.state.methods)
        case .modelAccess: return model.value(AdvancedKeys.modelAccess).stringValue != "read"
        default: return function.key.map(on) ?? false
        }
    }

    func hasLora(_ function: AdvancedFunction) -> Bool { function.lora.map { installed?.has($0) == true } ?? true }

    private func isDownloading(_ function: AdvancedFunction) -> Bool { busy.isDownloading && forFunction == function }

    func isOn(_ function: AdvancedFunction) -> Bool {
        usable && stored(function) && (hasLora(function) || isDownloading(function))
    }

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

    var canSwitch: Bool {
        loaded && busy != .checking && busy != .removing && !opening && (available || switchedOn)
    }

    func canSwitch(_ function: AdvancedFunction) -> Bool {
        loaded && usable && blocking(function) == nil && (hasLora(function) || isDownloading(function) || (busy == .none && !opening))
    }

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
            return hasUpdate ? .update(version: String(remoteVersion ?? 0)) : .check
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
                parts = [Self.absent(Self.firstDownloadMB)]
                if hasLeftovers && note == nil { parts.append(.key("mac.packs.partial")) }
            }
        }
        if busy == .none, let note { parts.append(note) }
        return .joined(parts, separator: " · ")
    }

    /// What the card on the page adds to its line: how much its switch would download.
    var absentNote: LocalText? { ready && installed == nil && busy == .none ? Self.absent(Self.firstDownloadMB) : nil }

    /// Under the device: the test, or its result.
    var deviceHint: Hint? { busy == .testing ? Hint(text: .key("playground.uni.testing")) : hint }

    /// After a function's description: why it cannot be switched on, or how large it is.
    func hint(_ function: AdvancedFunction) -> Hint? {
        if let other = blocking(function) {
            return Hint(text: .filled("playground.uni.needs_switch", [.key(other)]))
        }
        if isDownloading(function), case let .downloading(done, total) = busy { return Hint(text: progressText(done, total)) }
        if installed != nil && !hasLora(function) { return Hint(text: Self.absent(Self.loraMB)) }
        if let slow = function.slowKey.flatMap({ model.value($0).intValue }), slow > 0, speedMs > slow {
            return Hint(text: .key("playground.uni.slow"), warns: true)
        }
        return nil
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
            let found = await packOffMainUnthrown { () -> (InstalledUni?, Bool) in
                let store = UniStore(dataFolder: data)
                return (store.installed(), store.hasLeftovers)
            }
            (installed, hasLeftovers) = found
            ready = true
        } catch {
            installed = nil
            ready = false
            note = Self.text(for: error, importing: false)
        }
        input.mixedReady = usable && hasLora(.mixed)
    }

    /// When the window opens, the page is entered and the app comes to the front: another program may
    /// have changed the files.
    func refresh() async {
        if !ready { note = nil }
        await Task { await self.read() }.value
        // The input method takes the name in the file as it is: one from another computer would not start.
        if model.loadState == .ready, usable, !ConfigSchema.uniDevices.contains(model.value(AdvancedKeys.device).stringValue ?? "") {
            model.set(AdvancedKeys.device, .string(device))
        }
    }

    /// A backup was imported, maybe from a computer with more of the model than this one: what has no
    /// files is switched off in the file too, which is what other programs see.
    func imported() async {
        await refresh()
        guard ready, model.loadState == .ready, !busy.isDownloading else { return }
        switchOffEverywhere(model: installed == nil, withoutLora)
    }

    private func update() { input.mixedReady = usable && hasLora(.mixed) }

    // MARK: The switches

    private func store(_ function: AdvancedFunction, _ isOn: Bool) {
        switch function {
        case .mixed:
            let before = input.state
            var state = before
            InputRules.tickMixed(&state, isOn)
            model.writeInput(state, before: before)
        case .modelAccess:
            if !isOn { model.set(AdvancedKeys.modelAccess, .string("read")) }
        default:
            if let key = function.key { model.set(key, .bool(isOn)) }
        }
    }

    /// 改错's key gives way to one that has the same meanwhile.
    private func giveWay() { model.setSwitchKeys(SwitchKeys(document: model.document).givingWay()) }

    /// The main switch.
    func turn(_ isOn: Bool) {
        guard canSwitch, isOn != switchedOn else { return }
        guard isOn else {
            model.set(AdvancedKeys.enable, .bool(false))
            update()
            if forSwitch { job?.cancel() }
            return
        }
        deviceBefore = installed == nil ? model.value(AdvancedKeys.device).stringValue : nil
        model.set(AdvancedKeys.device, .string(device))
        model.set(AdvancedKeys.enable, .bool(true))
        giveWay()
        update()
        if installed != nil {
            startTest()
        } else if busy == .none {
            forSwitch = true
            startJob()
        }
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
        if !stored(function) {
            if isDownloading(function) { job?.cancel() }
        } else if !hasLora(function) && busy == .none {
            forFunction = function
            startJob()
        }
        giveWay()
    }

    func setDevice(_ device: String) {
        guard canChooseDevice, ConfigSchema.uniDevices.contains(device),
              model.set(AdvancedKeys.device, .string(device)) else { return }
        startTest()
    }

    func setThreads(_ count: Int) {
        guard canChooseDevice, (1...threadLimit).contains(count), model.set(AdvancedKeys.threads, .int(count)) else { return }
        startTest()
    }

    func setIdleSeconds(_ seconds: Int) { model.set(AdvancedKeys.idleSeconds, .int(seconds)) }

    private var withoutLora: [AdvancedFunction] { AdvancedFunction.allCases.filter { !hasLora($0) } }

    /// The page switches the model or functions off by itself. Nothing is written that is off already.
    private func switchOffEverywhere(model whole: Bool, _ functions: [AdvancedFunction] = []) {
        if whole && on(AdvancedKeys.enable) { model.set(AdvancedKeys.enable, .bool(false)) }
        for function in functions where stored(function) { store(function, false) }
        update()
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

    /// The page's Cancel: what asked for the download is off again.
    func cancel() {
        guard busy.isDownloading else { return }
        if forSwitch { model.set(AdvancedKeys.enable, .bool(false)) }
        if let forFunction { store(forFunction, false) }
        job?.cancel()
    }

    private func check() {
        setBusy(.checking)
        note = nil
        checked = nil
        let downloader = packs.downloader
        job = Task { [weak self] in
            let result: Result<UniManifest, Error>
            do { result = .success(try await packOffMain { try await downloader.checkUni() }) } catch { result = .failure(error) }
            guard let self else { return }
            self.setBusy(.none)
            switch result {
            case let .success(manifest):
                self.checked = manifest
                self.remoteVersion = manifest.version
            case let .failure(error):
                self.note = .key((error as? PackError) == .invalid ? "learning.failed_invalid" : "learning.failed_network")
            }
        }
    }

    private func setBusy(_ now: Busy) {
        busy = now
        packs.otherBusy = now.isDownloading || now == .removing
    }

    private func startJob(from package: OfflinePackage? = nil) {
        // What comes switches nothing on by itself: a function that is on in the file without its LoRA
        // counted as off until now; the same for the model, unless its switch asked.
        switchOffEverywhere(model: installed == nil && !forSwitch, withoutLora.filter { $0 != forFunction })
        importing = package != nil
        note = nil
        token += 1
        let mine = token
        setBusy(.downloading(done: 0, total: 0))
        let wanted = forFunction?.lora.map { [$0] } ?? Self.withTheBase
        // Update installs what the check found, whichever source answers first later.
        let known = package?.uni ?? (hasUpdate ? checked : nil)
        // One more function never brings an older version: a source may be behind.
        let oldest = installed?.version ?? 0
        let downloader = packs.downloader
        let appVersion = self.appVersion
        let service = self.service
        let report: PackProgressHandler = { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.token == mine, self.busy.isDownloading else { return }
                self.busy = .downloading(done: done, total: total)
            }
        }
        job = Task { [weak self] in
            var failure: Error?
            do {
                guard let self else { return }
                let data = try await self.packs.folder()
                let unchanged = self.packs.sameFolder(data)
                try await packOffMain {
                    var plan = known
                    if plan == nil { plan = try await downloader.checkUni(atLeast: oldest) }
                    guard let plan else { throw PackError.invalid }
                    if let refusal = plan.refusal(appVersion: appVersion) { throw refusal }
                    // An offline package brings every function it holds.
                    let loras = package == nil ? wanted : plan.loras.map(\.id)
                    try await UniStore(dataFolder: data).install(plan, loras: loras, progress: report, fetch: { file, destination, progress in
                        if let package {
                            try package.extract(file, to: destination, progress: progress, freeBytes: downloader.freeBytes)
                        } else {
                            try await downloader.download("advanced/" + file.file, file, to: destination,
                                                          mirror: "advanced-mac/v\(plan.version)/" + file.file,
                                                          checkedFrom: plan.checkedFrom, progress: progress)
                        }
                    }, beforeCommit: unchanged, endServers: service.endServers)
                }
            } catch {
                failure = error
            }
            let cancelled = Task.isCancelled
            await self?.finished(mine, failure, cancelled: cancelled)
        }
    }

    private func finished(_ mine: Int, _ failure: Error?, cancelled: Bool) async {
        guard token == mine else { return }
        let wanted = forFunction.map(stored) ?? (forSwitch && on(AdvancedKeys.enable))
        if failure != nil && cancelled && wanted {
            // Off, and on again before the download had ended: it goes on with what has come.
            return startJob()
        }
        token += 1
        // Read before the row says something else: the switch is on only with files.
        await Task { await self.read() }.value
        let byImport = importing
        forSwitch = false
        let function = forFunction
        forFunction = nil
        setBusy(.none)
        checked = nil
        if let failure {
            note = Self.text(for: cancelled ? PackError.cancelled : failure, importing: byImport)
            if ready && installed == nil {
                switchOffEverywhere(model: true)
                if let deviceBefore { model.set(AdvancedKeys.device, .string(deviceBefore)) }
            }
            if let function { switchOffEverywhere(model: false, [function]) }
        } else {
            remoteVersion = nil
            update()
            if function == nil { startTest() }  // also shows that it runs
        }
        deviceBefore = nil
    }

    /// The package the user chose with "Import from file…".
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
        guard let manifest = package.uni else { return say(PackController.wrongKind(package.kind.place)) }
        if let refusal = manifest.refusal(appVersion: appVersion) { return say(Self.text(for: refusal, importing: true)) }
        await refresh()
        guard ready else { return say(note ?? .key("mac.packs.busy")) }
        guard busy == .none else { return say(.key("mac.packs.busy")) }
        if let installed {
            // The same version again brings what is missing or damaged.
            if installed.version == manifest.version && installed.isWhole(manifest) {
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
        question = PackQuestion(kind: installed == nil ? .removeLeftovers(.translator) : .remove(.translator),
                                text: .key(installed == nil ? "mac.packs.remove_partial_confirm" : "playground.uni.remove_confirm"))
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
        job = Task { [weak self] in
            guard let self else { return }
            var left: LocalText?
            do {
                let data = try await self.packs.folder()
                let gone = try await packOffMain { try await UniStore(dataFolder: data).remove(endServers: service.endServers) }
                if !gone { left = .key("playground.uni.remove_left") }
            } catch {
                left = Self.text(for: error, importing: false)
            }
            await Task { await self.read() }.value
            self.setBusy(.none)
            self.note = left
            self.remoteVersion = nil
            self.checked = nil
            self.speedMs = 0
            if self.ready && self.installed == nil { self.switchOffEverywhere(model: true, self.withoutLora) }
        }
    }

    // MARK: The speed line

    private func startTest() {
        guard busy == .none, installed != nil, available else { return }
        setBusy(.testing)
        hint = nil
        speedMs = 0
        let device = self.device
        let threads = self.threads
        let service = self.service
        job = Task { [weak self] in
            let result: Result<UniTrial, Error>
            do { result = .success(try await service.test(device, threads)) } catch { result = .failure(error) }
            self?.tested(result, on: device)
        }
    }

    private func tested(_ result: Result<UniTrial, Error>, on device: String) {
        setBusy(.none)
        guard case let .success(trial) = result else {
            // Not tried: the input method does not answer. The switch stays.
            if case let .failure(error) = result, !(error is CancellationError) {
                hint = Hint(text: .key("mac.uni.not_tested"), warns: true)
            }
            return
        }
        guard trial.works else {
            // Never to the processor by itself: the page says why, and the user chooses. Another device
            // chosen elsewhere meanwhile was not the one that failed.
            if self.device == device { switchOffEverywhere(model: true) }
            hint = Hint(text: .key("playground.uni.device_failed"), warns: true)
            return
        }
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
