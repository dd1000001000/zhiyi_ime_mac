// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Learning page does besides the downloads (PackLogic.swift), the translation switch and
// choice (ModelsController.setFeature; ModelRules) and the configuration rules (SchemaLearning.swift):
// the entries of its menus, the preview, what a removed pack changes in the configuration, and the
// built-in translator's card, which Windows 1.8.2 moved here from the Models page
// (settings/web/pages/learning.js, web_api_models.cc translator_view). The views are
// App/LearningPage.swift and App/LearningViews.swift.
//
// As Windows does (R4), the model is tried after the translator was turned on (the switch, the
// built-in model chosen while translation is on, a fallback to it) or another device was chosen, and
// after an update of the model in use: a model that does not translate is turned off with a message
// (never moved to the CPU), and on the graphics processor a few pages are timed there and on the CPU
// (ModelTrials.swift). A change made elsewhere tries nothing. A download never turns the translator
// on (R5).
//
// Not like Windows: the setting is saved at once, so it is on in the input method while the trial
// runs.

import Combine
import Foundation

/// An entry of a candidate language menu.
struct LanguageChoice: Equatable, Sendable {
    var code: String  // "": Off
    var title: LocalText
    /// A language without an installed pack is shown but cannot be chosen, unless the chosen
    /// translation plugin translates into it or the built-in translator translates everything.
    var enabled: Bool
}

struct DeviceChoice: Equatable, Sendable {
    var value: String
    var title: LocalText
}

enum LearningMenus {
    /// Language names in their own writing, after the interface's name (native_name).
    static func nativeName(_ code: String) -> String {
        switch code {
        case "zh": return "简体中文"
        case "en": return "English"
        case "ja": return "日本語"
        case "ko": return "한국어"
        case "fr": return "Français"
        case "de": return "Deutsch"
        case "es": return "Español"
        case "ru": return "Русский"
        default: return ""
        }
    }

    /// The menu of the language shown after the candidates of `source` (fill_target_combo). Until
    /// the packs are read (`ready`) nothing says which are there. `selected` stays in the menu
    /// whatever it is: Windows shows Off for a language without its pack and saves that; here the
    /// setting is only changed by a choice, so the menu shows what is set.
    /// `byPlugin`: the languages the chosen translation plugin's manifest lists for `source`
    /// (models::target_offered), also while translation is off (`translationOff`: they are marked
    /// so, learning.target_translate_off).
    /// `byTranslator`: the built-in translator translates everything (learning.translator_only): it
    /// needs no pack, and has every language.
    static func languages(source: String, selected: String, installed: [String], ready: Bool,
                          byPlugin: [String] = [], byTranslator: Bool = false, translationOff: Bool = false) -> [LanguageChoice] {
        var out = [LanguageChoice(code: "", title: .key("learning.off"), enabled: true)]
        for target in GlossaryCatalog.targets(of: source) {
            let here = ready && installed.contains(target)
            let plugin = byPlugin.contains(target)
            var title = LocalText.key("lang." + target)
            if ready && !here {
                var mark: [LocalText] = plugin ? [.key("learning.by_plugin")] : byTranslator ? [] : [.key("learning.not_downloaded")]
                if (plugin || byTranslator) && translationOff { mark.append(.key("learning.target_translate_off")) }
                title = .joined([title] + mark, separator: "")
            }
            out.append(LanguageChoice(code: target, title: title, enabled: here || plugin || byTranslator))
        }
        if !out.contains(where: { $0.code == selected }) {
            out.append(LanguageChoice(code: selected, title: .literal(selected), enabled: false))
        }
        return out
    }

    /// Where the model runs. A value that is neither (nothing yet, or the card of a Windows
    /// configuration) is an entry of its own, so the menu shows what is set.
    static func devices(selected: String) -> [DeviceChoice] {
        let known = [DeviceChoice(value: "metal", title: .key("mac.learning.device_metal")),
                     DeviceChoice(value: "cpu", title: .literal("CPU"))]
        if known.contains(where: { $0.value == selected }) { return known }
        let other: LocalText = selected.isEmpty ? .key("mac.learning.device_none")
                                                : .key("mac.learning.device_other", args: [selected])
        return [DeviceChoice(value: selected, title: other)] + known
    }
}

/// The candidate window drawn beside the menus (draw_gloss_preview).
struct GlossPreview: Equatable, Sendable {
    struct Row: Equatable, Sendable {
        var text: String
        var gloss: String  // "": none
    }

