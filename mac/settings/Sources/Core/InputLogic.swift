// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What the Languages & input page does (settings/web/pages/input.js, input_panels.js of the Windows
// program), apart from the view (App/InputPage.swift, App/InputPanels.swift):
//
//  * which Traditional data the input method has: Traditional is offered only when its pinyin data
//    is installed, and of its built-in methods only those whose files are listed
//    (input_methods.cc hant_ready, hant_methods_not_installed). The app reads the dictionary manifest
//    of the input method it is inside of (Contents/Resources/<ZhiyiDataSubdir>/dictionary_manifest.json); where
//    there is none to read (a build directory, the fake backend) everything is offered;
//  * the language and method in use: input_state.json of the data folder, read again when the input
//    method posts the distributed notification "<its bundle id>.inputStateChanged" after a switch key
//    (with the configuration, which may have a new method in use);
//  * every edit: InputRules on the document, written as one edit (ConfigModel.writeInput);
//  * the names the list shows, the sub-page open and where a search result goes (InputPlaces).

import Combine
import Foundation

/// Which Traditional data the input method has.
struct InputDataAvailability: Equatable, Sendable {
    var hantReady: Bool
    /// The built-in Traditional methods whose files are not installed.
    var hantMissing: [String]

    /// Nothing to read: everything is offered (every package ships the Traditional data).
    static let everything = InputDataAvailability(hantReady: true, hantMissing: [])

    /// What `manifest` (dictionary_manifest.json, its text) says; `folder`: where its paths start.
    /// A manifest that does not read offers nothing of Traditional.
    static func read(manifest data: Data?, folder: URL) -> InputDataAvailability {
        guard let data, let json = try? JSONValue.parse(String(decoding: data, as: UTF8.self)),
              let files = json.value(at: ["files"])?.arrayValue else {
            return InputDataAvailability(hantReady: false, hantMissing: [])
        }
        var roles: [String: (path: String, size: Int)] = [:]
        for file in files {
            guard let role = file.value(at: ["role"])?.stringValue, let path = file.value(at: ["path"])?.stringValue,
                  !role.isEmpty, !path.isEmpty, roles[role] == nil else { continue }
            roles[role] = (path, file.value(at: ["size"])?.intValue ?? -1)
        }
        func listed(_ names: [String]) -> Bool { names.allSatisfy { roles[$0] != nil } }
        // The pinyin data must be there at its size (hant_data_installed); the others only listed.
        let ready = ["pinyin_hant_dict", "pinyin_hant_idx", "pinyin_hant_topn"].allSatisfy { role in
            guard let entry = roles[role] else { return false }
            let url = folder.appendingPathComponent(entry.path.replacingOccurrences(of: "\\", with: "/"))
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
            return size == entry.size
        }
        let missing = InputMethods.hantBuiltin.filter { method in
            if method == "jyutping" { return !listed(["jyutping_dict", "jyutping_idx", "jyutping_spellings"]) }
            if method == "wubi" { return !listed(["wubi_hant_dict", "wubi_hant_prefix_index"]) }
            let id = InputMethods.tableID(of: method)
            if InputMethods.builtinTableIDs.contains(id) {
                return !listed(["table_\(id)_dict", "table_\(id)_index", "table_\(id)_meta"])
            }
            return false
        }
        return InputDataAvailability(hantReady: ready, hantMissing: missing)
    }

    /// The manifest of the input method at `host` (its bundle).
    static func of(inputMethodAt host: URL) -> InputDataAvailability {
        let folder = InputMethodHost.dataDirectory(ofInputMethodAt: host)
        return read(manifest: try? Data(contentsOf: folder.appendingPathComponent("dictionary_manifest.json")), folder: folder)
    }
}

/// The page's names of languages and methods (input.js langName, methodName, pairName).
enum InputNames {
    static func language(_ language: InputLanguage) -> String {
        switch language {
        case .hans: return "input.lang_zh_hans"
        case .english: return "input.lang_en"
        case .hant: return "input.lang_zh_hant"
        case .mixed: return "playground.uni.mixed"
        }
    }

