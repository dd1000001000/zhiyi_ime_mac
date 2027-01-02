// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The rules of the Models page (ports of settings/models_util.h): which model serves each of the
// five rows, and each function of 高级模型 (five more, Windows 1.9.4, drawn on its own page), what
// choosing one writes, how much text before the caret a plugin gets, what the status line of a
// plugin says, and the words for what went wrong. The page's keys are SchemaModels.swift,
// what it does Core/ModelsLogic.swift.

import Foundation

/// What a model is chosen for (kRows of models_settings.cc): the rows of "Which model to use", in the
/// page's order, then the functions of 高级模型, whose rows are on its page (AdvancedViews.swift).
enum ModelRole: String, CaseIterable, Sendable {
    case rank, compose, next, translate, voice
    case convert, correct, remember
    case advancedRank = "advanced_rank", advancedNext = "advanced_next"

    static let modelsPage: [ModelRole] = [.rank, .compose, .next, .translate, .voice]
    static let advanced: [ModelRole] = [.convert, .correct, .remember, .advancedRank, .advancedNext]
    var isAdvanced: Bool { Self.advanced.contains(self) }

    /// What a plugin declares to be offered here: 高级选词 and 高级联想 are "rank" and "next" again.
    var capability: String {
        switch self {
        case .advancedRank: return ModelRole.rank.rawValue
        case .advancedNext: return ModelRole.next.rawValue
        default: return rawValue
        }
    }
    /// The Models page's row for the same (高级选词, 高级联想): its plugin is asked already.
    var modelsPageTwin: ModelRole? { self == .advancedRank ? .rank : self == .advancedNext ? .next : nil }
    /// The plugin also gets the text after the caret, which a consent given before 1.9.4 did not say.
    var sendsAfter: Bool { modelsPageTwin != nil }

    /// plugins.<role>: the plugin that serves it, "" for none.
    var pluginKey: ConfigKey { ConfigKey("plugins." + rawValue) }
    /// How much text before the caret its plugin gets; nil for voice, which reads no text, and for 改错
    /// and 自动记忆, whose length is fixed.
    var contextKey: ConfigKey? {
        switch self {
        case .rank, .compose, .next, .translate: return ConfigKey("context." + rawValue)
        case .convert: return AdvancedKeys.convertChars
        case .advancedRank: return AdvancedKeys.rankChars
        case .advancedNext: return AdvancedKeys.nextChars
        case .voice, .correct, .remember: return nil
        }
    }
    var titleKey: String {
        switch self {
        case .convert: return "playground.uni.mixed"
        case .correct: return "playground.uni.correct"
        case .remember: return "playground.uni.memory_auto"
        case .advancedRank: return "playground.uni.choice"
        case .advancedNext: return "playground.uni.predict"
        default: return "models." + rawValue
        }
    }
    /// What a row of the Models page decides; the translation and voice rows say which model is chosen
    /// for what.
    var hintKey: String { hasBuiltinModels ? "models.\(rawValue)_choice_hint" : "models.\(rawValue)_hint" }
    var fallbackKey: String { "models.fallback_" + rawValue }
    /// The translation and voice rows: their built-in choices are models to download, and each has a
    /// switch on its own page (`feature`).
    var hasBuiltinModels: Bool { self == .translate || self == .voice }

    init?(pluginKey key: ConfigKey) {
        guard key.path.count == 2, key.path[0] == "plugins", let role = ModelRole(rawValue: key.path[1]) else { return nil }
        self = role
    }

    /// The General page's switch of a word row (Windows 1.9.1, issue #95: laya.rank, laya.compose,
    /// laya.next_words), which holds the built-in model and the row's plugin alike; nil for the
    /// translation and voice rows, which have their own (`feature`), and the advanced ones.
    var generalSwitch: ConfigKey? {
        switch self {
        case .rank: return ConfigKey("laya.rank")
        case .compose: return ConfigKey("laya.compose")
        case .next: return ConfigKey("laya.next_words")
        default: return nil
        }
    }

