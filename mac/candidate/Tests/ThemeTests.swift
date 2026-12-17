// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.

import CoreGraphics
import Foundation

@MainActor
func registerThemeTests() {
    typealias T = TestKit

    T.test("json: keeps the order of object keys and reads escapes") {
        let value = JSONValue.parse(#"{"b": 1, "a": {"x": "中😀\n"}, "c": [true, null, 2.5]}"#)
        T.expect(value != nil)
        T.expectEqual(value?.entries?.map(\.key) ?? [], ["b", "a", "c"])
        T.expectEqual(value?["a"]?["x"]?.stringValue ?? "", "中😀\n")
        T.expectEqual(value?["b"]?.int32Value ?? 0, 1)
    }

    T.test("json: rejects what is not one complete document") {
        for bad in ["", "{", #"{"a":1,}"#, "[1 2]", #"{"a":1} x"#, #""\ud800""#, "\"a\u{1}b\"", "01x", "-"] {
            T.expect(JSONValue.parse(bad) == nil, "accepted \(bad.debugDescription)")
        }
        T.expect(JSONValue.parse("  [ ]  ") != nil)
    }

    T.test("json: integers wrap to 32 bits and fractions are cut, as nlohmann's get<int>") {
        T.expectEqual(JSONValue.parse("4294967295")?.int32Value ?? 0, -1)
        T.expectEqual(JSONValue.parse("2562065")?.int32Value ?? 0, 2562065)
        T.expectEqual(JSONValue.parse("-7")?.int32Value ?? 0, -7)
        T.expectEqual(JSONValue.parse("1.9")?.int32Value ?? 0, 1)
        T.expectEqual(JSONValue.parse("-1.9")?.int32Value ?? 0, -1)
        T.expect(JSONValue.parse("\"3\"")?.int32Value == nil)
    }

    T.test("json: the last of repeated keys wins") {
        T.expectEqual(JSONValue.parse(#"{"k": 1, "k": 2}"#)?["k"]?.int32Value ?? 0, 2)
    }

    T.test("color: 0xBBGGRR has red in the lowest byte") {
        let color = RGBColor(bgr: 0x30_20_10)
        T.expectEqual(color.red, 0x10)
        T.expectEqual(color.green, 0x20)
        T.expectEqual(color.blue, 0x30)
        T.expectEqual(color.bgr, 0x30_20_10)
        // Bits above 24 do not count.
        T.expectEqual(RGBColor(bgr: Int(Int32(bitPattern: 0xff00_00ff))), RGBColor(red: 255, green: 0, blue: 0))
        T.expectEqual(RGBColor(bgr: -1), RGBColor(red: 255, green: 255, blue: 255))
    }

    T.test("scheme: a scheme with two colours gets the rest from the fallback chain") {
        let text = #"{"preset_color_schemes": {"mini": {"back_color": 16777215, "text_color": 0}}}"#
        let catalog = ThemeCatalog(json: Data(text.utf8))
        T.expect(catalog != nil)
        var style = CandidateStyle()
        style.themeName = "mini"
        let theme = Theme(style: style, catalog: catalog ?? ThemeCatalog())
        T.expectEqual(theme.background, RGBColor(red: 255, green: 255, blue: 255))
        T.expectEqual(theme.text, RGBColor(red: 0, green: 0, blue: 0))
        T.expectEqual(theme.border, RGBColor(red: 0, green: 0, blue: 0))      // border = text
        T.expectEqual(theme.labelText, RGBColor(red: 0, green: 0, blue: 0))
        T.expectEqual(theme.hilitedBack, RGBColor(red: 255, green: 255, blue: 255))
        // Comments are 3 parts text and 2 parts background: (0*3 + 255*2) / 5 = 102.
        T.expectEqual(theme.commentText, RGBColor(red: 102, green: 102, blue: 102))
        T.expectEqual(theme.preeditSeparator, theme.commentText)
        // The cursor colour contrasts with the background.
        T.expect(ColorMath.contrastRatio(theme.preeditCursor.bgr, theme.background.bgr) >= 4.5)
    }

    T.test("scheme: a missing text colour is black and a missing background white") {
        let catalog = ThemeCatalog(json: JSONValue.parse(#"{"preset_color_schemes": {"empty": {}}}"#)!)!
        var style = CandidateStyle()
        style.themeName = "empty"
        let theme = Theme(style: style, catalog: catalog)
        T.expectEqual(theme.text, RGBColor(red: 0, green: 0, blue: 0))
        T.expectEqual(theme.background, RGBColor(red: 255, green: 255, blue: 255))
    }

    T.test("scheme: -1 counts as not set, like a missing key") {
        let text = #"{"preset_color_schemes": {"a": {"back_color": 255, "text_color": 65280, "border_color": -1}}}"#
        let catalog = ThemeCatalog(json: JSONValue.parse(text)!)!
        var style = CandidateStyle()
        style.themeName = "a"
        let theme = Theme(style: style, catalog: catalog)
        T.expectEqual(theme.border, RGBColor(red: 0, green: 255, blue: 0))  // = text_color
        T.expectEqual(theme.background, RGBColor(red: 255, green: 0, blue: 0))
    }

    // Windows 1.8.3 (note 28 §2) has no box around the focused preedit part, so a scheme's
    // preedit_active_back_color / preedit_active_border_color no longer mean anything (the engine
    // stopped computing their defaults). A scheme that still has them reads as one without them.
    T.test("scheme: the old active-preedit colours are accepted and change nothing") {
        let with = #"{"preset_color_schemes": {"s": {"back_color": 16777215, "hilited_text_color": 2105376, "preedit_active_back_color": 255, "preedit_active_border_color": 65280}}}"#
        let without = #"{"preset_color_schemes": {"s": {"back_color": 16777215, "hilited_text_color": 2105376}}}"#
        guard let a = ThemeCatalog(json: JSONValue.parse(with)!), let b = ThemeCatalog(json: JSONValue.parse(without)!) else {
            T.expect(false, "the schemes do not parse")
            return
        }
        T.expectEqual(a.schemes["s"], b.schemes["s"])
        var style = CandidateStyle()
        style.themeName = "s"
        T.expectEqual(Theme(style: style, catalog: a), Theme(style: style, catalog: b))
    }

    T.test("catalog: the order of the file is kept and an unknown name falls back to the first") {
        let text = #"{"preset_color_schemes": {"zeta": {"back_color": 1}, "alpha": {"back_color": 2}}}"#
        let catalog = ThemeCatalog(json: JSONValue.parse(text)!)!
        T.expectEqual(catalog.order, ["zeta", "alpha"])
        T.expectEqual(catalog.resolvedName("alpha") ?? "", "alpha")
        T.expectEqual(catalog.resolvedName("nope") ?? "", "zeta")
        var style = CandidateStyle()
        style.themeName = "nope"
        T.expectEqual(Theme(style: style, catalog: catalog).background, RGBColor(red: 1, green: 0, blue: 0))
    }

    T.test("catalog: an invalid file gives the built-in blue theme") {
        T.expect(ThemeCatalog(json: Data("{}".utf8)) == nil)
        T.expect(ThemeCatalog(json: Data(#"{"preset_color_schemes": {"a": 3}}"#.utf8)) == nil)
        T.expect(ThemeCatalog(json: Data(#"{"preset_color_schemes": {}}"#.utf8)) == nil)
        var style = CandidateStyle()
        style.fontSize = 20
        let theme = Theme(style: style, catalog: ThemeCatalog())
        T.expectEqual(theme.background, RGBColor(red: 1, green: 78, blue: 139))
        T.expectEqual(theme.fontSize, 20)
        T.expectEqual(theme.preeditFontSize, 18)
        T.expectEqual(theme.preeditCursor, RGBColor(red: 254, green: 255, blue: 127))
    }

    T.test("data/themes.json: both shipped schemes parse and keep their documented colours") {
        let path = TestKit.repositoryRoot + "/data/themes.json"
        guard let data = FileManager.default.contents(atPath: path) else {
            T.expect(false, "cannot read \(path)")
            return
        }
        guard let catalog = ThemeCatalog(json: data) else {
            T.expect(false, "cannot parse \(path)")
            return
        }
        T.expectEqual(catalog.order.first ?? "", "moon_light")
        T.expect(catalog.order.contains("moon_dark"))
        var style = CandidateStyle()
        let light = Theme(style: style, catalog: catalog)
        T.expectEqual(light.background.bgr, 16447735)
        T.expectEqual(light.hilitedBack.bgr, 14181139)
        T.expectEqual(light.text.bgr, 2234645)
        style.themeName = "moon_dark"
        let dark = Theme(style: style, catalog: catalog)
        T.expectEqual(dark.background.bgr, 3090469)
        T.expectEqual(dark.border.bgr, 1249295)
        T.expect(ColorMath.relativeLuminance(dark.background.bgr) < ColorMath.relativeLuminance(light.background.bgr))
        // The cursor colour of each scheme must read on its background.
        for theme in [light, dark] {
            T.expect(ColorMath.contrastRatio(theme.preeditCursor.bgr, theme.background.bgr) >= 4.5)
        }
    }

    T.test("theme: the cursor at rest is a mix of the preedit text and the cursor colour") {
        var theme = Theme()
        theme.preeditText = RGBColor(red: 0, green: 0, blue: 0)
        theme.preeditCursor = RGBColor(red: 100, green: 200, blue: 40)
        T.expectEqual(theme.preeditCursorIdle, RGBColor(red: 65, green: 130, blue: 26))
    }

    T.test("theme: high contrast replaces every colour with the system palette") {
        let palette = HighContrastPalette(
            window: RGBColor(red: 0, green: 0, blue: 0), windowText: RGBColor(red: 255, green: 255, blue: 0),
            highlight: RGBColor(red: 0, green: 255, blue: 255), highlightText: RGBColor(red: 0, green: 0, blue: 128))
        let base = Theme()
        T.expectEqual(base.forRendering(highContrast: nil), base)
        let high = base.forRendering(highContrast: palette)
        T.expectEqual(high.background, palette.window)
        T.expectEqual(high.text, palette.windowText)
        T.expectEqual(high.hilitedBack, palette.highlight)
        T.expectEqual(high.hilitedText, palette.highlightText)
        T.expectEqual(high.border, palette.windowText)
        T.expectEqual(high.fontSize, base.fontSize)
    }

    T.test("theme: hover and divider colours are mixes of background, highlight and text") {
        var theme = Theme()
        theme.background = RGBColor(red: 200, green: 100, blue: 0)
        theme.hilitedBack = RGBColor(red: 100, green: 0, blue: 50)
        theme.text = RGBColor(red: 0, green: 40, blue: 200)
        T.expectEqual(theme.hoverBack, RGBColor(red: 150, green: 50, blue: 25))
        T.expectEqual(theme.preeditDivider, RGBColor(red: 150, green: 85, blue: 50))
    }

    T.test("style: reads the style, layout and theme sections and clamps the font size") {
        let text = """
        {"style": {"font_face": "PingFang SC", "font_point": 100, "layout": "horizontal"},
         "layout": {"min_width": 200, "max_width": 500, "margin_x": 7, "label_font_point": 11,
                    "border_width": 0, "hilite_padding_x": "bad"},
         "theme": "moon_dark"}
        """
        let style = CandidateStyle(config: JSONValue.parse(text)!)
        T.expectEqual(style.fontName, "PingFang SC")
        T.expectEqual(style.fontSize, 72)
        T.expect(style.orientation == .horizontal)
        T.expectEqual(style.layout.minWidth, 200)
        T.expectEqual(style.layout.maxWidth, 500)
        T.expectEqual(style.layout.marginX, 7)
        T.expectEqual(style.layout.borderWidth, 0)
        T.expectEqual(style.layout.hilitePaddingX, LayoutConfig().hilitePaddingX)  // wrong type: default
        T.expectEqual(style.preeditFontSize, 11)
        T.expectEqual(style.themeName, "moon_dark")

        let small = CandidateStyle(config: JSONValue.parse(#"{"style": {"font_point": 3, "layout": "sideways"}}"#)!)
        T.expectEqual(small.fontSize, 8)
        T.expect(small.orientation == .vertical)  // anything but "horizontal"
        T.expectEqual(small.preeditFontSize, 6)   // two less than the candidate font
    }

    T.test("style: the expanded panel's narrowest cell and the learning mode's targets") {
        let text = #"{"layout": {"expanded_cell_min_width": 120}, "learning": {"chinese_target": "en", "english_target": ""}}"#
        let style = CandidateStyle(config: JSONValue.parse(text)!)
        T.expectEqual(style.layout.expandedCellMinWidth, 120)
        T.expect(style.learningMode)
        let english = CandidateStyle(config: JSONValue.parse(#"{"learning": {"english_target": "zh"}}"#)!)
        T.expect(english.learningMode)
        let off = CandidateStyle(config: JSONValue.parse(#"{"learning": {"chinese_target": "", "english_target": 3}}"#)!)
        T.expect(!off.learningMode)
        T.expectEqual(off.layout.expandedCellMinWidth, 0)
        T.expect(!CandidateStyle().learningMode)
    }

    T.test("style: the shipped default.json reads without error") {
        let path = TestKit.repositoryRoot + "/data/default.json"
        guard let data = FileManager.default.contents(atPath: path), let json = JSONValue.parse(data) else {
            T.expect(false, "cannot read \(path)")
            return
        }
        let style = CandidateStyle(config: json)
        T.expect(style.orientation == .vertical)
        T.expectEqual(style.fontSize, 14)
        T.expectEqual(style.layout.marginX, 12)
        T.expectEqual(style.layout.candidateSpacing, 11)
        T.expectEqual(style.themeName, "moon_light")
    }

    T.test("follow system: the built-in look is moon_light or moon_dark by the appearance") {
        let followed = CandidateStyle(config: JSONValue.parse(
            #"{"theme": "mine", "theme_follow_system": true}"#)!)
        T.expect(followed.followSystem && !followed.skinApplied && !followed.skinGlass)
        T.expectEqual(followed.schemeName(systemIsDark: false), "moon_light")
        T.expectEqual(followed.schemeName(systemIsDark: true), "moon_dark")
        let fixed = CandidateStyle(config: JSONValue.parse(
            #"{"theme": "mine", "theme_follow_system": false}"#)!)
        T.expectEqual(fixed.schemeName(systemIsDark: true), "mine")
        // A skin has one look: it never follows, whatever the setting says.
        let skinned = CandidateStyle(config: JSONValue.parse(
            #"{"theme": "moon_light", "theme_follow_system": true, "skin_applied": true, "skin_glass": true}"#)!)
        T.expect(skinned.skinApplied && skinned.skinGlass)
        T.expectEqual(skinned.schemeName(systemIsDark: true), "moon_light")
        // Only booleans count.
        let odd = CandidateStyle(config: JSONValue.parse(#"{"theme_follow_system": 1, "skin_applied": "yes"}"#)!)
        T.expect(!odd.followSystem && !odd.skinApplied)

        let catalog = ThemeCatalog(json: JSONValue.parse(
            #"{"preset_color_schemes": {"moon_light": {"back_color": 255}, "moon_dark": {"back_color": 65280}}}"#)!)!
        let light = Theme(style: followed, catalog: catalog, systemIsDark: false)
        let dark = Theme(style: followed, catalog: catalog, systemIsDark: true)
        T.expectEqual(light.background, RGBColor(red: 255, green: 0, blue: 0))
        T.expectEqual(dark.background, RGBColor(red: 0, green: 255, blue: 0))
    }

    T.test("follow system: the shipped moon schemes are one light and one dark") {
        let data = FileManager.default.contents(atPath: TestKit.repositoryRoot + "/data/themes.json")!
        let catalog = ThemeCatalog(json: data)!
        let style = CandidateStyle(config: JSONValue.parse(#"{"theme_follow_system": true}"#)!)
        T.expect(PanelAppearance(background: Theme(style: style, catalog: catalog, systemIsDark: false).background) == .light)
        T.expect(PanelAppearance(background: Theme(style: style, catalog: catalog, systemIsDark: true).background) == .dark)
    }

    T.test("scheme: the schemes of the runtime configuration take the place of the file's") {
        let file = ThemeCatalog(json: JSONValue.parse(
            #"{"preset_color_schemes": {"a": {"back_color": 255}, "b": {"back_color": 65280}}}"#)!)!
        let runtime = ThemeCatalog(schemes: JSONValue.parse(
            #"{"b": {"back_color": 16711680}, "c": {"back_color": 0}}"#)!)!
        let both = file.overlaid(with: runtime)
        T.expectEqual(both.order, ["a", "b", "c"])
        T.expectEqual(both.schemes["a"]?.backColor, 255)
        T.expectEqual(both.schemes["b"]?.backColor, 16711680)
        T.expectEqual(both.schemes["c"]?.backColor, 0)
        T.expectEqual(ThemeCatalog().overlaid(with: runtime).order, ["b", "c"])
        T.expectEqual(file.overlaid(with: ThemeCatalog()), file)
        T.expect(ThemeCatalog(schemes: JSONValue.parse("{}")!) == nil)
        T.expect(ThemeCatalog(schemes: JSONValue.parse(#"{"a": 1}"#)!) == nil)
    }

    T.test("font: points are converted the way Windows does at 96 dpi") {
        T.expectEqual(FontSpec(name: "x", typographicPoints: 14).size, 19)  // 18.67 rounds up
        T.expectEqual(FontSpec(name: "x", typographicPoints: 12).size, 16)
        T.expectEqual(FontSpec(name: "x", typographicPoints: 9).size, 12)
        T.expectEqual(FontSpec(name: "x", typographicPoints: 11).size, 15)  // 14.67
        T.expectEqual(glossFontPoint(fontSize: 14), 11)
        T.expectEqual(glossFontPoint(fontSize: 8), 8)
        T.expectEqual(glossFontPoint(fontSize: 72), 57)
    }
}
