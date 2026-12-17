// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Fuzzy page's row of regions and saved presets (settings/web/pages/fuzzy.js): the list, "Save
// as preset" with the row that names it, and "Delete preset" for a saved one. What they do is
// Core/FuzzyLogic.swift.

import SwiftUI

struct FuzzyPresetSection: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    /// The page's (FuzzyPage.swift): the pairs' checks change it too.
    let selection: FuzzySelection
    @State private var naming = false
    @State private var name = ""

    private var presets: [FuzzyPreset] { FuzzyPreset.list(model.value(ConfigKey("engine.fuzzy_presets"))) }
    private var groups: [String] { model.stringList("engine.fuzzy_groups") }

    var body: some View {
        let presets = presets
        let shown = selection.shown(groups: groups, presets: presets)
        // The buttons follow the pairs' switch, as the list does.
        let off = !model.isEnabled("engine.fuzzy_groups")
        HStack {
            Picker(text.tr("fuzzy.region"), selection: model.fuzzyRegionBinding("engine.fuzzy_groups", selection: selection)) {
                Text(text.tr("fuzzy.region_custom")).tag(FuzzyChoice.custom)
                ForEach(Array(FuzzyRules.regions.enumerated()), id: \.offset) { index, region in
                    Text(text.tr(region.titleKey)).tag(FuzzyChoice.region(index))
                }
                if !presets.isEmpty {
                    Divider()
                    ForEach(presets, id: \.name) { Text($0.name).tag(FuzzyChoice.preset($0.name)) }
                }
            }
            .disabled(!model.isEnabled("engine.fuzzy_groups"))
            if case .preset(let chosen) = shown {
                Button(text.tr("fuzzy.delete_preset")) { delete(chosen) }
                    .disabled(off)
            }
            Button(text.tr("fuzzy.save_preset")) { startNaming(shown) }
                .disabled(off || naming)
        }
        .searchAnchor("fuzzy-region")
        if naming && !off {
            let note = FuzzyRules.saveNote(name: name, groups: groups, presets: presets)
            HStack {
                TextField(text.tr("fuzzy.preset_name"), text: $name)
                    .onSubmit { save() }
                    .onExitCommand { naming = false }
                Button(text.tr("button.ok")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!note.canSave)
                Button(text.tr("button.cancel")) { naming = false }
            }
            if let key = note.noteKey {
                HintText(key == "fuzzy.preset_full" ? text.strings.format(key, [String(ConfigSchema.maxFuzzyPresets)]) : text.tr(key))
            }
        }
    }

    private func startNaming(_ shown: FuzzyChoice) {
        if case .preset(let chosen) = shown { name = chosen } else { name = "" }
        naming = true
    }

    /// Saved under the typed name (replacing one of that name), and shown as chosen.
    private func save() {
        guard let list = FuzzyRules.saving(name: name, groups: groups, presets: presets),
              let saved = FuzzyPreset.savedName(name) else { return }
        if model.set("engine.fuzzy_presets", FuzzyRules.json(list)) {
            selection.saved(saved)
            naming = false
        }
    }

    /// Gone from the list; the checks stay, as Custom.
    private func delete(_ chosen: String) {
        let list = presets.filter { $0.name != chosen }
        selection.deleted(keeping: groups)
        _ = model.set("engine.fuzzy_presets", FuzzyRules.json(list))
    }
}
