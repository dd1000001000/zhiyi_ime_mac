// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The settings the candidate window reads from the configuration: the "style" and "layout"
// sections and "theme" of default.json (engine/include/cxxime/config.h, engine/src/config.cc).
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
    var preeditHighlightPaddingX: CGFloat = 4
    var preeditHighlightPaddingY: CGFloat = 2
    var preeditConfirmedGap: CGFloat = 6
    var preeditBoundaryGap: CGFloat = 1
    var preeditHighlightCorner: CGFloat = 3
    var preeditHighlightBorderWidth: CGFloat = 1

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
    var layout = LayoutConfig()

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
            number("preedit_highlight_padding_x", &layout.preeditHighlightPaddingX)
            number("preedit_highlight_padding_y", &layout.preeditHighlightPaddingY)
            number("preedit_confirmed_gap", &layout.preeditConfirmedGap)
            number("preedit_boundary_gap", &layout.preeditBoundaryGap)
            number("preedit_highlight_corner", &layout.preeditHighlightCorner)
            number("preedit_highlight_border_width", &layout.preeditHighlightBorderWidth)
            if let value = section["label_font_point"]?.int32Value { layout.labelFontPoint = Int(value) }
        }
        if let name = root["theme"]?.stringValue { themeName = name }
    }

    /// The font size of the preedit text in points: two less than the candidate font unless
    /// the settings give one (layout.label_font_point), 1-72.
    var preeditFontSize: Int {
        var size = fontSize > 2 ? fontSize - 2 : fontSize
        if layout.labelFontPoint > 0 { size = layout.labelFontPoint }
        return min(72, max(1, size))
    }
}
