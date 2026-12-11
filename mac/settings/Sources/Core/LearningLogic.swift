// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Learning page does besides the downloads (PackLogic.swift) and the configuration rules
// (SchemaLearning.swift): the entries of its menus, the preview, what a downloaded or removed pack
// changes in the configuration; and the offline translator's part of the Models page: what a
// downloaded or removed model changes and what its controls may do (settings/editor_translator.cc,
// web_api_models.cc). The views are App/LearningPage.swift, App/LearningViews.swift and
// App/ModelsViews.swift.
//
// As Windows does (editor_translator.cc), the model is tried after the user turned it on or chose
// another device, and after it was downloaded or imported: a model that does not translate is turned
// off with a message, and on the graphics processor a few pages are timed there and on the CPU
// (ModelTrials.swift). A change made elsewhere tries nothing.
//
// Not like Windows: the setting is saved at once, so it is on in the input method while the trial
// runs. A translator switched off (elsewhere) while its model is on its way stays off when it
// arrives, and is not tried.

import Combine
import Foundation

/// An entry of a candidate language menu.
struct LanguageChoice: Equatable, Sendable {
    var code: String  // "": Off
    var title: LocalText
    /// A language without an installed pack is shown but cannot be chosen, unless the chosen
    /// translation plugin translates into it.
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
    /// (models::target_offered).
    static func languages(source: String, selected: String, installed: [String], ready: Bool,
                          byPlugin: [String] = []) -> [LanguageChoice] {
        var out = [LanguageChoice(code: "", title: .key("learning.off"), enabled: true)]
        for target in GlossaryCatalog.targets(of: source) {
            let here = ready && installed.contains(target)
            let plugin = byPlugin.contains(target)
            var title = LocalText.key("lang." + target)
            if ready && !here {
                title = .joined([title, .key(plugin ? "learning.by_plugin" : "learning.not_downloaded")], separator: "")
            }
            out.append(LanguageChoice(code: target, title: title, enabled: here || plugin))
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
    /// model.translatorSwitchOffs as it was when the download or import of the model was started.
    private var switchOffsAtStart: Int?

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
        model.edited = { [weak self] key in
            // Turned on, or another device while on (kTranslatorId, kTranslatorDeviceId).
            if key == LearningKeys.translator || key == LearningKeys.device { self?.tryTranslator() }
        }
        packs.events = { [weak self] in self?.handle($0) }
        packs.translatorInstallStarted = { [weak self] in
            guard let self else { return }
            switchOffsAtStart = self.model.translatorSwitchOffs
        }
    }

    // MARK: The translation plugin's languages

    /// Keeps `plugins` as `rows` says.
    func follow<P: Publisher>(_ rows: P) where P.Output == [PluginRow], P.Failure == Never {
        rows.assign(to: &$plugins)
    }

    /// The languages the chosen translation plugin's manifest lists for the candidates of `source`;
    /// none without such a plugin (models_translate_targets of editor_models_panel.cc).
    func pluginTargets(of source: String) -> [String] {
        guard let id = translationPlugin,
              let row = plugins.first(where: { $0.id == id && $0.valid && $0.declares.contains("translate") }),
              row.translateSources.contains(source) else { return [] }
        return row.translateTargets
    }

    /// Candidates of `source` can be shown in `target`: its pack is installed, or the plugin has it.
    private func offered(_ source: String, _ target: String) -> Bool {
        packs.installedTargets(of: source).contains(target) || pluginTargets(of: source).contains(target)
    }

    // MARK: What the downloads change

    func handle(_ event: PackEvent) {
        switch event {
        case .installed(.translator):
            // Downloaded to be used: on, and on a device this Mac knows (kMtInstalledMessage). Not
            // while a plugin translates (web_api_models.cc: the row keeps its plugin).
            guard hasTranslator, translationPlugin == nil else { return }
            // Switched off while the model was on its way: it stays off.
            if let atStart = switchOffsAtStart, atStart != model.translatorSwitchOffs { return }
            model.set(LearningKeys.translator, .bool(true))
            if !ConfigSchema.translatorDevices.contains(model.string("learning.translator_device")) {
                model.set(LearningKeys.device, .string(ConfigSchema.translatorDevices[0]))
            }
            tryTranslator()
        case .removed(.translator):
            if model.bool("learning.translator") { model.set(LearningKeys.translator, .bool(false)) }
        case let .removed(.glossary(id)):
            // A removed language falls back to Off, unless the translation plugin still has it.
            for source in GlossaryCatalog.sources {
                let key = LearningKeys.target(of: source)
                let target = model.value(key).stringValue ?? ""
                if !target.isEmpty && GlossaryCatalog.id(source, target) == id
                    && !pluginTargets(of: source).contains(target) {
                    model.set(key, .string(""))
                }
            }
        case .installed, .removed, .voicePackageChosen:
            break  // a new language changes no setting; the voice models are VoiceController's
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

    /// The plugin that translates instead of the built-in model; the model's controls wait then.
    var translationPlugin: String? { ModelRules.plugin(.translate, in: model.document) }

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

    /// A language is chosen and the candidate window is horizontal, where translations are not shown.
    var layoutHidesTranslations: Bool {
        model.string("style.layout") == "horizontal" && GlossaryCatalog.sources.contains { !chosen($0).isEmpty }
    }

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
    /// while a package of the model is being opened, which may bring the same. Windows shows no
    /// button while the model is tried (nor Remove, and the import waits).
    var canPressTranslator: Bool {
        if testing { return false }
        switch packs.translator.button {
        case .cancel: return true
        case .checking: return false
        case .download, .check, .update:
            return hasTranslator && translationPlugin == nil && !packs.importing.contains(.translator)
        }
    }

    var canImportTranslator: Bool { hasTranslator && translationPlugin == nil && !testing && packs.canImport(.translator) }

    /// Also without the program (what was downloaded can be deleted), but not while a package of
    /// this model is being opened: its question would replace this one.
    var canRemoveTranslator: Bool {
        packs.translator.canRemove && translationPlugin == nil && !testing && !packs.importing.contains(.translator)
    }
}
