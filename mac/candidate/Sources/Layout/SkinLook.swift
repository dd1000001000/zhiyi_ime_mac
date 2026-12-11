// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A user skin as the candidate window draws it: "skin_look" of the runtime configuration
// (shared/include/cxxime/skin_look.h) and what it means for the colours. The colours the engine
// could flatten are already in the scheme of the theme, the geometry in "layout" and the font in
// "style"; here are the alpha fills, the pictures, the shadow and the decorations.
//
// Lengths of a skin are DIP, which are points on macOS. The pictures are untrusted: nothing here
// reads a file.

import CoreGraphics
import Foundation

/// A picture of a skin. `width` and `height` are source pixels as shown, after the EXIF
/// `orientation` (1...8) has turned the stored pixels; `scale` is source pixels per DIP.
struct SkinImageRef: Equatable, Hashable {
    var file: String
    var scale: Double
    var width: Int
    var height: Int
    var orientation: Int
    var jpeg: Bool

    /// Limits of skin_package.h, checked again where the picture is drawn.
    static let maximumSide = 2048
    static let maximumFileBytes = 4 * 1024 * 1024
    static let maximumFiles = 16
    static let maximumDecodedBytes = 32 * 1024 * 1024
    static let maximumDecorations = 8

    init(file: String, scale: Double, width: Int, height: Int, orientation: Int = 1, jpeg: Bool = false) {
        self.file = file
        self.scale = scale
        self.width = width
        self.height = height
        self.orientation = orientation
        self.jpeg = jpeg
    }

    /// Nil for anything that is not a picture this window would draw.
    init?(json: JSONValue) {
        guard let file = json["file"]?.stringValue, file.hasPrefix("/"),
              let scale = json["scale"]?.doubleValue, scale > 0, scale <= 64,
              let width = json["width"]?.int32Value, let height = json["height"]?.int32Value,
              width > 0, height > 0,
              Int(width) <= Self.maximumSide, Int(height) <= Self.maximumSide else { return nil }
        self.init(file: file, scale: scale, width: Int(width), height: Int(height),
                  orientation: Int(json["orientation"]?.int32Value ?? 1), jpeg: json["jpeg"]?.boolValue ?? false)
    }
}

/// The nine-slice borders in source pixels.
struct SkinSlice: Equatable, Hashable {
    var top = 0
    var right = 0
    var bottom = 0
    var left = 0

    init(top: Int = 0, right: Int = 0, bottom: Int = 0, left: Int = 0) {
        self.top = top
        self.right = right
        self.bottom = bottom
        self.left = left
    }

    /// [top, right, bottom, left]; borders that reach outside the picture are cut to it.
    init(json: JSONValue?, width: Int, height: Int) {
        let values = (json?.items ?? []).map { Int($0.int32Value ?? 0) }
        guard values.count == 4 else { return }
        top = min(max(0, values[0]), height)
        right = min(max(0, values[1]), width)
        bottom = min(max(0, values[2]), height)
        left = min(max(0, values[3]), width)
    }
}

struct SkinBackgroundPicture: Equatable {
    var image: SkinImageRef
    var slice: SkinSlice
    var opacity: Double
}

struct SkinHighlightPicture: Equatable {
    var image: SkinImageRef
    var slice: SkinSlice
}

struct SkinIconPicture: Equatable {
    var image: SkinImageRef
    var width: Double
    var height: Double
    var gap: Double

    /// The room it takes in the preedit line, in whole points.
    var metrics: PreeditIconMetrics {
        PreeditIconMetrics(width: CGFloat(max(1, width.rounded())), height: CGFloat(max(1, height.rounded())),
                           gap: CGFloat(max(0, gap.rounded())))
    }
}

struct SkinShadowSpec: Equatable {
    var color: RGBColor
    var blur: Double
    var offsetX: Double
    var offsetY: Double
}

/// A point of a rectangle as fractions of its width and height, y down.
struct SkinPoint: Equatable {
    var x: Double
    var y: Double

    private static let names = ["top_left": (0.0, 0.0), "top": (0.5, 0.0), "top_right": (1.0, 0.0),
                                "left": (0.0, 0.5), "center": (0.5, 0.5), "right": (1.0, 0.5),
                                "bottom_left": (0.0, 1.0), "bottom": (0.5, 1.0), "bottom_right": (1.0, 1.0)]

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init?(name: String) {
        guard let p = Self.names[name] else { return nil }
        self.init(x: p.0, y: p.1)
    }
}

