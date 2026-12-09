// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Updates page does (settings/editor_update_panel.cc), without a view: the check when the
// window opens (update.notify) or by hand, the new version and its notes, the reminder with "skip
// this version", the download with progress and cancel, and the hand-over of the checked package to
// the system's installer. The installer is only opened, as when the user opens the file: it asks
// for what it needs, and nothing here runs it or has more rights than the window.
//
// Without a feed (this build has no release address or no key of the updates) the page says so, and
// nothing is requested, read or written. In the window the installer opens (--guide) nothing is
// requested unless the user asks for it.

import Combine
import Foundation

@MainActor
final class UpdateController: ObservableObject {
    enum Activity: Equatable, Sendable {
        case idle, checking, downloading, starting
    }

    /// The reminder shows this much of the notes (kPromptNotesLimit).
    static let promptNotesLimit = 600

    @Published private(set) var activity = Activity.idle
    @Published private(set) var status: LocalText?
    /// A release newer than this program, from the last check.
    @Published private(set) var release: UpdateRelease?
    /// Bytes of the release's package that are here.
    @Published private(set) var done: UInt64 = 0
    /// The reminder to show now.
    @Published private(set) var prompt: UpdateRelease?

    let currentVersion: String
    private let feed: (any UpdateFeed)?
    private let folders: UpdateFolders?
    /// Opens the package with the system's installer; false when it could not be opened.
    private let openInstaller: @MainActor (URL) async -> Bool
    /// What update.notify says now.
    private var notifies: @MainActor () -> Bool = { false }
    private var task: Task<Void, Never>?
    private var token = 0
    private var started = false
    private var checkedOnOpen = false
    private var prompted = false
    private var following: AnyCancellable?

    init(feed: (any UpdateFeed)?, currentVersion: String, folders: UpdateFolders?,
         openInstaller: @escaping @MainActor (URL) async -> Bool) {
        self.feed = feed
        self.currentVersion = currentVersion
        self.folders = folders
        self.openInstaller = openInstaller
    }

    var isAvailable: Bool { feed != nil && folders != nil }

    // MARK: Opening the window

    /// How the program was started, before `open`. With --guide it is the installer that opens it
    /// (mac/package/pkg/postinstall): installing asks nothing of the network that the user did not
    /// ask for, as for the language packs (PackController.opened). The next start checks as usual.
    func opened(arguments: [String]) {
        checksWhenOpened = !arguments.contains("--guide")
    }

    private var checksWhenOpened = true

    /// The window opened: what an update left behind, then the check when the configuration says so.
    func open(_ model: ConfigModel, router: Router) {
        if start() { router.select(.update) }
        follow(model)
    }

    /// The result of an update started from here. True when this program is the version that was
    /// being installed (the window then shows the Updates page).
    func start() -> Bool {
        guard !started, let feed, let folders else { return false }
        started = true
        var updated = false
        var state = folders.readState()
        if !state.pendingVersion.isEmpty {
            if state.pendingVersion == currentVersion {
                status = .key("update.updated", args: [currentVersion])
                updated = true
                folders.clean(product: feed.product)
            }
            // A newer one may still be in the installer, which this window does not watch; anything
            // else did not come.
            if ReleaseVersion.compare(state.pendingVersion, currentVersion) != 1 {
                state.pendingVersion = ""
                folders.writeState(state)
            }
        }
        folders.cleanInstalled(product: feed.product, current: currentVersion)
        return updated
    }

    /// The check on opening happens once, when the configuration is first there: it is what says
    /// whether the user wants it. While the input method does not answer, nothing is requested.
    func follow(_ model: ConfigModel) {
        notifies = { model.bool("update.notify") }
        // @Published hands the new state over before the property changes; the document is already in
        // place (ConfigModel.load and receive set it first).
        following = model.$loadState.sink { [weak self] state in
            guard state == .ready else { return }
            MainActor.assumeIsolated { self?.checkOnOpen() }
        }
    }

    private func checkOnOpen() {
        guard checksWhenOpened, !checkedOnOpen, isAvailable else { return }
        checkedOnOpen = true
        if notifies() { check(automatic: true) }
    }

    // MARK: Checking

    /// An automatic check is quiet: only a check by hand says that nothing is new or what failed.
    @discardableResult
    func check(automatic: Bool = false) -> Task<Void, Never>? {
        guard let feed, folders != nil, activity == .idle else { return nil }
        activity = .checking
        if !automatic { status = .key("update.checking") }
        let work = Task { [weak self] in
            let result: Result<UpdateRelease, Error>
            do { result = .success(try await packOffMain { try await feed.latest() }) }
            catch { result = .failure(error) }
            self?.checked(result, automatic: automatic, host: feed.host)
        }
        task = work
        return work
    }