    var source: String  // whose candidates: "zh" or "en"
    var target: String  // "": no translations
    var rows: [Row]

    /// What was typed.
    var typed: String { source == "en" ? "light" : "shijian" }

    /// A gloss as the horizontal preview wraps it (learning.js keepTogether, as the candidate window
    /// does): a part of speech stays with its word, and " · " with the word before it.
    static func keptTogether(_ gloss: String) -> String {
        var out = gloss.replacingOccurrences(of: " \u{00B7} ", with: "\u{00A0}\u{00B7} ")
        // "n. word": the part of speech at the start or after "· " is held to what follows.
        out = out.replacingOccurrences(of: #"(^|\x{00B7} )([a-z]+\.) "#, with: "$1$2\u{00A0}",
                                       options: .regularExpression)
        return out
    }

    private static func samples(_ source: String) -> [(text: String, syllables: String)] {
        source == "en" ? [("light", ""), ("lights", ""), ("lighting", "")]
                       : [("时间", "shi:jian"), ("事件", "shi:jian"), ("实践", "shi:jian")]
    }

    init(source: String, target: String, glossary: GlossaryReader?) {
        self.source = source
        self.target = target
        // Only a pack of this pair, as the input method takes it (GlossaryStore::lookup).
        let pack = glossary.flatMap { $0.source == source && $0.target == target ? $0 : nil }
        rows = Self.samples(source).map {
            Row(text: $0.text, gloss: GlossSense.line(pack?.lookup($0.text, syllables: $0.syllables) ?? []))
        }
    }
}

@MainActor
final class LearningController: ObservableObject {
    let model: ConfigModel
    let packs: PackController
    /// false: the input method around this program has no llama-server, so a model would translate
    /// nothing.
    let hasTranslator: Bool
    private let trials: ModelTrials
    /// A trial of the model is running: its controls wait.
    @Published private(set) var testing = false
    /// The speeds the last trial measured; nil: the card says what it usually says.
    @Published private(set) var speed: LocalText?
    /// The installed plugins, as the Models page's controller last read them (`follow`).
    @Published private(set) var plugins: [PluginRow] = []
    /// The trial in progress (the tests wait for it).
    private(set) var trial: Task<Void, Never>?

    /// The pack the preview read last, and which file that was.
    private var cached: (identity: String, glossary: GlossaryReader?)?

    /// Whether the input method around the program has the translator. A program that is not inside
    /// an input method (a build directory) cannot tell and leaves it usable, as the recommendation
    /// switches are.
    nonisolated static func hasTranslator(host: InputMethodHost?, application: PackApplication) -> Bool {
        host == nil || application.translatorServerAvailable
    }

    init(model: ConfigModel, packs: PackController, hasTranslator: Bool, trials: ModelTrials = .none) {
        self.model = model
        self.packs = packs
        self.hasTranslator = hasTranslator
        self.trials = trials
        model.translatorCheck = { [weak self, weak packs] in
            guard hasTranslator, self?.testing != true, let card = packs?.translator else { return false }
            return card.installed != nil && card.activity == .idle
        }
        model.translatorUsable = { [weak self] in self?.translatorUsable ?? false }
        model.edited = { [weak self] key in
            if key == LearningKeys.translatorOnly, model.value(key) == .bool(false) { self?.dropUnofferedTargets() }
            // Turned on, or another device while on (kTranslatorId, kTranslatorDeviceId).
            if key == LearningKeys.translator || key == LearningKeys.device { self?.tryTranslator() }
        }
        packs.events = { [weak self] in self?.handle($0) }
    }

    // MARK: The translation plugin's languages

    /// Keeps `plugins` as `rows` says.
    func follow<P: Publisher>(_ rows: P) where P.Output == [PluginRow], P.Failure == Never {
        rows.assign(to: &$plugins)
    }

    /// The languages the chosen translation plugin's manifest lists for the candidates of `source`;
    /// none without such a plugin. A plugin kept while translation is off counts too
    /// (models_translate_targets of editor_models_panel.cc, Windows 1.8.2).
    func pluginTargets(of source: String) -> [String] {
        guard let id = translationPlugin,
              let row = plugins.first(where: { $0.id == id && $0.valid && $0.declares.contains("translate") }),
              row.translateSources.contains(source) else { return [] }
        return row.translateTargets
    }

