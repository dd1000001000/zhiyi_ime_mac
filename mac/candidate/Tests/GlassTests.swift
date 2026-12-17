// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The decisions of the glass look (Sources/Layout/PanelGlass.swift): which appearance a theme
// takes, the scrim and the veils, which surface the display options give, the corner radius of each
// path. The drawing and the container are tested in Snapshot/.

import CoreGraphics
import Foundation

@MainActor
private func shippedTheme(_ name: String) -> Theme? {
    let path = TestKit.repositoryRoot + "/data/themes.json"
    guard let data = FileManager.default.contents(atPath: path), let catalog = ThemeCatalog(json: data) else { return nil }
    var style = CandidateStyle()
    style.themeName = name
    return Theme(style: style, catalog: catalog)
}

/// The colours of a shipped theme under another scheme name: not the built-in look, so its glass
/// selection is the soft veil.
@MainActor
private func customTheme(_ name: String) -> Theme? {
    let path = TestKit.repositoryRoot + "/data/themes.json"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let catalog = ThemeCatalog(json: Data(text.replacingOccurrences(of: "\"\(name)\"", with: "\"custom\"").utf8))
    else { return nil }
    var style = CandidateStyle()
    style.themeName = "custom"
    return Theme(style: style, catalog: catalog)
}

@MainActor
func registerGlassTests() {
    typealias T = TestKit

    T.test("glass: the appearance follows the luminance of the background, not the system") {
        T.expect(PanelAppearance(background: RGBColor(red: 255, green: 255, blue: 255)) == .light)
        T.expect(PanelAppearance(background: RGBColor(red: 0, green: 0, blue: 0)) == .dark)
        T.expect(PanelAppearance(background: RGBColor(red: 23, green: 26, blue: 31)) == .dark)
        // The relative luminance of sRGB: 0.5 is a grey of about 188.
        T.expect(PanelAppearance(background: RGBColor(red: 196, green: 196, blue: 196)) == .light)
        T.expect(PanelAppearance(background: RGBColor(red: 180, green: 180, blue: 180)) == .dark)
        // Not the brightness of one channel: yellow is light, saturated red and blue are dark.
        T.expect(PanelAppearance(background: RGBColor(red: 255, green: 255, blue: 0)) == .light)
        T.expect(PanelAppearance(background: RGBColor(red: 255, green: 0, blue: 0)) == .dark)
        T.expect(PanelAppearance(background: RGBColor(red: 0, green: 0, blue: 255)) == .dark)
        // The shipped themes: light is aqua, dark is dark aqua; so is the built-in blue theme.
        T.expect(shippedTheme("moon_light")?.appearance == .light)
        T.expect(shippedTheme("moon_dark")?.appearance == .dark)
        T.expect(Theme.azureFallback(style: CandidateStyle()).appearance == .dark)
        // The alpha of a background does not change the answer (a glass theme asks again).
        T.expect(shippedTheme("moon_dark")?.forGlass().appearance == .dark)
        T.expect(shippedTheme("moon_light")?.forGlass().appearance == .light)
    }

    T.test("glass: the scrim is 0.60 on a light theme and 0.50 on a dark one, the colour of the background") {
        T.expectEqual(PanelGlass.lightScrimAlpha, 0.60)
        T.expectEqual(PanelGlass.darkScrimAlpha, 0.50)
        T.expectEqual(PanelGlass.scrimAlpha(.light), 0.60)
        T.expectEqual(PanelGlass.scrimAlpha(.dark), 0.50)
        T.expectEqual(PanelGlass.byte(0.60), 153)
        T.expectEqual(PanelGlass.byte(0.50), 128)
        T.expectEqual(PanelGlass.byte(-1), 0)
        T.expectEqual(PanelGlass.byte(2), 255)
        for name in ["moon_light", "moon_dark"] {
            guard let theme = shippedTheme(name) else { T.expect(false, "no theme \(name)"); continue }
            let glass = theme.forGlass()
            T.expectEqual(glass.background.red, theme.background.red, name)
            T.expectEqual(glass.background.green, theme.background.green, name)
            T.expectEqual(glass.background.blue, theme.background.blue, name)
            T.expectEqual(glass.background.alpha, name == "moon_light" ? 153 : 128, name)
            T.expect(glass.glass && !theme.glass, "\(name): only the glass theme says so")
        }
    }

    T.test("glass: on another scheme the text colours stay, the selection and the border become veils") {
        for name in ["moon_light", "moon_dark"] {
            guard let theme = customTheme(name) else { T.expect(false, "no theme \(name)"); continue }
            let glass = theme.forGlass()
            for (role, a, b) in [("text", theme.text, glass.text), ("comment", theme.commentText, glass.commentText),
                                 ("label", theme.labelText, glass.labelText), ("preedit", theme.preeditText, glass.preeditText),
                                 ("cursor", theme.preeditCursor, glass.preeditCursor), ("prev", theme.prevPage, glass.prevPage)] {
                T.expectEqual(a, b, "\(name): \(role)")
            }
            T.expectEqual(glass.fontName, theme.fontName)
            T.expectEqual(glass.fontSize, theme.fontSize)
            // The selected row keeps the text colour; its comment is stronger than a plain comment.
            T.expectEqual(glass.hilitedText, theme.text, name)
            T.expect(ColorMath.contrastRatio(glass.selectedCommentText.bgr, theme.background.bgr)
                        > ColorMath.contrastRatio(theme.commentText.bgr, theme.background.bgr), "\(name): stronger comment")
            // Drawing it twice is drawing it once.
            T.expectEqual(glass.forGlass(), glass, name)
        }
    }

    T.test("glass: on another scheme the selected row and the hovered one are veils, the pointer's the lighter") {
        for name in ["moon_light", "moon_dark"] {
            guard let theme = customTheme(name) else { T.expect(false, "no theme \(name)"); continue }
            let glass = theme.forGlass()
            let veil: UInt8 = theme.appearance == .dark ? 255 : 0
            for (what, color) in [("selection", glass.hilitedBack), ("hover", glass.hoverBack)] {
                T.expect(color.alpha > 0 && color.alpha <= 64, "\(name) \(what): alpha \(color.alpha) is a veil, not a pill")
                T.expect(color.red == veil && color.green == veil && color.blue == veil,
                         "\(name) \(what): black on the light theme, white on the dark one")
            }
            T.expect(glass.hoverBack.alpha < glass.hilitedBack.alpha, "\(name): hover is lighter than the selection")
            // The opaque theme is what it was: a solid pill and a mixed hover colour.
            T.expectEqual(theme.hilitedBack.alpha, 255)
            T.expectEqual(theme.hoverBack.alpha, 255)
            T.expect(theme.hilitedText != theme.text, "\(name): the solid selection has its own text colour")
        }
        T.expectEqual(PanelGlass.lightSelectionAlpha, 0.10)
        T.expectEqual(PanelGlass.darkSelectionAlpha, 0.19)
        T.expect(PanelGlass.lightHoverAlpha < PanelGlass.lightSelectionAlpha && PanelGlass.darkHoverAlpha < PanelGlass.darkSelectionAlpha)
        T.expect(PanelGlass.hairlineAlpha(.light) > 0 && PanelGlass.hairlineAlpha(.dark) > 0)
        // The border is a hairline and the divider lets the material show. The focused part of the
        // preedit has no box since Windows 1.8.3 (note 28 §2), so the glass theme has no colour for
        // one any more: none of its colours is named for it.
        if let glass = shippedTheme("moon_light")?.forGlass() {
            T.expect(glass.border.alpha > 0 && glass.border.alpha < 64)
            T.expect(glass.preeditDivider.alpha > 0 && glass.preeditDivider.alpha < 80)
            let names = Mirror(reflecting: glass).children.compactMap(\.label)
            T.expect(!names.contains { $0.lowercased().contains("preeditactive") }, "\(names)")
        }
    }

    T.test("built-in look: moon_light and moon_dark without a skin, and only those") {
        for (name, dark) in [("moon_light", false), ("moon_dark", true)] {
            guard let theme = shippedTheme(name), let custom = customTheme(name) else {
                T.expect(false, "no theme \(name)")
                continue
            }
            T.expect(theme.builtIn && theme.dark == dark && !theme.softSelection, name)
            T.expectEqual(theme.typeScale, TypeScale(label: 0.80, comment: 0.74))
            T.expect(!custom.builtIn && custom.typeScale == TypeScale(), "\(name) under another name")
            T.expectEqual(custom.recommendation, nil)
        }
        var skinned = CandidateStyle()
        skinned.skinApplied = true
        let path = T.repositoryRoot + "/data/themes.json"
        if let data = FileManager.default.contents(atPath: path), let catalog = ThemeCatalog(json: data) {
            T.expect(!Theme(style: skinned, catalog: catalog).builtIn, "a skin keeps the sizes and selection it had")
        }
    }

    T.test("built-in look: the selection is a solid accent pill on the glass path too, with the 1.8.0 colours") {
        func c(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) -> RGBColor {
            RGBColor(red: r, green: g, blue: b, alpha: a)
        }
        guard let light = shippedTheme("moon_light"), let dark = shippedTheme("moon_dark") else {
            T.expect(false, "no theme")
            return
        }
        // data/themes.json, 1.8.0.
        T.expectEqual(light.background, c(247, 248, 250))
        T.expectEqual(light.hilitedBack, c(19, 99, 216))
        T.expectEqual(light.hilitedText, c(255, 255, 255))
        T.expectEqual(dark.hilitedBack, c(161, 196, 247))
        T.expectEqual(dark.hilitedText, c(11, 26, 51))
        // GlassColors: on_highlight_secondary, hover, greyed, aux_error.
        T.expectEqual(light.selectedLabelText, c(255, 255, 255, 235))
        T.expectEqual(light.selectedAnnotationText, c(255, 255, 255, 235))
        T.expectEqual(dark.selectedLabelText, c(11, 26, 51, 194))
        T.expectEqual(light.hoverBack, c(19, 99, 216, 26))
        T.expectEqual(dark.hoverBack, c(161, 196, 247, 20))
        T.expectEqual(light.greyedText, c(81, 86, 96))
        T.expectEqual(dark.greyedText, c(166, 173, 185))
        T.expectEqual(light.auxErrorText, c(119, 24, 19))
        T.expectEqual(dark.auxErrorText, c(255, 200, 206))
        for theme in [light, dark] {
            let glass = theme.forGlass()
            T.expectEqual(glass.hilitedBack, theme.hilitedBack)
            T.expectEqual(glass.hilitedText, theme.hilitedText)
            T.expectEqual(glass.hoverBack, theme.hoverBack)
            T.expect(glass.glass && glass.background.alpha < 255 && !glass.softSelection)
        }
        // "Increase contrast" takes the colours and keeps the sizes.
        let palette = HighContrastPalette(window: c(0, 0, 0), windowText: c(255, 255, 255),
                                          highlight: c(26, 235, 255), highlightText: c(0, 0, 0))
        let contrast = light.forRendering(highContrast: palette)
        T.expect(contrast.highContrast && contrast.builtIn && contrast.typeScale == TypeScale.builtIn)
        T.expectEqual(contrast.selectedLabelText, nil)
        T.expectEqual(contrast.greyedText, nil)
        T.expectEqual(contrast.auxErrorText, c(255, 255, 255))
        T.expectEqual(contrast.recommendation, nil)
    }

    T.test("glass: Reduce transparency and Increase contrast fall back to the opaque surface") {
        T.expect(DisplayOptions().surface == .glass)
        T.expect(DisplayOptions(reduceTransparency: true).surface == .opaque)
        T.expect(DisplayOptions(increaseContrast: true).surface == .opaque)
        T.expect(DisplayOptions(reduceTransparency: true, increaseContrast: true).surface == .opaque)
        T.expectEqual(DisplayOptions(), DisplayOptions(reduceTransparency: false, increaseContrast: false))
    }

    T.test("glass: the opaque theme is untouched by everything above; the high contrast palette still wins on the opaque path") {
        guard let theme = shippedTheme("moon_light") else { T.expect(false, "no theme"); return }
        T.expect(!theme.glass)
        let palette = HighContrastPalette(window: RGBColor(red: 0, green: 0, blue: 0), windowText: RGBColor(red: 255, green: 255, blue: 255),
                                          highlight: RGBColor(red: 26, green: 235, blue: 255), highlightText: RGBColor(red: 0, green: 0, blue: 0))
        let contrast = theme.forRendering(highContrast: palette)
        T.expect(!contrast.glass && contrast.background.alpha == 255 && contrast.hilitedBack.alpha == 255)
        T.expectEqual(theme.forRendering(highContrast: nil), theme)
    }

    T.test("glass: the corner radius is 12 on the glass path and the configured 4 on the opaque path") {
        T.expectEqual(PanelGlass.cornerRadius, 12)
        T.expectEqual(PanelGlass.windowRadius(.glass, configured: LayoutConfig().roundCornerEx), 12)
        T.expectEqual(PanelGlass.windowRadius(.opaque, configured: LayoutConfig().roundCornerEx), 4)
        T.expectEqual(PanelGlass.windowRadius(.opaque, configured: 7), 7, "a configured radius is kept on the opaque path")
        T.expectEqual(PanelGlass.windowRadius(.glass, configured: 0), 12, "the glass path has its own")
    }

    T.test("glass: the wash of a recommended row is stronger on the selected row and on a dark theme") {
        for look in [PanelAppearance.light, .dark] {
            T.expect(PanelGlass.washAlpha(look, selected: true) > PanelGlass.washAlpha(look, selected: false))
        }
        T.expect(PanelGlass.washAlpha(.dark, selected: false) > PanelGlass.washAlpha(.light, selected: false))
        T.expect(PanelGlass.washAlpha(.dark, selected: true) > PanelGlass.washAlpha(.light, selected: true))
    }
}
