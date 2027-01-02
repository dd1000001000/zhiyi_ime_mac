// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings document as the window sees it, and how changes get to the input method.
//
//   confirmed   the configuration the backend last reported
//   document    what the window shows: confirmed plus every edit the user made (published)
//
// "Apply immediately": an edit changes `document` at once (the control does not wait) and a
// save is scheduled; edits made within `Timing.debounce` of each other go out as ONE merge patch
// (`MergePatch.diff(confirmed, document)`: an edit that is undone before the save sends nothing,
// two edits of one key send the last), and a key being dragged on never delays the save by more
// than `Timing.maxWait`. One save is in flight at a time, so the backend sees patches in the
// order the user made the edits.
//
// When a save ends, the window shows `confirmed` with the edits made since the save started on
// top (what the user changed after the patch was sent is a new request: it is kept and sent
// next). So when a save fails the keys it carried go back to what the backend has, and `failure`
// says what went wrong; when it succeeds they show the value the backend reports, which is how an
// engine that normalised a value (a page size out of range) shows up in the window.

import Combine
import Foundation

@MainActor
final class ConfigModel: ObservableObject {
    struct Timing: Sendable, Equatable {
        /// Quiet time before a save starts.
        var debounce: TimeInterval = 0.25
        /// A save starts at the latest this long after the first edit that is not saved yet.
        var maxWait: TimeInterval = 1.0
    }

    enum LoadState: Equatable {
        case notLoaded, loading, ready
        case failed(SettingsError)
    }

    struct Failure: Identifiable, Equatable {
        let id: Int
        let error: SettingsError
        /// The keys of the patch that was refused ("engine.page_size").
        let keys: [String]
    }

    @Published private(set) var document: JSONValue = .object([:])
    @Published private(set) var loadState: LoadState = .notLoaded
    @Published private(set) var failure: Failure?
    @Published private(set) var isSaving = false
    @Published private(set) var info = BackendInfo(version: "", build: "")
    /// How many saves have failed. Unlike `failure` it only counts saves, and dismissing the
    /// message does not change it: whoever flushes compares it before and after.
    private(set) var failedSaves = 0
    /// (laya.model_dir, laya.onnx) -> whether the app has that model. The app looks into the input
    /// method it is inside of (InputMethodHost); where that is not known nothing is greyed out.
    var contextModelCheck: (_ modelDirectory: String?, _ wholeGraph: String?) -> Bool = { _, _ in true }
    /// Whether the offline translator's controls can be used now: the input method has the program,
    /// the model is installed and nothing is being done with it (LearningController sets it).
    var translatorCheck: () -> Bool = { true }
    /// Translation is on, by a model or plugin that is there (LearningController sets it).
    var translatorUsable: () -> Bool = { true }
    /// What the voice input controls depend on (VoiceController sets it).
    var voiceGate: () -> VoiceGate = { VoiceGate() }
    /// The Models page's rows (ModelsController sets them): what a row shows, and what the person
    /// chose in it.
    var shownRole: ((ModelRole) -> String)?
    var chooseRole: ((ModelRole, String) -> Void)?
    /// The translation and voice switches of their pages (ModelsController.setFeature), and whether
    /// one can be used now (R3: on, or the choice can serve; ModelsController.canSwitchOn).
    var switchFeature: ((ModelFeature, Bool) -> Void)?
    var canSwitchOn: (ModelFeature) -> Bool = { _ in true }
    /// A plugin is being confirmed, imported or deleted: the rows wait.
    var modelsBusy: () -> Bool = { false }
    /// Called after the user changed a control (`request`, Core/PageLogic.swift): not for changes
    /// made elsewhere or by the program. The pages that try a model then take it from here.
    var edited: ((ConfigKey) -> Void)?

    let backend: any SettingsBackend
    let timing: Timing
    private let scheduler: any Scheduler