    /// The built-in translator translates everything (translator_offers): it has every language. Its choice
    /// stays while translation is off, as a paused plugin's does.
    var translatorHasAll: Bool {
        model.value(LearningKeys.translatorOnly) == .bool(true) && translationPlugin == nil && packs.translator.installed != nil
    }

    /// Candidates of `source` can be shown in `target` without its pack: the plugin has it, or the
    /// built-in translator.
    private func offeredWithoutPack(_ source: String, _ target: String) -> Bool {
        pluginTargets(of: source).contains(target) || translatorHasAll
    }

    /// Candidates of `source` can be shown in `target`: its pack is installed, or it needs none.
    private func offered(_ source: String, _ target: String) -> Bool {
        packs.installedTargets(of: source).contains(target) || offeredWithoutPack(source, target)
    }

    /// The chosen translation is there: the plugin has a language of a source, or the model is installed.
    private var choiceUsable: Bool {
        if translationPlugin != nil { return GlossaryCatalog.sources.contains { !pluginTargets(of: $0).isEmpty } }
        return hasTranslator && packs.translator.installed != nil
    }

    /// Translation is on, by a plugin or model that is there (translator_usable).
    var translatorUsable: Bool { translationOn && choiceUsable }

    /// What "use no language packs" says: what it does, or what it needs first.
    var translatorOnlyHint: String {
        if model.translatesEverything || translatorUsable { return "learning.translator_only_desc" }
        return choiceUsable ? "learning.translator_only_needs_on" : "learning.translator_only_needs_model"
    }

    /// Another translator was chosen, or it no longer translates everything: a language nothing has any
    /// more falls back to Off (drop_unoffered_targets). Not before the packs and the plugin are read.
    func dropUnofferedTargets() {
        guard packs.ready, translationPlugin.map({ id in plugins.contains { $0.id == id } }) ?? true else { return }
        for source in GlossaryCatalog.sources where !chosen(source).isEmpty && !offered(source, chosen(source)) {
            model.set(LearningKeys.target(of: source), .string(""))
        }
    }

    // MARK: What the downloads change

    func handle(_ event: PackEvent) {
        switch event {
        case .installed(.translator):
            // Nothing is turned on (R5); an update of the model in use must run there.
            if inUse { tryTranslator() }
        case let .removed(.glossary(id)):
            // A removed language falls back to Off, unless it needs no pack.
            for source in GlossaryCatalog.sources {
                let key = LearningKeys.target(of: source)
                let target = model.value(key).stringValue ?? ""
                if !target.isEmpty && GlossaryCatalog.id(source, target) == id
                    && !offeredWithoutPack(source, target) {
                    model.set(key, .string(""))
                }
            }
        case .installed, .removed:
            break  // a new language changes no setting; a removed translator is ModelsController's (R6)
        }
    }

    // MARK: The trial run

    /// start_translator_test: nothing while the model is off, not installed, on a device this Mac
    /// does not know, or without the program.
    private func tryTranslator() {
        let device = model.string("learning.translator_device")
        guard !testing, let run = trials.translator, model.bool("learning.translator"),
              ConfigSchema.translatorDevices.contains(device), let data = packs.dataFolder,
              let files = ModelStore(dataFolder: data, subject: .translator).translatorModel() else { return }
        testing = true
        speed = nil
        trial = Task { [weak self] in
            let result = await run(files.model, files.prompt, device)
            self?.tried(result, on: device)
        }
    }

    /// kMtTestedMessage.
    private func tried(_ result: TranslatorTrial, on device: String) {
        testing = false
        if !result.works {
            // Another device chosen elsewhere meanwhile was not the one that failed.
            guard model.string("learning.translator_device") == device else { return }
            if model.bool("learning.translator") { model.set(LearningKeys.translator, .bool(false)) }
            packs.notice = PackNotice(text: .key("learning.translator_card_failed"))
        } else if result.deviceMs > 0 && result.cpuMs > 0 {
            speed = .key(result.deviceMs > result.cpuMs ? "learning.translator_slower" : "learning.translator_speed",
                         args: [String(result.deviceMs), String(result.cpuMs)])
        }
    }

    // MARK: What the page says

    /// The chosen translation plugin, translating now or kept while translation is off.
    var translationPlugin: String? { RoleValue.plugin(of: ModelRules.choiceValue(.translate, in: model.document)) }