    /// The forms "auto" gives now (input_methods.cc hant_variant_for with Traditional's method in
    /// use): zhuyin Taiwan's, jyutping Hong Kong's, any other method the region's (auto_variant).
    static func automaticVariant(_ m: InputMethods) -> String {
        if m.hantVariant != "auto" { return m.hantVariant }
        switch m.hantInputStyle {
        case "zhuyin": return "tw"
        case "jyutping": return "hk"
        default: return m.hantAutoVariant
        }
    }

    /// The text of "auto" in the forms' list: "Automatic (Taiwan)".
    static func automaticVariantText(_ m: InputMethods, strings: UIStrings) -> String {
        LocalText.filled("mac.input.variant_auto", [.key("input.variant_" + automaticVariant(m))]).resolve(strings)
    }

    static func badge(_ language: InputLanguage) -> String {
        switch language {
        case .hans, .mixed: return "input.badge_zh_hans"  // 混输 is not in the round: never shown
        case .english: return "input.badge_en"
        case .hant: return "input.badge_zh_hant"
        }
    }

    /// The key of a method's name; nil for an imported table (its name is its "shape_tables" entry's).
    static func methodKey(_ language: InputLanguage, _ method: String) -> String? {
        switch method {
        case "full": return language == .hans ? "input.m_full" : "input.m_pinyin"
        case "shuangpin": return "input.m_shuangpin"
        case "wubi": return language == .hant ? "input.m_wubi_hant" : "input.m_wubi"
        case "zhuyin": return "input.m_zhuyin"
        case "jyutping": return "input.m_jyutping"
        case "words": return "input.m_words"
        case "letters": return "input.m_letters"
        case "table:cangjie5": return "input.m_cangjie5"
        case "table:cangjie3": return "input.m_cangjie3"
        case "table:quick3": return "input.m_quick3"
        case "table:array30": return "input.m_array30"
        default: return nil
        }
    }

    static func method(_ language: InputLanguage, _ method: String, state: InputState, strings: UIStrings) -> String {
        if let key = methodKey(language, method) { return strings(key) }
        let name = InputRules.importedName(state.methods, language, method) ?? ""
        return name.isEmpty ? InputMethods.tableID(of: method) : name
    }

    /// "繁體中文 · 注音" (input.name_pair), or the language alone.
    static func pair(_ language: InputLanguage, _ method: String?, state: InputState, strings: UIStrings) -> String {
        guard let method else { return strings(self.language(language)) }
        return strings.format("input.name_pair", [strings(self.language(language)), self.method(language, method, state: state, strings: strings)])
    }

    /// Where a language keeps its method in use.
    static func currentPath(_ language: InputLanguage) -> String {
        switch language {
        case .hans: return "engine.input_style"
        case .english: return "english.word_mode"
        case .hant: return "languages.zh_hant.input_style"
        case .mixed: return "languages.mixed.input_style"
        }
    }

    /// The name of an aux-code key (the lead key's and the gather key's lists).
    static func auxKey(_ key: String) -> String {
        switch key {
        case "/": return "advanced.aux_code_key_slash"
        case ",": return "advanced.aux_code_key_comma"
        default: return "advanced.aux_code_key_backtick"
        }
    }

    /// The zhuyin layouts' names, in the order the list shows them.
    static func zhuyinLayout(_ id: String) -> String { "zhuyin.layout_\(ZhuyinMethodSettings.layouts.contains(id) ? id : "dachen")" }
}

/// A sub-page of the Languages & input page: a language's own (method nil) or a method's.
struct InputPanel: Hashable, Sendable {
    var language: InputLanguage
    var method: String?

    /// What kind of panel it is.
    var kind: InputMethodKind? { method.map { InputMethodKind(language, $0) } }
}

