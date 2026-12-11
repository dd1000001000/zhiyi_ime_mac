// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Candidate window colours. Port of ui/src/theme.cc and of the colour part of
// engine/src/config.cc (the fallback chain of a scheme in themes.json), without AppKit.
//
// Colours in themes.json are integers in 0xBBGGRR order (Windows COLORREF): red is the lowest
// byte. Only the low 24 bits count; a field that is missing, or -1, takes the value of another
// field (see SchemeColors.resolved).

import Foundation

/// An sRGB colour with 8 bits per channel.
struct RGBColor: Equatable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var alpha: UInt8 = 255

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// From a 0xBBGGRR integer: red is the lowest byte.
    init(bgr value: Int) {
        red = UInt8(truncatingIfNeeded: value)
        green = UInt8(truncatingIfNeeded: value >> 8)
        blue = UInt8(truncatingIfNeeded: value >> 16)
        alpha = 255
    }

    /// The 0xBBGGRR integer of this colour.
    var bgr: Int { Int(red) | (Int(green) << 8) | (Int(blue) << 16) }

    /// Channel-wise mix in percent, rounded to the nearest (the candidate window's cursor colour).
    func mixed(with target: RGBColor, targetPercent: Int) -> RGBColor {
        let sourcePercent = 100 - targetPercent
        func channel(_ a: UInt8, _ b: UInt8) -> UInt8 {
            UInt8((Int(a) * sourcePercent + Int(b) * targetPercent + 50) / 100)
        }
        return RGBColor(red: channel(red, target.red), green: channel(green, target.green),
                        blue: channel(blue, target.blue))
    }
}

/// The colours and fonts the candidate window draws with.
struct Theme: Equatable {
    var background = RGBColor(red: 255, green: 255, blue: 255)
    var text = RGBColor(red: 0, green: 0, blue: 0)
    var commentText = RGBColor(red: 102, green: 102, blue: 102)
    var labelText = RGBColor(red: 128, green: 128, blue: 128)
    var preeditText = RGBColor(red: 128, green: 128, blue: 128)
    var preeditSeparator = RGBColor(red: 102, green: 102, blue: 102)
    var preeditActiveBack = RGBColor(red: 232, green: 240, blue: 248)
    var preeditActiveBorder = RGBColor(red: 176, green: 200, blue: 224)
    var preeditCursor = RGBColor(red: 0, green: 120, blue: 215)
    var hilitedText = RGBColor(red: 255, green: 255, blue: 255)
    var hilitedBack = RGBColor(red: 0, green: 120, blue: 215)
    var border = RGBColor(red: 200, green: 200, blue: 200)
    var prevPage = RGBColor(red: 128, green: 128, blue: 128)
    var nextPage = RGBColor(red: 128, green: 128, blue: 128)
    /// Typographic points of the candidate text (settings: 8-72).
    var fontSize = 14
    /// Typographic points of the text of the in-window preedit.
    var preeditFontSize = 12
    var fontName = "Microsoft YaHei UI"
    /// The colours are those of a window over a material (`forGlass`, PanelGlass.swift): the hover
    /// and the divider are then veils, not mixes of opaque colours. Never set on the Windows side.
    var glass = false
    /// The colour of a comment or a gloss on the selected row of a glass window (`forGlass`); the
    /// solid selection of the opaque window draws them in `hilitedText`.
    var selectedCommentText = RGBColor(red: 255, green: 255, blue: 255)