    private var confirmed: JSONValue = .object([:])
    /// The document as it was when the save in flight was sent (nil when none is).
    private var sentBase: JSONValue?
    private var timer: ScheduledWork?
    private var firstEditAt: TimeInterval?
    private var inFlight: Task<Void, Never>?
    private var failureCounter = 0

    init(backend: any SettingsBackend, scheduler: any Scheduler = MainScheduler(), timing: Timing = Timing()) {
        self.backend = backend
        self.scheduler = scheduler
        self.timing = timing
    }

    // MARK: Reading

    /// The value of `key`: the document's, else the default of the key.
    func value(_ key: ConfigKey) -> JSONValue {
        document.value(at: key.path) ?? ConfigSchema.spec(for: key)?.defaultValue ?? .null
    }

    func bool(_ dotted: String) -> Bool { value(ConfigKey(dotted)).boolValue ?? false }
    func string(_ dotted: String) -> String { value(ConfigKey(dotted)).stringValue ?? "" }
    func int(_ dotted: String) -> Int { value(ConfigKey(dotted)).intValue ?? 0 }
    func stringList(_ dotted: String) -> [String] {
        (value(ConfigKey(dotted)).arrayValue ?? []).compactMap(\.stringValue)
    }

    /// The patch the next save will send, nil when the window and the backend agree. The switch
    /// keys go together (SwitchKeys.completing), so do the numbers of the text before the caret
    /// (ModelRules.completing), and so do the languages and the input methods (InputMethods.completing).
    var pendingPatch: JSONValue? {
        var patch = MergePatch.diff(from: confirmed, to: document).map {
            InputMethods.completing(ModelRules.completing(SwitchKeys.completing($0, from: document), from: document),
                                    from: document)
        }
        // Values written even though the snapshot already shows them (setPunctuationKeys).
        for path in forced.sorted(by: { $0.joined(separator: ".") < $1.joined(separator: ".") }) {
            guard let value = document.value(at: path) else { continue }
            patch = (patch ?? .object([:])).setting(path, to: value)
        }
        return patch
    }

    /// Paths the next save sends whatever the snapshot says: Traditional's punctuation list while
    /// it only follows Simplified's (the snapshot has it, the user's file does not). A failed save
    /// drops them with the edit it carried.
    private var forced: Set<[String]> = []
    var hasUnsavedChanges: Bool { pendingPatch != nil }

    // MARK: Loading

    func load() async {
        loadState = .loading
        do {
            let snapshot = try await backend.loadConfig().strippingNulls()
            confirmed = snapshot
            document = snapshot
            loadState = .ready
            if let loaded = try? await backend.info() { info = loaded }
        } catch {
            loadState = .failed(Self.settingsError(error))
        }
    }

    /// When the window opens: what `load` got are the settings in force, without what was changed in
    /// default.json by hand since. The empty patch has the input method read the file
    /// (ConfigStore::read_hand_edits), so that a group sent whole (`pendingPatch`) does not put the old
    /// values back. Windows reads the file itself. A failure changes nothing.
    func takeHandEdits() async {
        guard loadState == .ready, let reply = try? await backend.applyPatch(.object([:])) else { return }
        receive(external: reply)
    }

    /// Reads the configuration again after something outside the window changed it (a backup was
    /// imported: settings/editor_backup.cc loads the configuration again). It is taken like a change
    /// made elsewhere (`receive`): edits not saved yet stay on top. A failure changes nothing (the
    /// change also arrives as a pushed snapshot).
    func reload() async {
        guard let snapshot = try? await backend.loadConfig() else { return }
        receive(external: snapshot)
    }

    /// Follows what the backend pushes (changes made elsewhere) until the task is cancelled.
    func observeBackend() async {
        for await snapshot in await backend.changes() {
            // A snapshot can be handed over after the task was cancelled (it was already on its way
            // or buffered): a cancelled follower applies nothing more.
            if Task.isCancelled { break }
            receive(external: snapshot)
        }
    }