enum SkinLayer: Equatable {
    case back
    case top
}

struct SkinDecorationSpec: Equatable {
    var image: SkinImageRef
    /// As drawn, DIP.
    var width: Double
    var height: Double
    var anchor = SkinPoint(x: 1, y: 0)
    var pivot = SkinPoint(x: 1, y: 1)
    var offsetX = 0.0
    var offsetY = 0.0
    var layer = SkinLayer.top
    var opacity = 1.0
    var belowCaret = true
    var aboveCaret = true
    var hideOnCaretOverlap = true

    init(image: SkinImageRef, width: Double, height: Double) {
        self.image = image
        self.width = width
        self.height = height
    }

    init?(json: JSONValue) {
        guard let image = SkinImageRef(json: json),
              let width = json["draw_width"]?.doubleValue, let height = json["draw_height"]?.doubleValue,
              width > 0, height > 0, width <= 4096, height <= 4096 else { return nil }
        self.init(image: image, width: width, height: height)
        if let p = json["anchor"]?.stringValue.flatMap(SkinPoint.init(name:)) { anchor = p }
        if let p = json["pivot"]?.stringValue.flatMap(SkinPoint.init(name:)) { pivot = p }
        let offset = (json["offset"]?.items ?? []).map { $0.doubleValue ?? 0 }
        if offset.count == 2 {
            offsetX = min(max(offset[0], -4096), 4096)
            offsetY = min(max(offset[1], -4096), 4096)
        }
        if json["layer"]?.stringValue == "back" { layer = .back }
        opacity = min(max(json["opacity"]?.doubleValue ?? 1, 0), 1)
        belowCaret = json["below_caret"]?.boolValue ?? true
        aboveCaret = json["above_caret"]?.boolValue ?? true
        hideOnCaretOverlap = json["hide_on_caret_overlap"]?.boolValue ?? true
    }
}

struct SkinLook: Equatable {
    var id = ""
    /// "moon_dark" as the base theme.
    var dark = false
    /// The material behind the background colour.
    var glass = false
    var imagesDisabled = false
    /// Names every picture with its size and time: the key of the picture cache and of the crash
    /// guard.
    var imageSignature = ""
    /// The SkinColors names the skin gives.
    var colors: [String: RGBColor] = [:]
    var background: SkinBackgroundPicture?
    var highlight: SkinHighlightPicture?
    var preeditIcon: SkinIconPicture?
    var shadow: SkinShadowSpec?
    var decorations: [SkinDecorationSpec] = []

    init() {}

    /// Nil when `json` is not an object.
    init?(json: JSONValue) {
        guard json.entries != nil else { return nil }
        id = json["id"]?.stringValue ?? ""
        dark = json["base"]?.stringValue == "moon_dark"
        glass = json["glass"]?.boolValue ?? false
        imagesDisabled = json["images_disabled"]?.boolValue ?? false
        imageSignature = json["image_signature"]?.stringValue ?? ""
        for (name, value) in json["colors"]?.entries ?? [] {
            if let color = value.stringValue.flatMap(Self.color(hex:)) { colors[name] = color }
        }
        if let section = json["shadow"], let color = section["color"]?.stringValue.flatMap(Self.color(hex:)) {
            let offset = (section["offset"]?.items ?? []).map { $0.doubleValue ?? 0 }
            shadow = SkinShadowSpec(color: color, blur: min(max(section["blur"]?.doubleValue ?? 0, 0), 256),
                                    offsetX: min(max(offset.count == 2 ? offset[0] : 0, -1024), 1024),
                                    offsetY: min(max(offset.count == 2 ? offset[1] : 0, -1024), 1024))
        }
        // The crash guard's: nothing of the pictures is touched.
        if imagesDisabled { return }
        if let section = json["background_image"], let image = SkinImageRef(json: section) {
            background = SkinBackgroundPicture(
                image: image, slice: SkinSlice(json: section["slice"], width: image.width, height: image.height),
                opacity: min(max(section["opacity"]?.doubleValue ?? 1, 0), 1))
        }
        if let section = json["highlight_image"], let image = SkinImageRef(json: section) {
            highlight = SkinHighlightPicture(
                image: image, slice: SkinSlice(json: section["slice"], width: image.width, height: image.height))
        }
        if let section = json["preedit_icon"], let image = SkinImageRef(json: section),
           let width = section["draw_width"]?.doubleValue, let height = section["draw_height"]?.doubleValue,
           width > 0, height > 0, width <= 512, height <= 512 {
            preeditIcon = SkinIconPicture(image: image, width: width, height: height,
                                          gap: min(max(section["gap"]?.doubleValue ?? 0, 0), 512))
        }
        decorations = (json["decorations"]?.items ?? []).prefix(SkinImageRef.maximumDecorations)
            .compactMap(SkinDecorationSpec.init(json:))
    }

