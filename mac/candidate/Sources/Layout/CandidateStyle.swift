// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings the candidate window reads from the configuration: the "style" and "layout"
// sections, "theme" and "theme_follow_system" of default.json, the translation targets of
// "learning", and "skin_applied" / "skin_glass" of the runtime configuration (engine/include/cxxime/config.h, engine/src/config.cc).
// All lengths are in points of the macOS coordinate space (one Windows pixel at 100% scaling
// is one point); nothing is scaled by a DPI.

import CoreGraphics
import Foundation

struct LayoutConfig: Equatable {
    var minWidth: CGFloat = 160
    var maxWidth: CGFloat = 0           // 0: automatic (see resolved(forScreenWidth:))
    var maxHeight: CGFloat = 0          // 0: no limit (vertical layout)
    var marginX: CGFloat = 12
    var marginY: CGFloat = 12
    var spacing: CGFloat = 10           // preedit to candidates gap
    var candidateSpacing: CGFloat = 8   // between candidate cells (horizontal layout)
    var rowSpacing: CGFloat = 4         // between candidate rows (vertical layout)
    var hiliteSpacing: CGFloat = 4      // inner gap: label to text
    var hilitePaddingX: CGFloat = 4     // highlight padding, horizontal
    var hilitePaddingY: CGFloat = 2     // highlight padding, vertical
    var roundCorner: CGFloat = 4        // highlight corner radius
    var roundCornerEx: CGFloat = 4      // window corner radius
    var borderWidth: CGFloat = 1
    var labelFontPoint: Int = 0         // preedit font size, 0: derived from the font size
    var preeditConfirmedGap: CGFloat = 6
    /// The gap on each side of the focused part of the preedit, where there is text beside it.
    var preeditBoundaryGap: CGFloat = 1
    /// The narrowest cell of the expanded panel (a skin's expanded_cell_min_width); 0: none.
    var expandedCellMinWidth: CGFloat = 0

    /// The width limits as the Windows candidate window applies them before it lays out:
    /// the window is never wider than the screen it is on, and with no maximum set it is at most
    /// `autoMaximumWidth(screenWidth:)`. `screenWidth` <= 0 (unknown) leaves the limits alone.
    func resolved(forScreenWidth screenWidth: CGFloat) -> LayoutConfig {
        guard screenWidth > 0 else { return self }
        var result = self
        var limit = screenWidth
        if result.maxWidth <= 0 {
            limit = autoMaximumWidth(screenWidth: screenWidth)
        }
        let layoutWidth = max(1, limit - result.borderWidth * 2)
        if result.maxWidth <= 0 || result.maxWidth > layoutWidth {
            result.maxWidth = layoutWidth
        }
        if result.minWidth > layoutWidth {
            result.minWidth = layoutWidth
        }
        return result
    }
}

/// The automatic window width limit: 960 points, or 80% of the screen if that is less.
/// `scale` is 1 on macOS (points); it stays a parameter for tests of the Windows rule.
func autoMaximumWidth(screenWidth: CGFloat, scale: CGFloat = 1) -> CGFloat {
    if screenWidth <= 0 { return 0 }
    let comfortable = (960 * (scale > 0 ? scale : 1) + 0.5).rounded(.down)
    let proportional = (screenWidth * 80 / 100).rounded()  // MulDiv rounds to nearest
    return max(1, min(comfortable, proportional))
}

enum CandidateOrientation: Equatable {
    case vertical
    case horizontal
}

struct CandidateStyle: Equatable {
    var fontName = "Microsoft YaHei UI"
    /// Typographic points (settings: 8-72).
    var fontSize = 14
    /// "vertical" or "horizontal"; anything else is vertical, as on Windows.
    var orientation = CandidateOrientation.vertical
    var themeName = "moon_light"
    /// theme_follow_system: the built-in look is light or dark by the system's appearance, and
    /// `themeName` waits for the time it is turned off.
    var followSystem = false
    /// A skin is applied: the scheme named `themeName` holds its colours (engine/src/config_skin.cc).
    var skinApplied = false
    /// The applied skin asks for the material behind its background.
    var skinGlass = false
    /// "skin_look" of the runtime configuration: what the engine could not fold into the colours,
    /// the layout and the font (SkinLook.swift).
    var skin: SkinLook?
    var layout = LayoutConfig()
    /// Learning mode: a translation target is set (learning.chinese_target or english_target). The
    /// horizontal layout then keeps a line for the translations from the start, as Windows does
    /// (it looks at the configuration only, not at whether a translation came).
    var learningMode = false
    /// 混输: how long a word the model changed stays marked (playground.uni.mixed.changed_ms).
    var mixedChangedMilliseconds = 1200

