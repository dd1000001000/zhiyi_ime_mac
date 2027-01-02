// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Learning page (language packs) and the Models page (offline translation, the voice
// models) do with downloads: editor_learning_panel.cc, editor_translator.cc, editor_voice_panel.cc
// and editor_offline.cc of the Windows settings program, without a view. The pages show
// `PackController`'s rows and cards, call its actions, present its question and notice, and change
// the configuration when `events` says so (README.md "Language packs and models").
//
// The data folder is asked from the input method for every change (`PhraseFolderLocator`, which
// refuses while it moves), and asked again before what was fetched is put in place.

import Combine
import Darwin
import Foundation

enum PackSubject: Hashable, Sendable {
    case glossary(String)  // <source>-<target>
    case translator
    case voice(VoiceModelKind)
    /// The speaker model of "only my own voice" (settings/web_api_own_voice.cc).
    case ownVoice

    /// One of the files voice input works with: the texts of the voice models are its too.
    var isVoice: Bool {
        switch self {
        case .voice, .ownVoice: return true
        case .glossary, .translator: return false
        }
    }

    var modelSubject: ModelStore.Subject? {
        switch self {
        case .glossary: return nil
        case .translator: return .translator
        case let .voice(kind): return .voice(kind)
        case .ownVoice: return .ownVoice
        }
    }
}

/// The "Import from file…" buttons: one per kind of package, and the Learning page's, which takes a
/// language pack or the translation model, whichever the package is (learning.importOffline,
/// Windows 1.8.2).
enum PackImportPlace: String, Sendable {
    case glossary, translator, voice, learning
    case ownVoice = "own_voice"
    /// 高级模型: imported by its own controller (AdvancedLogic.swift).
    case uni

    /// Whether a package of `kind` is imported here.
    func takes(_ kind: PackImportPlace) -> Bool {
        self == kind || (self == .learning && (kind == .glossary || kind == .translator))
    }
}

extension PackageKind {
    var place: PackImportPlace {
        switch self {
        case .glossary: return .glossary
        case .translator: return .translator
        case .voice: return .voice
        case .ownVoice: return .ownVoice
        case .uni: return .uni
        }
    }
}

enum PackActivity: Equatable, Sendable {
    case idle
    case checking
    case downloading(done: UInt64, total: UInt64)
    case importing(done: UInt64, total: UInt64)
}

/// What the action button of a row or a card says and does (`press`).
enum PackButton: Equatable, Sendable {
    case download
    case cancel
    case check
    case update(version: String)
    case checking  // disabled

    var title: LocalText {
        switch self {
        case .download: return .key("learning.download")
        case .cancel: return .key("learning.cancel")
        case .check: return .key("learning.check")
        case let .update(version): return .key("learning.update_to", args: [version])
        case .checking: return .key("learning.checking")
        }
    }
}

struct PackRow: Identifiable, Equatable, Sendable {
    var source: String
    var target: String
    var installed: InstalledGlossary?
    var builtinVersion: UInt32?
    var remote: GlossaryPackInfo?
    var activity = PackActivity.idle
    var note: LocalText?
    var noteIsGood = false

    var id: String { GlossaryCatalog.id(source, target) }
    var languageName: LocalText { .key("lang." + target) }
    var canRemove: Bool { installed != nil && activity == .idle }

    var hasUpdate: Bool {
        guard let remote, let installed else { return false }
        return remote.version > installed.version
    }

    var button: PackButton {
        switch activity {
        case .downloading, .importing: return .cancel
        case .checking: return .checking
        case .idle:
            if installed == nil { return .download }
            if hasUpdate, let remote { return .update(version: String(remote.version)) }
            return .check
        }
    }

    private static func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f", Double(bytes) / (1024 * 1024)) }

    /// The small line under the language's name without the note: progress, or what is installed.
    var detail: LocalText {
        switch activity {
        case let .downloading(done, total):
            return .key("learning.downloading", args: [Self.megabytes(done), Self.megabytes(total)])
        case let .importing(done, total):
            return .key("learning.importing", args: [Self.megabytes(done), Self.megabytes(total)])
        case .idle, .checking:
            if let installed {
                return .key("learning.status_installed",
                            args: [String(installed.version), Self.megabytes(installed.size), String(installed.entries)])
            }
            if let remote { return .key("learning.status_absent_size", args: [Self.megabytes(remote.size)]) }
            return .key("learning.status_absent")
        }
    }

    /// The note shown after `detail`; none while something is being fetched.
    var shownNote: LocalText? {
        switch activity {
        case .downloading, .importing: return nil
        case .idle, .checking: return note
        }
    }

    /// `detail` and the note after " · ".
    var status: LocalText { shownNote.map { .joined([detail, $0], separator: " · ") } ?? detail }
}

struct ModelCard: Equatable, Sendable {
    var subject: PackSubject
    var installed: InstalledModelRecord?
    var remoteVersion: UInt32?
    var remoteName = ""
    var activity = PackActivity.idle
    var note: LocalText?
    /// An install that did not finish left files (ModelStore.hasLeftovers).
    var hasLeftovers = false

    /// Remove: the model, or while there is none what an unfinished install left (`askRemove` asks
    /// the matching question). Windows shows Remove only for an installed model.
    var canRemove: Bool { (installed != nil || hasLeftovers) && activity == .idle }

    var hasUpdate: Bool {
        guard let remoteVersion, let installed else { return false }
        return remoteVersion > installed.version
    }

    private var shownRemote: String { remoteName.isEmpty ? String(remoteVersion ?? 0) : remoteName }