    /// "#RRGGBBAA".
    static func color(hex: String) -> RGBColor? {
        guard hex.count == 9, hex.hasPrefix("#"), let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        return RGBColor(red: UInt8(value >> 24), green: UInt8((value >> 16) & 0xff),
                        blue: UInt8((value >> 8) & 0xff), alpha: UInt8(value & 0xff))
    }

    /// Anything to draw outside the box.
    var hasOverlays: Bool { (shadow.map { $0.color.alpha > 0 } ?? false) || !decorations.isEmpty }
}

extension RGBColor {
    /// A colour with alpha, mixed with the opaque colour under it (skin_flatten).
    func flattened(on under: RGBColor) -> RGBColor {
        let a = Int(alpha)
        func channel(_ top: UInt8, _ bottom: UInt8) -> UInt8 {
            UInt8((Int(top) * a + Int(bottom) * (255 - a) + 127) / 255)
        }
        return RGBColor(red: channel(red, under.red), green: channel(green, under.green),
                        blue: channel(blue, under.blue))
    }
}

extension Theme {
    /// This theme, made from the scheme that holds the skin's flattened colours, with what the
    /// scheme cannot carry (the painter's style, ui/skin/src/skin_painter_impl.cc).
    /// `backgroundPicture`: whether the skin's background picture, if it has one, can be drawn.
    func applying(_ skin: SkinLook, backgroundPicture: Bool) -> Theme {
        var result = self
        let c = skin.colors
        result.skinned = true
        result.dark = skin.dark
        // What is computed from other colours is computed from the opaque ones.
        result.hoverFill = c["hover_background"] ?? hoverBack
        result.dividerFill = c["divider"] ?? preeditDivider
        // Text colours with alpha lie on what is under them.
        if let color = c["preedit_separator"] { result.preeditSeparator = color.flattened(on: background) }
        result.selectedLabelText = c["highlight_label"]?.flattened(on: hilitedBack)
        result.selectedAnnotationText = c["highlight_comment"]?.flattened(on: hilitedBack)
        let luma = 0.2126 * Double(background.red) + 0.7152 * Double(background.green)
            + 0.0722 * Double(background.blue)
        let from = c["recommend_start"], to = c["recommend_end"]
        func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGBColor { RGBColor(red: r, green: g, blue: b) }
        let blue = rgb(66, 133, 255), purple = rgb(156, 104, 255)
        result.recommendation = RecommendationColors(
            from: from ?? blue, to: to ?? purple,
            selectedFrom: from ?? rgb(52, 112, 240), selectedTo: to ?? rgb(128, 82, 236),
            starFrom: from ?? blue, starTo: to ?? purple,
            selectedStarFrom: rgb(255, 255, 255).withAlpha(245), selectedStarTo: rgb(255, 255, 255).withAlpha(245),
            washOpacity: luma < 128 ? 0.26 : 0.13)
        // Without its picture a see-through box would show nothing to read on: it stays opaque, in
        // the flattened colours of the scheme.
        if skin.background != nil && !backgroundPicture { return result }
        if let color = c["background"] { result.background = color }
        if let color = c["border"] { result.border = color }
        if let color = c["highlight_background"] { result.hilitedBack = color }
        if let color = c["preedit_active_background"] { result.preeditActiveBack = color }
        if let color = c["preedit_active_border"] { result.preeditActiveBorder = color }
        return result
    }
}
