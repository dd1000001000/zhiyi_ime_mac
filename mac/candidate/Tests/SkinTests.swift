// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A user skin without pictures on screen (Sources/Layout/SkinLook.swift and SkinGeometry.swift):
// "skin_look" as the runtime configuration carries it, the colours of the theme, the nine slices,
// where decorations and the shadow go and when they hide, and the shadow's pixels. The drawing is
// tested in Snapshot/.

import CoreGraphics
import Foundation

private let lookJSON = """
{"id": "fig", "base": "moon_light", "glass": false, "images_disabled": false, "folder": "/s/fig/",
 "image_signature": "sig-1", "layout": "vertical", "font": "",
 "colors": {"background": "#FFF6F480", "highlight_background": "#C95348C0", "highlight_label": "#FFFFFF80",
            "highlight_comment": "#FFE3DFFF", "hover_background": "#FBE3DF40", "divider": "#F4D8D3FF",
            "preedit_separator": "#00000080", "recommend_start": "#C95348FF", "recommend_end": "#A83265FF",
            "border": "#EFC2BA80", "bad": "red"},
 "background_image": {"file": "/s/fig/box.png", "scale": 2, "width": 40, "height": 20, "orientation": 1,
                      "jpeg": false, "slice": [4, 99, 4, 6], "opacity": 0.5},
 "highlight_image": {"file": "/s/fig/hl.jpg", "scale": 1, "width": 8, "height": 8, "orientation": 6,
                     "jpeg": true, "slice": [1, 1, 1, 1]},
 "preedit_icon": {"file": "/s/fig/icon.png", "scale": 2, "width": 32, "height": 32, "orientation": 1,
                  "jpeg": false, "draw_width": 16.4, "draw_height": 15.6, "gap": 4},
 "shadow": {"color": "#00000030", "blur": 12, "offset": [0, 3]},
 "decorations": [
   {"id": "a", "file": "/s/fig/a.png", "scale": 2, "width": 100, "height": 112, "orientation": 1, "jpeg": false,
    "draw_width": 50, "draw_height": 56, "anchor": "bottom_right", "pivot": "bottom_left", "offset": [4, 0],
    "layer": "top", "opacity": 1, "horizontal": true, "vertical": true, "below_caret": true,
    "above_caret": false, "hide_on_caret_overlap": true},
   {"id": "relative", "file": "a.png", "scale": 1, "width": 1, "height": 1, "draw_width": 1, "draw_height": 1},
   {"id": "huge", "file": "/s/fig/h.png", "scale": 1, "width": 4096, "height": 4, "draw_width": 1, "draw_height": 1},
   {"id": "b", "file": "/s/fig/b.png", "scale": 1, "width": 10, "height": 10, "orientation": 1, "jpeg": false,
    "draw_width": 10, "draw_height": 10, "anchor": "top_left", "pivot": "bottom_right", "offset": [0, 0],
    "layer": "back", "opacity": 0.5, "below_caret": true, "above_caret": true, "hide_on_caret_overlap": false}
 ]}
"""

private func look(_ text: String = lookJSON) -> SkinLook {
    JSONValue.parse(text).flatMap(SkinLook.init(json:)) ?? SkinLook()
}

private func rgba(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8 = 255) -> RGBColor {
    RGBColor(red: r, green: g, blue: b, alpha: a)
}