    /// A configuration that did not come from this window. The edits that are not saved yet stay
    /// on top of it.
    ///
    /// A configuration that arrives while nothing is loaded (the input method was not running when
    /// the window opened, and now it is) is the load: the window shows it and can be edited.
    func receive(external snapshot: JSONValue) {
        let fresh = snapshot.strippingNulls()
        switch loadState {
        case .notLoaded, .failed:
            confirmed = fresh
            document = fresh
            loadState = .ready
            // `load` did not get this far: the version for the About page.
            Task { @MainActor [weak self] in
                if let loaded = try? await self?.backend.info() { self?.info = loaded }
            }
            return
        case .loading, .ready:
            break
        }
        let local = MergePatch.diff(from: confirmed, to: document)
        // The save in flight is part of "my edits": its base moves onto the new snapshot with them.
        if let base = sentBase {
            let sent = MergePatch.diff(from: confirmed, to: base)
            sentBase = sent.map { MergePatch.apply($0, to: fresh) } ?? fresh
        }
        confirmed = fresh
        document = local.map { MergePatch.apply($0, to: fresh) } ?? fresh
        scheduleSave()
    }

    // MARK: Editing

    /// Sets `key` to `value` and schedules the save. False, and nothing changes, when the key is
    /// not one a page edits, the value is not one the page may write, voice input would be turned
    /// on without its model (VoiceRules), or nothing is loaded yet.
    @discardableResult
    func set(_ key: ConfigKey, _ value: JSONValue) -> Bool {
        guard loadState == .ready, let spec = ConfigSchema.spec(for: key), spec.accepts(value),
              !VoiceRules.refuses(settingKey: key, to: value, in: document, gate: voiceGate) else { return false }
        var next = document
        let changes = [(key, value)] + ConfigRules.implied(settingKey: key, to: value, in: document)
        for (changedKey, changedValue) in changes {
            next = next.setting(changedKey.path, to: changedValue)
        }
        guard next != document else { return true }
        document = next
        scheduleSave()
        return true
    }

    @discardableResult
    func set(_ dotted: String, _ value: JSONValue) -> Bool { set(ConfigKey(dotted), value) }

    /// Writes the switch keys as one edit (they are not single keys of the schema: the rules over the
    /// whole set are SwitchKeys'). False, and nothing changes, when nothing is loaded.
    @discardableResult
    func setSwitchKeys(_ keys: SwitchKeys) -> Bool {
        guard loadState == .ready else { return false }
        let next = keys.writing(to: document)
        guard next != document else { return true }
        document = next
        scheduleSave()
        return true
    }

    /// Writes the Languages & input page's state (Core/InputRules.swift) as one edit: the methods
    /// whole when they changed, and the method in use of each language. False, and nothing changes,
    /// when nothing is loaded.
    @discardableResult
    func writeInput(_ state: InputState, before: InputState) -> Bool {
        guard loadState == .ready else { return false }
        let next = state.writing(to: document, comparedWith: before)
        guard next != document else { return true }
        document = next
        scheduleSave()
        return true
    }

    /// Writes the setup guide's languages and input methods as one edit: FirstRunLanguages.applying
    /// over the document, so "languages", "methods" and "shape_tables" go whole, made from the
    /// settings as the engine reads them now (an upgrading user's old flat keys stay what they
    /// mean). False, and nothing changes, when nothing is loaded, the choice is incomplete or the
    /// settings have languages already (set in Settings or by an earlier guide: they stay).
    @discardableResult
    func writeFirstRun(_ choice: FirstRunChoice, withHant: Bool) -> Bool {
        guard loadState == .ready, FirstRunLanguages.needed(document: document),
              let next = FirstRunLanguages.applying(choice, withHant: withHant, to: document) else { return false }
        if next != document {
            document = next
            scheduleSave()
        }
        return true
    }

