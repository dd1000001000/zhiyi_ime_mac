// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Models page does (settings/web_api_models.cc), without a view: the five rows and what
// choosing in them does, the consent asked of the input method before a plugin is chosen, and the
// installed plugins (import, replace or keep both, delete, reload, their status). Since Windows
// 1.8.2 (notes 19) the rows only choose which model serves: they list what can be used, a chosen
// plugin that is gone stays listed with "Fix" (R2, R6), and the translation and voice switches are on
// the Learning and Voice input pages, which call `setFeature` here. A download never chooses a model
// nor turns a switch on (R5); a chosen built-in model that is removed hands over to another
// downloaded one or turns its feature off (R6). The rules are ModelRules.swift, the requests
// PluginClient.swift; the downloads are PackController's, with VoiceController and
// LearningController for the voice and translation models. Which model serves a function of 高级模型
// (Windows 1.9.4) is chosen by the same rules, in rows on its own page (`ownRow`); what follows from it
// for the function is AdvancedController's. The views are App/ModelsPage.swift and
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
    /// "Not chosen": the chosen built-in model is not downloaded. Shown, never chosen.
    var placeholder = false
    /// The chosen plugin, gone or no longer usable: shown, with "Fix" beside the row.
    var gone = false
    var id: String { value }
}

/// What a row shows (the rows of view.models in web_api_models.cc).
struct ModelRowState: Equatable, Sendable {
    /// The choice (row_value).
    var value: String
    var items: [RoleItem]
    /// The choice's name: the built-in model's short name or the plugin's label.
    var text: LocalText
    /// The choice can serve (value_usable).
    var usable: Bool
    /// How many entries can be chosen.
    var usableCount: Int
    /// The translation and voice rows' switch (feature_on); true for the word rows.
    var on: Bool
    /// The chosen plugin is gone or cannot serve (R2): "missing" and "Fix".
    var gone: Bool
    /// The chosen built-in model is not downloaded.
    var notChosen: Bool
    /// A plugin is chosen (row_plugin), served now or kept while the switch is off.
    var hasPlugin: Bool

    /// Nothing can serve: no menu, the row says so (R1).
    var none: Bool { !gone && usableCount == 0 }
    /// One choice: its name, no menu.
    var plain: Bool { !none && !gone && !notChosen && usableCount <= 1 }
}

/// "Which model" under a function of 高级模型 (own_row of web_api_models.cc).
struct OwnModelRowState: Equatable, Sendable {
    var value: String
    var items: [RoleItem]
    /// The Models page has the same plugin for it.
    var note: LocalText?
    /// There is something to choose, or something was chosen.
    var shown: Bool { items.count > 1 }
}