@MainActor
func registerSkinTests() {
    typealias T = TestKit

    T.test("skin look: the fields of skin_look; pictures that may not be drawn are left out") {
        let skin = look()
        T.expectEqual(skin.id, "fig")
        T.expect(!skin.dark && !skin.glass && !skin.imagesDisabled)
        T.expectEqual(skin.imageSignature, "sig-1")
        T.expectEqual(skin.colors["background"], rgba(255, 246, 244, 128))
        T.expectEqual(skin.colors["bad"], nil)
        T.expectEqual(skin.background?.opacity, 0.5)
        T.expectEqual(skin.background?.slice, SkinSlice(top: 4, right: 40, bottom: 4, left: 6))  // cut to the picture
        T.expectEqual(skin.highlight?.image.orientation, 6)
        T.expect(skin.highlight?.image.jpeg == true)
        T.expectEqual(skin.preeditIcon?.metrics, PreeditIconMetrics(width: 16, height: 16, gap: 4))
        T.expectEqual(skin.shadow, SkinShadowSpec(color: rgba(0, 0, 0, 48), blur: 12, offsetX: 0, offsetY: 3))
        // A relative file and a picture larger than the limit are not pictures.
        T.expectEqual(skin.decorations.map(\.image.file), ["/s/fig/a.png", "/s/fig/b.png"])
        T.expectEqual(skin.decorations.first?.anchor, SkinPoint(x: 1, y: 1))
        T.expectEqual(skin.decorations.first?.pivot, SkinPoint(x: 0, y: 1))
        T.expectEqual(skin.decorations.last?.layer, .back)
        T.expect(skin.hasOverlays)
        T.expect(SkinLook(json: JSONValue.string("x")) == nil)
    }

    T.test("skin look: with images disabled (the crash guard) there is no picture and no decoration") {
        let skin = look(lookJSON.replacingOccurrences(of: "\"images_disabled\": false", with: "\"images_disabled\": true"))
        T.expect(skin.imagesDisabled)
        T.expect(skin.background == nil && skin.highlight == nil && skin.preeditIcon == nil && skin.decorations.isEmpty)
        T.expect(skin.shadow != nil && skin.colors["background"] != nil, "colours and shadow stay")
    }

    T.test("skin look: the runtime configuration gives it to the style, only while a skin is applied") {
        let applied = JSONValue.parse("{\"skin_applied\": true, \"skin_glass\": true, \"skin_look\": \(lookJSON)}")!
        T.expectEqual(CandidateStyle(config: applied).skin?.id, "fig")
        let off = JSONValue.parse("{\"skin_look\": \(lookJSON)}")!
        T.expect(CandidateStyle(config: off).skin == nil)
    }

    T.test("skin theme: fills keep the skin's alpha, texts on them are mixed with what is under them") {
        var style = CandidateStyle()
        style.skinApplied = true
        var base = Theme()
        base.background = rgba(250, 240, 240)
        base.hilitedBack = rgba(200, 100, 100)
        base.hilitedText = rgba(255, 255, 255)
        base.commentText = rgba(100, 100, 100)
        base.preeditSeparator = base.commentText
        let theme = base.applying(look(), backgroundPicture: true)
        T.expect(theme.skinned && !theme.builtIn && theme.typeScale == TypeScale())
        T.expectEqual(theme.background, rgba(255, 246, 244, 128))
        T.expectEqual(theme.hilitedBack, rgba(201, 83, 72, 192))
        T.expectEqual(theme.border, rgba(239, 194, 186, 128))
        T.expectEqual(theme.selectedLabelText, rgba(255, 255, 255, 128).flattened(on: base.hilitedBack))
        T.expectEqual(theme.selectedAnnotationText, rgba(255, 227, 223))
        T.expectEqual(theme.preeditSeparator, rgba(125, 120, 120))
        T.expectEqual(theme.hoverBack, rgba(251, 227, 223, 64))
        T.expectEqual(theme.preeditDivider, rgba(244, 216, 211))
        T.expectEqual(theme.recommendation?.from, rgba(201, 83, 72))
        T.expectEqual(theme.recommendation?.selectedTo, rgba(168, 50, 101))
        // Glass keeps a translucent background as the tint; the selection stays solid.
        let glass = theme.forGlass()
        T.expectEqual(glass.background, theme.background)
        T.expectEqual(glass.border, theme.border)
        T.expectEqual(glass.hilitedBack, theme.hilitedBack)
        T.expect(glass.glass && !glass.softSelection)
        // An opaque background on glass is tinted 70 % (light) or 75 % (dark).
        var solid = theme
        solid.background = rgba(10, 20, 30)
        T.expectEqual(solid.forGlass().background, rgba(10, 20, 30, 179))
        solid.dark = true
        T.expectEqual(solid.forGlass().background, rgba(10, 20, 30, 191))
        // "Increase contrast" takes everything of the skin.
        let palette = HighContrastPalette(window: rgba(0, 0, 0), windowText: rgba(255, 255, 255),
                                          highlight: rgba(26, 235, 255), highlightText: rgba(0, 0, 0))
        let contrast = theme.forRendering(highContrast: palette)
        T.expect(!contrast.skinned && contrast.background == rgba(0, 0, 0) && contrast.hoverFill == nil
                 && contrast.dividerFill == nil && contrast.selectedLabelText == nil && contrast.recommendation == nil)
    }

    T.test("skin theme: without its background picture the box stays opaque in the scheme's colours") {
        var base = Theme()
        base.background = rgba(250, 240, 240)
        let theme = base.applying(look(), backgroundPicture: false)
        T.expectEqual(theme.background, base.background)
        T.expectEqual(theme.hilitedBack, base.hilitedBack)
        T.expectEqual(theme.border, base.border)
    }

    T.test("nine slice: corners keep their size, edges stretch one way, small boxes share the borders") {
        let slice = SkinSlice(top: 4, right: 4, bottom: 4, left: 4)
        let pieces = skinNineSlice(sourceWidth: 20, sourceHeight: 20, slice: slice, factor: 0.5, width: 100, height: 40)
        T.expectEqual(pieces.count, 9)
        T.expectRect(pieces[0].source, left: 0, top: 0, right: 4, bottom: 4)
        T.expectRect(pieces[0].target, left: 0, top: 0, right: 2, bottom: 2)
        T.expectRect(pieces[4].source, left: 4, top: 4, right: 16, bottom: 16)
        T.expectRect(pieces[4].target, left: 2, top: 2, right: 98, bottom: 38)
        T.expectRect(pieces[8].target, left: 98, top: 38, right: 100, bottom: 40)
        // Narrower than both borders: 3 and 5 of 8 for 2 : 3 borders, no middle column.
        let narrow = skinNineSlice(sourceWidth: 20, sourceHeight: 20, slice: SkinSlice(left: 0), factor: 1,
                                   width: 8, height: 8)
        T.expectEqual(narrow.count, 1)
        let shared = skinNineSlice(sourceWidth: 20, sourceHeight: 20, slice: SkinSlice(right: 6, left: 4), factor: 1,
                                   width: 8, height: 8)
        T.expectEqual(shared.map(\.target.width), [3, 5])
        // Borders that take the whole picture stretch a line one pixel wide.
        let all = skinNineSlice(sourceWidth: 10, sourceHeight: 10, slice: SkinSlice(right: 5, left: 5), factor: 1,
                                width: 30, height: 10)
        T.expectEqual(all.count, 3)
        T.expectRect(all[1].source, left: 5, top: 0, right: 6, bottom: 10)
        T.expectRect(all[1].target, left: 5, top: 0, right: 25, bottom: 10)
        T.expect(skinNineSlice(sourceWidth: 0, sourceHeight: 1, slice: slice, factor: 1, width: 1, height: 1).isEmpty)
    }

    // Box pixels at 2 per point: the box is 400 x 200 on a screen that starts 100 left and 600
    // above it.
    let box = CGRect(x: 0, y: 0, width: 400, height: 200)
    let monitor = CGRect(left: -100, top: -600, right: 1900, bottom: 600)
    let caretAbove = CGRect(left: 0, top: -48, right: 2, bottom: -8)

    T.test("decorations: the pivot on the anchor, moved by the offset, in device pixels") {
        let skin = look()
        let rect = skinDecorationRect(skin.decorations[0], box: box, scale: 2)
        // bottom_left (0, 1) of a 100 x 112 picture on the box's bottom right, 8 pixels to the right.
        T.expectRect(rect, left: 408, top: 88, right: 508, bottom: 200)
        T.expectRect(skinDecorationRect(skin.decorations[1], box: box, scale: 2), left: -20, top: -20, right: 0, bottom: 0)
        T.expectRect(skinShadowRect(skin.shadow!, box: box, scale: 2), left: -24, top: -18, right: 424, bottom: 230)
    }

    T.test("decorations: hidden by the side of the caret, without a caret, on the caret's line and off screen") {
        let skin = look()
        func reasons(above: Bool, caret: CGRect?, screen: CGRect? = nil) -> [SkinHideReason] {
            placeSkinDecorations(skin.decorations, box: box, scale: 2, aboveCaret: above, caret: caret,
                                 monitor: screen ?? monitor)
                .map(\.reason)
        }
        T.expectEqual(reasons(above: false, caret: caretAbove), [.shown, .shown])
        T.expectEqual(reasons(above: true, caret: caretAbove), [.otherPlacement, .shown])
        T.expectEqual(reasons(above: false, caret: nil), [.noCaret, .noCaret])
        // The first covers y 88...200; its caret line is 2 pixels more than the caret on each side.
        let line = CGRect(left: -90, top: 201, right: -88, bottom: 241)
        T.expectEqual(reasons(above: false, caret: line), [.caretLine, .shown])
        T.expectEqual(reasons(above: false, caret: line.offsetBy(dx: 0, dy: 1)), [.shown, .shown])
        // "caret_overlap": "keep" stays on the line.
        T.expectEqual(reasons(above: false, caret: CGRect(left: 0, top: -30, right: 2, bottom: -10))[1], .shown)
        T.expectEqual(reasons(above: false, caret: caretAbove, screen: CGRect(left: -100, top: -100, right: 400, bottom: 300)),
                      [.offScreen, .shown])
        let cut = placeSkinDecorations(skin.decorations, box: box, scale: 2, aboveCaret: false, caret: caretAbove,
                                       monitor: CGRect(left: -10, top: -10, right: 450, bottom: 300))
        T.expectRect(cut[0].visible, left: 408, top: 88, right: 450, bottom: 200)
        T.expectRect(cut[0].rect, left: 408, top: 88, right: 508, bottom: 200)  // never moved
        T.expectRect(cut[1].visible, left: -10, top: -10, right: 0, bottom: 0)
    }

    T.test("decorations: each layer covers its shown ones, the back one the shadow too") {
        let skin = look()
        let placements = placeSkinDecorations(skin.decorations, box: box, scale: 2, aboveCaret: false,
                                              caret: caretAbove, monitor: monitor)
        let back = skinLayerBounds(skin, placements: placements, layer: .back, box: box, scale: 2, monitor: monitor)
        T.expectRect(back ?? .zero, left: -24, top: -20, right: 424, bottom: 230)
        let front = skinLayerBounds(skin, placements: placements, layer: .top, box: box, scale: 2, monitor: monitor)
        T.expectRect(front ?? .zero, left: 408, top: 88, right: 508, bottom: 200)
        var bare = skin
        bare.shadow = nil
        bare.decorations = []
        T.expect(skinLayerBounds(bare, placements: [], layer: .back, box: box, scale: 2, monitor: monitor) == nil)
        T.expect(!bare.hasOverlays)
    }

    T.test("surroundings: screen coordinates (y up) become box pixels; only a caret with a height counts") {
        let frame = CGRect(x: 100, y: 200, width: 200, height: 100)
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let skin = look()
        // A caret 20 high, 4 above the box.
        let around = skinSurroundings(skin, frame: frame, scale: 2, aboveCaret: false,
                                      caret: CGRect(x: 100, y: 304, width: 1, height: 20), monitor: screen)
        T.expectRect(around.box, left: 0, top: 0, right: 400, bottom: 200)
        T.expectRect(around.monitor, left: -200, top: -1000, right: 1800, bottom: 600)
        T.expectEqual(around.placements.map(\.reason), [.shown, .shown])
        T.expectRect(skinScreenRect(around.placements[0].rect, box: frame, scale: 2),
                     left: 304, top: 200, right: 354, bottom: 256)
        for caret in [CGRect(x: 100, y: 304, width: 0, height: 0), CGRect(x: 100, y: 304, width: 1, height: 300)] {
            let none = skinSurroundings(skin, frame: frame, scale: 2, aboveCaret: false, caret: caret, monitor: screen)
            T.expectEqual(none.placements.map(\.reason), [.noCaret, .noCaret])
        }
    }

    T.test("shadow: nothing under the box, fading outwards, moved by the offset") {
        let shadow = SkinShadowSpec(color: rgba(0, 0, 0, 128), blur: 4, offsetX: 0, offsetY: 3)
        let box = CGRect(x: 0, y: 0, width: 40, height: 20)
        let bounds = skinShadowRect(shadow, box: box, scale: 1)
        T.expectRect(bounds, left: -4, top: -1, right: 44, bottom: 27)
        let pixels = skinShadowPixels(shadow, bounds: bounds, box: box, cornerRadius: 4, scale: 1, shape: nil)
        func alpha(_ x: Int, _ y: Int) -> Int {
            Int(pixels[((y - Int(bounds.minY)) * Int(bounds.width) + x - Int(bounds.minX)) * 4 + 3])
        }
        T.expectEqual(alpha(20, 10), 0)  // under the box
        T.expect(alpha(20, 20) > 80, "just below: \(alpha(20, 20))")
        T.expect(alpha(20, 20) > alpha(20, 23) && alpha(20, 23) > alpha(20, 26), "fading")
        T.expect(alpha(-2, 12) > 0 && alpha(-2, 12) < alpha(20, 21))
        T.expect(alpha(20, -1) < alpha(20, 20) / 8, "the offset moved it down: \(alpha(20, -1))")
        // The outline of a picture: only its solid half casts, and nothing lies under that half.
        var shape = SkinShape(width: 40, height: 20, alpha: [UInt8](repeating: 0, count: 800))
        for y in 0..<20 { for x in 0..<20 { shape.alpha[y * 40 + x] = 255 } }
        let outline = skinShadowPixels(shadow, bounds: bounds, box: box, cornerRadius: 4, scale: 1, shape: shape)
        func outlined(_ x: Int, _ y: Int) -> Int {
            Int(outline[((y - Int(bounds.minY)) * Int(bounds.width) + x - Int(bounds.minX)) * 4 + 3])
        }
        T.expectEqual(outlined(10, 10), 0)
        T.expect(outlined(10, 21) > 40, "below the solid half: \(outlined(10, 21))")
        T.expectEqual(outlined(34, 21), 0)  // below the clear half
        T.expectEqual(skinBoxBlurWidths(sigma: 2), [3, 3, 5])
    }
}