    var button: PackButton {
        switch activity {
        case .downloading, .importing: return .cancel
        case .checking: return .checking
        case .idle:
            if installed == nil { return .download }
            return hasUpdate ? .update(version: shownRemote) : .check
        }
    }

    /// About what the speaker model is, in MB: said before its manifest is read.
    static let ownVoiceMB = 115

    var status: LocalText {
        let voice = subject.isVoice
        var parts: [LocalText]
        switch activity {
        case .checking:
            return .key("learning.checking")
        case let .downloading(done, total):
            return .key("learning.downloading", args: [String(done >> 20), String(total >> 20)])
        case let .importing(done, total):
            return .key("learning.importing", args: [String(done >> 20), String(total >> 20)])
        case .idle:
            if let installed {
                parts = [.key(voice ? "voice.model_installed" : "learning.translator_installed", args: [installed.shownVersion])]
                if hasUpdate {
                    parts.append(.key("learning.has_update", args: [shownRemote]))
                } else if remoteVersion != nil {
                    parts.append(.key("learning.latest"))
                }
            } else if case .voice(.qwen) = subject {
                parts = [.key("voice.missing_qwen")]
            } else if subject == .ownVoice {
                parts = [.key("learning.status_absent_size", args: [String(Self.ownVoiceMB)])]
            } else {
                parts = [.key(voice ? "voice.missing" : "learning.translator_missing")]
            }
            if installed == nil && hasLeftovers { parts.append(.key("mac.packs.partial")) }
        }
        if let note { parts.append(note) }
        return .joined(parts, separator: " · ")
    }
}

struct PackQuestion: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case remove(PackSubject)
        /// The model is not installed: only what an unfinished install left goes.
        case removeLeftovers(PackSubject)
        case importOlder(PackSubject)
    }
    var id = UUID()
    var kind: Kind
    var text: LocalText
}

/// Something to tell in a dialog with one button.
struct PackNotice: Identifiable, Equatable, Sendable {
    var id = UUID()
    var text: LocalText
}

/// What the pages (or the app) do about a change; the configuration is theirs.
enum PackEvent: Equatable, Sendable {
    /// Downloaded or imported. Nothing is chosen and no switch is turned on (Windows 1.8.2, R5): the
    /// pages say where to choose the model (ModelsController); SenseVoice and a translator in use are
    /// tried (VoiceController, LearningController).
    case installed(PackSubject)
    /// A language whose pack is gone is turned off (learning.chinese_target / english_target); a
    /// chosen translation or voice model that is gone hands over to another downloaded one or turns
    /// its feature off (R6, ModelsController).
    case removed(PackSubject)
}

@MainActor
final class PackController: ObservableObject {
    @Published private(set) var rows: [PackRow]
    @Published private(set) var translator = ModelCard(subject: .translator)
    @Published private(set) var voices: [VoiceModelKind: ModelCard]
    @Published private(set) var ownVoice = ModelCard(subject: .ownVoice)
    @Published private(set) var question: PackQuestion?
    @Published var notice: PackNotice?
    /// Why the data folder cannot be used now (or what is wrong in it).
    @Published private(set) var problem: LocalText?
    /// The data folder was found; before that the rows say nothing about what is installed.
    @Published private(set) var ready = false
    /// The data folder `refresh` last read (the preview reads the pack in it); nil while not ready.
    @Published private(set) var dataFolder: URL?

    /// The files of 高级模型 are being changed (AdvancedController sets it).
    @Published var otherBusy = false

    var events: (@MainActor (PackEvent) -> Void)?
    var downloader: PackDownloader
    let application: PackApplication
    private let trust: PackTrust
    private let appVersion: String
    private let locator: any PhraseFolderLocator

    private var tasks: [PackSubject: Task<Void, Never>] = [:]
    /// What the last check of a model found: Update installs that, as the rows of the language packs
    /// do, whichever source answers first later.
    private var checked: [PackSubject: ModelPlan] = [:]
    /// The subjects whose task only asks the server: no file of theirs changes.
    private var onlyChecking: Set<PackSubject> = []
    private var tokens: [PackSubject: Int] = [:]
    private var nextToken = 0
    private var pendingImport: (package: OfflinePackage, subject: PackSubject, questionID: UUID)?
    @Published private(set) var importing: Set<PackImportPlace> = []
    /// The built-in packs are being copied (`load`): what would change a pack waits for it.
    @Published private var seeding: Task<Void, Never>?
    /// A failure of that copying other than an unreadable state.json, which `refresh` finds itself.
    private var seedingProblem: LocalText?
    /// Called just before the built-in packs are copied, off the main actor (the tests wait there).
    var beforeSeeding: @Sendable () -> Void = {}

    init(folder: any PhraseFolderLocator, application: PackApplication, appVersion: String, trust: PackTrust = .product) {
        locator = folder
        self.application = application
        self.appVersion = appVersion
        self.trust = trust
        downloader = PackDownloader(trust: trust, appVersion: appVersion)
        rows = GlossaryCatalog.pairs.map { PackRow(source: $0.source, target: $0.target) }
        voices = Dictionary(uniqueKeysWithValues: VoiceModelKind.allCases.map { ($0, ModelCard(subject: .voice($0))) })
    }

    /// llama-server is in the application (without it an installed model translates nothing).
    var translatorServerAvailable: Bool { application.translatorServerAvailable }

