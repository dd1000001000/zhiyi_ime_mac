// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide's languages and input methods (Windows 1.9.0: the installer's two pages). What
// is preselected and written is Core/FirstRunLanguages.swift.

import SwiftUI

/// The setup's languages and input methods with the simple settings (FirstRunLanguages): shown
/// while the settings have no languages, then written as one edit. Saved by the input method, so
/// shown once it answers, and once the window knows whether Traditional's data is installed
/// (InputController.availabilityKnown): it neither preselects nor writes from a guess.
struct GuideLanguagesSection: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @State private var choice: FirstRunChoice?
    @State private var written = false

    private var withHant: Bool { input.availability.hantReady }

    var body: some View {
        if model.loadState == .ready && input.availabilityKnown && (written || FirstRunLanguages.needed(document: model.document)) {
            Section(text.tr("mac.guide.card_languages")) {
                if written {
                    HintText(text.tr("mac.guide.languages_done"))
                } else if let choice {
                    HintText(text.tr("mac.guide.languages_intro"))
                    ForEach(languages(choice), id: \.self) { language in
                        Toggle(text.tr(InputNames.language(language)), isOn: languageBinding(language.id))
                        if choice.languages.contains(language.id) { methods(language) }
                    }
                    simpleSettings(choice)
                    HStack {
                        if FirstRunLanguages.incomplete(choice, withHant: withHant) {
                            HintText(text.tr("mac.guide.languages_need_one"))
                        }
                        Spacer()
                        Button(text.tr("mac.guide.languages_apply")) { apply(choice) }
                            .disabled(FirstRunLanguages.incomplete(choice, withHant: withHant))
                    }
                }
            }
            .onAppear(perform: prepare)
        }
        EmptyView().task { await input.loadAvailability() }
    }

    private func prepare() {
        guard choice == nil else { return }
        let variant = FirstRunLanguages.autoVariant(region: Locale.current.region?.identifier,
                                                    preferredLanguages: Locale.preferredLanguages)
        choice = FirstRunLanguages.preselected(interfaceLanguage: text.strings.language, autoVariant: variant,
                                               withHant: withHant, document: model.document)
    }

    private func languages(_ choice: FirstRunChoice) -> [InputLanguage] {
        let shown = InputRules.shownLanguages(hantReady: withHant)
        // The order written (Traditional first: Traditional, English, Simplified).
        return choice.hantFirst && withHant ? [.hant, .english, .hans] : shown
    }

    @ViewBuilder
    private func methods(_ language: InputLanguage) -> some View {
        let ids = language == .hans ? FirstRunLanguages.hansMethods
            : language == .english ? FirstRunLanguages.enMethods : FirstRunLanguages.hantMethods
        HStack(spacing: 16) {
            ForEach(ids, id: \.self) { method in
                Toggle(text.tr(InputNames.methodKey(language, method) ?? method), isOn: methodBinding(language, method))
            }
        }
        .padding(.leading, 20)
    }

    @ViewBuilder
    private func simpleSettings(_ choice: FirstRunChoice) -> some View {
        if choice.ticked("zh_hans", "shuangpin") {
            schemePicker(text.tr("general.shuangpin_scheme"), \.hansScheme)
        }
        if choice.ticked("zh_hans", "full") || choice.ticked("zh_hans", "shuangpin") {
            Picker(text.tr("mac.guide.fuzzy"), selection: field(\.fuzzyRegion)) {
                ForEach(FirstRunLanguages.fuzzyOptions(choice), id: \.self) { region in
                    Text(text.tr(region == "off" ? "mac.guide.fuzzy_off" : "fuzzy.region_" + region)).tag(region)
                }
            }
        }
        if withHant && choice.ticked("zh_hant") {
            Picker(text.tr("input.variant"), selection: field(\.hantVariant)) {
                ForEach(FirstRunLanguages.variants, id: \.self) { Text(text.tr("input.variant_" + $0)).tag($0) }
            }
            Picker(text.tr("input.hant_punct_preset"), selection: field(\.hantPunct)) {
                Text(text.tr("input.hant_punct_corner") + " " + text.tr("input.hant_punct_corner_marks")).tag("corner")
                Text(text.tr("input.hant_punct_curly") + " " + text.tr("input.hant_punct_curly_marks")).tag("curly")
            }
            if choice.ticked("zh_hant", "shuangpin") {
                schemePicker(text.tr("input.lang_zh_hant") + " · " + text.tr("general.shuangpin_scheme"), \.hantScheme)
            }
            if choice.ticked("zh_hant", "zhuyin") {
                Picker(text.tr("zhuyin.layout"), selection: field(\.zhuyinLayout)) {
                    ForEach(FirstRunLanguages.zhuyinLayouts, id: \.self) { Text(text.tr("zhuyin.layout_" + $0)).tag($0) }
                }
            }
            if choice.ticked("zh_hant", "jyutping") {
                Toggle(text.tr("jyutping.colloquial_first"), isOn: flag(\.jyutpingColloquial))
            }
        }
        // English words: spelling correction and automatic spaces (the installer's page has both).
        if choice.ticked("en", "words") {
            HStack(spacing: 16) {
                Toggle(text.tr("general.english_correction"), isOn: flag(\.enCorrection))
                Toggle(text.tr("general.auto_space"), isOn: flag(\.enAutoSpace))
            }
        }
    }

    private func schemePicker(_ title: String, _ path: WritableKeyPath<FirstRunChoice, String>) -> some View {
        Picker(title, selection: field(path)) {
            ForEach(FirstRunLanguages.shuangpinSchemes, id: \.self) { Text(text.tr(ShuangpinChoice.titleKey(for: $0))).tag($0) }
        }
    }

    private func field(_ path: WritableKeyPath<FirstRunChoice, String>) -> Binding<String> {
        Binding(get: { choice?[keyPath: path] ?? "" }, set: { choice?[keyPath: path] = $0 })
    }

    private func flag(_ path: WritableKeyPath<FirstRunChoice, Bool>) -> Binding<Bool> {
        Binding(get: { choice?[keyPath: path] ?? false }, set: { choice?[keyPath: path] = $0 })
    }

    private func languageBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { choice?.languages.contains(id) == true }, set: { on in
            if on { choice?.languages.insert(id) } else { choice?.languages.remove(id) }
        })
    }

    private func methodBinding(_ language: InputLanguage, _ method: String) -> Binding<Bool> {
        let path: WritableKeyPath<FirstRunChoice, Set<String>> = language == .hans ? \.hans : language == .english ? \.en : \.hant
        return Binding(get: { choice?[keyPath: path].contains(method) == true }, set: { on in
            if on { choice?[keyPath: path].insert(method) } else { choice?[keyPath: path].remove(method) }
        })
    }

    private func apply(_ choice: FirstRunChoice) {
        written = model.writeFirstRun(choice, withHant: withHant)
    }
}