    /// The switch of a translation or voice row; nil for the word rows.
    var feature: ModelFeature? {
        switch self {
        case .translate: return .translate
        case .voice: return .voice
        default: return nil
        }
    }
}

/// The two features with a switch of their own besides their row (models_util.h Feature): the
/// Learning page's translation and the Voice page's voice input.
enum ModelFeature: CaseIterable, Sendable {
    case translate, voice

    var role: ModelRole { self == .translate ? .translate : .voice }
    /// plugins.<feature>_paused: the plugin kept while the feature is off.
    var pausedKey: ConfigKey { ConfigKey("plugins.\(role.rawValue)_paused") }
}

/// The values of a row besides a plugin's id ("" in a word row is the built-in model). The
/// translation and voice rows have no "not used" (Windows 1.8.2, models_util.h): their switches are on
/// the Learning and Voice input pages.
enum RoleValue {
    static let builtin = ""
    static let translator = "@translator"
    static let senseVoice = "@sensevoice"
    static let qwen = "@qwen"

    static func plugin(of value: String) -> String? { value.isEmpty || value.hasPrefix("@") ? nil : value }

    static func voice(_ kind: VoiceModelKind) -> String { kind == .qwen ? qwen : senseVoice }

    /// One of the built-in models of the translation and voice rows (is_builtin_row_value).
    static func isBuiltinModel(_ value: String) -> Bool { subject(of: value) != nil }

    /// The model a built-in row value stands for; nil for the others.
    static func subject(of value: String) -> PackSubject? {
        switch value {
        case translator: return .translator
        case senseVoice: return .voice(.senseVoice)
        case qwen: return .voice(.qwen)
        default: return nil
        }
    }
}

enum ModelRules {
    static let enable = ConfigKey("plugins.enable")

    private static func current(_ key: ConfigKey, _ document: JSONValue) -> JSONValue? {
        document.value(at: key.path) ?? ConfigSchema.spec(for: key)?.defaultValue
    }

