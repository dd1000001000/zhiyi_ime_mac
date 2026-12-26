// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window with a user skin: the box as the view draws it, between the pictures of the two child
// windows (shadow and decorations), composed as they lie on the screen. The configurations below are
// what the engine gives the window for the templates in data/skins/templates and for a skin with
// every kind of picture (made here). The geometry is tested in Tests/SkinTests.swift.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let basicConfig = #"""
{"layout":{"border_width":1,"candidate_spacing":12,"hilite_padding_x":6,"hilite_padding_y":3,
"hilite_spacing":4,"label_font_point":0,"margin_x":12,"margin_y":10,"max_height":0,"max_width":0,
"min_width":200,"preedit_boundary_gap":1,"preedit_confirmed_gap":6,
"round_corner":6,"round_corner_ex":10,"row_spacing":6,"spacing":10},
"resolved_color_schemes":{"moon_light":{"back_color":15661309,"border_color":11916258,
"candidate_text_color":2568250,"comment_text_color":7373198,"hilited_back_color":15661309,
"hilited_candidate_back_color":1795512,"hilited_candidate_text_color":16777215,
"hilited_text_color":2772843,"label_text_color":6456218,"nextpage_color":6456218,
"preedit_cursor_color":1795512,"prevpage_color":6456218,"text_color":2568250}},"skin_applied":true,
"skin_look":{"base":"moon_light","colors":{"background":"#FDF8EEFF","border":"#E2D3B5FF",
"comment":"#8E8170FF","divider":"#EADFC8FF","highlight_background":"#B8651BFF",
"highlight_comment":"#FFE9CFFF","highlight_label":"#FFE9CFFF","highlight_text":"#FFFFFFFF",
"hover_background":"#F3E7CFFF","label":"#9A8362FF","page_arrow":"#9A8362FF",
"placeholder_text":"#B5A893FF","preedit_active_background":"#F3E7CFFF",
"preedit_active_border":"#D9C08FFF","preedit_caret":"#B8651BFF","preedit_separator":"#BCA988FF",
"preedit_text":"#6B4F2AFF","recommend_end":"#A8402AFF","recommend_start":"#B8651BFF",
"text":"#3A3027FF"},"decorations":[],"folder":"@FOLDER@/","font":"","glass":false,"id":"basic",
"image_signature":"","images_disabled":false,"layout":"vertical","shadow":{"blur":12.0,
"color":"#00000030","offset":[0.0,3.0]}},"style":{"font_face":"Microsoft YaHei UI","font_point":14,
"layout":"vertical"},"theme":"moon_light","theme_follow_system":false}
"""#

private let figureConfig = #"""
{"layout":{"border_width":1,"candidate_spacing":11,"hilite_padding_x":6,"hilite_padding_y":3,
"hilite_spacing":4,"label_font_point":0,"margin_x":12,"margin_y":10,"max_height":0,"max_width":0,
"min_width":160,"preedit_boundary_gap":1,"preedit_confirmed_gap":6,
"round_corner":7,"round_corner_ex":12,"row_spacing":4,"spacing":10},
"resolved_color_schemes":{"moon_light":{"back_color":16054015,"border_color":12239599,
"candidate_text_color":2829631,"comment_text_color":7830163,"hilited_back_color":16054015,
"hilited_candidate_back_color":4740041,"hilited_candidate_text_color":16777215,
"hilited_text_color":4409994,"label_text_color":6975656,"nextpage_color":6975656,
"preedit_cursor_color":4938201,"prevpage_color":6975656,"text_color":2829631}},"skin_applied":true,
"skin_look":{"base":"moon_light","colors":{"background":"#FFF6F4FF","border":"#EFC2BAFF",
"comment":"#937A77FF","divider":"#F4D8D3FF","highlight_background":"#C95348FF",
"highlight_comment":"#FFE3DFFF","highlight_label":"#FFE3DFFF","highlight_text":"#FFFFFFFF",
"hover_background":"#FBE3DFFF","label":"#A8706AFF","page_arrow":"#A8706AFF",
"placeholder_text":"#BFA29EFF","preedit_active_background":"#FBE3DFFF",
"preedit_active_border":"#EFC2BAFF","preedit_caret":"#D9594BFF","preedit_separator":"#D3A9A3FF",
"preedit_text":"#8A4A43FF","recommend_end":"#A83265FF","recommend_start":"#C95348FF",
"text":"#3F2D2BFF"},"decorations":[{"above_caret":true,"anchor":"bottom_right","below_caret":true,
"draw_height":56.0,"draw_width":56.0,"file":"@FOLDER@/assets/figure.png","height":128,
"hide_on_caret_overlap":true,"horizontal":true,"id":"figure","jpeg":false,"layer":"top",
"offset":[4.0,0.0],"opacity":1.0,"orientation":1,"pivot":"bottom_left","scale":2.0,"vertical":true,
"width":128}],"folder":"@FOLDER@/","font":"","glass":false,"id":"figure",
"image_signature":"figure|assets/figure.png:1675:1796902568887553757","images_disabled":false,
"layout":"vertical","shadow":{"blur":12.0,"color":"#00000030","offset":[0.0,3.0]}},
"style":{"font_face":"Microsoft YaHei UI","font_point":14,"layout":"vertical"},"theme":"moon_light",
"theme_follow_system":false}
"""#

private let richConfig = #"""
{"layout":{"border_width":0,"candidate_spacing":11,"hilite_padding_x":6,"hilite_padding_y":3,
"hilite_spacing":4,"label_font_point":0,"margin_x":12,"margin_y":10,"max_height":0,"max_width":0,
"min_width":160,"preedit_boundary_gap":1,"preedit_confirmed_gap":6,
"round_corner":8,"round_corner_ex":7,"row_spacing":4,"spacing":10},
"resolved_color_schemes":{"moon_light":{"back_color":15726569,"border_color":13418937,
"candidate_text_color":2766098,"comment_text_color":7767390,"hilited_back_color":15726569,
"hilited_candidate_back_color":5928990,"hilited_candidate_text_color":16777215,
"hilited_text_color":4610591,"label_text_color":7044428,"nextpage_color":2562065,
"preedit_cursor_color":2904272,"prevpage_color":2562065,"text_color":2766098}},"skin_applied":true,
"skin_look":{"background_image":{"file":"@FOLDER@/assets/box.png","height":48,"jpeg":false,
"opacity":1.0,"orientation":1,"scale":2.0,"slice":[16,16,16,16],"width":48},"base":"moon_light",
"colors":{"background":"#E8F6EEF0","comment":"#5E8576FF","highlight_background":"#1E785AFF",
"highlight_label":"#CDEEE0FF","highlight_text":"#FFFFFFFF","label":"#4C7D6BFF",
"preedit_caret":"#D0502CFF","preedit_text":"#1F5A46FF","text":"#12352AFF"},
"decorations":[{"above_caret":true,"anchor":"top_right","below_caret":true,"draw_height":32.0,
"draw_width":32.0,"file":"@FOLDER@/assets/star.png","height":64,"hide_on_caret_overlap":true,
"horizontal":true,"id":"star","jpeg":false,"layer":"top","offset":[-6.0,2.0],"opacity":1.0,
"orientation":1,"pivot":"center","scale":2.0,"vertical":true,"width":64},{"above_caret":true,
"anchor":"top_left","below_caret":true,"draw_height":28.0,"draw_width":28.0,
"file":"@FOLDER@/assets/star.png","height":64,"hide_on_caret_overlap":true,"horizontal":true,"id":"ear",
"jpeg":false,"layer":"back","offset":[10.0,0.0],"opacity":0.9,"orientation":1,"pivot":"center",
"scale":2.0,"vertical":true,"width":64}],"folder":"@FOLDER@/","font":"","glass":false,
"highlight_image":{"file":"@FOLDER@/assets/hl.png","height":24,"jpeg":false,"orientation":1,"scale":2.0,
"slice":[11,11,11,11],"width":24},"id":"rich",
"image_signature":"rich|assets/box.png:318:1796902584678856067|assets/hl.png:226:1796902584679241484|assets/icon.png:281:1796902584679791151|assets/star.png:549:1796902584681659277",
"images_disabled":false,"layout":"vertical","preedit_icon":{"draw_height":18.0,"draw_width":18.0,
"file":"@FOLDER@/assets/icon.png","gap":6.0,"height":32,"jpeg":false,"orientation":1,"scale":2.0,
"width":32},"shadow":{"blur":14.0,"color":"#00000050","offset":[0.0,5.0]}},
"style":{"font_face":"Microsoft YaHei UI","font_point":14,"layout":"vertical"},"theme":"moon_light",
"theme_follow_system":false}
"""#

/// The pictures of the "rich" skin, written once: a rounded box with a border, a pill, a dot for the
/// preedit line and a disc for the two decorations.
@MainActor
enum SkinFixtures {
    static let folder: String = MainActor.assumeIsolated {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("zhiyi-skin-snapshot-\(ProcessInfo.processInfo.processIdentifier)")
        let assets = url.appendingPathComponent("assets")
        try! FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        func write(_ name: String, _ width: Int, _ height: Int, _ draw: (CGContext) -> Void) {
            let context = SkinBitmaps.context(width: width, height: height)!
            draw(context)
            writePNG(context.makeImage()!, to: assets.appendingPathComponent(name).path)
        }
        func fill(_ context: CGContext, _ rect: CGRect, _ radius: CGFloat, _ r: Int, _ g: Int, _ b: Int, _ a: Int) {
            context.setFillColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255,
                                 alpha: CGFloat(a) / 255)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            context.fillPath()
        }
        write("box.png", 48, 48) { context in
            fill(context, CGRect(x: 0, y: 0, width: 48, height: 48), 14, 40, 90, 70, 255)
            context.setBlendMode(.copy)
            fill(context, CGRect(x: 3, y: 3, width: 42, height: 42), 11, 232, 246, 238, 235)
        }
        write("hl.png", 24, 24) { fill($0, CGRect(x: 0, y: 0, width: 24, height: 24), 11, 30, 120, 90, 255) }
        write("icon.png", 32, 32) { fill($0, CGRect(x: 0, y: 0, width: 32, height: 32), 16, 220, 90, 60, 255) }
        write("star.png", 64, 64) { fill($0, CGRect(x: 0, y: 0, width: 64, height: 64), 32, 250, 190, 40, 255) }
        return url.path
    }

    nonisolated static func writePNG(_ image: CGImage, to path: String) {
        let destination = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        precondition(CGImageDestinationFinalize(destination))
    }
}

/// One skinned window.
struct SkinScene {
    enum Skin: String { case basic, figure, rich }
    var skin: Skin
    var orientation = CandidateOrientation.vertical
    var preedit = true
    var comments = false
    var recommended = false
    var auxError = false
    var glass = false
    var options = DisplayOptions()
    var scale = 2
    var aboveCaret = false
    var mixed: SceneMixed?

    var name: String {
        var text = "skin-\(skin.rawValue)-\(orientation == .vertical ? "vertical" : "horizontal")"
        if !preedit { text += "-plain" }
        if comments { text += "-comment" }
        if recommended { text += "-recommended" }
        if auxError { text += "-auxerror" }
        if glass { text += "-glass" }
        if options.reduceTransparency { text += "-opaque" }
        if options.increaseContrast { text += "-contrast" }
        if aboveCaret { text += "-above" }
        if let mixed { text += "-mixed-" + mixed.rawValue }
        if scale != 2 { text += "-\(scale)x" }
        return text
    }
}

@MainActor
struct RenderedSkin {
    /// Points around the box on the canvas, for the shadow and the decorations.
    static let margin = 64

    let scene: SkinScene
    let style: CandidateStyle
    let pass: SkinPass
    let theme: Theme
    let layout: CandidateWindowLayout
    let pictures: SkinPictures?
    /// The box alone (with `SnapshotRenderer.margin` around it), and the whole of the three windows.
    let box: SnapshotImage
    let canvas: SnapshotImage
    let surroundings: SkinSurroundings?
    let back: SkinLayerImage?
    let front: SkinLayerImage?

    static func config(_ scene: SkinScene) -> JSONValue {
        let text: String
        var folder = SkinFixtures.folder
        switch scene.skin {
        case .basic: text = basicConfig
        case .figure:
            text = figureConfig
            folder = TestKit.repositoryRoot + "/data/skins/templates/figure"
        case .rich: text = richConfig
        }
        var json = text.replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "@FOLDER@", with: folder)
        if scene.glass { json = json.replacingOccurrences(of: "\"skin_applied\":true", with: "\"skin_applied\":true,\"skin_glass\":true") }
        return JSONValue.parse(json)!
    }

    init(_ scene: SkinScene, crashGuard: SkinCrashGuard = SkinCrashGuard(), redraws: Int = 0) {
        self.scene = scene
        let root = Self.config(scene)
        var style = CandidateStyle(config: root)
        style.orientation = scene.orientation
        let catalog = ThemeCatalog(schemes: root["resolved_color_schemes"]!)!
        self.style = style
        pictures = style.skin.map { SkinPictures($0, crashGuard: crashGuard) }
        pass = SkinPass(look: Theme(style: style, catalog: catalog), style: style, options: scene.options,
                        pictures: pictures)
        theme = pass.theme.forRendering(highContrast: scene.options.increaseContrast
                                            ? SceneFactory.highContrastPalette : nil)

        var items = [("你好", "nh"), ("你们", "nm"), ("拟好", "ni hao"), ("泥好", "nhao")]
            .map { CandidateItem(text: $0.0, comment: scene.comments ? $0.1 : "") }
        if scene.recommended { items[0].recommended = true }
        var input = CandidateWindowInput(page: CandidatePageInput(items: items, highlighted: 1), screenWidth: 1280,
                                         auxError: scene.auxError, preeditIcon: pass.preeditIcon)
        if let mixed = scene.mixed {
            input.mixed = SceneFactory.mixedView(mixed)
            input.mixedTexts = SceneFactory.mixedTexts
            input.page = CandidatePageInput(items: SceneFactory.mixedWords(mixed), highlighted: 0)
        } else if scene.preedit {
            input.preedit = scene.auxError
                ? PreeditInput(text: "nihao;zz", cursor: 8, focusedStart: 0, focusedEnd: 5, auxSuffixBytes: 3)
                : PreeditInput(text: "nihao", cursor: 5, focusedStart: 0, focusedEnd: 5)
        }
        layout = calculateCandidateWindowLayout(input, style: style, theme: theme, measurer: AppKitTextMeasurer())

        let backdrop: SceneBackdrop? = pass.surface == .glass ? .blue : nil
        box = SnapshotRenderer.render(layout: layout, theme: theme, style: style, scale: scene.scale,
                                      backdrop: backdrop, redraws: redraws, skin: pass.skin, pictures: pictures)

        let scale = CGFloat(scene.scale)
        var behind: SkinLayerImage?, ahead: SkinLayerImage?, around: SkinSurroundings?
        if let skin = pass.skin, skin.hasOverlays, let pictures {
            // The window below the caret (or above it), on a screen with room all around.
            let frame = CGRect(origin: CGPoint(x: 400, y: 400), size: layout.size)
            let caret = CGRect(x: 400, y: scene.aboveCaret ? frame.minY - 24 : frame.maxY + 4, width: 1, height: 20)
            let found = skinSurroundings(skin, frame: frame, scale: scale, aboveCaret: scene.aboveCaret,
                                         caret: caret, monitor: CGRect(x: 0, y: 0, width: 2000, height: 1500))
            let corner = layout.config.roundCornerEx * scale
            pictures.firstDraw(.overlay, scale: scale) {
                @MainActor func layer(_ which: SkinLayer) -> SkinLayerImage? {
                    pictures.layer(which, of: skin, placements: found.placements, box: found.box, scale: scale,
                                   monitor: found.monitor, cornerRadius: corner)
                }
                behind = layer(.back)
                ahead = layer(.top)
            }
            around = found
        }
        back = behind
        front = ahead
        surroundings = around

        let width = Int(layout.size.width.rounded(.up)) + Self.margin * 2
        let height = Int(layout.size.height.rounded(.up)) + Self.margin * 2
        let context = SnapshotRenderer.makeContext(width: width, height: height, scale: scene.scale)
        // In device pixels, from the top left.
        context.concatenate(context.ctm.inverted())
        let pixelHeight = height * scene.scale
        let origin = CGFloat(Self.margin * scene.scale)
        func place(_ layer: SkinLayerImage?) {
            guard let layer else { return }
            SkinBitmaps.draw(layer.image, in: context, at: layer.bounds.offsetBy(dx: origin, dy: origin),
                             height: pixelHeight)
        }
        place(behind)
        let inset = CGFloat((Self.margin - SnapshotRenderer.margin) * scene.scale)
        SkinBitmaps.draw(SkinBitmaps.image(pixels: box.pixels, width: box.width, height: box.height)!, in: context,
                         at: CGRect(x: inset, y: inset, width: CGFloat(box.width), height: CGFloat(box.height)),
                         height: pixelHeight)
        place(ahead)
        canvas = SnapshotRenderer.image(of: context, width: width, height: height, scale: scene.scale)
    }

    /// A pixel at a point of the box (points from its top left, outside it too).
    func pixel(_ x: CGFloat, _ y: CGFloat) -> PixelColor {
        let p = canvas.pixel(Int((x + CGFloat(Self.margin)) * CGFloat(canvas.scale)),
                             Int((y + CGFloat(Self.margin)) * CGFloat(canvas.scale)))
        return PixelColor(r: p.r, g: p.g, b: p.b, a: p.a)
    }

    /// The box's pixels, for the checks of the unskinned scenes.
    var window: WindowPixels { WindowPixels(image: box, windowSize: layout.size) }
}

@MainActor
enum SkinScenes {
    static func all() -> [SkinScene] {
        var scenes: [SkinScene] = []
        for skin in [SkinScene.Skin.basic, .figure, .rich] {
            for orientation in [CandidateOrientation.vertical, .horizontal] {
                scenes.append(SkinScene(skin: skin, orientation: orientation))
            }
        }
        scenes.append(SkinScene(skin: .rich, preedit: false, comments: true, recommended: true))
        scenes.append(SkinScene(skin: .rich, auxError: true))
        scenes.append(SkinScene(skin: .rich, glass: true))
        scenes.append(SkinScene(skin: .rich, glass: true, options: DisplayOptions(reduceTransparency: true)))
        scenes.append(SkinScene(skin: .rich, options: DisplayOptions(increaseContrast: true)))
        scenes.append(SkinScene(skin: .figure, comments: true, recommended: true, scale: 1))
        scenes.append(SkinScene(skin: .figure, aboveCaret: true))
        scenes.append(SkinScene(skin: .rich, aboveCaret: true))
        scenes.append(SkinScene(skin: .rich, orientation: .horizontal, aboveCaret: true))
        for skin in [SkinScene.Skin.basic, .figure, .rich] {
            scenes.append(SkinScene(skin: skin, mixed: .converted))
            scenes.append(SkinScene(skin: skin, orientation: .horizontal, mixed: .words))
        }
        scenes.append(SkinScene(skin: .rich, glass: true, mixed: .correcting))
        scenes.append(SkinScene(skin: .rich, options: DisplayOptions(increaseContrast: true), mixed: .converted))
        return scenes
    }
}

private func color(_ r: Int, _ g: Int, _ b: Int) -> RGBColor { RGBColor(red: UInt8(r), green: UInt8(g), blue: UInt8(b)) }

@MainActor
func registerSkinSnapshotTests() {
    typealias T = TestKit

    T.test("skin: every scene draws its rows, keeps the box's pixels clickable and draws nothing twice") {
        for scene in SkinScenes.all() {
            let r = RenderedSkin(scene)
            T.expectEqual(r.layout.rows.count, scene.mixed.map { SceneFactory.mixedWords($0).count } ?? 4, scene.name)
            let background = r.window.color(atX: r.layout.size.width - 8, y: r.layout.size.height - 8)
            for row in r.layout.rows {
                let under = color(background.r, background.g, background.b)
                T.expect(r.window.ink(in: row.textRect, background: under, threshold: 40) != nil,
                         "\(scene.name): row \(row.index) has no ink")
            }
            // Away from the corners the box has no clear pixel (the window server would pass the
            // clicks on it to the application below).
            var clear = 0
            let radius = r.layout.config.roundCornerEx
            let inner = CGRect(origin: .zero, size: r.layout.size).insetBy(dx: radius, dy: 1)
            let range = r.window.pixelRange(inner)
            for y in range.y { for x in range.x where r.box.pixel(x, y).a == 0 { clear += 1 } }
            T.expectEqual(clear, 0, "\(scene.name): clear pixels in the box")
            // (Without the skin the opaque window is drawn as before, on a surface AppKit clears.)
            if r.theme.skinned {
                let again = RenderedSkin(scene, redraws: 2)
                T.expect(r.box.sha256 == again.box.sha256, "\(scene.name): drawing three times differs from once")
            }
        }
    }

    T.test("skin: the pictures are the box, the selection and the mark before the typed text") {
        let r = RenderedSkin(SkinScene(skin: .rich))
        let size = r.layout.size
        // The border of the box picture (3 of its 48 pixels at 2 per point), not a drawn border.
        T.expect(WindowPixels.near(r.window.color(atX: size.width / 2, y: 0.5), color(40, 90, 70), tolerance: 3),
                 "top edge \(r.window.color(atX: size.width / 2, y: 0.5))")
        T.expect(WindowPixels.near(r.window.color(atX: 0.5, y: size.height / 2), color(40, 90, 70), tolerance: 3))
        let inside = r.window.color(atX: size.width - 6, y: size.height - 6)
        T.expect(inside.a > 225 && inside.a < 245, "the translucent middle keeps its alpha: \(inside)")
        // The corners are cut with the skin's radius.
        T.expect(r.window.color(atX: 1, y: 1).a < 40, "corner \(r.window.color(atX: 1, y: 1))")
        let row = r.layout.rows[1].highlightRect
        T.expect(WindowPixels.near(r.window.color(atX: row.left + 2.5, y: row.midY), color(30, 120, 90), tolerance: 3),
                 "highlight \(r.window.color(atX: row.left + 2.5, y: row.midY))")
        guard let preedit = r.layout.preedit else { return T.expect(false, "no preedit") }
        T.expectEqual(preedit.iconRect.size, CGSize(width: 18, height: 18))
        T.expect(WindowPixels.near(r.window.color(atX: preedit.iconRect.midX, y: preedit.iconRect.midY),
                                   color(220, 90, 60), tolerance: 3), "icon")
        T.expect(preedit.runs.allSatisfy { $0.rect.left >= preedit.iconRect.right + 6 }, "the text follows the icon")
    }

    T.test("skin: the shadow lies outside the box only, the decorations behind and in front of it") {
        // Over the caret, the two discs that stick out of the box's top have nothing in their way.
        let r = RenderedSkin(SkinScene(skin: .rich, aboveCaret: true))
        let size = r.layout.size
        // Below the caret they would lie on its line, and hide.
        let under = RenderedSkin(SkinScene(skin: .rich))
        T.expectEqual(under.surroundings?.placements.map(\.reason), [.caretLine, .caretLine])
        T.expect(under.back != nil && under.front == nil, "only the shadow")
        T.expect(r.back != nil && r.front != nil)
        // Under the box there is no shadow; below it there is, and it fades.
        let near = r.pixel(size.width / 2, size.height + 3), far = r.pixel(size.width / 2, size.height + 16)
        T.expect(near.a > 20 && near.r < 20 && near.a > far.a, "shadow \(near) \(far)")
        T.expectEqual(r.pixel(size.width / 2, -30).a, 0)
        // "star": its centre 6 left of and 2 below the box's top right corner, over the box.
        T.expect(WindowPixels.near(r.pixel(size.width - 6, 2), color(250, 190, 40), tolerance: 3),
                 "front \(r.pixel(size.width - 6, 2))")
        // "ear": behind the box, so only what sticks out of it shows.
        let ear = r.pixel(10, -8)
        T.expect(ear.a > 220 && ear.r > 200 && ear.g > 150, "back \(ear)")
        T.expect(!WindowPixels.near(r.pixel(10, 6), color(250, 190, 40), tolerance: 20), "the box covers the back layer")
        // The template's figure stands right of the box, on its bottom edge.
        let figure = RenderedSkin(SkinScene(skin: .figure))
        T.expectEqual(figure.surroundings?.placements.map(\.reason), [.shown])
        T.expect(figure.front != nil && figure.front!.bounds.minX >= figure.layout.size.width * 2)
        let template = RenderedSkin(SkinScene(skin: .basic))
        T.expect(template.back != nil && template.front == nil, "colours and shadow only")
    }

    T.test("skin: Increase contrast takes the skin away; a skin on glass is tinted; Reduce transparency is opaque") {
        let contrast = RenderedSkin(SkinScene(skin: .rich, options: DisplayOptions(increaseContrast: true)))
        T.expect(contrast.pass.skin == nil && contrast.back == nil && contrast.front == nil)
        T.expect(contrast.pass.preeditIcon == nil && !contrast.theme.skinned && contrast.theme.highContrast)
        T.expect(WindowPixels.near(contrast.window.color(atX: 6, y: contrast.layout.size.height - 8),
                                   color(0, 0, 0), tolerance: 2))
        let plain = RenderedSkin(SkinScene(skin: .rich))
        T.expectEqual(plain.pass.surface, .opaque)
        let glass = RenderedSkin(SkinScene(skin: .rich, glass: true))
        T.expectEqual(glass.pass.surface, .glass)
        T.expect(glass.theme.forGlass().background == glass.theme.background && glass.pass.skin != nil,
                 "the skin's translucent background is the tint of the glass")
        let opaque = RenderedSkin(SkinScene(skin: .rich, glass: true, options: DisplayOptions(reduceTransparency: true)))
        T.expectEqual(opaque.pass.surface, .opaque)
        T.expect(!opaque.theme.glass && opaque.pass.skin != nil)
    }

    T.test("skin: pictures are decoded and first drawn between the crash guard's begin and end") {
        final class Calls { var list: [String] = [] }
        let calls = Calls()
        let guardians = SkinCrashGuard(begin: { calls.list.append("begin \($0.prefix(5))") },
                                       end: { calls.list.append("end \($0.prefix(5))") })
        let first = RenderedSkin(SkinScene(skin: .rich), crashGuard: guardians)
        // Decoding, the box, the layers.
        T.expectEqual(calls.list, Array(repeating: ["begin rich|", "end rich|"], count: 3).flatMap { $0 })
        calls.list = []
        _ = SnapshotRenderer.render(layout: first.layout, theme: first.theme, style: first.style,
                                    skin: first.pass.skin, pictures: first.pictures)
        T.expectEqual(calls.list, [], "a picture drawn once is not guarded again")
        // No picture, no guard.
        _ = RenderedSkin(SkinScene(skin: .basic), crashGuard: guardians)
        T.expectEqual(calls.list, [])
    }

    T.test("skin: a nine-sliced picture of one colour has no seam at any size and scale") {
        guard let skin = RenderedSkin(SkinScene(skin: .rich)).pass.skin, var spec = skin.background else {
            return T.expect(false, "no picture")
        }
        let path = SkinFixtures.folder + "/assets/solid.png"
        let context = SkinBitmaps.context(width: 30, height: 30)!
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 30))
        SkinFixtures.writePNG(context.makeImage()!, to: path)
        var solid = skin
        spec.image = SkinImageRef(file: path, scale: 2, width: 30, height: 30, orientation: 1, jpeg: false)
        spec.slice = SkinSlice(top: 10, right: 7, bottom: 9, left: 11)
        spec.opacity = 1
        solid.background = spec
        let pictures = SkinPictures(solid)
        for scale in [1.0, 1.25, 2.0, 3.0] {
            for (width, height) in [(301, 97), (64, 200), (17, 13), (1000, 41)] {
                guard let image = pictures.boxPicture(spec, width: width, height: height, scale: scale,
                                                      fill: color(255, 0, 0), radius: 0),
                      let pixels = SkinBitmaps.pixels(of: image) else {
                    T.expect(false, "no picture \(width) x \(height)")
                    continue
                }
                var wrong = 0
                for i in stride(from: 0, to: pixels.count, by: 4)
                where pixels[i] > 1 || pixels[i + 2] < 254 || pixels[i + 3] < 254 { wrong += 1 }
                T.expectEqual(wrong, 0, "\(width) x \(height) at \(scale): pixels at the seams")
            }
        }
    }

    T.test("skin: a picture is decoded only if it is what the skin said, and turned upright") {
        let path = SkinFixtures.folder + "/assets/hl.png"
        let good = SkinImageRef(file: path, scale: 2, width: 24, height: 24, orientation: 1, jpeg: false)
        T.expect(SkinImageDecoder.decode(good) != nil)
        @MainActor func refused(_ change: (inout SkinImageRef) -> Void, _ what: String) {
            var ref = good
            change(&ref)
            T.expect(SkinImageDecoder.decode(ref) == nil, what)
        }
        refused({ $0.width = 23 }, "another size")
        refused({ $0.jpeg = true }, "another type")
        refused({ $0.file = SkinFixtures.folder + "/assets" }, "a folder")
        refused({ $0.file = SkinFixtures.folder + "/assets/missing.png" }, "no file")
        let link = SkinFixtures.folder + "/assets/link.png"
        try? FileManager.default.removeItem(atPath: link)
        try? FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
        refused({ $0.file = link }, "a link")
        let text = SkinFixtures.folder + "/assets/text.png"
        try? Data("not a picture at all".utf8).write(to: URL(fileURLWithPath: text))
        refused({ $0.file = text }, "text")
        let large = SkinFixtures.folder + "/assets/large.png"
        var bytes = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        bytes.append(Data(count: SkinImageRef.maximumFileBytes))
        try? bytes.write(to: URL(fileURLWithPath: large))
        refused({ $0.file = large }, "a file over the size limit")
        // A 3 x 2 picture whose pixel (x, y) is the number 10y + x, for each EXIF orientation.
        let stored: [UInt8] = [0, 1, 2, 10, 11, 12].flatMap { [UInt8($0), 0, 0, 255] }
        let expected: [[Int]] = [[2, 1, 0, 12, 11, 10], [12, 11, 10, 2, 1, 0], [10, 11, 12, 0, 1, 2],
                                 [0, 10, 1, 11, 2, 12], [10, 0, 11, 1, 12, 2], [12, 2, 11, 1, 10, 0],
                                 [2, 12, 1, 11, 0, 10]]
        for (index, wanted) in expected.enumerated() {
            let turned = SkinImageDecoder.oriented(stored, width: 3, height: 2, orientation: index + 2) ?? []
            T.expectEqual(stride(from: 0, to: turned.count, by: 4).map { Int(turned[$0]) }, wanted,
                          "orientation \(index + 2)")
        }
        // Fewer pixels than the size says are refused, not read past.
        T.expect(SkinImageDecoder.oriented(stored, width: 3, height: 3, orientation: 6) == nil, "too few pixels")
    }
}

/// What `--skin-window-check` runs, in a process of its own (it makes the NSApplication): the child
/// windows around a skinned box, with a parent far off every screen that is never ordered in, and the
/// panel's own relayout without showing it. Nothing appears on the screen. An empty list: all right.
@MainActor
func skinWindowProblems() -> [String] {
    var problems: [String] = []
    func expect(_ condition: Bool, _ what: String) { if !condition { problems.append(what) } }

    let rendered = RenderedSkin(SkinScene(skin: .rich))
    guard let skin = rendered.pass.skin, let pictures = rendered.pictures else { return ["no skin"] }
    let parent = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 120, height: 200),
                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    parent.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 3)
    let monitor = CGRect(x: -40000, y: -40000, width: 20000, height: 20000)
    let overlays = SkinOverlays()
    func show(aboveCaret: Bool) {
        let frame = parent.frame
        let caret = CGRect(x: frame.minX, y: aboveCaret ? frame.minY - 24 : frame.maxY + 4, width: 1, height: 20)
        overlays.show(around: parent, skin: skin, pictures: pictures, scale: 2, monitor: monitor,
                      aboveCaret: aboveCaret, caret: caret, cornerRadius: 7)
    }
    show(aboveCaret: true)
    guard let back = overlays.back, let front = overlays.front else { return ["no child windows"] }
    for (name, panel) in [("back", back), ("front", front)] {
        expect(panel.parent === parent, "\(name): a child of the box's window")
        expect(panel.ignoresMouseEvents, "\(name): takes no mouse event")
        expect(!panel.canBecomeKey && !panel.canBecomeMain && panel.styleMask.contains(.nonactivatingPanel),
               "\(name): never the focus")
        expect(!panel.hasShadow && !panel.isOpaque, "\(name): clear, without the system's shadow")
        expect(panel.level == parent.level, "\(name): level \(panel.level.rawValue)")
        expect(panel.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]),
               "\(name): over full screen applications as the box is")
        expect(panel.contentView?.layer?.contents != nil, "\(name): no picture")
    }
    // The shadow reaches around the box; the discs stick out of its top.
    expect(back.frame.minX < parent.frame.minX && back.frame.minY < parent.frame.minY
               && back.frame.maxX > parent.frame.maxX && back.frame.maxY > parent.frame.maxY,
           "back \(back.frame) around \(parent.frame)")
    expect(front.frame.maxY > parent.frame.maxY, "front \(front.frame)")

    // A box that moved takes them with it, without composing again.
    let picture = front.contentView?.layer?.contents as AnyObject
    let before = front.frame.origin
    parent.setFrameOrigin(CGPoint(x: parent.frame.minX + 50, y: parent.frame.minY - 20))
    show(aboveCaret: true)
    expect(front.frame.origin == CGPoint(x: before.x + 50, y: before.y - 20), "front follows: \(front.frame.origin)")
    expect((front.contentView?.layer?.contents as AnyObject) === picture, "composed again for a move")

    // Below the caret both discs would lie on its line.
    show(aboveCaret: false)
    expect(front.parent == nil && !front.isVisible, "the front window is gone when it shows nothing")
    expect(back.parent === parent, "the shadow stays")
    show(aboveCaret: true)
    expect(front.parent === parent, "and back again")
    overlays.hide()
    expect(back.parent == nil && front.parent == nil && !back.isVisible && !front.isVisible, "hidden")
    expect(parent.childWindows?.isEmpty ?? true, "no child left")

    // The panel itself, never shown.
    let panel = CandidatePanel.shared
    var options = DisplayOptions()
    panel.displayOptions = { options }
    let root = RenderedSkin.config(SkinScene(skin: .rich))
    let style = CandidateStyle(config: root)
    let catalog = ThemeCatalog(schemes: root["resolved_color_schemes"]!)!
    panel.configure(style: style, catalog: catalog)
    panel.update(page: CandidatePageInput(items: [CandidateItem(text: "a")]), preedit: .plain("a"))
    expect(panel.drawnSkin?.id == "rich" && !panel.hasShadow && panel.surface == .opaque,
           "skinned: \(String(describing: panel.drawnSkin?.id)) shadow \(panel.hasShadow) \(panel.surface)")
    options.increaseContrast = true
    panel.update(page: CandidatePageInput(items: [CandidateItem(text: "a")]), preedit: .plain("a"))
    expect(panel.drawnSkin == nil && panel.hasShadow, "Increase contrast")
    options = DisplayOptions()
    panel.configure(style: CandidateStyle(), catalog: catalog)
    expect(panel.drawnSkin == nil && panel.hasShadow && panel.surface == .glass, "without a skin")
    expect(!panel.isVisible, "the panel was never shown")
    return problems
}

@MainActor
func registerSkinWindowTests() {
    TestKit.test("skin: the child windows take no click and no focus, follow the box and go with it") {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [TestKit.repositoryRoot, "--skin-window-check"]
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        do { try child.run() } catch { TestKit.expect(false, "cannot start the check: \(error)"); return }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        child.waitUntilExit()
        TestKit.expect(child.terminationStatus == 0, "the window check failed:\n" + output)
    }
}

@MainActor
func removeSkinFixtures() {
    try? FileManager.default.removeItem(atPath: SkinFixtures.folder)
}