    /// The built-in 1.8.0 look (moon_light or moon_dark without a skin): smaller labels and
    /// comments, and a solid accent selection on the glass path too.
    var builtIn = false
    /// The dark variant of the built-in look, or of a skin's base.
    var dark = false
    /// A user skin is drawn (`applying(_:backgroundPicture:)`).
    var skinned = false
    /// The colours are the system's ("Increase contrast").
    var highContrast = false
    /// The label on the selected row; nil: `hilitedText`.
    var selectedLabelText: RGBColor?
    /// The comment and the gloss on the selected row; nil: `hilitedText`, or
    /// `selectedCommentText` on a soft selection.
    var selectedAnnotationText: RGBColor?
    /// In place of the computed `hoverBack` and `preeditDivider`.
    var hoverFill: RGBColor?
    var dividerFill: RGBColor?
    /// The candidates while the aux code matches nothing; nil: the comment colour.
    var greyedText: RGBColor?
    /// The aux suffix that matches nothing (kAuxErrorColor).
    var auxErrorText = RGBColor(red: 196, green: 43, blue: 28)
    /// The reranking mark's colours; nil: the ones the Mac window always had.
    var recommendation: RecommendationColors?

    var typeScale: TypeScale { builtIn ? .builtIn : TypeScale() }
    /// The selected row of a glass window is a veil that keeps the text colour. The built-in look
    /// and skins have a solid selection of their own colour.
    var softSelection: Bool { glass && !builtIn && !skinned }

    /// The colour of the preedit cursor while it is at rest (between the preedit text and the
    /// accent colour); the accent colour itself shows for a moment after the cursor moved.
    var preeditCursorIdle: RGBColor {
        preeditText.mixed(with: preeditCursor, targetPercent: 65)
    }

    /// The colour under the pointer for a candidate that is not highlighted: half way between
    /// the background and the highlight.
    var hoverBack: RGBColor {
        if let hoverFill { return hoverFill }
        if glass { return PanelGlass.veil(appearance, alpha: PanelGlass.hoverAlpha(appearance)) }
        func middle(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Int(a) + Int(b)) / 2) }
        return RGBColor(red: middle(background.red, hilitedBack.red),
                        green: middle(background.green, hilitedBack.green),
                        blue: middle(background.blue, hilitedBack.blue))
    }

    /// The colour of the line between the preedit and the candidates: a quarter of the way from
    /// the background to the text colour.
    var preeditDivider: RGBColor {
        if let dividerFill { return dividerFill }
        if glass { return text.withAlpha(PanelGlass.byte(PanelGlass.dividerAlpha)) }
        func quarter(_ b: UInt8, _ t: UInt8) -> UInt8 { UInt8((Int(b) * 3 + Int(t)) / 4) }
        return RGBColor(red: quarter(background.red, text.red),
                        green: quarter(background.green, text.green),
                        blue: quarter(background.blue, text.blue))
    }
}

/// The reranking mark: the gradient under (or as) a recommended candidate and the star.
struct RecommendationColors: Equatable {
    var from: RGBColor
    var to: RGBColor
    /// The gradient as the selection itself.
    var selectedFrom: RGBColor
    var selectedTo: RGBColor
    var starFrom: RGBColor
    var starTo: RGBColor
    /// The star on a selection that is the gradient.
    var selectedStarFrom: RGBColor
    var selectedStarTo: RGBColor
    /// The wash under a recommended candidate that is not selected.
    var washOpacity: Double

    /// The built-in 1.8.0 look (GlassColors, ui/src/candidate_glass.cc).
    static func builtIn(dark: Bool) -> RecommendationColors {
        func c(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) -> RGBColor {
            RGBColor(red: r, green: g, blue: b, alpha: a)
        }
        let from = dark ? c(161, 196, 247) : c(19, 99, 216)
        let to = dark ? c(198, 179, 250) : c(116, 80, 228)
        let white = c(255, 255, 255, 245)
        return RecommendationColors(
            from: from, to: to, selectedFrom: from, selectedTo: to,
            starFrom: dark ? c(152, 189, 246) : c(35, 82, 172),
            starTo: dark ? c(195, 171, 251) : c(96, 62, 182),
            selectedStarFrom: dark ? c(36, 89, 201) : white,
            selectedStarTo: dark ? c(106, 63, 214) : white, washOpacity: 0.10)
    }
}

/// The system colours that replace the theme while the user asks for more contrast (Windows
/// high contrast mode; on macOS "Increase contrast"). Filled by the AppKit layer.
struct HighContrastPalette: Equatable {
    var window: RGBColor
    var windowText: RGBColor
    var highlight: RGBColor
    var highlightText: RGBColor
}

