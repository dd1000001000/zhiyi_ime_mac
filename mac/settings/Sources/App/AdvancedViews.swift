// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 高级模型 on the Playground page (settings/web/playground/advanced.js): its card there, and its
// sub-page with the switch, the model's files, where it runs and its functions; 混输 has a sub-page
// of its own, 记忆's is MemoryViews.swift. The rules are Core/AdvancedLogic.swift. The controls are
// here and not in PlaygroundPage.swift, because what they show is the controller's: a switch whose
// files are not there counts as off.

import SwiftUI

/// What goes after a description: " · " and a hint, orange when it warns.
struct DescribedHint: View {
    @EnvironmentObject var text: Localizer
    let description: String
    var hint: AdvancedController.Hint?

    var body: some View {
        (Text(description) + tail)
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var tail: Text {
        guard let hint else { return Text(verbatim: "") }
        let words = Text(verbatim: " · " + hint.text.resolve(text.strings))
        return hint.warns ? words.foregroundStyle(.orange) : words
    }
}

/// › to a sub-page.
struct OpenPlaceButton: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    let place: AdvancedPlace

    var body: some View {
        let name = text.strings.format("input.open_settings", [text.tr(place.titleKey)])
        Button { advanced.show(place) } label: { Image(systemName: "chevron.right") }
            .buttonStyle(.borderless)
            .help(name)
            .accessibilityLabel(name)
    }
}

/// The card on the page: its switch, and the way to the sub-page, which turning it on opens too.
struct AdvancedModelCard: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Button(text.tr("playground.uni.title")) { advanced.show(.model) }
                        .buttonStyle(.plain)
                    HintText(text.tr(advanced.descriptionKey))
                }
                Spacer()
                AdvancedSwitch(opens: true)
                OpenPlaceButton(place: .model)
            }
        }
    }
}

/// The main switch.
struct AdvancedSwitch: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    var opens = false

    var body: some View {
        Toggle(text.tr("playground.uni.title"), isOn: Binding(get: { advanced.switchedOn }, set: { on in
            advanced.turn(on)
            if on && opens { advanced.show(.model) }
        }))
        .labelsHidden()
        .toggleStyle(.switch)
        .disabled(!advanced.canSwitch)
    }
}

/// ‹ and the way back, as a method's sub-page of the Languages & input page has.
struct AdvancedCrumbs: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    let place: AdvancedPlace

    var body: some View {
        let back = text.tr(place.parent == nil ? "playground.uni.back" : "playground.uni.mixed_back")
        HStack(spacing: 6) {
            Button { advanced.back() } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
                .keyboardShortcut("[", modifiers: .command)
                .help(back)
                .accessibilityLabel(back)
            Button(text.tr("nav.playground")) { advanced.show(nil) }.buttonStyle(.link)
            Text("›").foregroundStyle(.secondary)
            if let parent = place.parent {
                Button(text.tr(parent.titleKey)) { advanced.show(parent) }.buttonStyle(.link)
                Text("›").foregroundStyle(.secondary)
            }
            Text(text.tr(place.titleKey)).bold()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.tr("input.crumbs"))
    }
}

/// The open sub-page.
struct AdvancedPlaceView: View {
    let place: AdvancedPlace

    var body: some View {
        Section { AdvancedCrumbs(place: place) }
        switch place {
        case .model: AdvancedModelRows()
        case .mixed: MixedTypingRows()
        case .memory: MemoryRows()
        }
    }
}

