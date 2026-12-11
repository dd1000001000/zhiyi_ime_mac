// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The glass path of the candidate window: the view drawn over a stand-in for the material (see
// `SceneBackdrop`: the harness cannot render a material), the contrast of every text role over the
// stand-ins, the container that puts the material behind the view (no window is made), and the
// display options that take the glass away. The opaque scenes and their tests are in
// SnapshotTests.swift and are not changed by any of this.

import AppKit
import CoreGraphics
import Foundation

extension SceneFactory {
    /// Every orientation x theme x content over a plain, coloured backdrop (not an extreme, so that
    /// the scrim and the veil of the selection are all visible), light and dark theme only: the high
    /// contrast palette is an opaque path.
    static func glassMatrix() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            for theme in [SceneTheme.moonLight, .moonDark] {
                for content in SceneContent.allCases {
                    var scene = SnapshotScene(orientation: orientation, theme: theme, content: content)
                    scene.backdrop = .blue
                    scenes.append(scene)
                }
            }
        }
        return scenes
    }

    /// The text of glosses and comments over each backdrop.
    static func glassBackdropScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for theme in [SceneTheme.moonLight, .moonDark] {
            for backdrop in SceneBackdrop.allCases {
                var scene = SnapshotScene(orientation: .vertical, theme: theme, content: .gloss)
                scene.backdrop = backdrop
                scenes.append(scene)
            }
        }
        return scenes
    }

    /// Recommended words: one that is not selected (the wash) and the selected one (a stronger wash
    /// instead of the veil).
    static func glassRecommendedScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            for theme in [SceneTheme.moonLight, .moonDark] {
                var scene = SnapshotScene(orientation: orientation, theme: theme, content: .comment)
                scene.items = [CandidateItem(text: "你好", comment: "nh", recommended: true),
                               CandidateItem(text: "拟好", comment: "nihao", recommended: true),
                               CandidateItem(text: "泥好", comment: "nh")]
                scene.variant = "recommended"
                scene.backdrop = .blue
                scenes.append(scene)
            }
        }
        return scenes
    }

    static func glassScenes() -> [SnapshotScene] {
        var seen = Set<String>()
        return (glassMatrix() + glassBackdropScenes() + glassRecommendedScenes()).filter { seen.insert($0.name).inserted }
    }
}

private func contrast(_ a: RGBColor, _ b: RGBColor) -> Double { ColorMath.contrastRatio(a.bgr, b.bgr) }

@MainActor
private func glassTheme(_ scene: SceneTheme) -> Theme {
    var style = CandidateStyle()
    style.themeName = scene.rawValue
    return Theme(style: style, catalog: SceneCache.catalog)
}

/// The shipped colours under another scheme name: not the built-in look, so the glass keeps the soft
/// veil, the grey comment on it and the blue-to-purple washes.
@MainActor
private func customTheme(_ scene: SceneTheme) -> Theme? {
    let path = TestKit.repositoryRoot + "/data/themes.json"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let catalog = ThemeCatalog(json: Data(text.replacingOccurrences(of: "\"\(scene.rawValue)\"",
                                                                          with: "\"custom\"").utf8))
    else { return nil }
    var style = CandidateStyle()
    style.themeName = "custom"
    return Theme(style: style, catalog: catalog)
}

/// The grounds a text role can have: the scrim over each stand-in, with the veils on top.
@MainActor
private func glassGrounds(_ scene: SceneTheme, _ backdrop: SceneBackdrop)
    -> (windows: [RGBColor], selected: [RGBColor], hovered: [RGBColor]) {
    let base = glassTheme(scene)
    let glass = base.forGlass()
    let windows = backdrop.colors(base.appearance).map { glass.background.composited(over: $0) }
    return (windows, windows.map { glass.hilitedBack.composited(over: $0) },
            windows.map { glass.hoverBack.composited(over: $0) })
}

@MainActor
private func expectContrast(_ context: String, _ what: String, _ color: RGBColor, over grounds: [RGBColor],
                            atLeast minimum: Double, file: StaticString = #filePath, line: UInt = #line) {
    for ground in grounds {
        let ratio = contrast(color, ground)
        TestKit.expect(ratio >= minimum, "\(context): \(what) \(String(format: "%.2f", ratio)) < \(minimum) on \(ground)",
                       file: file, line: line)
    }
}