    /// A plugin's id (cxxime::valid_plugin_id_syntax).
    static func isPluginID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        func plain(_ c: UInt8) -> Bool {
            (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z")) || (c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9"))
        }
        guard !bytes.isEmpty, bytes.count <= 64, plain(bytes[0]) else { return false }
        return bytes.allSatisfy { plain($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") }
    }

    /// The plugin that serves `role`: named, with plugins on (the engine's plugin_chosen).
    static func plugin(_ role: ModelRole, in document: JSONValue) -> String? {
        guard current(enable, document) == .bool(true),
              let id = current(role.pluginKey, document)?.stringValue, isPluginID(id) else { return nil }
        return id
    }

    /// What the row shows (row_value): a word row's plugin as the rows show them (none with plugins
    /// off), else its built-in model, and an advanced row's alike; the translation and voice rows'
    /// choice, the switch aside (choice_value).
    static func value(_ role: ModelRole, in document: JSONValue) -> String {
        switch role {
        case .translate: return choiceValue(.translate, in: document)
        case .voice: return choiceValue(.voice, in: document)
        default: return plugin(role, in: document) ?? RoleValue.builtin
        }
    }

    /// The scenarios of the context recommendation the plugin `id` serves are not the built-in
    /// model's; true when `id` is chosen anywhere.
    static func uses(_ id: String, in document: JSONValue) -> Bool {
        ModelRole.allCases.contains { plugin($0, in: document) == id }
    }

    /// 高级选词 or 高级联想 with the plugin the Models page has for the same (same_as_models_page): it is
    /// asked once, with the Models page's numbers.
    static func sameAsModelsPage(_ role: ModelRole, in document: JSONValue) -> Bool {
        guard let twin = role.modelsPageTwin, let id = plugin(role, in: document) else { return false }
        return plugin(twin, in: document) == id
    }

    /// The edits of choosing `value` in a word row or an advanced one (write_row): every scenario as the rows show
    /// them (with plugins off the stored ids show as nothing and must not come back), the row's
    /// plugin or none, and plugins.enable as they say. The translation and voice rows are
    /// `writingChoice`.
    static func wordRowChanges(choosing value: String, for role: ModelRole, in document: JSONValue) -> [(ConfigKey, JSONValue)] {
        let before = FeatureState(document)
        var state = before
        state.dropHidden()
        state.plugins[role] = RoleValue.plugin(of: value) ?? ""
        state.deriveEnable()
        return state.edits(from: before)
    }

    /// The edits that take the plugin `id` out of every scenario and paused choice (clear_plugin), with
    /// plugins.enable as the rest says: a replaced plugin the person did not confirm again. The
    /// switches stay.
    static func clearing(_ id: String, in document: JSONValue) -> [(ConfigKey, JSONValue)] {
        let before = FeatureState(document)
        var state = before
        for role in ModelRole.allCases where state.plugins[role] == id { state.plugins[role] = "" }
        for feature in ModelFeature.allCases where state.paused[feature] == id { state.paused[feature] = "" }
        // Plugins that were off stay off: the ids they kept are not shown anywhere.
        if state.enable { state.deriveEnable() }
        return state.edits(from: before)
    }

    // MARK: Switches and choices (models_util.h, Windows 1.8.3)
    //
    // Translation and voice each have a switch and a choice of model. Switching off keeps a chosen
    // plugin in plugins.translate_paused / voice_paused, which the engine never reads; switching on
    // puts it back. Choosing never touches the switch. Each function returns the edits it makes, as
    // ConfigModel.writeModelChoice takes them: only these keys (R8): plugins.*, plugins.*_paused,
    // plugins.enable, learning.translator, learning.translator_device, voice.enable, voice.model.

    /// The keys these functions read and write, as one value.
    struct FeatureState: Equatable {
        var enable: Bool
        var plugins: [ModelRole: String]
        var paused: [ModelFeature: String]
        var translator: Bool
        var device: String
        var voiceEnable: Bool
        var voiceModel: String

        init(_ document: JSONValue) {
            func string(_ key: ConfigKey) -> String { ModelRules.current(key, document)?.stringValue ?? "" }
            enable = ModelRules.current(ModelRules.enable, document) == .bool(true)
            plugins = Dictionary(uniqueKeysWithValues: ModelRole.allCases.map { ($0, string($0.pluginKey)) })
            paused = Dictionary(uniqueKeysWithValues: ModelFeature.allCases.map { ($0, string($0.pausedKey)) })
            translator = ModelRules.current(LearningKeys.translator, document) == .bool(true)
            device = string(LearningKeys.device)
            voiceEnable = ModelRules.current(VoiceKeys.enable, document) == .bool(true)
            voiceModel = string(VoiceKeys.model)
        }

        /// shown_plugins: with plugins.enable off (an old file that kept the ids) every row shows
        /// none, and a later write does not turn a plugin on by itself.
        mutating func dropHidden() {
            if !enable { for role in ModelRole.allCases { plugins[role] = "" } }
        }

        /// derived_enable: any scenario with a plugin turns the plugins on, none turns them off.
        mutating func deriveEnable() { enable = plugins.values.contains { !$0.isEmpty } }

        /// R4 with the Mac rule: a device llama-server does not know (empty, or a GPU name from a
        /// Windows backup) becomes `defaultDevice`; none is written when no default is given.
        mutating func ensureKnownDevice(_ defaultDevice: String) {
            if !defaultDevice.isEmpty, !ConfigSchema.translatorDevices.contains(device) { device = defaultDevice }
        }

        /// What changed from `before`, in a fixed order.
        func edits(from before: FeatureState) -> [(ConfigKey, JSONValue)] {
            var out: [(ConfigKey, JSONValue)] = []
            for role in ModelRole.allCases where plugins[role] != before.plugins[role] {
                out.append((role.pluginKey, .string(plugins[role] ?? "")))
            }
            for feature in ModelFeature.allCases where paused[feature] != before.paused[feature] {
                out.append((feature.pausedKey, .string(paused[feature] ?? "")))
            }
            if enable != before.enable { out.append((ModelRules.enable, .bool(enable))) }
            if translator != before.translator { out.append((LearningKeys.translator, .bool(translator))) }
            if device != before.device { out.append((LearningKeys.device, .string(device))) }
            if voiceEnable != before.voiceEnable { out.append((VoiceKeys.enable, .bool(voiceEnable))) }
            if voiceModel != before.voiceModel { out.append((VoiceKeys.model, .string(voiceModel))) }
            return out
        }
    }

    /// Whether a row is switched off (web_api_models.cc row_off): a word row by its General page
    /// switch, translation and voice by theirs, an advanced one by its function's (advanced_row_on). A switched-off row is served by nothing, its plugin
    /// included. A switch the document lacks has the schema's default, as the page shows it.
    static func rowOff(_ role: ModelRole, in document: JSONValue) -> Bool {
        if let feature = role.feature { return !featureOn(feature, in: document) }
        func on(_ key: ConfigKey) -> Bool { current(key, document)?.boolValue == true }
        if let key = role.generalSwitch { return !on(key) }
        guard on(AdvancedKeys.enable) else { return true }
        switch role {
        case .convert:
            let cycle = current(ConfigKey("languages.cycle"), document)?.arrayValue ?? []
            return !cycle.contains(.string(InputLanguage.mixed.rawValue))
        case .correct: return !on(AdvancedKeys.correct)
        case .remember: return !on(AdvancedKeys.memory) || current(AdvancedKeys.modelAccess, document)?.stringValue == "read"
        case .advancedRank: return !on(ConfigKey("laya.rank")) || !on(AdvancedKeys.choice)
        case .advancedNext: return !on(ConfigKey("laya.next_words")) || !on(AdvancedKeys.predict)
        default: return false
        }
    }

    /// The built-in word model runs (web_api_models.cc builtin_running, the engine's laya_needs): a
    /// word row it serves (no plugin chosen there, or one that is not on this Mac) is switched on.
    static func builtinWordModelRunning(in document: JSONValue, isGone: (String) -> Bool = { _ in false }) -> Bool {
        [ModelRole.rank, .compose, .next].contains { role in
            (plugin(role, in: document).map(isGone) ?? true) && !rowOff(role, in: document)
        }
    }

    /// The switch as the engine acts on the file (feature_on): translation = a chosen plugin, or
    /// learning.translator with a device; voice = voice.enable.
    static func featureOn(_ feature: ModelFeature, in document: JSONValue) -> Bool {
        let state = FeatureState(document)
        switch feature {
        case .voice: return state.voiceEnable
        case .translate:
            // Mac: llama-server starts only on a device it knows (a GPU name from a Windows backup
            // starts nothing), so the built-in translator counts as on only with one of those.
            return plugin(.translate, in: document) != nil
                || (state.translator && ConfigSchema.translatorDevices.contains(state.device))
        }
    }

    /// The built-in model's value (builtin_choice): the translator, or the voice model voice.model names.
    static func builtinChoice(_ feature: ModelFeature, in document: JSONValue) -> String {
        switch feature {
        case .translate: return RoleValue.translator
        case .voice: return RoleValue.voice(.named(current(VoiceKeys.model, document)?.stringValue))
        }
    }

    /// The plugin kept for a switched-off feature (plugins.<feature>_paused), when one is named.
    static func pausedPlugin(_ feature: ModelFeature, in document: JSONValue) -> String? {
        let id = current(feature.pausedKey, document)?.stringValue ?? ""
        return isPluginID(id) ? id : nil
    }

    /// The current choice (choice_value): on, the plugin in use; off, the paused one (or an id left
    /// in plugins.X); no plugin, the built-in model. Never "not used": the switch is not part of it.
    static func choiceValue(_ feature: ModelFeature, in document: JSONValue) -> String {
        var shown = FeatureState(document)
        shown.dropHidden()
        let active = shown.plugins[feature.role] ?? ""
        if !featureOn(feature, in: document), let paused = FeatureState(document).paused[feature], !paused.isEmpty {
            return paused
        }
        return active.isEmpty ? builtinChoice(feature, in: document) : active
    }

    /// The switch (set_feature_enabled): off moves a chosen plugin to the paused key (and
    /// learning.translator / voice.enable off); on moves it back, or turns the built-in model on, with
    /// `defaultDevice` for a translator without a device (R4). `startsTranslator`: the built-in
    /// translator was turned on (the caller tries it on that device).
    static func settingFeature(_ feature: ModelFeature, on: Bool, in document: JSONValue,
                               defaultDevice: String = "") -> (edits: [(ConfigKey, JSONValue)], startsTranslator: Bool) {
        let before = FeatureState(document)
        var state = before
        state.dropHidden()
        var starts = false
        let role = feature.role
        if !on {
            if let active = state.plugins[role], !active.isEmpty { state.paused[feature] = active }
            state.plugins[role] = ""
            if feature == .translate { state.translator = false } else { state.voiceEnable = false }
        } else {
            if let paused = state.paused[feature], !paused.isEmpty {
                state.plugins[role] = paused
                state.paused[feature] = ""
            }
            if feature == .voice {
                state.voiceEnable = true
            } else if state.plugins[role]?.isEmpty ?? true {
                state.translator = true
                state.ensureKnownDevice(defaultDevice)
                starts = true
            } else {
                state.translator = false  // the plugin translates
            }
        }
        state.deriveEnable()
        return (state.edits(from: before), starts)
    }

    /// Only the choice (write_choice, R7): a plugin goes to plugins.X while the feature is on, else to
    /// the paused key; a built-in model clears both (voice: voice.model names it). The switch stays:
    /// the built-in translator chosen while translation is on turns learning.translator on (with
    /// `defaultDevice` when none is set; `startsTranslator`), a plugin then turns it off.
    static func writingChoice(_ feature: ModelFeature, _ value: String, in document: JSONValue,
                              defaultDevice: String = "") -> (edits: [(ConfigKey, JSONValue)], startsTranslator: Bool) {
        let on = featureOn(feature, in: document)
        let before = FeatureState(document)
        var state = before
        state.dropHidden()
        var starts = false
        let role = feature.role
        if let plugin = RoleValue.plugin(of: value) {
            if on {
                state.plugins[role] = plugin
                state.paused[feature] = ""
                if feature == .translate { state.translator = false }
            } else {
                state.paused[feature] = plugin
                state.plugins[role] = ""
            }
        } else {
            state.plugins[role] = ""
            state.paused[feature] = ""
            if feature == .voice {
                state.voiceModel = (value == RoleValue.qwen ? VoiceModelKind.qwen : .senseVoice).rawValue
            } else if on {
                state.translator = true
                state.ensureKnownDevice(defaultDevice)
                starts = true
            }
        }
        state.deriveEnable()
        return (state.edits(from: before), starts)
    }

    /// R6 (fallback_choice): a model in use deleted, or "fix" on a plugin that is gone. Another
    /// downloaded built-in model takes over (voice: the one voice.model names first, then the other),
    /// the switch as it was; without one the feature goes off and the choice back to the built-in
    /// model. Never a plugin. `installed(value)`: whether that built-in model is downloaded now.
    /// `to`: the value switched to, "" when the feature went off.
    static func fallingBack(_ feature: ModelFeature, in document: JSONValue, defaultDevice: String = "",
                            installed: (String) -> Bool) -> (edits: [(ConfigKey, JSONValue)], to: String) {
        var candidates: [String]
        if feature == .translate {
            candidates = [RoleValue.translator]
        } else {
            let first = builtinChoice(.voice, in: document)
            candidates = [first, first == RoleValue.qwen ? RoleValue.senseVoice : RoleValue.qwen]
        }
        let on = featureOn(feature, in: document)
        let before = FeatureState(document)
        for value in candidates where installed(value) {
            var state = before
            state.dropHidden()
            state.plugins[feature.role] = ""
            state.paused[feature] = ""
            if feature == .voice {
                state.voiceModel = (value == RoleValue.qwen ? VoiceModelKind.qwen : .senseVoice).rawValue
            } else {
                state.translator = on
                // R4 (ensure_translator_device): the built-in translator taking over gets a device.
                if on { state.ensureKnownDevice(defaultDevice) }
            }
            state.deriveEnable()
            return (state.edits(from: before), value)
        }
        var state = before
        state.dropHidden()
        if let active = state.plugins[feature.role], !active.isEmpty { state.paused[feature] = active }
        state.plugins[feature.role] = ""
        if feature == .translate { state.translator = false } else { state.voiceEnable = false }
        state.paused[feature] = ""
        state.deriveEnable()
        return (state.edits(from: before), "")
    }

    /// `id` is chosen for a scenario, or kept for a switched-off translation or voice (names_plugin):
    /// a delete or an update must take it out of both.
    static func names(_ id: String, in document: JSONValue) -> Bool {
        guard !id.isEmpty else { return false }
        let state = FeatureState(document)
        return state.plugins.values.contains(id) || state.paused.values.contains(id)
    }

    // MARK: The text before the caret

    /// What the menus offer (cxxime::kContextSteps); 0 sends none.
    static let contextSteps = [0, 32, 64, 128, 256, 512, 1024]

    /// The step a number of an older file stands on, as the engine reads it (context_step): the largest
    /// that is not more.
    static func contextStep(_ number: Int) -> Int { contextSteps.last { $0 <= number } ?? 0 }

    static func contextTitle(_ step: Int) -> LocalText {
        step == 0 ? .key("models.context_none") : .key("models.context_chars", args: [String(step)])
    }

    /// What a row with a plugin says about its number.
    static func contextNote(_ number: Int) -> LocalText {
        number <= 0 ? .key("models.context_plugin_none") : .key("models.context_plugin", args: [String(number)])
    }

    /// A patch that sets one of the numbers says all four, as the window shows them: a "context"
    /// section stops the input method from reading the package's numbers for it
    /// (ConfigStore::engine_user_json), and the roles a partial section leaves out would be migrated
    /// from the older keys instead (32 characters for a role a plugin serves). Those of the advanced
    /// rows are no part of it.
    static func completing(_ patch: JSONValue, from document: JSONValue) -> JSONValue {
        guard patch.value(at: ["context"])?.objectValue != nil else { return patch }
        var out = patch
        for key in ModelRole.modelsPage.compactMap(\.contextKey) {
            if let value = document.value(at: key.path) { out = out.setting(key.path, to: value) }
        }
        return out
    }

    // MARK: The status line of a plugin

    enum LineState: Equatable, Sendable {
        case invalid, notUsed, needsConsent, needsVoiceAck, consentWithdrawn
        /// Confirmed: what the input method's host says of it ("" while it has not run).
        case host(String)
    }

    /// plugin_line_state. `granted`: a consent is on record (the input method checks the files
    /// themselves when it starts the plugin, and says "needs_consent" when they changed).
    static func lineState(valid: Bool, granted: Bool, chosen: Bool, withdrawn: Bool, hostState: String,
                          needsVoiceAck: Bool) -> LineState {
        if !valid { return .invalid }
        let granted = granted && hostState != "needs_consent"
        if withdrawn && !granted && (hostState == "running" || hostState == "starting") { return .consentWithdrawn }
        if !granted { return chosen ? .needsConsent : .notUsed }
        return needsVoiceAck ? .needsVoiceAck : .host(hostState)
    }

    // MARK: What does not work

    /// The words of plugins.error_* (plugin_host.h Reason) for what plugin_status.json has under "trouble".
    static let troubleReasons = ["key", "connect", "model", "quota", "timeout", "stopped", "other"]

    /// Why the plugin of `entry` last failed in `role`; nil while it works.
    static func trouble(_ entry: JSONValue?, _ role: ModelRole) -> LocalText? {
        guard let reason = entry?.value(at: ["trouble", role.rawValue])?.stringValue, !reason.isEmpty else { return nil }
        return .key("plugins.error_" + (troubleReasons.contains(reason) ? reason : "other"))
    }

    // MARK: Words

    /// Why this input method runs no plugins.
    static func unavailable(_ reason: String) -> LocalText {
        switch reason {
        case "disclaim_unavailable": return .key("mac.models.unavailable_system")
        case "not_hardened": return .key("mac.models.unavailable_unsigned")
        case "guard_missing": return .key("mac.models.unavailable_guard")
        default: return .key("mac.models.unavailable_other", args: [reason])
        }
    }

    /// What a refused request or a failed job means, about the plugin called `name`; nil when there
    /// is nothing to say (the person said no, or called it off).
    static func message(for error: PluginError, operation: String, name: String) -> LocalText? {
        let detail = error.detail
        func cannot(_ why: LocalText) -> LocalText { .filled("plugins.unusable", [.literal(name), why]) }
        switch error.code {
        case "declined", "cancelled": return nil
        case "busy": return .key("mac.models.err_busy")
        case "unavailable": return unavailable(detail)
        case "bad_file": return .key("mac.models.err_file")
        case "zip": return .key("models.import_zip_error", args: [detail])
        case "no_manifest": return .key("models.import_no_manifest")
        case "invalid":
            return operation == "import" ? .key("models.import_bad_manifest", args: [detail]) : cannot(.literal(detail))
        case "io": return .key("models.import_io", args: [detail.isEmpty ? error.code : detail])
        case "not_found", "bad_id": return cannot(.key("models.folder_gone"))
        case "unreadable": return cannot(.joined([.key("models.package_unreadable"), .literal(detail)], separator: " "))
        case "unusable": return cannot(.literal(detail))
        case "too_long": return cannot(.key("models.consent_too_long"))
        case "changed": return .key("models.package_changed")
        case "no_confirmation": return .key("mac.models.err_no_confirmation")
        case "not_saved": return .key("plugins.consent_failed")
        case "needs_consent", "not_voice": return .key("models.voice_ack_failed")
        case "replace_failed": return .key("models.replace_failed", args: [name, detail])
        case "trash_failed": return .key("models.delete_failed", args: [name, detail])
        case "patch_failed":
            if operation == "delete" { return .key("models.delete_patch_failed", args: [name]) }
            if operation == "reload" { return .key("plugins.reload_failed") }
            return .key("mac.models.err_patch")
        case "stopped": return .key("mac.models.err_stopped")
        default:
            return operation == "import" ? .key("models.import_unexpected") : .key("mac.models.err_other", args: [error.code])
        }
    }

    /// The question window's line about the code signature (PluginConfirmation.signatureLine).
    static func signature(_ details: PluginDetails) -> [LocalText] {
        var out: [LocalText] = []
        switch details.signatureState {
        case "apple": out.append(.key("mac.models.signature_apple"))
        case "signed":
            let who: LocalText = details.signer.isEmpty ? .key("mac.models.signer_unknown") : .literal(details.signer)
            var parts = [LocalText.key("mac.models.signature_signed"), who]
            if !details.team.isEmpty { parts.append(.key("mac.models.signature_team", args: [details.team])) }
            out.append(.joined(parts, separator: ""))
        case "untrusted": out.append(.key("mac.models.signature_untrusted"))
        case "adhoc": out.append(.key("mac.models.signature_adhoc"))
        case "unsigned": out.append(.key("mac.models.signature_unsigned"))
        default: out.append(.key("mac.models.signature_invalid"))
        }
        if details.quarantined { out.append(.key("mac.models.signature_downloaded")) }
        out.append(.key("mac.models.signature_scope"))
        return out
    }

    /// "1.2 GB", "340 MB", "12 KB" (models_util.h size_text).
    static func sizeText(_ bytes: Int) -> String {
        let value = Double(max(0, bytes))
        if value >= 1024 * 1024 * 1024 { return String(format: "%.1f GB", value / (1024 * 1024 * 1024)) }
        if value >= 1024 * 1024 { return String(format: "%.0f MB", value / (1024 * 1024)) }
        return String(format: "%.0f KB", (value / 1024).rounded(.up))
    }
}