/// Where the search anchors of the page are (input.js PLACES and reveal).
enum InputPlaces {
    enum Place: Equatable, Sendable {
        /// The switch card and the list.
        case page
        case pinyin, shuangpin, zhuyin, jyutping, table, words
        /// Simplified Wubi 86's own (sentence input).
        case wubi
        /// Simplified's own panel (its punctuation), Traditional's, English's.
        case hansPanel, hantPanel, englishPanel
    }

    static let places: [String: Place] = [
        "language-memory": .page, "switch-lang": .page, "switch-method": .page, "languages": .page,
        "shuangpin-scheme": .shuangpin,
        "fuzzy-enable": .pinyin, "fuzzy-region": .pinyin, "fuzzy-initials": .pinyin, "fuzzy-finals": .pinyin,
        "aux-code": .pinyin, "aux-scheme": .pinyin, "aux-key": .pinyin, "aux-match": .pinyin, "aux-show": .pinyin,
        "aux-user": .pinyin, "aux-direct": .shuangpin, "aux-direct-first": .shuangpin,
        "aux-direct-sentence": .shuangpin, "aux-gather": .shuangpin,
        "tab-key": .pinyin, "shift-letter": .pinyin, "english-candidates": .pinyin, "english-mixed": .pinyin,
        "mixed-space": .pinyin,
        "english-correction": .words, "auto-space": .words,
        "punctuation": .hansPanel, "punctuation-en": .englishPanel,
        "hant-variant": .hantPanel, "punctuation-preset": .hantPanel,
        "table-import": .page,
        "table-name": .table, "table-source": .table, "table-max-len": .table, "wubi-auto-commit": .table,
        "wubi-sentence": .wubi,
        "wubi-overflow": .table, "table-before-empty": .table, "wubi-empty": .table, "table-select-keys": .table,
        "table-short-first": .table, "table-words": .table, "wubi-code-hint": .table, "table-pinyin": .table,
        "table-pinyin-key": .table, "table-make": .table,
        "zy-layout": .zhuyin, "zy-mode": .zhuyin, "zy-tone": .zhuyin, "zy-initials": .zhuyin, "zy-select-from": .zhuyin,
        "zy-space": .zhuyin, "zy-esc": .zhuyin, "zy-tab-break": .zhuyin, "zy-select-keys": .zhuyin,
        "jp-initials": .jyutping, "jp-tab-key": .jyutping, "jp-lazy": .jyutping, "jp-pairs": .jyutping, "jp-colloquial": .jyutping,
        "jp-data": .jyutping,
    ]

    /// The anchors that are on no panel while Traditional's data (or that method's) is not installed.
    static func hiddenAnchors(_ availability: InputDataAvailability) -> Set<String> {
        var hidden: Set<String> = []
        for (anchor, place) in places {
            let method: String?
            switch place {
            case .hantPanel: method = nil
            case .zhuyin: method = "zhuyin"
            case .jyutping: method = "jyutping"
            default: continue
            }
            if !availability.hantReady || method.map(availability.hantMissing.contains) == true { hidden.insert(anchor) }
        }
        return hidden
    }