@MainActor
func registerGlassSnapshotTests() {
    typealias T = TestKit

    func report(_ scene: SnapshotScene, _ problems: [String], file: StaticString = #filePath, line: UInt = #line) {
        T.expect(problems.isEmpty, "\(scene.name): " + problems.joined(separator: "; "), file: file, line: line)
    }

    // MARK: The drawing

    T.test("glass: the matrix of scenes over a backdrop: window, rows, free zone, ink, no clipping") {
        for scene in SceneFactory.glassMatrix() {
            let r = SceneCache.scene(scene)
            T.expectEqual(r.image.width, (Int(r.layout.size.width.rounded(.up)) + SnapshotRenderer.margin * 2) * scene.scale)
            report(scene, SceneChecks.windowProblems(r))
            report(scene, SceneChecks.rowProblems(r))
            report(scene, SceneChecks.freeZoneProblems(r))
            let clamped = scene.content == .long && scene.orientation == .vertical
            report(scene, SceneChecks.referenceInkProblems(r.built, allowClampedRight: clamped))
            if !clamped { report(scene, SceneChecks.clipProblems(r)) }
        }
    }

    T.test("glass: recommended rows keep their text, the wash and the star") {
        for scene in SceneFactory.glassRecommendedScenes() {
            let r = SceneCache.scene(scene)
            report(scene, SceneChecks.windowProblems(r))
            report(scene, SceneChecks.freeZoneProblems(r))
            report(scene, SceneChecks.referenceInkProblems(r.built))
            for row in r.layout.rows where row.recommended {
                T.expect(row.markRect.width > 0, "\(scene.name): row \(row.index) has a mark")
                // The wash tints the row: it is not the plain background of the window.
                let wash = r.pixels.color(atX: row.highlightRect.left + 2, y: row.highlightRect.midY)
                T.expect(WindowPixels.distance(wash, r.theme.background) > 12,
                         "\(scene.name): row \(row.index) is not tinted: \(wash)")
                for element in SceneChecks.elementRects(row) {
                    T.expect(r.pixels.ink(in: element.rect, background: RGBColor(red: UInt8(wash.r), green: UInt8(wash.g), blue: UInt8(wash.b))) != nil,
                             "\(scene.name): row \(row.index) \(element.name) has no ink")
                }
                let star = r.pixels.ink(in: row.markRect, background: RGBColor(red: UInt8(wash.r), green: UInt8(wash.g), blue: UInt8(wash.b)),
                                        threshold: 40)
                T.expect(star != nil, "\(scene.name): row \(row.index) has no star")
            }
        }
    }

    T.test("glass: over a busy backdrop the scrim covers every stripe and the text is drawn") {
        for scene in SceneFactory.glassBackdropScenes() where scene.backdrop == .busy {
            let r = SceneCache.scene(scene)
            let look = glassTheme(scene.theme).appearance
            let scrim = glassTheme(scene.theme).forGlass().background
            // Free pixels on the left strip, down the window: each is the scrim over one stripe colour.
            var found = Set<String>()
            for step in 0..<12 {
                let x = 3.0 + CGFloat(step) * 1.2
                let p = r.pixels.color(atX: x, y: r.layout.size.height / 2 + 20)
                let candidates = SceneBackdrop.busy.colors(look).map { scrim.composited(over: $0) }
                if let index = candidates.firstIndex(where: { WindowPixels.near(p, $0, tolerance: 3) }) { found.insert("\(index)") }
            }
            T.expect(found.count >= 2, "\(scene.name): the stripes show through the scrim in \(found.count) colours")
            T.expect(r.pixels.firstOpaquePixelOutsideWindow() == nil, "\(scene.name): nothing outside the window")
            for row in r.layout.rows {
                T.expect(r.pixels.ink(in: row.textRect, background: scrim.composited(over: SceneBackdrop.busy.colors(look)[0]),
                                      threshold: 200) != nil, "\(scene.name): row \(row.index) text")
            }
        }
    }

    T.test("glass: the window corner radius is 12 on the glass path and 4 on the opaque one") {
        let glass = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: .moonLight, content: .plain, backdrop: .blue))
        let opaque = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: .moonLight, content: .plain))
        T.expectEqual(glass.cornerRadius, 12)
        T.expectEqual(opaque.cornerRadius, 4)
        // (2, 2) is outside an arc of radius 12 and inside one of radius 4.
        T.expect(glass.pixels.color(atX: 1.75, y: 1.75).a < 40, "glass: \(glass.pixels.color(atX: 1.75, y: 1.75))")
        T.expect(opaque.pixels.color(atX: 1.75, y: 1.75).a > 200, "opaque: \(opaque.pixels.color(atX: 1.75, y: 1.75))")
        // The arc of the glass window reaches the edge 12 points from the corner.
        T.expect(glass.pixels.color(atX: 12.5, y: 0.5).a > 200 && glass.pixels.color(atX: 5, y: 0.5).a < 120,
                 "the straight edge starts at the end of the arc")
    }

    /// The darkest pixel (r + g + b) of the selected row's text.
    func darkest(_ r: RenderedScene) -> Int {
        var value = 765
        let range = r.pixels.pixelRange(r.layout.rows[r.layout.highlighted].textRect)
        for y in range.y { for x in range.x {
            let p = r.image.pixel(x, y)
            value = min(value, p.r + p.g + p.b)
        } }
        return value
    }

    T.test("glass: the selected row of the built-in look is the solid accent pill, as without glass") {
        for scene in SceneFactory.glassMatrix() where scene.content == .comment {
            let r = SceneCache.scene(scene)
            let row = r.layout.rows[r.layout.highlighted]
            let pill = r.pixels.color(atX: row.highlightRect.left + 2, y: row.highlightRect.midY)
            T.expect(WindowPixels.near(pill, glassTheme(scene.theme).hilitedBack, tolerance: 2),
                     "\(scene.name): the selection is \(pill)")
        }
        let light = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: .moonLight, content: .comment, backdrop: .blue))
        T.expect(darkest(light) > 150, "white text on the pill: \(darkest(light))")
    }

    T.test("glass: on another scheme the selected row is a soft veil, the text of it keeps its colour") {
        let path = TestKit.repositoryRoot + "/data/themes.json"
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        for name in ["moon_light", "moon_dark"] {
            guard let catalog = ThemeCatalog(json: Data(text.replacingOccurrences(of: "\"\(name)\"", with: "\"custom\"").utf8)) else {
                T.expect(false, "no catalog")
                continue
            }
            var style = CandidateStyle()
            style.themeName = "custom"
            var scene = SnapshotScene(orientation: .vertical, theme: .moonLight, content: .comment, backdrop: .blue)
            scene.variant = "custom-" + name
            let r = RenderedScene(SceneFactory.build(scene, style: style, theme: Theme(style: style, catalog: catalog)))
            let row = r.layout.rows[r.layout.highlighted]
            let veil = WindowPixels.distance(r.pixels.color(atX: row.highlightRect.left + 2, y: row.highlightRect.midY), r.theme.background)
            T.expect(veil > 12 && veil < 150, "\(name): the selection differs from the window by \(veil)")
            report(scene, SceneChecks.referenceInkProblems(r.built))
            report(scene, SceneChecks.rowProblems(r))
            if name == "moon_light" { T.expect(darkest(r) < 150, "the text of the selected row is dark: \(darkest(r))") }
        }
    }

    T.test("glass: a part that is drawn again does not double the scrim") {
        for scene in [SnapshotScene(orientation: .vertical, theme: .moonLight, content: .preedit, backdrop: .blue),
                      SnapshotScene(orientation: .horizontal, theme: .moonDark, content: .comment, backdrop: .red)] {
            let built = SceneFactory.build(scene, catalog: SceneCache.catalog)
            let once = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style,
                                               scale: scene.scale, backdrop: scene.backdrop)
            let again = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style,
                                                scale: scene.scale, backdrop: scene.backdrop, redraws: 2)
            T.expect(once.sha256 == again.sha256, "\(scene.name): drawing three times differs from drawing once")
        }
    }

    T.test("glass: a view that went back to the opaque path draws exactly what a new one does") {
        let scene = SnapshotScene(orientation: .vertical, theme: .moonDark, content: .gloss)
        let built = SceneFactory.build(scene, catalog: SceneCache.catalog)
        let view = CandidatePanelView(frame: .zero)
        _ = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style, view: view,
                                    backdrop: .blue)
        T.expect(view.surface == .glass && view.theme.glass)
        let back = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style, view: view)
        T.expect(view.surface == .opaque && !view.theme.glass)
        T.expectEqual(back.sha256, SceneCache.scene(scene).image.sha256)
    }

    // MARK: Contrast

    T.test("glass: every text role has its contrast over every backdrop (text 4.5, grey gloss and arrows 3)") {
        for scene in [SceneTheme.moonLight, .moonDark] {
            let glass = glassTheme(scene).forGlass()
            for backdrop in SceneBackdrop.allCases {
                let g = glassGrounds(scene, backdrop)
                let context = "\(scene.rawValue) over \(backdrop.rawValue)"
                for (what, color) in [("text", glass.text), ("label", glass.labelText), ("preedit", glass.preeditText)] {
                    expectContrast(context, what, color, over: g.windows, atLeast: 4.5)
                }
                // The word and the label of the selected row are drawn in `hilitedText`.
                expectContrast(context, "text and label on the selection", glass.hilitedText, over: g.selected, atLeast: 4.5)
                // The label and the comment on the pill are the pill's text colour, slightly through.
                for ground in g.selected {
                    for (what, color) in [("label", glass.selectedLabelText), ("comment", glass.selectedAnnotationText)] {
                        guard let color else { T.expect(false, "\(context): no colour on the pill"); continue }
                        expectContrast(context, what + " on the selection", color.composited(over: ground),
                                       over: [ground], atLeast: 4.5)
                    }
                }
                expectContrast(context, "gloss", glass.commentText, over: g.windows, atLeast: 3)
                expectContrast(context, "gloss on the hovered row", glass.commentText, over: g.hovered, atLeast: 3)
                // An aux code that matches nothing greys the list; the error colour is on the preedit line.
                // Greyed candidates are in the grey tier (as the gloss and the disabled button).
                for (what, color, minimum) in [("greyed candidate", glass.greyedText, 3.0),
                                               ("aux error", Optional(glass.auxErrorText), 4.5)] {
                    guard let color else { T.expect(false, "\(context): no \(what) colour"); continue }
                    expectContrast(context, what, color, over: g.windows, atLeast: minimum)
                }
                expectContrast(context, "page buttons", glass.prevPage, over: g.windows, atLeast: 3)
                expectContrast(context, "page button under the pointer", glass.hilitedText, over: g.selected, atLeast: 4.5)
                // The disabled page button is drawn in the preedit colour.
                expectContrast(context, "disabled page button", glass.preeditText, over: g.windows, atLeast: 3)
            }
        }
    }

    T.test("glass: the recommendation wash and the selected recommendation keep the text readable") {
        for scene in [SceneTheme.moonLight, .moonDark] {
            let glass = glassTheme(scene).forGlass()
            guard let colors = glass.recommendation else {
                T.expect(false, "no recommendation colours")
                continue
            }
            for backdrop in SceneBackdrop.allCases {
                for ground in glassGrounds(scene, backdrop).windows {
                    let alpha = PanelGlass.byte(colors.washOpacity)
                    for end in [colors.from, colors.to] {
                        let wash = [end.withAlpha(alpha).composited(over: ground)]
                        let context = "\(scene.rawValue) over \(backdrop.rawValue), wash"
                        expectContrast(context, "text", glass.text, over: wash, atLeast: 4.5)
                        expectContrast(context, "comment", glass.commentText, over: wash, atLeast: 3)
                    }
                }
            }
            // The selected recommendation is the solid gradient: the pill's text on both its ends.
            for end in [colors.selectedFrom, colors.selectedTo] {
                expectContrast(scene.rawValue, "text on the gradient", glass.hilitedText, over: [end], atLeast: 3)
            }
        }
    }

    T.test("glass: on another scheme the veil of the selection and its washes keep the text readable") {
        let from = RGBColor(red: 66, green: 133, blue: 255), to = RGBColor(red: 156, green: 104, blue: 255)
        let selectedFrom = RGBColor(red: 52, green: 112, blue: 240), selectedTo = RGBColor(red: 128, green: 82, blue: 236)
        for scene in [SceneTheme.moonLight, .moonDark] {
            guard let base = customTheme(scene) else {
                T.expect(false, "no custom theme")
                continue
            }
            let glass = base.forGlass()
            T.expect(!base.builtIn && glass.softSelection, scene.rawValue)
            for backdrop in SceneBackdrop.allCases {
                for under in backdrop.colors(base.appearance) {
                    let ground = glass.background.composited(over: under)
                    let name = "\(scene.rawValue) over \(backdrop.rawValue)"
                    let selected = [glass.hilitedBack.composited(over: ground)]
                    expectContrast(name, "text and label on the veil", glass.hilitedText, over: selected, atLeast: 4.5)
                    expectContrast(name, "gloss on the veil", glass.selectedCommentText, over: selected, atLeast: 3)
                    T.expect(contrast(glass.selectedCommentText, selected[0]) > contrast(glass.commentText, selected[0]),
                             "\(name): the comment on the veil is the stronger grey")
                    expectContrast(name, "page button under the pointer", glass.hilitedText, over: selected, atLeast: 4.5)
                    for (isSelected, ends) in [(false, [from, to]), (true, [selectedFrom, selectedTo])] {
                        let alpha = PanelGlass.byte(PanelGlass.washAlpha(base.appearance, selected: isSelected))
                        for end in ends {
                            let wash = [end.withAlpha(alpha).composited(over: ground)]
                            let context = "\(name), wash \(isSelected ? "selected" : "plain")"
                            expectContrast(context, "text", glass.text, over: wash, atLeast: 4.5)
                            expectContrast(context, "gloss", isSelected ? glass.selectedCommentText : glass.commentText,
                                           over: wash, atLeast: 3)
                        }
                    }
                }
            }
        }
    }

    // MARK: The container

    T.test("glass backdrop: the opaque container is the content alone, as before") {
        let content = NSView(frame: .zero)
        let backdrop = PanelBackdrop(content: content)
        backdrop.setFrameSize(NSSize(width: 200, height: 100))
        T.expect(backdrop.material == .none && content.superview === backdrop)
        T.expectEqual(content.frame, CGRect(x: 0, y: 0, width: 200, height: 100))
        backdrop.apply(surface: .opaque)
        T.expect(backdrop.material == .none && content.superview === backdrop)
    }

    T.test("glass backdrop: the visual effect path (macOS 14 and 15) holds the content, follows the size, is made once") {
        let content = NSView(frame: .zero)
        let backdrop = PanelBackdrop(content: content)
        backdrop.hasLiquidGlass = { false }
        backdrop.apply(surface: .glass)
        T.expect(backdrop.material == .visualEffect)
        guard let effect = content.superview as? NSVisualEffectView else { T.expect(false, "no visual effect view"); return }
        T.expect(effect.superview === backdrop && !effect.isHidden)
        T.expectEqual(effect.material, .menu)
        T.expectEqual(effect.blendingMode, .behindWindow)
        T.expectEqual(effect.state, .active)
        T.expect(effect.maskImage != nil, "the corners are cut")
        T.expectEqual(effect.maskImage?.capInsets.top ?? 0, PanelGlass.cornerRadius)
        T.expect(effect.maskImage?.resizingMode == .stretch)
        for size in [NSSize(width: 332, height: 214), NSSize(width: 180, height: 60), NSSize(width: 960, height: 400)] {
            backdrop.setFrameSize(size)
            T.expectEqual(content.frame, CGRect(origin: .zero, size: size), "the content is as large as the container")
            T.expectEqual(effect.frame, CGRect(origin: .zero, size: size))
            T.expectEqual(backdrop.subviews.count, 1, "one host, none added by resizing")
        }
        // Back and forth: the same view, hidden while opaque; the content is a direct subview then.
        backdrop.apply(surface: .opaque)
        T.expect(backdrop.material == .none && content.superview === backdrop && effect.isHidden && effect.subviews.isEmpty)
        T.expectEqual(content.frame, CGRect(origin: .zero, size: backdrop.bounds.size))
        backdrop.apply(surface: .glass)
        T.expect(content.superview === effect && !effect.isHidden, "the same view again")
        T.expectEqual(backdrop.subviews.count, 1, "no second host")
    }

    // Making an NSGlassEffectView creates the NSApplication, which this process must never have (a test
    // above and below says so): the check runs in a child process of its own, which shows no window.
    T.test("glass backdrop: Liquid Glass (macOS 26 and later) holds the content in an NSGlassEffectView of the regular style") {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [TestKit.repositoryRoot, "--liquid-glass-check"]
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        do { try child.run() } catch { T.expect(false, "cannot start the check: \(error)"); return }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        child.waitUntilExit()
        T.expect(child.terminationStatus == 0, "the Liquid Glass check failed:\n" + output)
    }

    T.test("glass backdrop: an older system, or an SDK without the glass view, takes the visual effect path") {
        let content = NSView(frame: .zero)
        let backdrop = PanelBackdrop(content: content)
        backdrop.hasLiquidGlass = { false }
        backdrop.apply(surface: .glass)
        T.expect(backdrop.material == .visualEffect)
        T.expect(PanelBackdrop(content: NSView(frame: .zero)).hasLiquidGlass() == PanelBackdrop.systemHasLiquidGlass)
    }

    T.test("glass backdrop: the theme, not the system, picks the appearance") {
        T.expectEqual(PanelBackdrop.appearance(for: glassTheme(.moonLight))?.name, NSAppearance.Name.aqua)
        T.expectEqual(PanelBackdrop.appearance(for: glassTheme(.moonDark))?.name, NSAppearance.Name.darkAqua)
    }

    // MARK: The display options

    T.test("display options: Reduce transparency and Increase contrast both take the glass away") {
        T.expect(DisplayOptions().surface == .glass)
        T.expect(DisplayOptions(reduceTransparency: true).surface == .opaque)
        T.expect(DisplayOptions(increaseContrast: true).surface == .opaque)
        T.expect(DisplayOptions(reduceTransparency: true, increaseContrast: true).surface == .opaque)
    }

    T.test("display options: the notification of the system is heard, with the options of that moment, until stop") {
        let center = NotificationCenter()
        final class State { var options = DisplayOptions(); var heard: [DisplayOptions] = [] }
        let state = State()
        let observer = DisplayOptionsObserver(center: center, read: { state.options }) { state.heard.append($0) }
        func post() { center.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil) }
        post()
        state.options = DisplayOptions(reduceTransparency: true)
        post()
        state.options = DisplayOptions(reduceTransparency: true, increaseContrast: true)
        post()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        T.expectEqual(state.heard, [DisplayOptions(), DisplayOptions(reduceTransparency: true),
                                    DisplayOptions(reduceTransparency: true, increaseContrast: true)])
        observer.stop()
        post()
        T.expectEqual(state.heard.count, 3, "a stopped observer says nothing")
        // The real reader answers without a window or an application.
        _ = DisplayOptionsObserver.current()
    }
}