    /// Something is writing into the data folder or may do so (a download, an import, a removal, the
    /// copying of the built-in packs): the folder should not be moved now. A check for updates only
    /// asks the server (`checkPacks`, `checkModel`: they are not even given the folder), so a move
    /// does not wait for one, as on Windows.
    var isBusy: Bool {
        otherBusy || seeding != nil || !importing.isEmpty || tasks.keys.contains { !onlyChecking.contains($0) }
    }

    func row(_ id: String) -> PackRow? { rows.first { $0.id == id } }

    func card(_ subject: PackSubject) -> ModelCard? {
        switch subject {
        case .glossary: return nil
        case .translator: return translator
        case let .voice(kind): return voices[kind]
        case .ownVoice: return ownVoice
        }
    }

    /// The glossary targets of `source` with an installed pack (the learning page's two menus).
    func installedTargets(of source: String) -> [String] {
        rows.filter { $0.source == source && $0.installed != nil }.map(\.target)
    }

    // MARK: Reading

    /// Of these pairs, those whose pack is not installed here; none when the data folder cannot be
    /// read (nothing can be said then).
    func notInstalled(_ pairs: [(source: String, target: String)]) async -> [(source: String, target: String)] {
        await load()
        guard ready else { return [] }
        return pairs.filter { row(GlossaryCatalog.id($0.source, $0.target))?.installed == nil }
    }

    /// When the page opens: copies the application's built-in packs as needed, then reads what is
    /// installed.
    func load() async { await uncancelled { await self.seedAndRead() } }

    /// Reads what is installed again.
    func refresh() async { await uncancelled { await self.readInstalled() } }

    /// `work` in a task of its own, which the caller's cancellation does not reach. Reading asks for
    /// the data folder, and that question is refused in a cancelled task (SocketBackend): after
    /// Cancel, or when the page that opened went away, everything read so far would be hidden.
    private func uncancelled(_ work: @escaping @MainActor () async -> Void) async {
        await Task { await work() }.value
    }

    private func seedAndRead() async {
        do {
            let store = GlossaryStore(dataFolder: try await folder(), builtinFolder: application.builtinGlossaries)
            while let running = seeding { await running.value }
            await seed(store)
            await refresh()
        } catch {
            ready = false
            problem = Self.text(for: error, subject: .glossary(""), importing: false)
        }
    }

    /// Copies the built-in packs, leaving out those something is changing now (a check for updates
    /// changes nothing). No suspension between looking which those are and setting `seeding`, which
    /// what starts later waits for.
    private func seed(_ store: GlossaryStore) async {
        let busy = Set(tasks.keys.compactMap { subject -> String? in
            if case let .glossary(id) = subject, !onlyChecking.contains(subject) { return id }
            return nil
        })
        let before = beforeSeeding
        let task = Task { [weak self] in
            var failure: LocalText?
            do {
                try await packOffMain {
                    before()
                    try store.seedBuiltins(excluding: busy)
                }
            } catch PackError.stateUnreadable {
            } catch {
                failure = Self.text(for: error, subject: .glossary(""), importing: false)
            }
            self?.seedingProblem = failure
            self?.seeding = nil
        }
        seeding = task
        await task.value
    }

    private func readInstalled() async {
        do {
            let data = try await folder()
            let builtin = application.builtinGlossaries
            let pairs = GlossaryCatalog.pairs
            let found = try await packOffMain { () -> ([(InstalledGlossary?, UInt32?)], [(InstalledModelRecord?, Bool)], String?) in
                let store = GlossaryStore(dataFolder: data, builtinFolder: builtin)
                let packs = pairs.map { (store.installed($0.source, $0.target), store.builtinVersion($0.source, $0.target)) }
                let subjects: [ModelStore.Subject] = [.translator] + VoiceModelKind.allCases.map { .voice($0) } + [.ownVoice]
                let models = subjects.map { subject -> (InstalledModelRecord?, Bool) in
                    let model = ModelStore(dataFolder: data, subject: subject)
                    return (model.installed(), model.hasLeftovers)
                }
                var unreadable: String?
                // Without built-in packs the record of the removed ones is not used.
                if builtin != nil {
                    do { _ = try store.removedBuiltins() }
                    catch { unreadable = store.stateFile.path }
                }
                return (packs, models, unreadable)
            }
            for (index, pack) in found.0.enumerated() {
                rows[index].installed = pack.0
                rows[index].builtinVersion = pack.1
            }
            (translator.installed, translator.hasLeftovers) = found.1[0]
            for (index, kind) in VoiceModelKind.allCases.enumerated() {
                voices[kind]?.installed = found.1[index + 1].0
                voices[kind]?.hasLeftovers = found.1[index + 1].1
            }
            if let last = found.1.last { (ownVoice.installed, ownVoice.hasLeftovers) = last }
            dataFolder = data
            ready = true
            problem = found.2.map {
                Self.text(for: PackError.stateUnreadable(path: $0), subject: .glossary(""), importing: false)
            } ?? seedingProblem
        } catch {
            ready = false
            dataFolder = nil
            problem = Self.text(for: error, subject: .glossary(""), importing: false)
        }
    }

    func folder() async throws -> URL {
        let url: URL
        do { url = try await locator.dataFolder() }
        catch PhraseError.moving { throw PackError.moving }
        guard PackFiles.isDirectory(url) else { throw SettingsError.errno(ENOENT, path: url.path) }
        return url
    }

    /// Throws when the data folder is no longer `used`.
    func sameFolder(_ used: URL) -> @Sendable () async throws -> Void {
        let locator = self.locator
        let path = used.standardizedFileURL.path
        return {
            do {
                if try await locator.dataFolder().standardizedFileURL.path != path { throw PackError.moving }
            } catch PhraseError.moving {
                throw PackError.moving
            }
        }
    }