extension Theme {
    /// The theme to draw with: the configured one, or the system colours when `palette` is set.
    func forRendering(highContrast palette: HighContrastPalette?) -> Theme {
        guard let palette else { return self }
        var result = self
        result.background = palette.window
        result.text = palette.windowText
        result.commentText = palette.windowText
        result.labelText = palette.windowText
        result.preeditText = palette.windowText
        result.preeditSeparator = palette.windowText
        result.preeditActiveBack = palette.highlight
        result.preeditActiveBorder = palette.highlightText
        result.preeditCursor = palette.windowText
        result.hilitedText = palette.highlightText
        result.hilitedBack = palette.highlight
        result.border = palette.windowText
        result.prevPage = palette.windowText
        result.nextPage = palette.windowText
        // Nothing of a skin or of the built-in colours stays; sizes do.
        result.highContrast = true
        result.skinned = false
        result.selectedLabelText = nil
        result.selectedAnnotationText = nil
        result.hoverFill = nil
        result.dividerFill = nil
        result.greyedText = nil
        result.auxErrorText = palette.windowText
        result.recommendation = nil
        return result
    }
}

// MARK: - Schemes (themes.json)

/// One entry of "preset_color_schemes". Fields are Windows-style 0xBBGGRR integers; -1 is "not
/// set". `resolved()` applies the fallback chain, as Config::load_themes does.
struct SchemeColors: Equatable {
    var name = ""
    var textColor: Int32 = -1
    var backColor: Int32 = -1
    var borderColor: Int32 = -1
    var candidateTextColor: Int32 = -1
    var labelTextColor: Int32 = -1
    var hilitedTextColor: Int32 = -1
    var hilitedBackColor: Int32 = -1
    var hilitedCandidateTextColor: Int32 = -1
    var hilitedCandidateBackColor: Int32 = -1
    var preeditCursorColor: Int32 = -1
    var commentTextColor: Int32 = -1
    var prevPageColor: Int32 = -1
    var nextPageColor: Int32 = -1
    var preeditActiveBackColor: Int32 = -1
    var preeditActiveBorderColor: Int32 = -1

    init() {}

    /// Reads one scheme object. Returns nil when `object` is not an object.
    init?(json object: JSONValue) {
        guard object.entries != nil else { return nil }
        func color(_ key: String) -> Int32 { object[key]?.int32Value ?? -1 }
        if let name = object["name"]?.stringValue { self.name = name }
        backColor = color("back_color")
        borderColor = color("border_color")
        textColor = color("text_color")
        candidateTextColor = color("candidate_text_color")
        labelTextColor = color("label_text_color")
        hilitedTextColor = color("hilited_text_color")
        hilitedBackColor = color("hilited_back_color")
        hilitedCandidateTextColor = color("hilited_candidate_text_color")
        hilitedCandidateBackColor = color("hilited_candidate_back_color")
        preeditCursorColor = color("preedit_cursor_color")
        commentTextColor = color("comment_text_color")
        prevPageColor = color("prevpage_color")
        nextPageColor = color("nextpage_color")
        preeditActiveBackColor = color("preedit_active_back_color")
        preeditActiveBorderColor = color("preedit_active_border_color")
    }

