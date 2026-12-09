// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The glass look of the candidate window and of the 中 / 英 indicator on macOS: the decisions and
// the colours, without AppKit (the window and its material are in Sources/AppKit/PanelBackdrop.swift).
// This file is macOS only; nothing of it reaches the Windows build, whose themes stay as they are.
//
// The window is a material (NSGlassEffectView from macOS 26, NSVisualEffectView before) with the
// theme's background colour over it as a translucent scrim, so that the text keeps the contrast the
// theme was made for. The selection is a soft translucent row instead of the solid pill. "Reduce
// transparency" and "Increase contrast" take all of it away: the drawing is then exactly the opaque
// one of the Windows build (`PanelSurface.opaque`).

import CoreGraphics
import Foundation

/// What the window is drawn on.
enum PanelSurface: Equatable {
    /// The opaque drawing of the Windows build: the theme's background, a solid selection, the
    /// window corner radius of the layout configuration.
    case opaque
    /// A material under a translucent scrim of the theme's background colour.
    case glass
}

/// The system's display options that take the glass away.
struct DisplayOptions: Equatable {
    var reduceTransparency = false
    var increaseContrast = false

    init(reduceTransparency: Bool = false, increaseContrast: Bool = false) {
        self.reduceTransparency = reduceTransparency
        self.increaseContrast = increaseContrast
    }

    /// Either option makes the window opaque again: "Reduce transparency" for the obvious reason,
    /// "Increase contrast" because it already replaces the theme by the system colours.
    var surface: PanelSurface { reduceTransparency || increaseContrast ? .opaque : .glass }
}

/// Which system appearance the panel takes: the theme says it, not the system (a light theme in a
/// dark system is still a light window, and its material must be the light one).
enum PanelAppearance: Equatable {
    case light
    case dark

    /// By the luminance of the background colour, below one half is dark (the rule `SchemeColors`
    /// uses for the colours it makes up).
    init(background: RGBColor) {
        self = ColorMath.relativeLuminance(background.bgr) < 0.5 ? .dark : .light
    }
}

enum PanelGlass {
    /// How much of the theme's background colour covers the material: a start, to be tuned by eye.
    /// The light scrim is stronger because dark text needs the calmer ground more than light text does.
    static let lightScrimAlpha = 0.60
    static let darkScrimAlpha = 0.50

    /// The window corner radius of the glass path; the opaque path keeps the one of the layout
    /// configuration (4).
    static let cornerRadius: CGFloat = 12

    /// The selected row: a soft veil in the colour that is the opposite of the ground.
    static let lightSelectionAlpha = 0.10
    static let darkSelectionAlpha = 0.20
    /// The row under the pointer: half of the selection.
    static let lightHoverAlpha = 0.05
    static let darkHoverAlpha = 0.10
    /// The thin line around the window and the line under the preedit.
    static let lightHairlineAlpha = 0.12
    static let darkHairlineAlpha = 0.18
    static let dividerAlpha = 0.18
    /// The preedit's active part keeps its colour, drawn lighter so that the material shows.
    static let preeditActiveAlpha = 0.55
    /// How far the grey of a comment or gloss on the selected row goes toward the text colour: the
    /// veil of the selection lowers the contrast of the grey, which on a light desktop under the dark
    /// theme (and on a dark one under the light theme) fell below 3:1 in the measurements.
    static let selectedCommentMixPercent = 50
    /// The blue-to-purple wash of a recommended row.
    static let lightWashAlpha = 0.13
    static let darkWashAlpha = 0.26
    static let lightSelectedWashAlpha = 0.28
    static let darkSelectedWashAlpha = 0.42

    static func scrimAlpha(_ appearance: PanelAppearance) -> Double {
        appearance == .dark ? darkScrimAlpha : lightScrimAlpha
    }

    static func selectionAlpha(_ appearance: PanelAppearance) -> Double {
        appearance == .dark ? darkSelectionAlpha : lightSelectionAlpha
    }

    static func hoverAlpha(_ appearance: PanelAppearance) -> Double {
        appearance == .dark ? darkHoverAlpha : lightHoverAlpha
    }

    static func hairlineAlpha(_ appearance: PanelAppearance) -> Double {
        appearance == .dark ? darkHairlineAlpha : lightHairlineAlpha
    }

    static func washAlpha(_ appearance: PanelAppearance, selected: Bool) -> Double {
        switch (appearance, selected) {
        case (.light, false): return lightWashAlpha
        case (.dark, false): return darkWashAlpha
        case (.light, true): return lightSelectedWashAlpha
        case (.dark, true): return darkSelectedWashAlpha
        }
    }

    /// An alpha value as the 8 bits of `RGBColor`.
    static func byte(_ alpha: Double) -> UInt8 {
        UInt8(max(0, min(255, (alpha * 255).rounded())))
    }

    /// The window corner radius: the glass path has its own, the opaque path the configured one.
    static func windowRadius(_ surface: PanelSurface, configured: CGFloat) -> CGFloat {
        surface == .glass ? cornerRadius : configured
    }

    /// The colour of a veil on the ground of `appearance`: black on a light ground, white on a dark one.
    static func veil(_ appearance: PanelAppearance, alpha: Double) -> RGBColor {
        let base: UInt8 = appearance == .dark ? 255 : 0
        return RGBColor(red: base, green: base, blue: base, alpha: byte(alpha))
    }
}

extension RGBColor {
    /// The same colour with another alpha.
    func withAlpha(_ alpha: UInt8) -> RGBColor {
        RGBColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

extension Theme {
    var appearance: PanelAppearance { PanelAppearance(background: background) }

    /// The theme drawn over a material: the background becomes the scrim (the same colour, partly
    /// transparent), the selection a soft veil that keeps the text colour, the border a hairline, the
    /// divider and the active part of the preedit translucent. Text colours stay those of the theme.
    func forGlass() -> Theme {
        guard !glass else { return self }
        let look = appearance
        var result = self
        result.glass = true
        result.background = background.withAlpha(PanelGlass.byte(PanelGlass.scrimAlpha(look)))
        result.border = PanelGlass.veil(look, alpha: PanelGlass.hairlineAlpha(look))
        result.hilitedBack = PanelGlass.veil(look, alpha: PanelGlass.selectionAlpha(look))
        // The text of the selected row keeps the colours of the rows around it.
        result.hilitedText = text
        result.selectedCommentText = commentText.mixed(with: text, targetPercent: PanelGlass.selectedCommentMixPercent)
        result.preeditActiveBack = preeditActiveBack.withAlpha(PanelGlass.byte(PanelGlass.preeditActiveAlpha))
        return result
    }
}