/// What `--liquid-glass-check` runs, in a process of its own: the NSGlassEffectView host of
/// `PanelBackdrop`. An empty list on a system or an SDK without the glass view (nothing to check).
@MainActor
func liquidGlassProblems() -> [String] {
    #if compiler(>=6.2)
    guard #available(macOS 26.0, *) else { return [] }
    var problems: [String] = []
    func expect(_ condition: Bool, _ what: String) { if !condition { problems.append(what) } }
    let content = NSView(frame: .zero)
    let backdrop = PanelBackdrop(content: content)
    backdrop.apply(surface: .glass)
    expect(backdrop.material == .liquidGlass, "the material is the glass")
    guard let glass = backdrop.subviews.compactMap({ $0 as? NSGlassEffectView }).first else {
        return problems + ["no NSGlassEffectView in the container"]
    }
    expect(glass.contentView === content, "the glass holds the content")
    expect(glass.style == .regular, "style regular")
    expect(glass.cornerRadius == PanelGlass.cornerRadius, "corner radius \(glass.cornerRadius)")
    for size in [NSSize(width: 332, height: 214), NSSize(width: 180, height: 60), NSSize(width: 960, height: 400)] {
        backdrop.setFrameSize(size)
        glass.layoutSubtreeIfNeeded()
        expect(glass.frame == CGRect(origin: .zero, size: size), "the glass fills the container: \(glass.frame)")
        expect(content.frame == CGRect(origin: .zero, size: size), "the content is as large as the container: \(content.frame) for \(size)")
    }
    backdrop.apply(surface: .opaque)
    expect(glass.contentView == nil && glass.isHidden && content.superview === backdrop, "opaque: the content is the container's own")
    expect(content.frame == CGRect(origin: .zero, size: backdrop.bounds.size), "opaque: the content fills the container")
    backdrop.apply(surface: .glass)
    expect(glass.contentView === content && !glass.isHidden, "glass again: the same view holds the content")
    expect(backdrop.subviews.compactMap { $0 as? NSGlassEffectView }.count == 1, "the glass view is made once")
    return problems
    #else
    return []
    #endif
}