    private func checked(_ result: Result<UpdateRelease, Error>, automatic: Bool, host: String) {
        activity = .idle
        task = nil
        if case let .success(latest) = result, ReleaseVersion.isNewerRelease(latest.version, than: currentVersion) {
            if release != latest { done = 0 }
            release = latest
            status = .key("update.available_status", args: [latest.version])
            if automatic, notifies(), !prompted, folders?.readState().skippedVersion != latest.version {
                prompted = true
                prompt = latest
            }
            return
        }
        if automatic { return }
        switch result {
        case .success:
            release = nil  // a release that was taken back is not offered any more
            done = 0
            status = .key("update.latest")
        case let .failure(error):
            switch error as? PackError {
            case .notFound: status = Self.hosted("update.not_found", "mac.update.not_found_host", host)
            case .invalid: status = .key("update.invalid")
            default: status = Self.hosted("update.network_failed", "mac.update.network_failed_host", host)
            }
        }
    }

    /// The Windows texts name GitHub; releases elsewhere are named by their server.
    private static func hosted(_ github: String, _ other: String, _ host: String) -> LocalText {
        host == "GitHub" ? .key(github) : .key(other, args: [host])
    }

    /// The line under the reminder switch: what is asked when Settings opens with it on. The
    /// language packs come from GitHub whatever the application's releases are.
    var notifyHint: LocalText {
        // Without releases of its own the switch is about the language packs only.
        guard isAvailable else { return .key("mac.update.notify_hint_packs") }
        return Self.hosted("update.notify_hint", "mac.update.notify_hint_host", feed?.host ?? "GitHub")
    }

    var releasePage: URL? { release.flatMap { feed?.page(for: $0) } }

    // MARK: The reminder

    /// "Remind me later" (and Escape).
    func later() { prompt = nil }

    /// This version is not announced again; a check still shows it.
    func skip() {
        guard let prompted = prompt, let folders else { return }
        prompt = nil
        var state = folders.readState()
        state.skippedVersion = prompted.version
        folders.writeState(state)
    }

    /// "Update now" of the reminder.
    @discardableResult
    func updateNow() -> Task<Void, Never>? {
        prompt = nil
        return download()
    }

    // MARK: Downloading and installing

    private static func megabytes(_ bytes: UInt64) -> String { String(format: "%.1f", Double(bytes) / (1024 * 1024)) }

    private func downloadingText(_ release: UpdateRelease) -> LocalText {
        .key("update.downloading", args: [Self.megabytes(done), Self.megabytes(release.size)])
    }

    /// The button of the new version: Update now, or Cancel while it downloads.
    func press() {
        if activity == .downloading { cancel() } else { download() }
    }

    /// Fetches the package, checks it and opens it.
    @discardableResult
    func download() -> Task<Void, Never>? {
        guard let feed, let folders, let release, activity == .idle else { return nil }
        activity = .downloading
        status = downloadingText(release)
        token += 1
        let mine = token
        let product = feed.product
        let progress: PackProgressHandler = { [weak self] done, total in
            Task { @MainActor in
                guard let self, self.token == mine, self.activity == .downloading else { return }
                self.done = done
                self.status = done >= total ? .key("update.verifying") : self.downloadingText(release)
            }
        }
        let work = Task { [weak self] in
            do {
                let package = try await packOffMain { () -> URL in
                    let destination = try folders.prepare(release, product: product)
                    try await feed.download(release, to: destination, progress: progress)
                    guard try folders.verify(destination, is: release) else {
                        PackFiles.remove(destination)
                        throw PackError.invalid
                    }
                    return destination
                }
                if Task.isCancelled { throw PackError.cancelled }
                await self?.handOver(package, release, folders)
            } catch {
                self?.failed(error)
            }
        }
        task = work
        return work
    }

    /// Stops a download; what is here stays and is continued the next time.
    func cancel() {
        if activity == .downloading { task?.cancel() }
    }

    private func failed(_ error: Error) {
        activity = .idle
        task = nil
        switch error as? PackError {
        case .cancelled: status = .key("update.cancelled")
        case .invalid:
            done = 0
            status = .key("update.verify_failed")
        case .disk: status = .key("update.disk_failed")
        case .busy: status = .key("mac.packs.busy")
        default:
            status = .key(error is CancellationError ? "update.cancelled" : "update.download_failed")
        }
    }

    private func handOver(_ package: URL, _ release: UpdateRelease, _ folders: UpdateFolders) async {
        activity = .starting
        done = release.size
        status = .key("update.starting")
        // Remembered first: the installer ends this program, and the next start reports the update.
        var state = folders.readState()
        state.pendingVersion = release.version
        folders.writeState(state)
        if await openInstaller(package) {
            status = .key("mac.update.installer_opened")
        } else {
            state = folders.readState()
            state.pendingVersion = ""
            folders.writeState(state)
            status = .key("update.launch_failed")
        }
        activity = .idle
        task = nil
    }
}