    /// Fills every field that is not set, in the order of the Windows build (each rule may use
    /// fields filled by the rules before it).
    func resolved() -> SchemeColors {
        var c = self
        if c.textColor == -1 { c.textColor = Int32(bitPattern: 0xff000000) }  // black
        // A missing back_color is white, 0xffffffff, which reads as -1 in an int: nothing to do.
        if c.candidateTextColor == -1 { c.candidateTextColor = c.textColor }
        if c.borderColor == -1 { c.borderColor = c.textColor }
        if c.hilitedTextColor == -1 { c.hilitedTextColor = c.textColor }
        if c.hilitedBackColor == -1 { c.hilitedBackColor = c.backColor }
        if c.hilitedCandidateTextColor == -1 { c.hilitedCandidateTextColor = c.hilitedTextColor }
        if c.hilitedCandidateBackColor == -1 { c.hilitedCandidateBackColor = c.hilitedBackColor }
        if c.labelTextColor == -1 { c.labelTextColor = c.textColor }
        if c.commentTextColor == -1 {
            c.commentTextColor = Int32(truncatingIfNeeded: ColorMath.muted(
                foreground: Int(c.candidateTextColor), background: Int(c.backColor)))
        }
        if c.preeditCursorColor == -1 {
            c.preeditCursorColor = Int32(truncatingIfNeeded: ColorMath.defaultPreeditCursor(c))
        }
        if c.prevPageColor == -1 { c.prevPageColor = c.textColor }
        if c.nextPageColor == -1 { c.nextPageColor = c.textColor }
        let dark = ColorMath.relativeLuminance(Int(c.backColor)) < 0.5
        if c.preeditActiveBackColor == -1 {
            c.preeditActiveBackColor = Int32(truncatingIfNeeded:
                ColorMath.defaultPreeditActiveBack(c, dark: dark))
        }
        if c.preeditActiveBorderColor == -1 {
            c.preeditActiveBorderColor = Int32(truncatingIfNeeded: ColorMath.blend(
                Int(c.backColor), Int(c.hilitedCandidateBackColor), amount: dark ? 0.40 : 0.30))
        }
        return c
    }
}

/// Colour arithmetic of the Windows config loader, on 0xBBGGRR integers.
enum ColorMath {
    static func channels(_ color: Int) -> (r: Int, g: Int, b: Int) {
        (color & 0xff, (color >> 8) & 0xff, (color >> 16) & 0xff)
    }

    /// 3 parts foreground, 2 parts background, per channel, rounded down.
    static func muted(foreground: Int, background: Int) -> Int {
        let f = channels(foreground), b = channels(background)
        func mix(_ x: Int, _ y: Int) -> Int { (x * 3 + y * 2) / 5 }
        return mix(f.r, b.r) | (mix(f.g, b.g) << 8) | (mix(f.b, b.b) << 16)
    }

    static func blend(_ source: Int, _ target: Int, amount: Double) -> Int {
        func channel(_ shift: Int) -> Int {
            let s = Double((source >> shift) & 0xff), t = Double((target >> shift) & 0xff)
            return Int((s * (1.0 - amount) + t * amount).rounded())
        }
        return channel(0) | (channel(8) << 8) | (channel(16) << 16)
    }

    private static func linearized(_ channel: Int) -> Double {
        let value = Double(channel) / 255.0
        if value <= 0.04045 { return value / 12.92 }
        return pow((value + 0.055) / 1.055, 2.4)
    }

    static func relativeLuminance(_ color: Int) -> Double {
        let c = channels(color)
        return 0.2126 * linearized(c.r) + 0.7152 * linearized(c.g) + 0.0722 * linearized(c.b)
    }

    static func contrastRatio(_ left: Int, _ right: Int) -> Double {
        let a = relativeLuminance(left), b = relativeLuminance(right)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func distance(_ left: Int, _ right: Int) -> Int {
        let a = channels(left), b = channels(right)
        return abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b)
    }