    /// Writes what choosing a row of the Models page, a translation or voice switch, or a fallback
    /// says (ModelRules) as one edit, with none of the rules by which single controls move other keys
    /// (ModelRules is the one source of them). False, and nothing changes, when a value is not one the page may write or nothing is
    /// loaded.
    @discardableResult
    func writeModelChoice(_ changes: [(ConfigKey, JSONValue)]) -> Bool {
        guard loadState == .ready,
              changes.allSatisfy({ ConfigSchema.spec(for: $0.0)?.accepts($0.1) == true }) else { return false }
        var next = document
        for (key, value) in changes {
            // Not added to a file that never had it just to say what it says anyway.
            if next.value(at: key.path) == nil && ConfigSchema.spec(for: key)?.defaultValue == value { continue }
            next = next.setting(key.path, to: value)
        }
        guard next != document else { return true }
        let translatorWasOn = value(LearningKeys.translator) == .bool(true)
        let deviceBefore = value(LearningKeys.device)
        document = next
        scheduleSave()
        // Chosen to be used: the translator is tried.
        if (!translatorWasOn && value(LearningKeys.translator) == .bool(true)) || deviceBefore != value(LearningKeys.device) {
            edited?(LearningKeys.translator)
        }
        return true
    }

    /// Writes what choosing a skin or a built-in look says: the patch of its entry in
    /// `zhiyi-skin list` (skin, theme) with theme_follow_system, the skin of a mode while following
    /// the appearance (skin_light, skin_dark: "" for the built-in look), or "" for the keys that
    /// name a skin before it is removed. False, and nothing changes, for anything else or when
    /// nothing is loaded.
    @discardableResult
    func chooseSkin(_ patch: JSONValue) -> Bool {
        guard loadState == .ready, let members = patch.objectValue else { return false }
        var next = document
        for (name, chosen) in members {
            switch name {
            case "skin", "skin_light", "skin_dark":
                guard let id = chosen.stringValue, id.isEmpty || SchemeID.isValid(id) else { return false }
                // A file without it has none (config.cc): "" is not added just to say so.
                if id.isEmpty && document.value(at: [name]) == nil { continue }
            case "theme":
                guard ConfigSchema.themes.contains(chosen.stringValue ?? "") else { return false }
            case "theme_follow_system":
                guard let follow = chosen.boolValue else { return false }
                // A file without it does not follow the system, so false is only written over a true.
                if !follow && value(ConfigKey(name)) != .bool(true) { continue }
            default:
                return false
            }
            next = next.setting([name], to: chosen)
        }
        guard next != document else { return true }
        document = next
        scheduleSave()
        return true
    }

    /// The files of the skin or the scheme pack in use were replaced: the empty patch has the input
    /// method read them again (mac/bridge/README.md "User skins", "Input schemes").
    func reloadFiles() async {
        await flush()
        do {
            let reply = try await backend.applyPatch(.object([:]))
            receive(external: reply)
        } catch {
            report(error)
        }
    }

    /// Removes the user's value of `key`, so the default applies again.
    @discardableResult
    func reset(_ key: ConfigKey) -> Bool {
        guard loadState == .ready, let spec = ConfigSchema.spec(for: key) else { return false }
        var next = document.removing(key.path, pruneEmptyParents: false)
        for (otherKey, otherValue) in ConfigRules.implied(settingKey: key, to: spec.defaultValue, in: document) {
            next = next.setting(otherKey.path, to: otherValue)
        }
        guard next != document else { return true }
        document = next
        scheduleSave()
        return true
    }