    /// The panel a search anchor opens: the one open when it has the row, else the one in use when it
    /// has it, else the first of its kind (Simplified full pinyin for the pinyin rows). nil: the list
    /// (the page's own rows) or an anchor that is not of this page.
    static func panel(for anchor: String, open: InputPanel?, inUse: InputPanel, rows: (InputLanguage) -> [String]) -> InputPanel?? {
        guard let place = places[anchor] else { return .none }
        if place == .page { return .some(nil) }
        func fits(_ panel: InputPanel) -> Bool {
            switch panel.kind {
            case nil:
                switch place {
                case .hansPanel: return panel.language == .hans || panel.language == .hant
                case .hantPanel: return panel.language == .hant
                case .englishPanel: return panel.language == .english
                default: return false
                }
            case .pinyin?: return place == .pinyin
            case .shuangpin?: return place == .pinyin || place == .shuangpin
            case .zhuyin?: return place == .zhuyin
            case .jyutping?: return place == .jyutping
            case .table?: return place == .table || (place == .wubi && panel.language == .hans && panel.method == "wubi")
            case .words?: return place == .words
            default: return false
            }
        }
        if let open, fits(open) { return .some(open) }
        if let method = inUse.method, fits(inUse), rows(inUse.language).contains(method) { return .some(inUse) }
        switch place {
        case .pinyin: return .some(InputPanel(language: .hans, method: "full"))
        case .shuangpin: return .some(InputPanel(language: .hans, method: "shuangpin"))
        case .zhuyin: return .some(InputPanel(language: .hant, method: "zhuyin"))
        case .jyutping: return .some(InputPanel(language: .hant, method: "jyutping"))
        case .table, .wubi: return .some(InputPanel(language: .hans, method: "wubi"))
        case .words: return .some(InputPanel(language: .english, method: "words"))
        case .hansPanel: return .some(InputPanel(language: .hans, method: nil))
        case .hantPanel: return .some(InputPanel(language: .hant, method: nil))
        case .englishPanel: return .some(InputPanel(language: .english, method: nil))
        case .page: return .some(nil)
        }
    }
}

/// The page's state that is not a setting: the data the input method has, the language and method in
/// use, and the sub-page open.
@MainActor
final class InputController: ObservableObject {
    let model: ConfigModel
    @Published private(set) var availability: InputDataAvailability
    /// `availability` has been read (at the app's start, RootView): until then Traditional reads as
    /// not installed, and the setup guide waits (it must not preselect nor write from a guess).
    @Published private(set) var availabilityKnown: Bool
    /// input_state.json as last read (nil: none, or not read).
    @Published private(set) var savedState: JSONValue?
    /// The sub-page shown (nil: the list).
    @Published var open: InputPanel?
    /// A row asked for by a search result, inside the sub-page `open` (App/InputPage.swift shows it).
    @Published var pendingAnchor: String?

    /// data/zhuyin_layouts.json as read (nil: none, or not read yet), for the Zhuyin panel's keyboard.
    @Published private(set) var zhuyinLayouts: JSONValue?

    /// The downloaded model can do 混输 (AdvancedController tells it when it has read the files).
    @Published var hasMixedModel = false
    /// 混输 can be typed (uni::mixed_ready): 高级模型 is on, and a plugin or the downloaded model serves
    /// it. Of the settings as they are now, which may load or change after the files are read.
    var mixedReady: Bool {
        guard model.value(AdvancedKeys.enable).boolValue == true else { return false }
        return hasMixedModel || AdvancedFunction.mixed.role.flatMap { ModelRules.plugin($0, in: model.document) }.map { !isGone($0) } == true
    }
    /// The plugin is not on this Mac (AdvancedController.follow): then the downloaded model serves.
    var isGone: @MainActor (String) -> Bool = { _ in false }
    /// 混输 is on and can be typed (view.input.mixedOn).
    var mixedOn: Bool { mixedReady && mixedTicked }
    /// Its switch, whether or not a model serves it: its key has a row then.
    var mixedTicked: Bool { InputRules.mixedTicked(state.methods) }
    /// Why 混输's key does nothing (input.js mixedRow), a text key; nil: it works.
    var mixedIssue: String? {
        SwitchKeys(document: model.document).mixedIssue ?? (mixedOn ? nil : "input.mixed_unavailable")
    }
    /// Each application has its own input state (Windows 1.9.6): the window then knows the default, not
    /// what is in use.
    var perApplication: Bool { value(InputRules.memoryScope) == .string("app") }

    /// "Clear app input records" asks first; what the last clearing said (a text key).
    @Published var confirmingClear = false
    @Published private(set) var clearing = false
    @Published private(set) var clearResult: (key: String, failed: Bool)?

    func clearApplications() async {
        guard !clearing else { return }
        clearing = true
        clearResult = nil
        do {
            try await model.backend.perform(.clearAppLanguages)
            clearResult = ("input.memory_cleared", false)
        } catch {
            clearResult = ("input.memory_clear_failed", true)
        }
        clearing = false
    }