    // MARK: Messages

    static func text(for error: Error, subject: PackSubject, importing: Bool) -> LocalText {
        if error is CancellationError { return .key(importing ? "offline.cancelled" : "learning.cancelled") }
        guard let known = error as? PackError else { return .failure(ConfigModel.settingsErrorNonisolated(error)) }
        let voice = subject.isVoice
        switch known {
        case .cancelled: return .key(importing ? "offline.cancelled" : "learning.cancelled")
        case .disk: return .key(voice ? "voice.failed_disk" : "learning.failed_disk")
        case .invalid: return .key(importing ? "offline.invalid_file" : "learning.failed_invalid")
        case .notFound:
            if case .glossary = subject { return .key("learning.not_found") }
            return .key("learning.failed_network")
        case .network: return .key("learning.failed_network")
        case let .needsApp(version):
            return .key(voice ? "voice.needs_app" : "learning.translator_needs_app", args: [version])
        case .unsupportedModel: return .key("mac.packs.unsupported_model")
        case .moving: return .key("mac.packs.moving")
        case .busy: return .key("mac.packs.busy")
        case let .stateUnreadable(path): return .key("mac.packs.state_unreadable", args: [path])
        case .unreadable: return .key("offline.unreadable")
        case .ambiguous: return .key("mac.packs.pick_manifest")
        case .otherSystem: return .key("mac.packs.not_for_mac")
        }
    }

    // MARK: Rows and cards

    private func update(_ id: String, _ change: (inout PackRow) -> Void) {
        if let index = rows.firstIndex(where: { $0.id == id }) { change(&rows[index]) }
    }

    private func updateCard(_ subject: PackSubject, _ change: (inout ModelCard) -> Void) {
        switch subject {
        case .glossary: break
        case .translator: change(&translator)
        case let .voice(kind):
            if var card = voices[kind] {
                change(&card)
                voices[kind] = card
            }
        case .ownVoice: change(&ownVoice)
        }
    }

    private func setActivity(_ subject: PackSubject, _ activity: PackActivity) {
        if case let .glossary(id) = subject {
            update(id) { $0.activity = activity }
        } else {
            updateCard(subject) { $0.activity = activity }
        }
    }

    private func isIdle(_ subject: PackSubject) -> Bool {
        if case let .glossary(id) = subject { return row(id)?.activity == .idle }
        return card(subject)?.activity == .idle
    }

    private func start(_ subjects: [PackSubject], _ activity: PackActivity, changesNothing: Bool = false,
                       _ work: @escaping @MainActor (_ token: Int) async -> Void) -> Task<Void, Never> {
        nextToken += 1
        let token = nextToken
        for subject in subjects {
            tokens[subject] = token
            if changesNothing { onlyChecking.insert(subject) } else { onlyChecking.remove(subject) }
            setActivity(subject, activity)
        }
        // A change of a pack waits until the built-in packs are copied.
        let copying = subjects.contains(where: { $0.modelSubject == nil }) ? seeding : nil
        let task = Task { [weak self] in
            await copying?.value
            await work(token)
            self?.release(subjects, token: token)
        }
        for subject in subjects { tasks[subject] = task }
        return task
    }

    /// What `token` started is over: its subjects are idle again, unless something newer has them.
    private func release(_ subjects: [PackSubject], token: Int) {
        for subject in subjects where tokens[subject] == token {
            tokens[subject] = nil
            tasks[subject] = nil
            onlyChecking.remove(subject)
            setActivity(subject, .idle)
        }
    }