    /// Translation is on (feature_on): a chosen plugin, or the translator with a device.
    var translationOn: Bool { ModelRules.featureOn(.translate, in: model.document) }

    /// The built-in translator translates now: chosen, and translation on.
    private var inUse: Bool {
        translationOn && ModelRules.choiceValue(.translate, in: model.document) == RoleValue.translator
    }

    /// The card's line: while the model is tried it says only that.
    var translatorStatus: LocalText { testing ? .key("learning.translator_testing") : packs.translator.status }

    var translatorHint: LocalText { speed ?? .key("learning.translator_hint") }

    private func chosen(_ source: String) -> String { model.value(LearningKeys.target(of: source)).stringValue ?? "" }

    /// The language translations are really shown in: set, and offered (learning::shown_target).
    private func shownTarget(_ source: String) -> String {
        let target = chosen(source)
        return offered(source, target) ? target : ""
    }

    /// Chinese candidates when they are translated, else English ones when those are.
    func preview() -> GlossPreview {
        var source = "zh"
        var target = shownTarget("zh")
        if target.isEmpty && !shownTarget("en").isEmpty {
            source = "en"
            target = shownTarget("en")
        }
        guard !target.isEmpty, let data = packs.dataFolder else { return GlossPreview(source: source, target: "", glossary: nil) }
        let url = GlossaryStore(dataFolder: data, builtinFolder: nil).path(source, target)
        return GlossPreview(source: source, target: target, glossary: glossary(at: url))
    }

    private func glossary(at url: URL) -> GlossaryReader? {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        let identity = "\(url.path)|\(info.st_dev)|\(info.st_ino)|\(info.st_size)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        if let cached, cached.identity == identity { return cached.glossary }
        let read = GlossaryReader(contentsOf: url)
        cached = (identity, read)
        return read
    }

    /// Chosen languages whose pack is not here and that no plugin translates into: nothing is
    /// translated into them.
    var missingPacks: [String] {
        guard packs.ready else { return [] }
        var out: [String] = []
        for source in GlossaryCatalog.sources {
            let target = chosen(source)
            if !target.isEmpty && !offered(source, target) && !out.contains(target) {
                out.append(target)
            }
        }
        return out
    }

    /// What the translation card needs first (renderTranslator of learning.js): a language pack (a
    /// translation model alone offers no language), or a language chosen while translation is on.
    var targetHint: LocalText? {
        guard packs.ready else { return nil }
        let anyPack = GlossaryCatalog.sources.contains { !packs.installedTargets(of: $0).isEmpty }
        if !anyPack && translationPlugin == nil && !model.translatesEverything { return .key("learning.need_lang_pack") }
        if GlossaryCatalog.sources.allSatisfy({ chosen($0).isEmpty }) && translationOn { return .key("learning.need_target") }
        return nil
    }

    /// The built-in translator's card while a plugin is chosen: it does not run then
    /// (learning.translator_not_used); its buttons still work.
    var translatorNotUsed: Bool { translationPlugin != nil }

    // MARK: The offline translator's card

    /// Why the model translates nothing, when the card can say.
    var translatorNote: LocalText? {
        if !hasTranslator { return .key("mac.learning.no_translator") }
        if packs.translator.installed != nil && model.bool("learning.translator")
            && !ConfigSchema.translatorDevices.contains(model.string("learning.translator_device")) {
            return .key("mac.learning.device_needed")
        }
        return nil
    }

    /// Download, Check, Update, or Cancel. Without the program only Cancel does anything useful; and
    /// while a package that may bring the model is being opened. Windows shows no button while the
    /// model is tried (nor Remove, and the import waits). A chosen plugin greys none of them: the card
    /// manages the download whatever translates (translator_view).
    var canPressTranslator: Bool {
        if testing { return false }
        switch packs.translator.button {
        case .cancel: return true
        case .checking: return false
        case .download, .check, .update:
            return hasTranslator && !packs.importing.contains(.translator) && !packs.importing.contains(.learning)
        }
    }

    /// The Learning page's one "Import from file…" (a language pack or the translation model).
    var canImport: Bool { !testing && packs.canImport(.learning) }

    /// Also without the program (what was downloaded can be deleted), but not while a package that
    /// may bring the model is being opened: its question would replace this one.
    var canRemoveTranslator: Bool {
        packs.translator.canRemove && !testing && !packs.importing.contains(.translator) && !packs.importing.contains(.learning)
    }
}