    private let readAvailability: @Sendable () -> InputDataAvailability
    private let zhuyinLayoutsFile: URL?
    private let locator: (any PhraseFolderLocator)?
    private var following: AnyCancellable?

    /// `readAvailability`: what the input method has (none given: everything); `locator`: the data
    /// folder, for input_state.json (none: nothing is read).
    init(model: ConfigModel, availability readAvailability: (@Sendable () -> InputDataAvailability)? = nil,
         locator: (any PhraseFolderLocator)? = nil, zhuyinLayouts: URL? = nil) {
        self.model = model
        self.zhuyinLayoutsFile = zhuyinLayouts
        self.readAvailability = readAvailability ?? { .everything }
        self.locator = locator
        availability = readAvailability == nil ? .everything : InputDataAvailability(hantReady: false, hantMissing: [])
        availabilityKnown = readAvailability == nil
    }

    var state: InputState { InputState(document: model.document) }

    var context: InputRules.SetContext {
        var context = InputRules.SetContext()
        context.hantReady = availability.hantReady
        return context
    }

    /// The languages shown, in the user's order.
    func languages(_ state: InputState) -> [InputLanguage] {
        let shown = InputRules.shownLanguages(hantReady: availability.hantReady)
        return state.methods.languageOrder.filter(shown.contains)
    }

    /// A language's method rows: not Traditional's built-in methods whose files are not installed.
    func rows(_ state: InputState, _ language: InputLanguage) -> [String] {
        let all = state.methods.list(language).order
        return language == .hant ? all.filter { !availability.hantMissing.contains($0) } : all
    }

    /// The ticked methods that have a row (the last of them cannot be unticked).
    func shownTicked(_ state: InputState, _ language: InputLanguage) -> [String] {
        let shown = rows(state, language)
        return state.methods.list(language).methods.filter(shown.contains)
    }

    func cycle(_ state: InputState) -> [InputLanguage] {
        (InputRules.value(state, "languages.cycle", hantReady: availability.hantReady)?.arrayValue ?? [])
            .compactMap { $0.stringValue.flatMap(InputLanguage.init(rawValue:)) }
    }

    func now(_ state: InputState) -> (language: InputLanguage, method: String, mixed: Bool) {
        InputRules.now(state, saved: savedState, hantReady: availability.hantReady, mixedReady: mixedReady)
    }

    // MARK: Reading

    /// Reads what the input method has and the state it saved.
    func load() async {
        await loadAvailability()
        await readSavedState()
    }

    /// Reads what the input method has (the window does at its start: the setup guide, About and
    /// the search need it before the Languages & input page is ever opened).
    func loadAvailability() async {
        let read = readAvailability
        let found = await Task.detached(priority: .utility) { read() }.value
        if found != availability { availability = found }
        if !availabilityKnown { availabilityKnown = true }
        if zhuyinLayouts == nil, let file = zhuyinLayoutsFile {
            let text = await Task.detached(priority: .utility) { try? String(contentsOf: file, encoding: .utf8) }.value
            zhuyinLayouts = text.flatMap { try? JSONValue.parse($0) }
        }
    }

    /// The Zhuyin panel's keyboard of a layout (no legends before the layouts are read).
    func zhuyinKeyboard(_ layout: String) -> SchemeKeyboard {
        ZhuyinKeyboard.keyboard(layouts: zhuyinLayouts, layout: layout)
    }

    private func readSavedState() async {
        guard let locator, let folder = try? await locator.dataFolder() else { return }
        let file = folder.appendingPathComponent("input_state.json")
        let text = await Task.detached(priority: .utility) { try? String(contentsOf: file, encoding: .utf8) }.value
        let parsed = text.flatMap { try? JSONValue.parse($0) }
        if parsed != savedState { savedState = parsed }
    }