    private func progressHandler(_ subject: PackSubject, token: Int, importing: Bool) -> PackProgressHandler {
        { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.tokens[subject] == token else { return }
                self.setActivity(subject, importing ? .importing(done: done, total: total)
                                                    : .downloading(done: done, total: total))
            }
        }
    }

    // MARK: Actions

    /// The action button of a row or a card: download, update, check, or cancel.
    @discardableResult
    func press(_ subject: PackSubject) -> Task<Void, Never>? {
        if case let .glossary(id) = subject { return pressPack(id) }
        guard let card = card(subject) else { return nil }
        switch card.activity {
        case .downloading, .importing:
            cancel(subject)
            return nil
        case .checking:
            return nil
        case .idle:
            if card.installed == nil || card.hasUpdate {
                return installModel(subject)
            }
            return checkModel(subject)
        }
    }

    func cancel(_ subject: PackSubject) { tasks[subject]?.cancel() }

    /// A language row's action button: not while it is being checked, and only Cancel while a package
    /// of language packs is being opened or imported (it may bring the same pack, and leaves out one
    /// that is busy).
    func canPress(_ row: PackRow) -> Bool {
        switch row.button {
        case .cancel: return true
        case .checking: return false
        case .download, .check, .update: return !importsPacks
        }
    }

    /// "Check all", for the same reason.
    var canCheckAll: Bool { !importsPacks }

    /// A package that may bring language packs is being opened or imported (the Learning page's one
    /// import may bring either).
    private var importsPacks: Bool { importing.contains(.glossary) || importing.contains(.learning) }

    private func pressPack(_ id: String) -> Task<Void, Never>? {
        guard let row = row(id) else { return nil }
        switch row.activity {
        case .downloading, .importing:
            cancel(.glossary(id))
            return nil
        case .checking:
            return nil
        case .idle:
            if row.installed != nil { return row.hasUpdate ? downloadPack(row) : checkPacks([id]) }
            // A removed built-in pack comes back from the application, unless the server has a
            // newer one.
            if let builtin = row.builtinVersion, (row.remote?.version ?? 0) <= builtin { return restorePack(row) }
            return downloadPack(row)
        }
    }

    /// As the Windows program when its window opens (editor_app.cc WM_CREATE, with
    /// start_pack_check(-1)): with update.notify on, the installed packs are checked, once. The
    /// check waits for the configuration (also one that arrives later, from an input method that
    /// was not running). A failure is said in the rows, as for "Check all", and nowhere else; with
    /// the setting off or no pack installed nothing is asked of the server. Nor when the installer
    /// opened the window (`opened`).
    func checkWhenOpened(_ model: ConfigModel) {
        guard checksWhenOpened else { return }
        openingWatch = model.$loadState.sink { [weak self] state in
            guard state == .ready else { return }
            MainActor.assumeIsolated { self?.openingCheck(model) }
        }
    }

    private func openingCheck(_ model: ConfigModel) {
        guard openingTask == nil else { return }
        openingTask = Task { [weak self] in
            guard model.bool("update.notify") else { return }
            await self?.load()
            guard let self, self.ready else { return }
            await self.checkAllPacks()?.value
        }
    }

    /// How the program was started, before `checkWhenOpened`. With --guide it is the installer that
    /// opens it (mac/package/pkg/postinstall): installing asks nothing of the network that the user
    /// did not ask for. The next start checks as usual.
    func opened(arguments: [String]) {
        checksWhenOpened = !arguments.contains("--guide")
    }

    private var checksWhenOpened = true

    /// The check made when the window opened (the tests wait for it); nil: none was decided on.
    private(set) var openingTask: Task<Void, Never>?
    private var openingWatch: AnyCancellable?

    /// "Check all": the installed packs.
    @discardableResult
    func checkAllPacks() -> Task<Void, Never>? {
        checkPacks(rows.filter { $0.installed != nil }.map(\.id))
    }

    private func checkPacks(_ ids: [String]) -> Task<Void, Never>? {
        let scope = ids.filter { row($0)?.activity == .idle }
        if scope.isEmpty { return nil }
        for id in scope { update(id) { $0.note = nil; $0.noteIsGood = false } }
        let downloader = self.downloader
        let appVersion = self.appVersion
        return start(scope.map { .glossary($0) }, .checking, changesNothing: true) { [weak self] _ in
            do {
                let packs = try await packOffMain { try await downloader.checkGlossaries() }
                for id in scope {
                    self?.update(id) { row in
                        row.remote = packs.first { $0.id == id && $0.isUsable(appVersion: appVersion) }
                        if let remote = row.remote, remote.version > (row.installed?.version ?? 0) {
                            row.note = .key("learning.has_update", args: [String(remote.version)])
                            row.noteIsGood = true
                        } else {
                            row.note = .key("learning.latest")
                        }
                    }
                }
            } catch {
                for id in scope { self?.update(id) { $0.note = Self.text(for: error, subject: .glossary(id), importing: false) } }
            }
        }
    }

    private func restorePack(_ row: PackRow) -> Task<Void, Never> {
        let subject = PackSubject.glossary(row.id)
        update(row.id) { $0.note = nil }
        return start([subject], .checking) { [weak self] _ in
            guard let self else { return }
            do {
                let data = try await self.folder()
                let store = GlossaryStore(dataFolder: data, builtinFolder: self.application.builtinGlossaries)
                try await packOffMain { try store.restoreBuiltin(source: row.source, target: row.target) }
                await self.refresh()
                self.events?(.installed(subject))
            } catch {
                self.update(row.id) { $0.note = Self.text(for: error, subject: subject, importing: false) }
            }
        }
    }

    private func downloadPack(_ row: PackRow) -> Task<Void, Never> {
        let subject = PackSubject.glossary(row.id)
        update(row.id) { $0.note = nil; $0.noteIsGood = false }
        let downloader = self.downloader
        let appVersion = self.appVersion
        return start([subject], .downloading(done: 0, total: row.remote?.size ?? 0)) { [weak self] token in
            guard let self else { return }
            do {
                let data = try await self.folder()
                let store = GlossaryStore(dataFolder: data, builtinFolder: self.application.builtinGlossaries)
                let known = row.remote
                let report = self.progressHandler(subject, token: token, importing: false)
                let unchanged = self.sameFolder(data)
                let remote = try await packOffMain { () -> GlossaryPackInfo in
                    var remote = known
                    if remote == nil {
                        remote = try await downloader.checkGlossaries().first { $0.id == row.id && $0.isUsable(appVersion: appVersion) }
                    }
                    guard let remote else { throw PackError.notFound }
                    try store.prepare()
                    let path = store.downloadPath(remote)
                    try await downloader.download("glossary/" + remote.file, remote.packFile, to: path,
                                                  mirror: "glossary/" + remote.file, checkedFrom: remote.checkedFrom,
                                                  progress: report)
                    try await unchanged()
                    try store.install(path, source: row.source, target: row.target)
                    return remote
                }
                self.update(row.id) { $0.remote = remote }
                await self.refresh()
                self.events?(.installed(subject))
            } catch {
                self.update(row.id) { $0.note = Self.text(for: error, subject: subject, importing: false) }
                // The transfer is over before the list is read again: that waits for the input
                // method, and Cancel has nothing left to stop.
                self.release([subject], token: token)
                await self.refresh()
            }
        }
    }

    private func checkModel(_ subject: PackSubject) -> Task<Void, Never> {
        updateCard(subject) { $0.note = nil }
        let downloader = self.downloader
        checked[subject] = nil
        return start([subject], .checking, changesNothing: true) { [weak self] _ in
            do {
                let remote = try await packOffMain { () -> (ModelPlan, String) in
                    if case let .voice(kind) = subject { return (ModelPlan(try await downloader.checkVoice(kind)), "") }
                    if subject == .ownVoice { return (ModelPlan(try await downloader.checkSpeaker()), "") }
                    let manifest = try await downloader.checkTranslator()
                    return (ModelPlan(manifest), manifest.name)
                }
                self?.checked[subject] = remote.0
                self?.updateCard(subject) { $0.remoteVersion = remote.0.version; $0.remoteName = remote.1 }
            } catch {
                let invalid = (error as? PackError) == .invalid
                self?.updateCard(subject) { $0.note = .key(invalid ? "learning.failed_invalid" : "learning.failed_network") }
            }
        }
    }

    /// What a manifest says to install, and what the record says besides the version.
    private struct ModelPlan: Sendable {
        var version: UInt32
        var shownVersion: String
        var minApp: String
        var files: [PackFile]
        var extra: [String: JSONValue]
        var unsupported = false
        var checkedFrom: PackSource?

        init(_ manifest: TranslatorManifest) {
            checkedFrom = manifest.checkedFrom
            version = manifest.version
            shownVersion = manifest.shownVersion
            minApp = manifest.minApp
            files = [manifest.model]
            extra = ["model": .string(manifest.model.file)]
            if !manifest.prompt.isEmpty { extra["prompt"] = .string(manifest.prompt) }
            if !manifest.name.isEmpty { extra["name"] = .string(manifest.name) }
            unsupported = !manifest.prompt.isEmpty && manifest.prompt != ModelStore.knownPrompt
        }

        init(_ manifest: VoiceManifest) {
            checkedFrom = manifest.checkedFrom
            version = manifest.version
            shownVersion = String(manifest.version)
            minApp = manifest.minApp
            files = manifest.files
            extra = [:]
        }

        func refusal(appVersion: String) -> PackError? {
            if !minApp.isEmpty && ReleaseVersion.isNewerRelease(minApp, than: appVersion) { return .needsApp(minApp) }
            return unsupported ? .unsupportedModel : nil
        }
    }

    /// Downloads the model (package nil) or takes it from an offline package.
    private func installModel(_ subject: PackSubject, from package: OfflinePackage? = nil) -> Task<Void, Never> {
        updateCard(subject) { $0.note = nil }
        let downloader = self.downloader
        let appVersion = self.appVersion
        // Of a download: what the check that offered Update found.
        let offered = checked[subject].flatMap { $0.version == card(subject)?.remoteVersion ? $0 : nil }
        checked[subject] = nil
        let known = package.map { $0.translator.map(ModelPlan.init) ?? $0.voice.map(ModelPlan.init) } ?? offered
        let total = package == nil ? 0 : known?.files.reduce(0) { $0 &+ $1.size } ?? 0
        let importing = package != nil
        let activity: PackActivity = importing ? .importing(done: 0, total: total) : .downloading(done: 0, total: 0)
        return start([subject], activity) { [weak self] token in
            guard let self, let model = subject.modelSubject else { return }
            do {
                let data = try await self.folder()
                let store = ModelStore(dataFolder: data, subject: model)
                let report = self.progressHandler(subject, token: token, importing: importing)
                let unchanged = self.sameFolder(data)
                try await packOffMain {
                    let plan: ModelPlan
                    if let known {
                        plan = known
                    } else if case let .voice(kind) = subject {
                        plan = ModelPlan(try await downloader.checkVoice(kind))
                    } else if subject == .ownVoice {
                        plan = ModelPlan(try await downloader.checkSpeaker())
                    } else {
                        plan = ModelPlan(try await downloader.checkTranslator())
                    }
                    if let refusal = plan.refusal(appVersion: appVersion) { throw refusal }
                    // The mirror keeps each version's files in a folder of its own.
                    let release: String, mirrored: String
                    if case let .voice(kind) = subject {
                        release = "voice/"
                        mirrored = (kind == .qwen ? "voice-qwen3-asr" : "voice") + "/v\(plan.version)/"
                    } else if subject == .ownVoice {
                        release = "voice/"
                        mirrored = "voice-own/v\(plan.version)/"
                    } else {
                        release = "translator/"
                        mirrored = "translator/v\(plan.version)/"
                    }
                    try await store.install(version: plan.version, files: plan.files, extra: plan.extra, progress: report,
                                            fetch: { file, destination, progress in
                        if let package {
                            try package.extract(file, to: destination, progress: progress, freeBytes: downloader.freeBytes)
                        } else {
                            try await downloader.download(release + file.file, file, to: destination,
                                                          mirror: mirrored + file.file, checkedFrom: plan.checkedFrom,
                                                          progress: progress)
                        }
                    }, beforeCommit: unchanged)
                }
                self.updateCard(subject) { $0.remoteVersion = nil; $0.remoteName = "" }
                await self.refresh()
                self.events?(.installed(subject))
            } catch {
                self.updateCard(subject) {
                    $0.remoteVersion = nil
                    $0.remoteName = ""
                    $0.note = Self.text(for: error, subject: subject, importing: importing)
                }
                self.release([subject], token: token)  // as in downloadPack
                await self.refresh()
            }
        }
    }

    // MARK: Removing

    /// Asks; `answer(true)` removes.
    func askRemove(_ subject: PackSubject) {
        guard isIdle(subject) else { return }
        pendingImport = nil
        let text: LocalText
        switch subject {
        case let .glossary(id):
            guard let row = row(id), row.installed != nil else { return }
            text = .key("learning.remove_confirm", named: ["0": row.languageName])
        case .translator:
            if translator.installed == nil { return askRemoveLeftovers(subject) }
            text = .key("learning.translator_remove_confirm")
        case let .voice(kind):
            if voices[kind]?.installed == nil { return askRemoveLeftovers(subject) }
            // Which of the two, and what happens when it is the chosen one (R6).
            text = .filled("voice.remove_model_confirm", [.shortName(.key(kind == .qwen ? "models.row_qwen" : "models.row_sensevoice"))])
        case .ownVoice:
            if ownVoice.installed == nil { return askRemoveLeftovers(subject) }
            text = .key("voice.own_remove_confirm")
        }
        question = PackQuestion(kind: .remove(subject), text: text)
    }

    private func askRemoveLeftovers(_ subject: PackSubject) {
        guard card(subject)?.hasLeftovers == true else { return }
        question = PackQuestion(kind: .removeLeftovers(subject), text: .key("mac.packs.remove_partial_confirm"))
    }

    /// The answer to `question`.
    @discardableResult
    func answer(_ yes: Bool) -> Task<Void, Never>? {
        guard let asked = question else { return nil }
        question = nil
        let pending = pendingImport
        pendingImport = nil
        guard yes else { return nil }
        switch asked.kind {
        case let .importOlder(subject):
            guard let pending, pending.questionID == asked.id, isIdle(subject) else { return nil }
            return installModel(subject, from: pending.package)
        case let .remove(subject):
            guard isIdle(subject) else { return nil }
            return remove(subject)
        case let .removeLeftovers(subject):
            guard isIdle(subject) else { return nil }
            return removeLeftovers(subject)
        }
    }

    /// No `.removed` event: there was no model, and one that came meanwhile is not touched.
    private func removeLeftovers(_ subject: PackSubject) -> Task<Void, Never> {
        start([subject], .checking) { [weak self] _ in
            guard let self, let model = subject.modelSubject else { return }
            do {
                let store = ModelStore(dataFolder: try await self.folder(), subject: model)
                try await packOffMain { try store.removeLeftovers() }
                self.updateCard(subject) { $0.note = nil }
            } catch {
                let text: LocalText
                if case let PackError.disk(code) = error {
                    text = .failure(.errno(code, path: self.removalPath(subject)))
                } else {
                    text = Self.text(for: error, subject: subject, importing: false)
                }
                self.notice = PackNotice(text: text)
            }
            await self.refresh()
        }
    }

    private func remove(_ subject: PackSubject) -> Task<Void, Never> {
        let activity = PackActivity.checking
        return start([subject], activity) { [weak self] _ in
            guard let self else { return }
            do {
                let data = try await self.folder()
                if case let .glossary(id) = subject, let row = self.row(id) {
                    let store = GlossaryStore(dataFolder: data, builtinFolder: self.application.builtinGlossaries)
                    try await packOffMain { try store.remove(source: row.source, target: row.target) }
                    self.update(id) { $0.note = nil }
                } else if let model = subject.modelSubject {
                    let store = ModelStore(dataFolder: data, subject: model)
                    try await packOffMain { try store.remove() }
                    self.updateCard(subject) { $0.note = nil; $0.remoteVersion = nil; $0.remoteName = "" }
                }
                await self.refresh()
                self.events?(.removed(subject))
            } catch {
                let text: LocalText
                if case let PackError.disk(code) = error {
                    text = .failure(.errno(code, path: self.removalPath(subject)))
                } else {
                    text = Self.text(for: error, subject: subject, importing: false)
                }
                self.notice = PackNotice(text: text)
                await self.refresh()
                // The record is gone also when some of the files stayed.
                if subject.modelSubject != nil, self.card(subject)?.installed == nil { self.events?(.removed(subject)) }
            }
        }
    }

    private func removalPath(_ subject: PackSubject) -> String {
        switch subject {
        case let .glossary(id): return "glossary/" + id + ".gloss"
        case .translator: return "translator"
        case let .voice(kind): return "local/" + kind.folderName
        case .ownVoice: return "local/" + SpeakerModel.folderName
        }
    }

    // MARK: Import from file

    /// The "Import from file…" button of a place: false while pressing it would do nothing. (The
    /// two voice models share the button, as on Windows; the Learning page has one for language packs
    /// and the translation model, offline.import_auto.)
    func canImport(_ place: PackImportPlace) -> Bool {
        if importing.contains(place) { return false }
        if place != .voice && place != .ownVoice && importing.contains(.learning) { return false }
        switch place {
        case .glossary: return true
        case .translator: return isIdle(.translator)
        case .voice: return VoiceModelKind.allCases.allSatisfy { isIdle(.voice($0)) }
        case .ownVoice: return isIdle(.ownVoice)
        case .uni: return false
        // A language pack can always be imported; the translator says it is busy when it is.
        case .learning: return !importing.contains(.glossary) && !importing.contains(.translator)
        }
    }

    /// The file the user chose with a page's "Import from file…": a .zip, a manifest, or a folder.
    /// What is imported is installed exactly as a download.
    @discardableResult
    func importPackage(_ url: URL, from place: PackImportPlace) -> Task<Void, Never>? {
        guard canImport(place) else { return nil }
        importing.insert(place)
        question = nil
        pendingImport = nil
        return Task { [weak self] in
            await self?.runImport(url, from: place)
            self?.importing.remove(place)
        }
    }

    private func say(_ text: LocalText) { notice = PackNotice(text: text) }

    /// Where a package of `kind` is imported, for "this is a … package; import it on …": the language
    /// packs' card, or the built-in model's card on the Learning or Voice input page
    /// (offline.place_*_web of Windows 1.8.2).
    static func place(of kind: PackImportPlace) -> LocalText {
        switch kind {
        case .glossary, .learning: return .key("offline.place_glossary")
        case .translator: return .key("offline.place_translator_web", named: ["0": .key("nav.learning")])
        case .voice: return .key("offline.place_voice_web", named: ["0": .key("nav.voice")])
        case .ownVoice: return .key("offline.place_own_voice_web", named: ["0": .key("nav.voice")])
        case .uni: return .key("offline.place_uni_web", named: ["0": .key("nav.playground")])
        }
    }

    /// The package in `package` is imported in another place than `place`.
    static func wrongKind(_ found: PackImportPlace) -> LocalText {
        .key("offline.wrong_kind", named: ["0": .key("offline.kind_" + found.rawValue), "1": place(of: found)])
    }

    private func runImport(_ url: URL, from place: PackImportPlace) async {
        let package: OfflinePackage
        let trust = self.trust
        do {
            package = try await packOffMain { try OfflinePackage.open(url, trust: trust) }
        } catch PackError.unreadable {
            return say(.key("offline.unreadable"))
        } catch PackError.ambiguous {
            return say(.key("mac.packs.pick_manifest"))
        } catch PackError.otherSystem {
            return say(.key("mac.packs.not_for_mac"))
        } catch {
            return say(.key("offline.invalid"))
        }
        let found = package.kind.place
        guard place.takes(found) else { return say(Self.wrongKind(found)) }
        if case .glossary = package.kind { return await importGlossaries(package) }

        let subject: PackSubject
        let plan: ModelPlan
        if case let .voice(kind) = package.kind, let manifest = package.voice {
            subject = .voice(kind)
            plan = ModelPlan(manifest)
        } else if package.kind == .ownVoice, let manifest = package.voice {
            subject = .ownVoice
            plan = ModelPlan(manifest)
        } else if let manifest = package.translator {
            subject = .translator
            plan = ModelPlan(manifest)
        } else {
            return
        }
        if let refusal = plan.refusal(appVersion: appVersion) {
            return say(Self.text(for: refusal, subject: subject, importing: true))
        }
        // A question that is open (Remove, asked while this package was read) is answered first:
        // another in its place would be answered by the buttons of the one on the screen.
        while question != nil {
            do { try await Task.sleep(nanoseconds: 50_000_000) } catch { return }
        }
        await refresh()
        if let problem, !ready { return say(problem) }
        guard isIdle(subject) else { return say(.key("mac.packs.busy")) }
        if let installed = card(subject)?.installed {
            // The same version again: nothing to do (it would replace the folder the model uses).
            if installed.version == plan.version { return say(.key("offline.same", args: [installed.shownVersion])) }
            if installed.version > plan.version {
                let asked = PackQuestion(kind: .importOlder(subject),
                                         text: .key("offline.older", args: [plan.shownVersion, installed.shownVersion]))
                pendingImport = (package, subject, asked.id)
                question = asked
                return
            }
        }
        await installModel(subject, from: package).value
    }

    /// Every pack of the package that this program reads and that is new here or newer than the
    /// installed one. Cancel on the pack being copied ends the whole import.
    private func importGlossaries(_ package: OfflinePackage) async {
        await refresh()
        if let problem, !ready { return say(problem) }
        var imported = 0
        var failed = 0
        var cancelled = false
        for remote in package.glossaries where remote.isUsable(appVersion: appVersion) {
            // What is newer than the installed pack is only known once no built-in one is being
            // copied. No suspension from here to `start`.
            while let running = seeding {
                await running.value
                await refresh()
            }
            guard let row = row(remote.id), row.activity == .idle,
                  row.installed.map({ $0.version < remote.version }) ?? true else { continue }
            let subject = PackSubject.glossary(row.id)
            update(row.id) { $0.note = nil; $0.noteIsGood = false }
            let task = start([subject], .importing(done: 0, total: remote.size)) { [weak self] token in
                guard let self else { return }
                do {
                    let data = try await self.folder()
                    let store = GlossaryStore(dataFolder: data, builtinFolder: self.application.builtinGlossaries)
                    let report = self.progressHandler(subject, token: token, importing: true)
                    let unchanged = self.sameFolder(data)
                    let freeBytes = self.downloader.freeBytes
                    try await packOffMain {
                        try store.prepare()
                        let path = store.downloadPath(remote)
                        try package.extract(remote.packFile, to: path, progress: report, freeBytes: freeBytes)
                        try await unchanged()
                        try store.install(path, source: row.source, target: row.target)
                    }
                    self.update(row.id) { $0.remote = remote }
                    imported += 1
                    self.events?(.installed(subject))
                } catch {
                    self.update(row.id) { $0.note = Self.text(for: error, subject: subject, importing: true) }
                    if !Task.isCancelled { failed += 1 }
                }
            }
            await task.value
            await refresh()
            // Also a Cancel that came too late for its own pack stops the ones after it.
            if task.isCancelled {
                cancelled = true
                break
            }
        }
        var text: [LocalText] = []
        if imported > 0 {
            text.append(.key("offline.packs_imported", args: [String(imported)]))
        } else if !cancelled {
            text.append(.key("offline.packs_none"))
        }
        if failed > 0 { text.append(.key("offline.packs_failed", args: [String(failed)])) }
        if cancelled { text.append(.key("offline.cancelled")) }
        say(.lines(text))
    }
}