    /// The colour of the text cursor in the preedit when the scheme does not say: a colour of
    /// the scheme (or one of its darker / lighter blends) that reads on the background and
    /// differs from the focused preedit text.
    static func defaultPreeditCursor(_ c: SchemeColors) -> Int {
        let minimumContrast = 4.5
        let minimumDistance = 96
        let amounts = [0.0, 0.12, 0.24, 0.36, 0.48, 0.60, 0.72, 0.84]
        let samples = [c.hilitedCandidateBackColor, c.hilitedBackColor, c.borderColor,
                       c.labelTextColor, c.candidateTextColor, c.commentTextColor, c.textColor,
                       c.hilitedCandidateTextColor].map { Int($0) }
        let back = Int(c.backColor), hilitedText = Int(c.hilitedTextColor)
        let target = contrastRatio(0x000000, back) > contrastRatio(0xffffff, back)
            ? 0x000000 : 0xffffff
        for sample in samples {
            for amount in amounts {
                let candidate = blend(sample, target, amount: amount)
                if contrastRatio(candidate, back) >= minimumContrast
                    && distance(candidate, hilitedText) >= minimumDistance {
                    return candidate
                }
            }
        }
        let onLight = 0x00c06700, onLightAlternate = 0x002c26a4
        let onDark = 0x003fd2ff, onDarkAlternate = 0x00ffc24c
        let lightBackground = relativeLuminance(back) >= 0.5
        let preferred = lightBackground ? onLight : onDark
        let alternate = lightBackground ? onLightAlternate : onDarkAlternate
        return distance(preferred, hilitedText) >= minimumDistance ? preferred : alternate
    }

    static func defaultPreeditActiveBack(_ c: SchemeColors, dark: Bool) -> Int {
        let minimumContrast = 4.5
        var amount = dark ? 0.20 : 0.12
        while amount > 0.0 {
            let candidate = blend(Int(c.backColor), Int(c.hilitedCandidateBackColor), amount: amount)
            if contrastRatio(candidate, Int(c.hilitedTextColor)) >= minimumContrast {
                return candidate
            }
            amount -= 0.02
        }
        return Int(c.backColor)
    }
}

// MARK: - Catalog

/// The schemes of data/themes.json, in file order.
struct ThemeCatalog: Equatable {
    private(set) var schemes: [String: SchemeColors] = [:]
    private(set) var order: [String] = []

    init() {}

    /// Reads {"preset_color_schemes": {name: scheme, ...}}. Returns nil (and so the built-in
    /// fallback theme is used) when the document is not valid, as Config::load_themes does.
    init?(json data: Data) {
        guard let root = JSONValue.parse(data) else { return nil }
        self.init(json: root)
    }

    init?(json root: JSONValue) {
        guard let section = root["preset_color_schemes"] else { return nil }
        self.init(schemes: section)
    }

    /// The schemes of one object {name: scheme, ...}: "preset_color_schemes" of themes.json, or
    /// "resolved_color_schemes" of the runtime configuration (the schemes as the engine has them,
    /// a skin's colours among them).
    init?(schemes section: JSONValue) {
        guard let entries = section.entries, !entries.isEmpty else { return nil }
        var parsed: [String: SchemeColors] = [:]
        var names: [String] = []
        for (name, value) in entries {
            guard let scheme = SchemeColors(json: value) else { return nil }
            if parsed[name] == nil { names.append(name) }
            parsed[name] = scheme.resolved()
        }
        schemes = parsed
        order = names
    }

    var isEmpty: Bool { schemes.isEmpty }

    /// These schemes with those of `other` in place of the ones of the same name; names only
    /// `other` has come after these.
    func overlaid(with other: ThemeCatalog) -> ThemeCatalog {
        var result = self
        for name in other.order {
            if result.schemes[name] == nil { result.order.append(name) }
            result.schemes[name] = other.schemes[name]
        }
        return result
    }

    /// The name that is used for `requested`: itself, or the first scheme of the file.
    func resolvedName(_ requested: String) -> String? {
        if schemes[requested] != nil { return requested }
        return order.first
    }
}