    /// The name of the notification the input method posts after a language or method switch.
    static func notificationName(inputMethod bundleIdentifier: String) -> Notification.Name {
        Notification.Name(bundleIdentifier + ".inputStateChanged")
    }

    /// Follows the input method's switches: the saved state and the configuration are read again.
    func follow(inputMethod bundleIdentifier: String,
                center: NotificationCenter = DistributedNotificationCenter.default()) {
        guard following == nil, !bundleIdentifier.isEmpty else { return }
        following = center.publisher(for: Self.notificationName(inputMethod: bundleIdentifier))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Task { await self.switched() }
                }
            }
    }

    /// The input method switched the language or the method: the dot of the list moves; an open
    /// sub-page stays open.
    func switched() async {
        await readSavedState()
        await model.reload()
    }

    // MARK: Editing

    /// Sets `path` by the page's rules; false (and nothing changes) when they refuse it.
    @discardableResult
    func set(_ path: String, _ value: JSONValue) -> Bool { trySet(path, value) == nil }

    /// `set` with the reason of a refusal (`disabled` too while no settings are loaded).
    func trySet(_ path: String, _ value: JSONValue) -> InputSetError? {
        let before = state
        var next = before
        if let error = InputRules.set(&next, path, value, context: context) { return error }
        return model.writeInput(next, before: before) ? nil : .disabled
    }

    func value(_ path: String) -> JSONValue? { InputRules.value(state, path, hantReady: availability.hantReady) }

    func enabled(_ path: String) -> Bool { InputRules.enabled(state, path) }

    /// A language's tick: in the switch key's cycle or not (the last one stays).
    @discardableResult
    func toggleLanguage(_ language: InputLanguage) -> Bool {
        let state = state
        let cycle = cycle(state)
        let next = cycle.contains(language) ? cycle.filter { $0 != language }
            : languages(state).filter { $0 == language || cycle.contains($0) }
        guard !next.isEmpty else { return false }
        return set("languages.cycle", .array(next.map { .string($0.id) }))
    }

    /// A method's tick (the last shown one stays).
    @discardableResult
    func toggleMethod(_ language: InputLanguage, _ method: String) -> Bool {
        let state = state
        let list = state.methods.list(language)
        let next = list.methods.contains(method) ? list.methods.filter { $0 != method }
            : list.order.filter { $0 == method || list.methods.contains($0) }
        let shown = rows(state, language)
        guard next.contains(where: shown.contains) else { return false }
        return set("languages.\(language.id).methods", .array(next.map(JSONValue.string)))
    }

    /// The dot: the method a language uses now (an unticked one is ticked).
    @discardableResult
    func makeCurrent(_ language: InputLanguage, _ method: String) -> Bool {
        set(InputNames.currentPath(language), language == .english ? .bool(method == "words") : .string(method))
    }

    /// A row moved from `from` to `to` among the rows shown (languages: method nil).
    @discardableResult
    func move(_ language: InputLanguage?, from: Int, to: Int) -> Bool {
        let state = state
        if let language {
            var shown = rows(state, language)
            guard shown.indices.contains(from), shown.indices.contains(to), from != to else { return false }
            let item = shown.remove(at: from)
            shown.insert(item, at: to)
            // A method without a row (its files not installed) keeps a place after the shown ones.
            let all = state.methods.list(language).order
            return set("languages.\(language.id).order", .array((shown + all.filter { !shown.contains($0) }).map(JSONValue.string)))
        }
        var order = languages(state)
        guard order.indices.contains(from), order.indices.contains(to), from != to else { return false }
        let item = order.remove(at: from)
        order.insert(item, at: to)
        return set("languages.order", .array(order.map { .string($0.id) }))
    }

    /// "Copy settings from…".
    @discardableResult
    func copy(to panel: InputPanel, from source: InputPanel) -> Bool {
        guard let method = panel.method, let fromMethod = source.method else { return false }
        let before = state
        var next = before
        guard InputRules.copyFrom(&next, panel.language, method, from: source.language, fromMethod) else { return false }
        return model.writeInput(next, before: before)
    }

    func copySources(_ panel: InputPanel) -> [InputPanel] {
        guard let method = panel.method else { return [] }
        let state = state
        return InputRules.copySources(state, panel.language, method, shown: languages(state), rows: { self.rows(state, $0) })
            .map { InputPanel(language: $0.0, method: $0.1) }
    }

    /// "Restore defaults".
    @discardableResult
    func reset(_ panel: InputPanel) -> Bool {
        guard let method = panel.method else { return false }
        let before = state
        var next = before
        guard InputRules.reset(&next, panel.language, method, defaults: .packageDefaults) else { return false }
        return model.writeInput(next, before: before)
    }

    /// Opens a sub-page when it is shown (its language and, for a method, its row).
    @discardableResult
    func show(_ panel: InputPanel?) -> Bool {
        guard let panel else {
            open = nil
            return true
        }
        let state = state
        guard languages(state).contains(panel.language) else { return false }
        if let method = panel.method, !rows(state, panel.language).contains(method) { return false }
        open = panel
        return true
    }

    /// A search result's row: the sub-page it is on opens (InputPlaces); false for an anchor of
    /// another page.
    @discardableResult
    func reveal(_ anchor: String) -> Bool {
        let state = state
        let now = now(state)
        guard let target = InputPlaces.panel(for: anchor, open: open, inUse: InputPanel(language: now.language, method: now.method),
                                            rows: { self.rows(state, $0) }) else { return false }
        guard let panel = target else {
            open = nil
            return true
        }
        guard show(panel) else { return false }
        pendingAnchor = anchor
        // Hidden while the switch that includes it is on: that one is shown.
        if anchor == "aux-direct-sentence", value("methods.\(panel.language.rawValue).shuangpin.aux_direct_first") == .bool(true) {
            pendingAnchor = "aux-direct-first"
        }
        return true
    }

    /// The open sub-page is gone (a table deleted, Traditional's files removed): back to the list.
    func dropGonePanel() {
        if let open, !show(open) { self.open = nil }
    }
}