    init() {}

    /// Reads the sections of a config document (the runtime JSON of the engine, or default.json).
    /// A key that is missing or has the wrong type keeps its default.
    init(config root: JSONValue) {
        if let style = root["style"], style.entries != nil {
            if let face = style["font_face"]?.stringValue { fontName = face }
            if let point = style["font_point"]?.int32Value {
                fontSize = min(72, max(8, Int(point)))
            }
            if let name = style["layout"]?.stringValue {
                orientation = name == "horizontal" ? .horizontal : .vertical
            }
        }
        if let section = root["layout"], section.entries != nil {
            func number(_ key: String, _ target: inout CGFloat) {
                if let value = section[key]?.int32Value { target = CGFloat(value) }
            }
            number("min_width", &layout.minWidth)
            number("max_width", &layout.maxWidth)
            number("max_height", &layout.maxHeight)
            number("margin_x", &layout.marginX)
            number("margin_y", &layout.marginY)
            number("spacing", &layout.spacing)
            number("candidate_spacing", &layout.candidateSpacing)
            number("row_spacing", &layout.rowSpacing)
            number("hilite_spacing", &layout.hiliteSpacing)
            number("hilite_padding_x", &layout.hilitePaddingX)
            number("hilite_padding_y", &layout.hilitePaddingY)
            number("round_corner", &layout.roundCorner)
            number("round_corner_ex", &layout.roundCornerEx)
            number("border_width", &layout.borderWidth)
            // The preedit_highlight_* keys of 1.8.2 and before are ignored: the focused part has
            // no box since Windows 1.8.3 (the engine no longer writes them).
            number("preedit_confirmed_gap", &layout.preeditConfirmedGap)
            number("preedit_boundary_gap", &layout.preeditBoundaryGap)
            number("expanded_cell_min_width", &layout.expandedCellMinWidth)
            if let value = section["label_font_point"]?.int32Value { layout.labelFontPoint = Int(value) }
        }
        if let learning = root["learning"], learning.entries != nil {
            let chinese = learning["chinese_target"]?.stringValue ?? ""
            let english = learning["english_target"]?.stringValue ?? ""
            learningMode = !chinese.isEmpty || !english.isEmpty
        }
        if let value = root["playground"]?["uni"]?["mixed"]?["changed_ms"]?.int32Value {
            mixedChangedMilliseconds = min(10_000, max(0, Int(value)))
        }
        if let name = root["theme"]?.stringValue { themeName = name }
        func flag(_ key: String) -> Bool {
            if case .bool(let value)? = root[key] { return value }
            return false
        }
        followSystem = flag("theme_follow_system")
        skinApplied = flag("skin_applied")
        skinGlass = flag("skin_glass")
        if skinApplied, let look = root["skin_look"] { skin = SkinLook(json: look) }
    }

    /// The scheme to draw with (resolve_candidate_scheme, ui/src/candidate_glass.cc): following the
    /// system it is moon_light or moon_dark by `systemIsDark`; a skin has one look only and never
    /// follows.
    func schemeName(systemIsDark: Bool) -> String {
        guard followSystem && !skinApplied else { return themeName }
        return systemIsDark ? "moon_dark" : "moon_light"
    }

    /// The font size of the preedit text in points: two less than the candidate font unless
    /// the settings give one (layout.label_font_point), 1-72.
    var preeditFontSize: Int {
        var size = fontSize > 2 ? fontSize - 2 : fontSize
        if layout.labelFontPoint > 0 { size = layout.labelFontPoint }
        return min(72, max(1, size))
    }
}
