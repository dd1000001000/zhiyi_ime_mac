// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// App/Bindings.swift, built into the tests: the bindings the page controls hold, used the way a
// control uses them (reading and writing `wrappedValue`). No view is made.

import Foundation
import SwiftUI

@MainActor
func registerBindingTests() {
    // fuzzy.js: only the list chooses a region; checking the pairs by hand until they are a region's
    // still shows Custom (the fuzzy box passes each change to FuzzySelection.manual).
    TestKit.test("bindings: pairs checked by hand show Custom, even when they make a region") {
        let f = await Fixture.make()
        let selection = FuzzySelection()
        let southwest = FuzzyRules.regions[0].groups
        _ = selection.shown(groups: f.model.stringList("engine.fuzzy_groups"), presets: [])
        for group in southwest where !f.model.stringList("engine.fuzzy_groups").contains(group) {
            f.model.memberBinding("engine.fuzzy_groups", member: group) { selection.manual($0) }.wrappedValue = true
        }
        for group in f.model.stringList("engine.fuzzy_groups") where !southwest.contains(group) {
            f.model.memberBinding("engine.fuzzy_groups", member: group) { selection.manual($0) }.wrappedValue = false
        }
        TestKit.expectEqual(Set(f.model.stringList("engine.fuzzy_groups")), Set(southwest))
        TestKit.expectEqual(selection.shown(groups: f.model.stringList("engine.fuzzy_groups"), presets: []), .custom)
        TestKit.expectEqual(FuzzyRules.choice(for: southwest, presets: []), .region(0), "the list itself would name it")
        // Each pinyin method's fuzzy box (InputPanels.swift, Windows 1.9.0) does the same over its path.
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/InputPanels.swift")
        TestKit.expect(page.contains("{ selection.manual($0) }") && page.contains("selection.choose(choice, groups:"))
    }

    TestKit.test("bindings: a switch, a choice and a number read the document and write through the checks") {
        let f = await Fixture.make()
        let uMode = f.model.boolBinding("advanced.u_mode")
        TestKit.expect(uMode.wrappedValue, "the default")
        uMode.wrappedValue = false
        TestKit.expect(!f.model.bool("advanced.u_mode"))
        TestKit.expect(!uMode.wrappedValue)
        let theme = f.model.choiceBinding("theme")
        theme.wrappedValue = "moon_dark"
        TestKit.expectEqual(f.model.string("theme"), "moon_dark")
        theme.wrappedValue = "nope"
        TestKit.expectEqual(theme.wrappedValue, "moon_dark", "a value the page may not write is refused")
        let size = f.model.intBinding("engine.page_size")
        size.wrappedValue = 9
        TestKit.expectEqual(f.model.int("engine.page_size"), 9)
        size.wrappedValue = 99
        TestKit.expectEqual(size.wrappedValue, 9)
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"advanced":{"u_mode":false},"engine":{"page_size":9},"theme":"moon_dark"}"#])
    }

    TestKit.test("bindings: the diagnostic log's switch is off for \"off\" and keeps another mode while it is on") {
        let f = await Fixture.make()
        let key = "diagnostics.trace_mode"
        let trace = f.model.traceBinding(key)
        TestKit.expect(!trace.wrappedValue, "off by default")
        trace.wrappedValue = true
        TestKit.expectEqual(f.model.string(key), "normal")
        await f.settle()
        TestKit.expectEqual(await f.patches(), [#"{"diagnostics":{"trace_mode":"normal"}}"#])
        for mode in ["error", "verbose"] {
            f.model.set(key, .string(mode))
            TestKit.expect(trace.wrappedValue, mode)
            trace.wrappedValue = true
            TestKit.expectEqual(f.model.string(key), mode, "a mode written in the file stays")
        }
        trace.wrappedValue = false
        TestKit.expectEqual(f.model.string(key), "off")
        TestKit.expect(!f.model.set(key, .string("on")), "no mode of the input method")
        let names = readText(TestKit.repositoryRoot + "/shared/src/diagnostics_config.cc")
        for mode in TraceMode.all { TestKit.expect(names.contains("return \"\(mode)\";"), mode) }
    }

    TestKit.test("bindings: the input log switch asks through `confirm` and does not turn itself on") {
        let f = await Fixture.make()
        var asked = 0
        let collect = f.model.boolBinding("privacy.collect_input", confirm: { asked += 1 })
        collect.wrappedValue = true
        TestKit.expectEqual(asked, 1, "the page is told to ask")
        TestKit.expect(!collect.wrappedValue && !f.model.bool("privacy.collect_input"), "still off")
        TestKit.expect(!f.model.bool("privacy.experience_program"), "the program is not joined either")
        TestKit.expect(!f.model.hasUnsavedChanges)
        let unconfirmed = f.model.boolBinding("privacy.collect_input")
        unconfirmed.wrappedValue = true
        TestKit.expect(!f.model.bool("privacy.collect_input"), "without `confirm` it does nothing")
        // What the dialog does when the user agrees.
        f.model.set("privacy.collect_input", .bool(true))
        TestKit.expect(collect.wrappedValue)
        collect.wrappedValue = false
        TestKit.expectEqual(asked, 1, "turning it off does not ask")
        TestKit.expect(!f.model.bool("privacy.collect_input"))
        // Other switches never ask.
        let program = f.model.boolBinding("privacy.experience_program", confirm: { asked += 1 })
        program.wrappedValue = true
        TestKit.expect(f.model.bool("privacy.experience_program"))
        TestKit.expectEqual(asked, 1)
    }

    TestKit.test("bindings: a fuzzy pair toggle adds and removes its pair in the engine's order") {
        let f = await Fixture.make()
        let toggles = Dictionary(uniqueKeysWithValues: ConfigSchema.fuzzyGroups.map {
            ($0, f.model.memberBinding("engine.fuzzy_groups", member: $0))
        })
        for group in ["wang_huang", "n_l", "z_zh", "in_ing"] { toggles[group]!.wrappedValue = true }
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), ["z_zh", "n_l", "in_ing", "wang_huang"])
        TestKit.expect(toggles["n_l"]!.wrappedValue)
        TestKit.expect(!toggles["c_ch"]!.wrappedValue)
        toggles["n_l"]!.wrappedValue = false
        TestKit.expectEqual(f.model.stringList("engine.fuzzy_groups"), ["z_zh", "in_ing", "wang_huang"])
        TestKit.expect(!toggles["n_l"]!.wrappedValue)
    }

    TestKit.test("bindings: the input style shows the retired initials as full pinyin and writes only when picked") {
        let old = ConfigSchema.defaultDocument().setting(["engine", "input_style"], to: .string("initials"))
        let f = await Fixture.make(initial: old)
        let style = f.model.inputStyleBinding("engine.input_style")
        TestKit.expectEqual(style.wrappedValue, "full", "settings_view_model.cc input_style_of: initials is full pinyin")
        TestKit.expectEqual(f.model.string("engine.input_style"), "initials", "reading writes nothing")
        TestKit.expect(!f.model.hasUnsavedChanges)
        style.wrappedValue = "initials"
        TestKit.expectEqual(f.model.string("engine.input_style"), "initials", "the page never writes the retired style")
        TestKit.expect(!f.model.hasUnsavedChanges)
        style.wrappedValue = "shuangpin"
        TestKit.expectEqual(f.model.string("engine.input_style"), "shuangpin")
        style.wrappedValue = "full"
        await f.settle()
        TestKit.expectEqual(await f.backend.config.value(at: ["engine", "input_style"]), .string("full"))
    }

    TestKit.test("bindings: the font size picker writes the point size of the choice and shows the stored one") {
        let f = await Fixture.make()
        let size = f.model.fontSizeBinding("style.font_point")
        TestKit.expectEqual(size.wrappedValue, .medium, "the default 14")
        for choice in [FontSizeChoice.large, .xsmall, .small, .medium, .xlarge, .xxlarge, .large] {
            size.wrappedValue = choice
            TestKit.expectEqual(f.model.int("style.font_point"), choice.point, "\(choice)")
            TestKit.expectEqual(size.wrappedValue, choice)
        }
        f.model.set("style.font_point", .int(18))
        TestKit.expectEqual(size.wrappedValue, .large)
        f.model.set("style.font_point", .int(30))
        TestKit.expectEqual(size.wrappedValue, .xxlarge)
    }
}