extension ConfigModel {
    /// The schemes of a kind the methods use (the old key's value too; the methods' only once the
    /// user's file has them, before that they are the old key's copies), each once (scheme_refs).
    func schemeRefs(_ kind: SchemeKind) -> [String] {
        let state = InputState(document: document)
        let shuangpin = kind == .shuangpin
        var refs = [string(shuangpin ? "engine.shuangpin_scheme" : "advanced.aux_code_scheme")]
        guard state.methods.inUserFile else { return refs }
        for language in [InputLanguage.hans, .hant] {
            for method in shuangpin ? ["shuangpin"] : ["full", "shuangpin"] {
                let ref = InputRules.methodValues(state.methods, language, method)[shuangpin ? "shuangpin_scheme" : "aux_code_scheme"]?
                    .stringValue ?? ""
                if !refs.contains(ref) { refs.append(ref) }
            }
        }
        return refs
    }

    /// Every method that uses the scheme `from` uses `to` (a removed scheme's fallback; replace_scheme
    /// and scheme_patch of input_view_model.cc): the old key, and each method when the user's file has
    /// the methods. False when nothing is loaded.
    @discardableResult
    func replaceScheme(_ kind: SchemeKind, from: String, to: String) -> Bool {
        let before = InputState(document: document)
        var next = before
        for language in [InputLanguage.hans, .hant] {
            for method in ["full", "shuangpin"] {
                var p = InputRules.pinyin(next.methods, language, method)
                if kind == .shuangpin && p.shuangpinScheme == from { p.shuangpinScheme = to }
                if kind == .aux && p.auxCodeScheme == from { p.auxCodeScheme = to }
                if language == .hant { next.methods.hantPinyin[method] = p } else { next.methods.hansPinyin[method] = p }
            }
        }
        // The old keys follow Simplified's methods (InputMethods.flatKeys); a file without the methods
        // gets only them.
        return writeInput(next, before: before)
    }
}