extension Theme {
    /// Port of build_theme_from_config. `style` supplies the font and the theme name; `systemIsDark`
    /// counts only while the style follows the system.
    ///
    /// An unknown theme name falls back to the first scheme of the catalog (Config::load_themes);
    /// with an empty catalog (themes.json could not be read) the built-in blue theme is used.
    init(style: CandidateStyle, catalog: ThemeCatalog, systemIsDark: Bool = false) {
        let wanted = style.schemeName(systemIsDark: systemIsDark)
        let requested = catalog.resolvedName(wanted) ?? wanted
        let scheme = catalog.schemes[requested] ?? catalog.schemes["aqua"]
        guard let s = scheme else {
            self = Theme.azureFallback(style: style)
            return
        }
        var t = Theme()
        t.background = RGBColor(bgr: Int(s.backColor))
        t.border = RGBColor(bgr: Int(s.borderColor))
        t.text = RGBColor(bgr: Int(s.candidateTextColor))
        t.commentText = RGBColor(bgr: Int(s.commentTextColor))
        t.labelText = RGBColor(bgr: Int(s.labelTextColor))
        t.hilitedText = RGBColor(bgr: Int(s.hilitedCandidateTextColor))
        t.hilitedBack = RGBColor(bgr: Int(s.hilitedCandidateBackColor))
        t.preeditText = RGBColor(bgr: Int(s.hilitedTextColor))
        t.preeditSeparator = t.commentText
        t.preeditActiveBack = RGBColor(bgr: Int(s.preeditActiveBackColor))
        t.preeditActiveBorder = RGBColor(bgr: Int(s.preeditActiveBorderColor))
        t.preeditCursor = RGBColor(bgr: Int(s.preeditCursorColor))
        t.prevPage = RGBColor(bgr: Int(s.prevPageColor))
        t.nextPage = RGBColor(bgr: Int(s.nextPageColor))
        t.fontSize = style.fontSize
        t.preeditFontSize = style.preeditFontSize
        t.fontName = style.fontName
        if !style.skinApplied && (requested == "moon_light" || requested == "moon_dark") {
            t.useBuiltInLook(dark: requested == "moon_dark")
        }
        self = t
    }

    /// What the 1.8.0 look has beyond the colours of the scheme (GlassColors).
    private mutating func useBuiltInLook(dark: Bool) {
        builtIn = true
        self.dark = dark
        // Labels, comments and glosses on the accent pill: the pill's text colour, a little weaker.
        selectedLabelText = hilitedText.withAlpha(dark ? 194 : 235)
        selectedAnnotationText = selectedLabelText
        hoverFill = preeditCursor.withAlpha(dark ? 20 : 26)  // the accent, faint
        greyedText = dark ? RGBColor(red: 166, green: 173, blue: 185) : RGBColor(red: 81, green: 86, blue: 96)
        auxErrorText = dark ? RGBColor(red: 255, green: 200, blue: 206) : RGBColor(red: 119, green: 24, blue: 19)
        recommendation = .builtIn(dark: dark)
    }

    /// The theme used when no scheme file could be read.
    static func azureFallback(style: CandidateStyle) -> Theme {
        var t = Theme()
        t.background = RGBColor(red: 1, green: 78, blue: 139)
        t.text = RGBColor(red: 232, green: 232, blue: 255)
        t.commentText = RGBColor(red: 139, green: 170, blue: 208)
        t.labelText = RGBColor(red: 100, green: 150, blue: 198)
        t.hilitedText = RGBColor(red: 254, green: 255, blue: 127)
        t.hilitedBack = RGBColor(red: 1, green: 94, blue: 169)
        t.border = RGBColor(red: 1, green: 78, blue: 139)
        t.preeditText = RGBColor(red: 248, green: 255, blue: 255)
        t.preeditSeparator = t.commentText
        t.preeditActiveBack = RGBColor(bgr: ColorMath.blend(t.background.bgr, t.hilitedBack.bgr, amount: 0.20))
        t.preeditActiveBorder = RGBColor(bgr: ColorMath.blend(t.background.bgr, t.hilitedBack.bgr, amount: 0.40))
        t.preeditCursor = RGBColor(red: 254, green: 255, blue: 127)
        t.prevPage = RGBColor(red: 100, green: 150, blue: 198)
        t.nextPage = RGBColor(red: 100, green: 150, blue: 198)
        t.fontSize = style.fontSize
        t.preeditFontSize = style.preeditFontSize
        t.fontName = style.fontName
        return t
    }
}
