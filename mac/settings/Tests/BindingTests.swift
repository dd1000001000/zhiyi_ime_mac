// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// App/Bindings.swift, built into the tests: the bindings the page controls hold, used the way a
// control uses them (reading and writing `wrappedValue`). No view is made.

import Foundation
import SwiftUI

@MainActor
func registerBindingTests() {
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

    TestKit.test("bindings: the font size picker writes the point size of the choice and shows the stored one") {
        let f = await Fixture.make()
        let size = f.model.fontSizeBinding("style.font_point")
        TestKit.expectEqual(size.wrappedValue, .medium, "the default 14")
        for choice in [FontSizeChoice.large, .small, .medium, .large] {
            size.wrappedValue = choice
            TestKit.expectEqual(f.model.int("style.font_point"), choice.point, "\(choice)")
            TestKit.expectEqual(size.wrappedValue, choice)
        }
        f.model.set("style.font_point", .int(30))
        TestKit.expectEqual(size.wrappedValue, .large)
    }
}