    /// Replaces a language's punctuation list (punctuation.keys, punctuation.zh_hant.keys,
    /// punctuation.en.keys) and schedules the save; `hant` also writes Traditional's list (its
    /// first write, while it still follows Simplified's). Not keys of ConfigSchema (no control has
    /// them): the lists are composed by the punctuation table (Core/PunctuationLogic.swift), which
    /// keeps in them what the engine does not report. False, and nothing changes, when nothing is
    /// loaded.
    @discardableResult
    func setPunctuationKeys(_ items: [JSONValue], language: InputLanguage = .hans, hant: [JSONValue]? = nil) -> Bool {
        guard loadState == .ready else { return false }
        var next = document.setting(Punctuation.path(language), to: .array(items))
        if let hant, language != .hant { next = next.setting(Punctuation.path(.hant), to: .array(hant)) }
        // The snapshot shows Traditional's list even before the file has it: it is written anyway.
        let force = hant != nil || language == .hant
        if force { forced.insert(Punctuation.path(.hant)) }
        guard next != document || force else { return true }
        document = next
        scheduleSave()
        return true
    }

    func dismissFailure() { failure = nil }

    /// Reports a failure of something that is not a save (a button of a page).
    func report(_ error: Error, keys: [String] = []) {
        failureCounter += 1
        failure = Failure(id: failureCounter, error: Self.settingsError(error), keys: keys)
    }

    // MARK: Saving

    /// Saves now what is not saved and waits until nothing is in flight and nothing is unsaved:
    /// window close, quit. Each pass waits for one save (the one in flight, a save chained by it,
    /// or one started here for edits made while the last one was out, whose timer may still be
    /// running). There is no limit on the passes: a pass only follows a save that ended with new
    /// edits on top (a failed save reverts what it carried, a successful one confirms it), so it
    /// ends as soon as the user stops editing. A limit would return with edits unsaved. The loop
    /// must not test `hasUnsavedChanges`: when the user undoes the edit a save in flight carries,
    /// nothing is unsaved until that save ends and confirms the edit, then the undo is.
    func flush() async {
        timer?.cancel()
        timer = nil
        while true {
            startSave()
            guard let running = inFlight else { return }
            await running.value
        }
    }

    private func scheduleSave() {
        guard pendingPatch != nil else {
            timer?.cancel()
            timer = nil
            firstEditAt = nil
            return
        }
        let start = firstEditAt ?? scheduler.now
        firstEditAt = start
        let remaining = max(0, start + timing.maxWait - scheduler.now)
        timer?.cancel()
        timer = scheduler.schedule(after: min(timing.debounce, remaining)) { [weak self] in
            self?.timerFired()
        }
    }

    private func timerFired() {
        timer = nil
        startSave()
    }

    private func startSave() {
        guard inFlight == nil, loadState == .ready, let patch = pendingPatch else { return }
        timer?.cancel()
        timer = nil
        firstEditAt = nil
        isSaving = true
        sentBase = document
        forced = []
        inFlight = Task { @MainActor [weak self] in
            await self?.save(patch)
        }
    }

    private func save(_ patch: JSONValue) async {
        var failed: SettingsError?
        var reply: JSONValue?
        do {
            reply = try await backend.applyPatch(patch).strippingNulls()
        } catch {
            failed = Self.settingsError(error)
        }
        // What the user changed since the patch was sent stays; everything else is the backend's.
        let unsaved = sentBase.flatMap { MergePatch.diff(from: $0, to: document) }
        if let reply { confirmed = reply }
        document = unsaved.map { MergePatch.apply($0, to: confirmed) } ?? confirmed
        sentBase = nil
        if let failed {
            failedSaves += 1
            failureCounter += 1
            failure = Failure(id: failureCounter, error: failed,
                              keys: MergePatch.leafPaths(of: patch).map { $0.joined(separator: ".") })
        }
        inFlight = nil
        isSaving = false
        // Edits made while this save was in flight (or kept by a failure) go next, at once when
        // no timer is running for them.
        if pendingPatch == nil {
            timer?.cancel()
            timer = nil
            firstEditAt = nil
        } else if timer == nil {
            startSave()
        }
    }

    static func settingsError(_ error: Error) -> SettingsError {
        if let known = error as? SettingsError { return known }
        if error is CancellationError { return .timedOut }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return .errno(Int32(truncatingIfNeeded: ns.code)) }
        return .malformedReply(ns.localizedDescription)
    }
}
