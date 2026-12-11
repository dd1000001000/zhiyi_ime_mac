// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The rules of the Models page (ports of settings/models_util.h): which model serves each of the
// five rows, what choosing one writes, the numbers of the text before the caret, what the status
// line of a plugin says, and the words for what went wrong. The page's keys are SchemaModels.swift,
// what it does Core/ModelsLogic.swift.

import Foundation

/// The rows of "Which model to use", in the page's order.
enum ModelRole: String, CaseIterable, Sendable {
    case rank, compose, next, translate, voice

    /// plugins.<role>: the plugin that serves it, "" for none.
    var pluginKey: ConfigKey { ConfigKey("plugins." + rawValue) }
    /// context.<role>; nil for voice, which reads no text.
    var contextKey: ConfigKey? { self == .voice ? nil : ConfigKey("context." + rawValue) }
    var titleKey: String { "models." + rawValue }
    var hintKey: String { "models.\(rawValue)_hint" }
    var fallbackKey: String { "models.fallback_" + rawValue }
    /// Rows whose built-in choice is a model to download, or "Not used".
    var hasBuiltinModels: Bool { self == .translate || self == .voice }

    init?(pluginKey key: ConfigKey) {
        guard key.path.count == 2, key.path[0] == "plugins", let role = ModelRole(rawValue: key.path[1]) else { return nil }
        self = role
    }
}

/// The values of a row besides a plugin's id ("" in a word row is the built-in model).
enum RoleValue {
    static let builtin = ""
    static let off = "@off"
    static let translator = "@translator"
    static let senseVoice = "@sensevoice"
    static let qwen = "@qwen"

    static func plugin(of value: String) -> String? { value.isEmpty || value.hasPrefix("@") ? nil : value }

    static func voice(_ kind: VoiceModelKind) -> String { kind == .qwen ? qwen : senseVoice }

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

    /// What the row shows.
    static func value(_ role: ModelRole, in document: JSONValue) -> String {
        if let plugin = plugin(role, in: document) { return plugin }
        switch role {
        case .rank, .compose, .next: return RoleValue.builtin
        case .translate:
            return current(LearningKeys.translator, document) == .bool(true) ? RoleValue.translator : RoleValue.off
        case .voice:
            guard current(VoiceKeys.enable, document) == .bool(true) else { return RoleValue.off }
            return RoleValue.voice(.named(current(VoiceKeys.model, document)?.stringValue))
        }
    }

    /// The scenarios of the context recommendation the plugin `id` serves are not the built-in
    /// model's; true when `id` is chosen anywhere.
    static func uses(_ id: String, in document: JSONValue) -> Bool {
        ModelRole.allCases.contains { plugin($0, in: document) == id }
    }

    /// The edits of choosing `value` in `role`'s row (write_row of models_util.h). `installed`:
    /// whether the built-in model `value` names is here. Every plugins.* is written as the rows show
    /// them (with plugins off the stored ids show as nothing and must not come back).
    static func changes(choosing value: String, for role: ModelRole, in document: JSONValue,
                        installed: Bool) -> [(ConfigKey, JSONValue)] {
        var plugins: [ModelRole: String] = [:]
        for other in ModelRole.allCases { plugins[other] = plugin(other, in: document) ?? "" }
        plugins[role] = RoleValue.plugin(of: value) ?? ""
        var out: [(ConfigKey, JSONValue)] = ModelRole.allCases.map { ($0.pluginKey, .string(plugins[$0] ?? "")) }
        out.append((enable, .bool(plugins.values.contains { !$0.isEmpty })))
        switch role {
        case .rank, .compose, .next:
            break
        case .translate:
            let on = value == RoleValue.translator && installed
            out.append((LearningKeys.translator, .bool(on)))
            // The input method translates only on a device it knows.
            if on, !ConfigSchema.translatorDevices.contains(current(LearningKeys.device, document)?.stringValue ?? "") {
                out.append((LearningKeys.device, .string(ConfigSchema.translatorDevices[0])))
            }
        case .voice:
            if RoleValue.plugin(of: value) != nil {
                out.append((VoiceKeys.enable, .bool(true)))
            } else if case let .voice(kind)? = RoleValue.subject(of: value) {
                out.append((VoiceKeys.model, .string(kind.rawValue)))
                out.append((VoiceKeys.enable, .bool(installed)))
            } else {
                out.append((VoiceKeys.enable, .bool(false)))
            }
        }
        return out
    }

    // MARK: The text before the caret

    static let mostContext = 1024
    /// About how many characters the built-in model really uses (cxxime::approx_builtin_chars).
    static let builtinChars: [ModelRole: Int] = [.rank: 170, .compose: 200, .next: 170, .translate: 120]

    /// What a box's text stands for (parse_context_edit): digits, full-width too; blank or
    /// anything else keeps `previous`; more than 1024 is 1024.
    static func contextValue(_ text: String, previous: Int) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return previous }
        var value = 0
        for scalar in trimmed.unicodeScalars {
            let digit: Int
            switch scalar.value {
            case 0x30...0x39: digit = Int(scalar.value) - 0x30
            case 0xFF10...0xFF19: digit = Int(scalar.value) - 0xFF10
            default: return previous
            }
            value = min(value * 10 + digit, mostContext + 1)
        }
        return min(value, mostContext)
    }

    /// What a row says about its number (nil: the built-in model serves it and can use all of it).
    static func contextNote(_ role: ModelRole, number: Int, hasPlugin: Bool) -> LocalText? {
        if hasPlugin {
            return number <= 0 ? .key("models.context_plugin_none") : .key("models.context_plugin", args: [String(number)])
        }
        guard let builtin = builtinChars[role], number > builtin else { return nil }
        return .key("models.context_builtin_cap", args: [String(builtin)])
    }

    /// A patch that sets one of the numbers says all four, as the window shows them: a "context"
    /// section stops the input method from reading the package's numbers for it
    /// (ConfigStore::engine_user_json), and the roles a partial section leaves out would be migrated
    /// from the older keys instead (32 characters for a role a plugin serves).
    static func completing(_ patch: JSONValue, from document: JSONValue) -> JSONValue {
        guard patch.value(at: ["context"])?.objectValue != nil else { return patch }
        var out = patch
        for key in ModelRole.allCases.compactMap(\.contextKey) {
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