struct AdvancedModelRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var advanced: AdvancedController

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(text.tr("playground.uni.title"))
                    HintText(text.tr(advanced.descriptionKey))
                }
                Spacer()
                AdvancedSwitch()
            }
            .searchAnchor("uni-enable")
            if !advanced.available { HintText(text.tr("mac.uni.no_program")) }
            AdvancedKindRow().searchAnchor("uni-model")
            AdvancedFilesRow().searchAnchor("uni-files")
            HStack {
                OfflinePackagesLink()
                Spacer()
                Button(text.tr("offline.import")) {
                    chooseOfflinePackage(title: text.tr("offline.pick_title")) { advanced.importPackage($0) }
                }
                .disabled(!advanced.canImport)
            }
            .searchAnchor("uni-offline")
            AdvancedDeviceRows()
        }
        Section(text.tr("playground.uni.functions")) {
            AdvancedFunctionRow(function: .mixed, opens: .mixed).searchAnchor("uni-mixed")
            if input.mixedTicked { MixedKeyRows().searchAnchor("uni-mixed-key") }
            OwnModelRow(function: .mixed)
            AdvancedFunctionRow(function: .correct).searchAnchor("uni-correct")
            if advanced.isOn(.correct) { SwitchKeysCard(page: .playground) }
            OwnModelRow(function: .correct)
            AdvancedFunctionRow(function: .memory, opens: .memory).searchAnchor("uni-memory")
            AdvancedFunctionRow(function: .choice).searchAnchor("uni-choice")
            OwnModelRow(function: .choice)
            AdvancedFunctionRow(function: .predict).searchAnchor("uni-predict")
            OwnModelRow(function: .predict)
        }
    }
}

/// The 0.5B or the 1.7B, for all functions.
struct AdvancedKindRow: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("playground.uni.model"), selection: Binding(get: { advanced.kind }, set: { advanced.choose($0) })) {
                ForEach(UniModelKind.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(!advanced.canChooseKind)
            HintText(text.strings.format("playground.uni.model_desc", UniModelKind.allCases.map(\.diskGB)))
        }
    }
}

/// The chosen model's files: their state, progress, download, update, check or cancel, remove, licenses.
struct AdvancedFilesRow: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text.tr(advanced.kind.titleKey))
                Text(advanced.ready ? advanced.status.resolve(text.strings) : advanced.note?.resolve(text.strings) ?? "")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ProgressLine(activity: advanced.activity)
                if let licenses = advanced.installed?.licenses, !licenses.isEmpty {
                    Menu(text.tr("mac.uni.licenses")) {
                        ForEach(licenses, id: \.self) { file in
                            Button(file.lastPathComponent) { NSWorkspace.shared.open(file) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            Spacer()
            ActionButton(button: advanced.button) { advanced.press() }
                .disabled(!advanced.canPress)
            if advanced.showsRemove {
                Button(text.tr("learning.remove")) { advanced.askRemove() }
                    .disabled(!advanced.canRemove)
            }
        }
    }
}

/// Where the model runs, how fast it is there, and how long it stays in memory.
struct AdvancedDeviceRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("learning.translator_device"), selection: Binding(get: { advanced.device }, set: { advanced.setDevice($0) })) {
                ForEach(LearningMenus.devices(selected: advanced.device), id: \.value) {
                    Text($0.title.resolve(text.strings)).tag($0.value)
                }
            }
            .disabled(!advanced.canChooseDevice)
            if let hint = advanced.deviceHint {
                Text(hint.text.resolve(text.strings))
                    .font(.callout)
                    .foregroundStyle(hint.warns ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .searchAnchor("uni-device")
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("mac.uni.threads"), selection: Binding(get: { advanced.threads }, set: { advanced.setThreads($0) })) {
                ForEach(1...advanced.threadLimit, id: \.self) { Text(verbatim: String($0)).tag($0) }
            }
            .disabled(!advanced.canChooseDevice)
            HintText(text.tr("mac.uni.threads_hint"))
        }
        .searchAnchor("uni-threads")
        VStack(alignment: .leading, spacing: 3) {
            Picker(text.tr("mac.uni.idle"), selection: Binding(get: { advanced.idleSeconds }, set: { advanced.setIdleSeconds($0) })) {
                ForEach(advanced.idleMenu, id: \.self) { seconds in
                    Text(AdvancedController.idleText(seconds).resolve(text.strings)).tag(seconds)
                }
            }
            HintText(text.tr("mac.uni.idle_hint"))
        }
        .searchAnchor("uni-idle")
    }
}