/// A line under the translation or voice row, or under "Now using" on their pages: what cannot work
/// now, and where that is fixed.
struct ModelRowNote: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// "Fix" (R6).
        case fix
        /// "Go" to a page and a row of it.
        case go(SettingsPage, anchor: String)
    }

    var text: LocalText
    var action: Action?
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
    /// The row whose plugin is being confirmed.
    @Published private(set) var choosing: ModelRole?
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
    /// What changed by itself or what to do next, for the translation or voice feature: a removed
    /// model's replacement (R6), a download that is not chosen yet (R5). Shown on its page and row
    /// until the next one.
    @Published private(set) var featureNotes: [ModelFeature: ModelRowNote] = [:]

    /// Another model was chosen for a function of 高级模型, or a plugin that served some is gone
    /// (AdvancedController.follow).
    var ownModelChosen: (@MainActor (ModelRole) -> Void)?
    var ownModelGone: (@MainActor ([ModelRole]) async -> Void)?

    /// The translation has another plugin, or none: the Learning page drops the languages it lacks.
    var translatorChosen: (@MainActor () -> Void)?

    private var listing = 0
    /// The last empty patch after a model came or went (the tests wait for it).
    private(set) var reloading: Task<Void, Never>?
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
        model.switchFeature = { [weak self] feature, on in self?.setFeature(feature, on: on) }
        model.canSwitchOn = { [weak self] feature in self?.canSwitchOn(feature) ?? true }
        model.modelsBusy = { [weak self] in self?.busy == true }
        let before = packs.events
        packs.events = { [weak self] event in
            before?(event)
            self?.handle(event)
        }
    }

    // MARK: The rows

    func shown(_ role: ModelRole) -> String { ModelRules.value(role, in: model.document) }

    private func card(_ subject: PackSubject) -> ModelCard? { packs.card(subject) }
    private func canRun(_ role: ModelRole) -> Bool {
        role == .translate ? hasTranslator : role == .voice ? voice.available : true
    }

    /// The built-in model `value` is downloaded (builtin_installed). Until the data folder is read
    /// nothing is said to be missing.
    func builtinInstalled(_ value: String) -> Bool {
        guard let subject = RoleValue.subject(of: value) else { return false }
        return !packs.ready || card(subject)?.installed != nil
    }

    /// The plugin `id` can serve `role` (plugin_offers): valid, offering it, on an input method that
    /// runs plugins. Until the list is read nothing is said to be missing.
    func pluginOffers(_ role: ModelRole, _ id: String) -> Bool {
        guard loaded else { return true }
        return service.available && plugins.contains { $0.id == id && $0.valid && $0.declares.contains(role.capability) }
    }

    /// A chosen plugin that is not on this Mac: the input method uses the built-in model in its place.
    func isGone(_ id: String) -> Bool { loaded && !plugins.contains { $0.id == id } }

    /// A usable choice (value_usable, 3.1): a downloaded built-in model this input method can run, or
    /// a plugin the row can use.
    func valueUsable(_ role: ModelRole, _ value: String) -> Bool {
        if let id = RoleValue.plugin(of: value) { return pluginOffers(role, id) }
        if !role.hasBuiltinModels { return value == RoleValue.builtin }
        return canRun(role) && builtinInstalled(value)
    }

    /// The name of the plugin `id`; two of one name are told apart by their ids.
    func label(_ id: String) -> LocalText {
        guard let row = plugins.first(where: { $0.id == id }) else {
            return loaded ? .key("plugins.missing", args: [id]) : .literal(id)
        }
        let name = row.valid && !row.name.isEmpty ? row.name : row.id
        let twins = plugins.filter { $0.id != id && $0.valid && $0.name == name }
        return .literal(twins.isEmpty ? name : "\(name) (\(id))")
    }

    private static func titleKey(of value: String) -> String? {
        switch value {
        case RoleValue.translator: return "models.row_translator"
        case RoleValue.senseVoice: return "models.row_sensevoice"
        case RoleValue.qwen: return "models.row_qwen"
        default: return nil
        }
    }

    /// What a row says it uses (choice_label): the built-in model's short name or the plugin's label.
    func choiceLabel(_ role: ModelRole, _ value: String) -> LocalText {
        if let key = Self.titleKey(of: value) { return .shortName(.key(key)) }
        if value == RoleValue.builtin && !role.hasBuiltinModels { return .key("models.builtin") }
        return label(value)
    }

    private func builtinItem(_ value: String) -> RoleItem {
        var title = LocalText.key(Self.titleKey(of: value) ?? "models.builtin")
        if packs.ready, let subject = RoleValue.subject(of: value), let card = card(subject), let installed = card.installed {
            let state: LocalText
            if card.hasUpdate, let remote = card.remoteVersion {
                state = .key("models.row_update", args: [String(installed.version), String(remote)])
            } else {
                state = .key("models.row_installed", args: [String(installed.version)])
            }
            title = .joined([title, state], separator: " · ")
        }
        return RoleItem(value: value, title: title)
    }

    /// The menu of a row (row_items, R1): what can be used (the word rows' built-in model, the
    /// downloaded built-in models this input method runs, the plugins offering the row), then the
    /// choice when it cannot be used: "Not chosen" for a built-in model that is not downloaded, the
    /// chosen plugin marked missing.
    func items(_ role: ModelRole) -> [RoleItem] {
        var out: [RoleItem]
        switch role {
        case .translate:
            out = canRun(role) && builtinInstalled(RoleValue.translator) ? [builtinItem(RoleValue.translator)] : []
        case .voice:
            out = canRun(role) ? [RoleValue.senseVoice, RoleValue.qwen].filter(builtinInstalled).map(builtinItem) : []
        default:
            out = [RoleItem(value: RoleValue.builtin, title: .key("models.builtin"))]
        }
        if service.available {
            // 高级选词 or 高级联想 beside the same plugin on the Models page would change nothing.
            let twin = ModelRules.sameAsModelsPage(role, in: model.document) ? nil : role.modelsPageTwin.map(shown)
            out += plugins.filter { $0.valid && $0.declares.contains(role.capability) && $0.id != twin }
                .map { RoleItem(value: $0.id, title: label($0.id)) }
        }
        let chosen = shown(role)
        if !out.contains(where: { $0.value == chosen }) {
            if role.hasBuiltinModels && RoleValue.isBuiltinModel(chosen) {
                out.append(RoleItem(value: chosen, title: .key("models.not_chosen"), placeholder: true))
            } else {
                out.append(RoleItem(value: chosen, title: .key("plugins.missing", args: [chosen]), gone: true))
            }
        }
        return out
    }

    /// The row as the page shows it.
    func row(_ role: ModelRole) -> ModelRowState {
        let value = shown(role)
        let items = items(role)
        let builtin = RoleValue.isBuiltinModel(value)
        let usable = valueUsable(role, value)
        return ModelRowState(value: value, items: items, text: choiceLabel(role, value), usable: usable,
                             usableCount: items.filter { !$0.placeholder && !$0.gone }.count,
                             on: role.feature.map { ModelRules.featureOn($0, in: model.document) } ?? true,
                             gone: role.hasBuiltinModels && !builtin && !usable,
                             notChosen: role.hasBuiltinModels && builtin && !builtinInstalled(value),
                             hasPlugin: RoleValue.plugin(of: value) != nil)
    }

    /// The number of the row's plugin can be chosen (context_enabled): there is a plugin, and it is not
    /// asked with the Models page's number.
    func choosesContext(_ role: ModelRole) -> Bool {
        role.contextKey != nil && RoleValue.plugin(of: shown(role)) != nil && !ModelRules.sameAsModelsPage(role, in: model.document)
    }

    private func contextNumber(_ key: ConfigKey) -> Int { ModelRules.contextStep(model.value(key).intValue ?? 0) }

    /// The row's explanation, and what its number does.
    func rowNotes(_ role: ModelRole) -> [LocalText] {
        var out: [LocalText] = [.key(role.hintKey)]
        // Why a built-in model is not offered.
        if !canRun(role) {
            out.append(.key(role == .voice ? "mac.voice.no_recognizer" : "mac.learning.no_translator"))
        }
        if let key = role.contextKey, choosesContext(role) { out.append(ModelRules.contextNote(contextNumber(key))) }
        return out
    }

    // MARK: The functions of 高级模型

    func ownRow(_ role: ModelRole) -> OwnModelRowState {
        OwnModelRowState(value: shown(role), items: items(role),
                         note: ModelRules.sameAsModelsPage(role, in: model.document) ? .key("playground.uni.same_model") : nil)
    }

    /// Why the plugin chosen for a function does not work (own_problem); nil when nothing is known
    /// against it.
    func ownProblem(_ role: ModelRole) -> LocalText? {
        guard loaded, let id = RoleValue.plugin(of: shown(role)) else { return nil }
        if isGone(id) { return .key("playground.uni.own_missing") }
        guard pluginOffers(role, id), let plugin = plugins.first(where: { $0.id == id }) else {
            return .key("playground.uni.own_unusable")
        }
        let entry = service.plugins.value(at: [id])
        let state = entry?.value(at: ["state"])?.stringValue ?? ""
        if !plugin.recorded || state == "needs_consent" || (role.sendsAfter && !plugin.afterRecorded) {
            return .key("playground.uni.own_unconfirmed")
        }
        if state == "disabled" { return .key("playground.uni.own_stopped") }
        return ModelRules.trouble(entry, role)
    }

    /// The page and rows a feature's switch and built-in models are on (PLACE of models.js).
    private static func place(_ feature: ModelFeature) -> (page: SettingsPage, models: String, on: String) {
        feature == .translate ? (.learning, "translator-builtin", "translator-switch") : (.voice, "voice-models", "voice-enable")
    }

    /// Under the translation or voice row of the Models page (paintRow): a missing plugin and "Fix",
    /// nothing usable, the built-in model not downloaded, the switch off; each with where to go.
    func rowWarnings(_ role: ModelRole) -> [ModelRowNote] {
        guard let feature = role.feature else { return [] }
        let row = row(role)
        let place = Self.place(feature)
        let name = feature == .translate ? "translate" : "voice"
        var out: [ModelRowNote] = []
        if row.gone {
            out.append(ModelRowNote(text: .key("models.gone_hint"), action: .fix))
        } else if row.none {
            out.append(ModelRowNote(text: .key("models.none_usable_" + name), action: .go(place.page, anchor: place.models)))
        } else if row.notChosen {
            out.append(ModelRowNote(text: .key("models.builtin_not_downloaded"), action: .go(place.page, anchor: place.models)))
        }
        if !row.on && !row.none {
            out.append(ModelRowNote(text: .key("models.feature_off_" + name), action: .go(place.page, anchor: place.on)))
        }
        return out
    }

    /// "Now using: X" on the Learning, Voice input and General pages (paintUsing), with "(missing)"
    /// or "(not downloaded)".
    func usingText(_ role: ModelRole) -> LocalText {
        let row = row(role)
        // The label of a plugin that is not there says so itself: with the mark, its id alone.
        let listed = !row.gone || plugins.contains { $0.id == row.value }
        let now = LocalText.filled("models.now_using", [listed ? row.text : .literal(row.value)])
        if row.gone { return .joined([now, .key("models.missing_mark")], separator: "") }
        if row.notChosen { return .joined([now, .key("models.not_downloaded_mark")], separator: "") }
        return now
    }

    /// What the translation or voice choice cannot do, under "Now using" (paintUsing).
    func usingHints(_ role: ModelRole) -> [ModelRowNote] {
        let row = row(role)
        let translate = role == .translate
        var out: [ModelRowNote] = []
        if row.gone {
            out.append(ModelRowNote(text: .key("models.gone_hint"), action: .fix))
        } else if !row.usable && row.usableCount == 0 {
            out.append(ModelRowNote(text: .key(translate ? "models.need_download_translate" : "models.need_download_voice")))
        } else if !row.usable {
            out.append(ModelRowNote(text: .key("models.builtin_not_downloaded")))
        }
        if row.hasPlugin && !row.gone {
            out.append(ModelRowNote(text: .key(translate ? "models.plugin_private_translate" : "models.plugin_private_voice")))
        }
        return out
    }

    /// The General page's "Now using: word choice X · sentences Y · next words Z", and which of the
    /// first two a plugin has (general.js update: models.plugin_owns_laya).
    var usingLaya: LocalText {
        .filled("models.now_using_laya", [choiceLabel(.rank, shown(.rank)), choiceLabel(.compose, shown(.compose)),
                                          choiceLabel(.next, shown(.next))])
    }

    var pluginOwnsLaya: LocalText? {
        var ids: [String] = []
        for role in [ModelRole.rank, .compose] {
            if let id = RoleValue.plugin(of: shown(role)), !ids.contains(id) { ids.append(id) }
        }
        guard !ids.isEmpty else { return nil }
        var names: [LocalText] = []
        for (index, id) in ids.enumerated() {
            if index > 0 { names.append(.key("models.name_sep")) }
            names.append(label(id))
        }
        return .filled("models.plugin_owns_laya", [.joined(names, separator: "")])
    }

    /// "A row with a plugin does not switch to the built-in model": nil without a plugin serving a
    /// row (serving_plugin: none in a row switched off, Windows 1.9.1).
    var fallbackText: LocalText? {
        let document = model.document
        let parts = ModelRole.modelsPage.filter { role in
            ModelRules.plugin(role, in: document).map { !isGone($0) } ?? false && !ModelRules.rowOff(role, in: document)
        }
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

    /// The plugin that translates now (the built-in model does not run then).
    var translateProvider: LocalText? {
        ModelRules.plugin(.translate, in: model.document).map {
            isGone($0) ? .key("playground.uni.own_missing") : .filled("models.plugin_provides_translate", [label($0)])
        }
    }
    /// The plugin, whether it recognizes while the person speaks, and its limit when that is
    /// shorter than the longest recording (web_api_models.cc voice_view). The chosen plugin, also
    /// while voice input is off.
    var voiceProvider: LocalText? {
        guard let id = RoleValue.plugin(of: shown(.voice)) else { return nil }
        if isGone(id) { return .key("playground.uni.own_missing") }
        let row = plugins.first { $0.id == id && $0.valid }
        let mode = LocalText.key(row?.voiceStream == true ? "models.voice_mode_stream" : "models.voice_mode_final")
        let line = LocalText.filled("models.plugin_provides_voice", [label(id), mode])
        let longest = model.document.value(at: ["voice", "max_seconds"])?.intValue ?? 120
        guard let limit = row?.voiceMaxSeconds, limit < longest else { return line }
        return .joined([line, .filled("models.voice_plugin_max", [.literal(String(limit))])], separator: " ")
    }

    // MARK: Choosing

    /// A row was changed. Only what the menu lets choose is taken ("Not chosen" and a missing plugin
    /// are shown, not chosen again); a built-in model is written at once, a plugin is confirmed by the
    /// person first. Only the choice changes (R7): the switches stay.
    func choose(_ role: ModelRole, _ value: String) {
        guard model.loadState == .ready, !busy, question == nil, value != shown(role),
              let item = items(role).first(where: { $0.value == value }), !item.placeholder, !item.gone,
              !role.isAdvanced || model.value(AdvancedKeys.enable) == .bool(true) else { return }
        say(nil)
        if let id = RoleValue.plugin(of: value) {
            // Marked busy here, so a second choice does not start before the first has asked.
            busy = true
            work = Task { await self.choosePlugin(role, id) }
        } else {
            write(role, value)
        }
    }

    /// Writes the choice of a row (write_row): the plugin of a word row or a function, or the translation and voice
    /// rows' choice alone (write_choice; the built-in translator chosen while translation is on is
    /// tried by LearningController, through ConfigModel.edited).
    private func write(_ role: ModelRole, _ value: String) {
        let translator = RoleValue.plugin(of: shown(.translate))
        defer { if RoleValue.plugin(of: shown(.translate)) != translator { translatorChosen?() } }
        if let feature = role.feature {
            model.writeModelChoice(ModelRules.writingChoice(feature, value, in: model.document,
                                                            defaultDevice: ConfigSchema.translatorDevices[0]).edits)
        } else {
            model.writeModelChoice(ModelRules.wordRowChanges(choosing: value, for: role, in: model.document))
        }
        if role.isAdvanced { ownModelChosen?(role) }
    }

    /// "Use this" on the Voice input page: only the choice of the voice row.
    func useVoiceModel(_ kind: VoiceModelKind) { choose(.voice, RoleValue.voice(kind)) }

    /// The translation or voice switch of its page (set_feature_enabled). Turning it on is refused
    /// while the choice cannot serve (R3: `canSwitchOn`); off keeps a chosen plugin paused.
    @discardableResult
    func setFeature(_ feature: ModelFeature, on: Bool) -> Bool {
        guard model.loadState == .ready, !busy else { return false }
        if on == ModelRules.featureOn(feature, in: model.document) { return true }
        if on && !canSwitchOn(feature) { return false }
        let change = ModelRules.settingFeature(feature, on: on, in: model.document,
                                               defaultDevice: ConfigSchema.translatorDevices[0])
        return model.writeModelChoice(change.edits)
    }

    /// The switch can be turned on: it is on, or the choice can serve (R3).
    func canSwitchOn(_ feature: ModelFeature) -> Bool {
        ModelRules.featureOn(feature, in: model.document) || valueUsable(feature.role, shown(feature.role))
    }

    /// "Fix" beside a chosen plugin that is gone (R2, R6): another downloaded built-in model, or the
    /// feature off with the built-in model chosen.
    func fix(_ role: ModelRole) {
        guard let feature = role.feature, !busy else { return }
        let value = shown(role)
        guard !RoleValue.isBuiltinModel(value), !valueUsable(role, value) else { return }
        fallBack(feature, from: value)
    }

    /// R6 for the feature whose choice `gone` cannot serve any more (fall_back): its own keys only
    /// (R8), saved at once. The note says what happened; nothing when nothing changed (the translator
    /// removed while translation was off).
    private func fallBack(_ feature: ModelFeature, from gone: String) {
        let change = ModelRules.fallingBack(feature, in: model.document,
                                               defaultDevice: ConfigSchema.translatorDevices[0]) { [weak self] value in
            value != gone && (self.map { $0.canRun(feature.role) && $0.builtinInstalled(value) } ?? false)
        }
        guard !change.edits.isEmpty, model.writeModelChoice(change.edits) else { return }
        let note: LocalText
        if change.to.isEmpty {
            note = .key(feature == .translate ? "models.fallback_off_translate" : "models.fallback_off_voice")
        } else {
            var text = LocalText.filled("models.switched_to", [choiceLabel(feature.role, change.to)])
            if change.to == RoleValue.senseVoice { text = .joined([text, .key("models.switched_no_live")], separator: "") }
            note = text
        }
        featureNotes[feature] = ModelRowNote(text: note)
    }

    /// A built-in model arrived or went (PackEvent). Removed while chosen: R6. Downloaded or
    /// imported: nothing is chosen and no switch moves (R5); the page says what is left to do.
    private func handle(_ event: PackEvent) {
        changed(event)
        reloadService(after: event)
    }

    /// The input method looks at the models again: a file that came or went is no change of a setting.
    private func reloadService(after event: PackEvent) {
        let subject: PackSubject
        switch event {
        case let .installed(what), let .removed(what): subject = what
        }
        guard subject.modelSubject != nil, model.loadState == .ready else { return }
        reloading = Task { [model] in await model.reloadFiles() }
    }

    private func changed(_ event: PackEvent) {
        switch event {
        case let .removed(subject):
            guard let value = Self.value(of: subject), let feature = Self.feature(of: subject),
                  shown(feature.role) == value else { return }
            fallBack(feature, from: value)
        case let .installed(subject):
            guard let value = Self.value(of: subject), let feature = Self.feature(of: subject) else { return }
            let on = ModelRules.featureOn(feature, in: model.document)
            let role = feature.role
            if shown(role) == value {
                featureNotes[feature] = on ? nil : ModelRowNote(text: .key("models.downloaded_switch_on_only"))
            } else if !valueUsable(role, shown(role)) {
                let text = LocalText.key("models.downloaded_choose")
                featureNotes[feature] = ModelRowNote(text: on ? text : .joined([text, .key("models.downloaded_switch_on")], separator: ""),
                                                     action: .go(.models, anchor: "model-" + role.rawValue))
            } else {
                featureNotes[feature] = nil
            }
        }
    }

    /// Takes the note of `feature` away (its page was left, or it was read).
    func dismissNote(_ feature: ModelFeature) { featureNotes[feature] = nil }

    private static func value(of subject: PackSubject) -> String? {
        switch subject {
        case .translator: return RoleValue.translator
        case let .voice(kind): return RoleValue.voice(kind)
        case .glossary, .ownVoice: return nil
        }
    }

    private static func feature(of subject: PackSubject) -> ModelFeature? {
        switch subject {
        case .translator: return .translate
        case .voice: return .voice
        case .glossary, .ownVoice: return nil
        }
    }

    private func choosePlugin(_ role: ModelRole, _ id: String) async {
        defer { busy = false; waiting = false; choosing = nil }
        busy = true
        choosing = role
        do {
            let job = try await confirm(id, after: role.sendsAfter)
            guard succeeded(job, "confirm", id) else {
                await refresh()
                return
            }
            // The second question, for the microphone: when voice input is the plugin's (or becomes).
            if job.result.value(at: ["voice_ack_needed"]) == .bool(true),
               role == .voice || RoleValue.plugin(of: shown(.voice)) == id {
                let voiceJob = try await finish(client.start("confirm_voice", ["id": .string(id)]))
                if !succeeded(voiceJob, "confirm_voice", id) && role == .voice {
                    await refresh()
                    return
                }
            }
            write(role, id)
        } catch {
            report(error, "confirm", id)
        }
        await refresh()
    }

    // MARK: Jobs

    /// The consent for `id`. `after`: it is to get the text after the caret too, also when it is chosen
    /// for that already; one that does not say so is asked for again.
    private func confirm(_ id: String, after: Bool = false) async throws -> PluginJob {
        let after = after || ModelRole.advanced.contains { $0.sendsAfter && ModelRules.plugin($0, in: model.document) == id }
        return try await finish(client.start("confirm", ["id": .string(id), "after": .bool(after)]))
    }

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

    /// The rows the plugin `id` (nil: the built-in models) is chosen for (used_for); a row whose
    /// switch is off says so ("Translation (off)"), the word rows by their General page switches
    /// since Windows 1.9.1 (issue #95, row_off). A plugin's functions of 高级模型 too; its own files are
    /// not this page's.
    private func usedFor(_ id: String?) -> [LocalText] {
        let document = model.document
        var out: [LocalText] = []
        for role in id == nil ? ModelRole.modelsPage : ModelRole.allCases {
            let value = shown(role)
            let uses: Bool
            if let id {
                uses = RoleValue.plugin(of: value) == id
            } else if role.hasBuiltinModels {
                uses = RoleValue.isBuiltinModel(value) && packs.ready && builtinInstalled(value)
            } else {
                uses = value == RoleValue.builtin
            }
            guard uses else { continue }
            let off = ModelRules.rowOff(role, in: document)
            out.append(off ? .filled("models.used_off", [.key(role.titleKey)]) : .key(role.titleKey))
        }
        return out
    }

    var installedRows: [InstalledModelRow] {
        let running = builtinRunning
        var out = [InstalledModelRow(id: Self.builtinID, name: .key("models.builtin"), version: "", isInvalid: false,
                                     capabilities: ModelRole.modelsPage.map { .key($0.titleKey) },
                                     usedFor: usedFor(nil),
                                     unused: running ? .literal("—") : .key("models.used_not_running"))]
        for plugin in plugins {
            // 高级选词 and 高级联想 are "rank" and "next" again: not said twice.
            let capabilities = ModelRole.allCases.filter {
                plugin.valid && $0.modelsPageTwin == nil && plugin.declares.contains($0.capability)
            }
            out.append(InstalledModelRow(id: plugin.id, name: label(plugin.id), version: SkinRules.oneLine(plugin.version),
                                         isInvalid: !plugin.valid, capabilities: capabilities.map { .key($0.titleKey) },
                                         usedFor: usedFor(plugin.id), unused: .literal("—")))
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

    /// The built-in word model runs; it serves the rows of a plugin that is not here too.
    private var builtinRunning: Bool { ModelRules.builtinWordModelRunning(in: model.document, isGone: isGone) }

    /// The lines under the table (status_lines of web_api_models.cc).
    var statusLines: [LocalText] {
        let document = model.document
        var ids: [String] = []
        for role in ModelRole.allCases {
            if let id = ModelRules.plugin(role, in: document), !ids.contains(id) { ids.append(id) }
        }
        if selected != Self.builtinID && !ids.contains(selected) { ids.insert(selected, at: 0) }
        let idle = !builtinRunning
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
            let builtinServes = [ModelRole.rank, .compose, .next].contains { ModelRules.plugin($0, in: document).map(isGone) ?? true }
            if idle && builtinServes && selected != Self.builtinID { lines.append(.key("models.builtin_not_running")) }
            // A chosen plugin whose General page switch is off is not asked (issue #95).
            let offKeys: [ModelRole: String] = [.rank: "plugins.rank_off", .compose: "plugins.compose_off",
                                                .next: "plugins.next_words_off"]
            for role in [ModelRole.rank, .compose, .next]
            where ModelRules.plugin(role, in: document) != nil && ModelRules.rowOff(role, in: document) {
                lines.append(.key(offKeys[role]!))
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
            // Whole milliseconds, the median and the 95th percentile (web_api_models.cc).
            func milliseconds(_ key: String) -> String {
                if case let .double(value)? = entry?.value(at: [key]), value.isFinite, abs(value) < 1e12 {
                    return String(Int(value.rounded()))
                }
                return String(entry?.value(at: [key])?.intValue ?? 0)
            }
            calls = [.key("plugins.status_calls", args: [String(count), milliseconds("p50_ms"), milliseconds("p95_ms")])]
        }
        // Answers that came but could not be used (混输, 改错, 自动记忆).
        let unused = (entry?.value(at: ["unused"])?.objectValue ?? [:]).values
            .reduce(0) { $0 + max(0, $1.value(at: ["count"])?.intValue ?? 0) }
        if unused > 0 { calls.append(.key("plugins.status_unused", args: [String(unused)])) }
        var troubles: [LocalText] = []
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
            for trouble in ModelRole.allCases.compactMap({ ModelRules.trouble(entry, $0) }) where !troubles.contains(trouble) {
                troubles.append(trouble)
            }
            detail = entry?.value(at: ["last_error"])?.stringValue ?? ""
        }
        var line: [LocalText] = [.filled("plugins.status_line", [.literal(id), .joined(state, separator: "")])]
        if plugin == nil { line.append(.joined([.literal(" ("), .key("models.folder_gone"), .literal(")")], separator: "")) }
        let short = String(SkinRules.oneLine(detail).prefix(120))
        // " (wrong key, timed out: <what the plugin said>)"
        if !troubles.isEmpty || !short.isEmpty {
            line.append(.literal(" ("))
            if !troubles.isEmpty { line.append(.joined(troubles, separator: ", ")) }
            if !short.isEmpty { line.append(.literal((troubles.isEmpty ? "" : ": ") + short)) }
            line.append(.literal(")"))
        }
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
        // Chosen already, its folder was missing: the input method looks again ("{}" changes no setting).
        if ModelRules.uses(id, in: model.document) { await model.reloadFiles() }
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
                await model.reloadFiles()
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
    /// the built-in model without that yes (the plugin leaves every row, the switches stay).
    private func replaced(_ id: String, _ result: JSONValue, wasUsed: Bool) async {
        await refresh()
        select(id)
        let name = label(id)
        let left = result.value(at: ["left_at"])?.stringValue ?? ""
        say(left.isEmpty ? .filled("models.replaced_note", [name])
                         : .filled("models.replaced_old_left", [name, .literal(left)]), error: !left.isEmpty)
        guard wasUsed, service.available else { return }
        do {
            let job = try await confirm(id)
            var confirmed = succeeded(job, "confirm", id)
            if confirmed && job.result.value(at: ["voice_ack_needed"]) == .bool(true)
                && ModelRules.plugin(.voice, in: model.document) == id {
                let voiceJob = try await finish(client.start("confirm_voice", ["id": .string(id)]))
                if !succeeded(voiceJob, "confirm_voice", id) {
                    write(.voice, ModelRules.builtinChoice(.voice, in: model.document))
                    say(.filled("models.replaced_declined", [name]), error: true)
                }
            }
            confirmed = confirmed || job.error?.code != "declined"
            if !confirmed {
                let served = advancedRoles(of: id)
                model.writeModelChoice(ModelRules.clearing(id, in: model.document))
                await ownModelGone?(served)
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

    /// The functions of 高级模型 the plugin is chosen for.
    private func advancedRoles(of id: String) -> [ModelRole] {
        ModelRole.advanced.filter { ModelRules.plugin($0, in: model.document) == id }
    }

    private func delete(_ id: String) async {
        defer { busy = false }
        let served = advancedRoles(of: id)
        say(nil)
        let name = label(id)
        var gone = false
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
                gone = true
            }
        } catch {
            report(error, "delete", id)
        }
        await model.reload()
        if gone { await model.reloadFiles() }
        await refresh()
        if gone { await ownModelGone?(served) }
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
                let job = try await confirm(id)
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