/// A function: its switch, why it cannot be used or what it would download, and its sub-page.
struct AdvancedFunctionRow: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    @EnvironmentObject var models: ModelsController  // what is wrong with its plugin
    let function: AdvancedFunction
    var opens: AdvancedPlace?

    var body: some View {
        let title = text.tr(function.titleKey)
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                DescribedHint(description: text.tr(function.descriptionKey), hint: advanced.hint(function))
            }
            Spacer()
            Toggle(title, isOn: Binding(get: { advanced.isOn(function) }, set: { advanced.turn(function, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .disabled(!advanced.canSwitch(function))
            if let opens { OpenPlaceButton(place: opens) }
        }
    }
}

/// Which model the function uses, and how much text before the caret a plugin gets. Shown when a plugin
/// can do it. A plugin is chosen after the input method has asked in its own window.
struct OwnModelRow: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    @EnvironmentObject var models: ModelsController
    let function: AdvancedFunction

    var body: some View {
        if let role = function.role {
            let row = models.ownRow(role)
            if row.shown {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Picker(text.tr("playground.uni.own_model"),
                               selection: Binding(get: { row.value }, set: { advanced.chooseModel(function, $0) })) {
                            ForEach(row.items) { Text($0.title.resolve(text.strings)).tag($0.value) }
                        }
                        .disabled(!advanced.canChooseModel(function))
                        .accessibilityLabel(text.tr(role.titleKey) + " " + text.tr("playground.uni.own_model"))
                        ContextMenu(role: role)
                    }
                    if let note = row.note { HintText(note.resolve(text.strings)) }
                    if models.waiting && models.choosing == role { HintText(text.tr("mac.models.waiting")) }
                }
                .padding(.leading, 16)
            }
        }
    }
}

// MARK: 混输

/// How each script is typed in 混输; a method without its data is left out.
struct MixedTypingRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController

    var body: some View {
        Section {
            Picker(text.tr("mcp.short_zh_hans"), selection: input.pick("methods.mixed.hans")) {
                Text(text.tr("input.m_full")).tag("full")
                Text(text.tr("input.m_shuangpin")).tag("shuangpin")
            }
            .searchAnchor("uni-mixed-hans")
            Toggle(text.tr("mcp.short_en"), isOn: input.flag("methods.mixed.en"))
                .searchAnchor("uni-mixed-en")
            if input.availability.hantReady {
                Picker(text.tr("mcp.short_zh_hant"), selection: input.pick("methods.mixed.hant")) {
                    ForEach(MixedMethodSettings.hantMethods.filter { !input.availability.hantMissing.contains($0) }, id: \.self) {
                        Text(text.tr("input.m_" + ($0 == "full" ? "pinyin" : $0))).tag($0)
                    }
                }
                .searchAnchor("uni-mixed-hant")
            }
            Toggle(text.tr("playground.uni.mixed_space"), isOn: input.flag("methods.mixed.space"))
                .searchAnchor("uni-mixed-space")
            Toggle(text.tr("playground.uni.mixed_expand"), isOn: input.flag("methods.mixed.expand_on_down"))
                .disabled(!input.enabled("methods.mixed.expand_on_down"))
                .searchAnchor("uni-mixed-expand")
        }
    }
}

// MARK: Questions and notices

/// Each button moves the controller on before it returns (README.md "Alerts").
struct AdvancedAlerts: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController

    func body(content: Content) -> some View {
        content
            .alert(question.title, isPresented: asking, actions: {
                Button(yes, role: destructive ? .destructive : nil) { advanced.answer(true) }
                Button(text.tr("button.cancel"), role: .cancel) { advanced.answer(false) }
            }, message: { Text(question.message) })
            .alert(notice.title, isPresented: telling, actions: {
                Button(text.tr("button.ok"), role: .cancel) { advanced.notice = nil }
            }, message: { Text(notice.message) })
    }

    private var destructive: Bool {
        if case .importOlder? = advanced.question?.kind { return false }
        return true
    }

    private var yes: String { text.tr(destructive ? "learning.remove" : "mac.wordlists.import_button") }
    private var question: PromptText { PromptText(advanced.question?.text.resolve(text.strings) ?? "") }
    private var notice: PromptText { PromptText(advanced.notice?.text.resolve(text.strings) ?? "") }

    private var asking: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { advanced.question != nil } }, set: { _ in })
    }

    private var telling: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { advanced.notice != nil } }, set: { _ in })
    }
}
