// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The snapshot tests of CandidatePanelView: the matrix of scenes (vertical / horizontal x
// moon_light / moon_dark / high contrast x plain / comment / gloss / emoji / long text / preedit
// line / page buttons), with pixel assertions on each, and golden hashes where they are stable.

import AppKit
import CoreGraphics
import Foundation

@MainActor
enum SceneCache {
    private static var catalogValue: ThemeCatalog?
    private static var rendered: [String: RenderedScene] = [:]

    static var catalog: ThemeCatalog {
        if let catalogValue { return catalogValue }
        let value = SceneFactory.catalog(repositoryRoot: TestKit.repositoryRoot)
        catalogValue = value
        return value
    }

    static func scene(_ scene: SnapshotScene) -> RenderedScene {
        if let hit = rendered[scene.name] { return hit }
        let value = RenderedScene(SceneFactory.build(scene, catalog: catalog))
        rendered[scene.name] = value
        return value
    }

    /// Scenes the golden file may hold: the matrix and the special ones, not the ones that depend on
    /// the system colours.
    static func goldenScenes() -> [SnapshotScene] {
        SceneFactory.matrix() + SceneFactory.specialScenes() + SceneFactory.glassScenes() + SceneFactory.auxScenes()
            + SceneFactory.preeditScenes() + SceneFactory.panelScenes()
            + SceneFactory.mixedScenes()
    }
}

extension SceneFactory {
    /// Scenes beyond the matrix: glyphs of fallback fonts that stick out of a line, the system
    /// font, other sizes and the 1x scale.
    static func specialScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        let fallback = ["မြန်မာ", "ខ្មែរ", "∑√≈①㊣", "😀✓", "👨‍👩‍👧‍👦", "🎉🇨🇳❤️"].map { CandidateItem(text: $0) }
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            var s = SnapshotScene(orientation: orientation, theme: .moonLight, content: .emoji)
            s.items = fallback
            s.variant = "fallback"
            scenes.append(s)
        }
        for size in [8, 24] {
            var s = SnapshotScene(orientation: .vertical, theme: .moonLight, content: .emoji)
            s.fontSize = size
            s.items = fallback
            s.variant = "fallback"
            scenes.append(s)
        }
        // The smallest and the largest size the settings offer.
        for size in [10, 25] {
            for (orientation, content) in [(CandidateOrientation.vertical, SceneContent.gloss), (.horizontal, .pages)] {
                var s = SnapshotScene(orientation: orientation, theme: .moonLight, content: content)
                s.fontSize = size
                scenes.append(s)
            }
        }
        for name in ["Segoe UI", "SimSun", "Consolas"] {
            var s = SnapshotScene(orientation: .vertical, theme: .moonLight, content: .emoji)
            s.fontName = name
            scenes.append(s)
        }
        var oneX = SnapshotScene(orientation: .vertical, theme: .moonDark, content: .comment)
        oneX.scale = 1
        scenes.append(oneX)
        var middle = SnapshotScene(orientation: .horizontal, theme: .moonLight, content: .pages)
        middle.pageCurrent = 2
        scenes.append(middle)
        var middleVertical = SnapshotScene(orientation: .vertical, theme: .moonDark, content: .pages)
        middleVertical.pageCurrent = 2
        scenes.append(middleVertical)
        return scenes
    }
}

@MainActor
func registerSnapshotTests() {
    typealias T = TestKit

    func report(_ scene: SnapshotScene, _ problems: [String], file: StaticString = #filePath, line: UInt = #line) {
        T.expect(problems.isEmpty, "\(scene.name): " + problems.joined(separator: "; "), file: file, line: line)
    }

    T.test("snapshot: the matrix of scenes renders, window colours and border") {
        for scene in SceneFactory.matrix() {
            let r = SceneCache.scene(scene)
            T.expect(r.layout.size.width > 20 && r.layout.size.height > 20, "\(scene.name): size \(r.layout.size)")
            T.expectEqual(r.image.width, (Int(r.layout.size.width.rounded(.up)) + SnapshotRenderer.margin * 2) * scene.scale)
            report(scene, SceneChecks.windowProblems(r))
        }
    }

    T.test("snapshot: rows have the highlight colour, the background elsewhere, ink in every element only") {
        for scene in SceneFactory.matrix() { report(scene, SceneChecks.rowProblems(SceneCache.scene(scene))) }
    }

    T.test("snapshot: no ink outside the rows, the page buttons and the preedit part") {
        for scene in SceneFactory.matrix() { report(scene, SceneChecks.freeZoneProblems(SceneCache.scene(scene))) }
    }

    T.test("snapshot: the glyphs of every element fit its rectangle (reference ink, emoji included)") {
        for scene in SceneFactory.matrix() {
            let clamped = scene.content == .long && scene.orientation == .vertical
            report(scene, SceneChecks.referenceInkProblems(SceneCache.scene(scene).built, allowClampedRight: clamped))
        }
    }

    T.test("snapshot: larger text rectangles draw the same pixels (nothing is clipped at right or bottom)") {
        for scene in SceneFactory.matrix() where !(scene.content == .long && scene.orientation == .vertical) {
            report(scene, SceneChecks.clipProblems(SceneCache.scene(scene)))
        }
    }

    T.test("snapshot: emoji, symbols and tall marks of fallback fonts are not clipped") {
        for scene in SceneFactory.specialScenes() where scene.content == .emoji {
            let r = SceneCache.scene(scene)
            report(scene, SceneChecks.referenceInkProblems(r.built))
            report(scene, SceneChecks.clipProblems(r))
            report(scene, SceneChecks.rowProblems(r))
            report(scene, SceneChecks.freeZoneProblems(r))
            report(scene, SceneChecks.windowProblems(r))
        }
    }

    T.test("snapshot: an aux code is coloured; one that matches nothing greys the list and takes the highlight") {
        for scene in SceneFactory.auxScenes() {
            let r = SceneCache.scene(scene)
            report(scene, SceneChecks.windowProblems(r))
            report(scene, SceneChecks.rowProblems(r))
            report(scene, SceneChecks.freeZoneProblems(r))
            report(scene, SceneChecks.referenceInkProblems(r.built))
            report(scene, SceneChecks.clipProblems(r))
            T.expectEqual(r.layout.highlighted == -1, scene.auxError, scene.name)
            T.expectEqual(r.layout.candidatesGreyed, scene.auxError, scene.name)
            if scene.content != .preedit { continue }
            guard let runs = r.layout.preedit?.runs else {
                T.expect(false, "\(scene.name): no preedit")
                continue
            }
            let suffix = runs.filter { $0.kind == (scene.auxError ? .auxError : .auxSuffix) }
            T.expect(!suffix.isEmpty, "\(scene.name): no aux run")
            // The mark of "Increase contrast", where colour may not tell.
            T.expectEqual(runs.contains { $0.text == "\u{00D7}" },
                          scene.auxError && scene.theme == .highContrast, scene.name)
            // The colour of the code is that of the theme: some pixel of its run has it.
            guard let run = suffix.first, scene.theme != .highContrast, scene.backdrop == nil else { continue }
            let color = scene.auxError ? r.theme.auxErrorText : r.theme.preeditCursor
            T.expect(r.pixels.count(in: run.rect, near: color, tolerance: 40) > 4,
                     "\(scene.name): the aux code is not drawn in \(color)")
        }
    }

    T.test("snapshot: every row is as tall as its tallest glyph needs, and equally tall") {
        let plain = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: .moonLight, content: .plain))
        var scene = SnapshotScene(orientation: .vertical, theme: .moonLight, content: .emoji)
        scene.items = ["မြန်မာ", "好"].map { CandidateItem(text: $0) }
        scene.variant = "myanmar"
        let tall = SceneCache.scene(scene)
        T.expect(tall.layout.rowHeight > plain.layout.rowHeight,
                 "rows with Myanmar text (\(tall.layout.rowHeight)) are taller than plain rows (\(plain.layout.rowHeight))")
        T.expectEqual(Set(tall.layout.rows.map { $0.textRect.height }).count, 1, "all rows are the same height")
        // Plain Chinese text keeps the height of one line of the font.
        let font = SceneChecks.candidateFont(plain.built.style)
        T.expectEqual(plain.layout.rowHeight, (font.ascender - font.descender).rounded(.up))
    }

    T.test("snapshot: the emoji glyphs are drawn in colour") {
        for theme in [SceneTheme.moonLight, .moonDark] {
            let r = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: theme, content: .emoji))
            for row in r.layout.rows where ["😀", "❤️", "🇨🇳"].contains(row.text) {
                var colourful = 0
                let range = r.pixels.pixelRange(row.textRect)
                for y in range.y { for x in range.x {
                    let p = r.image.pixel(x, y)
                    if p.a == 255 && max(p.r, p.g, p.b) - min(p.r, p.g, p.b) > 90 { colourful += 1 }
                } }
                T.expect(colourful > 20, "\(theme.rawValue) row \(row.index) \"\(row.text)\": \(colourful) coloured pixels")
            }
        }
    }

    // The recommendation star plays when the recommendation appears (ui/src/sparkle.h).
    T.test("snapshot: the recommendation star plays and then rests where it rested before, layout unchanged") {
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            var scene = SnapshotScene(orientation: orientation, theme: .moonLight, content: .plain)
            scene.items = [CandidateItem(text: "你好"), CandidateItem(text: "拟好", recommended: true),
                           CandidateItem(text: "泥好")]
            scene.variant = "recommended"
            let built = SceneFactory.build(scene, catalog: SceneCache.catalog)
            guard let mark = built.layout.rows.first(where: \.recommended)?.markRect, mark.width > 0 else {
                T.expect(false, "\(scene.name): no mark")
                continue
            }
            var now: TimeInterval = 100
            let view = CandidatePanelView(frame: .zero)
            view.sparkleNow = { now }
            view.reducesMotion = { false }
            view.apply(layout: built.layout, theme: built.theme, style: built.style)
            @MainActor func draw() -> SnapshotImage {
                SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style,
                                        scale: scene.scale, view: view)
            }
            let resting = SnapshotRenderer.render(layout: built.layout, theme: built.theme,
                                                  style: built.style, scale: scene.scale)
            view.updateSparkle(items: scene.items!)
            T.expect(view.isSparkling && view.sparkleTime == 0, "\(scene.name): it starts")
            // The pixels that differ from the star at rest are around the mark only.
            let around = mark.insetBy(dx: -mark.width * 0.5, dy: -mark.height * 0.25)
                .offsetBy(dx: CGFloat(SnapshotRenderer.margin), dy: CGFloat(SnapshotRenderer.margin))
            var frames = Set<String>()
            for time in [0.0, 0.1, 0.21, 0.66] {
                now = 100 + time
                view.tickSparkle()
                let image = draw()
                var differing = 0, outside = 0
                for y in 0..<image.height {
                    for x in 0..<image.width where image.pixel(x, y) != resting.pixel(x, y) {
                        differing += 1
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(scene.scale),
                                            y: (CGFloat(y) + 0.5) / CGFloat(scene.scale))
                        if !around.contains(point) { outside += 1 }
                    }
                }
                T.expect(differing > 10, "\(scene.name) at \(time) s: \(differing) pixels differ")
                T.expectEqual(outside, 0, "\(scene.name) at \(time) s: pixels away from the mark")
                frames.insert(image.sha256)
            }
            T.expectEqual(frames.count, 4, "\(scene.name): the frames are not the same picture")
            now = 100.9
            view.tickSparkle()
            T.expect(!view.isSparkling && view.sparkleTime == nil, "\(scene.name): it ends")
            T.expectEqual(draw().sha256, resting.sha256, "\(scene.name): the settled picture")
        }
    }

    T.test("snapshot: the star's timer runs by itself and ends; with reduced motion there is none") {
        let items = [CandidateItem(text: "拟好", recommended: true)]
        let view = CandidatePanelView(frame: .zero)
        view.reducesMotion = { false }
        view.updateSparkle(items: items)
        T.expect(view.isSparkling)
        let deadline = Date(timeIntervalSinceNow: 5)
        var frames = Set<TimeInterval>()
        while view.isSparkling, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
            if let time = view.sparkleTime { frames.insert(time) }
        }
        T.expect(!view.isSparkling && view.sparkleTime == nil, "ended")
        T.expect(frames.count > 3, "\(frames.count) frames")

        let still = CandidatePanelView(frame: .zero)
        still.reducesMotion = { true }
        still.updateSparkle(items: items)
        T.expect(!still.isSparkling && still.sparkleTime == nil, "reduced motion: at rest at once")
    }

    // Windows 1.8.3 (note 28 §2) draws no box around the focused part: the background shows
    // around and between its letters, and its ink is checked against the background.
    T.test("snapshot: the preedit line has no box, its cursor and divider") {
        for scene in SceneFactory.matrix() where scene.content == .preedit {
            let r = SceneCache.scene(scene)
            guard let preedit = r.layout.preedit else { T.expect(false, "\(scene.name): no preedit"); continue }
            guard let focused = preedit.runs.first(where: \.focused) else {
                T.expect(false, "\(scene.name): no focused run"); continue
            }
            let around = focused.rect.grown(2, 0)
            let total = r.pixels.pixelRange(around)
            let pixels = total.x.count * total.y.count
            let background = r.pixels.count(in: around, near: r.theme.background)
            T.expect(background * 2 > pixels, "\(scene.name): \(background) of \(pixels) pixels around the focused part are background")
            T.expect(preedit.cursorRect.width > 0, "\(scene.name): cursor rectangle")
            let idle = preedit.cursorInFocus && r.theme.highContrast == false
            let expected = idle ? r.theme.preeditCursorIdle : r.theme.preeditCursor
            let cursor = r.pixels.color(atX: preedit.cursorRect.midX, y: preedit.cursorRect.midY)
            T.expect(WindowPixels.near(cursor, expected, tolerance: 3), "\(scene.name): cursor \(cursor) vs \(expected)")
            let dividerY = preedit.rect.bottom + (r.layout.config.spacing / 3).rounded(.down) + 0.5
            let divider = r.pixels.color(atX: r.layout.size.width / 2, y: dividerY)
            T.expect(WindowPixels.near(divider, r.dividerColor, tolerance: 3),
                     "\(scene.name): divider \(divider) vs \(r.dividerColor)")
            T.expect(r.layout.rows.first.map { $0.highlightRect.top >= dividerY } ?? false, "\(scene.name): rows below the divider")
            // The preedit text is ink inside the preedit line, above the divider.
            for run in preedit.runs where !run.text.isEmpty {
                T.expect(r.pixels.ink(in: run.rect, background: r.theme.background) != nil,
                         "\(scene.name): no ink for run \"\(run.text)\"")
            }
        }
    }

    T.test("snapshot: page buttons are drawn inside their rectangles, dimmed when there is no page that way") {
        for scene in SceneFactory.matrix() where scene.content == .pages {
            let r = SceneCache.scene(scene)
            T.expect(r.layout.showsPageButtons, "\(scene.name): buttons shown")
            for (name, rect) in [("previous", r.layout.previousButtonRect), ("next", r.layout.nextButtonRect)] {
                // Below the last row in the vertical layout, beside the rows in the horizontal one.
                let last = r.layout.rows.last!.highlightRect
                let region = scene.orientation == .vertical
                    ? CGRect(left: rect.left - 3, top: last.bottom, right: rect.right + 3, bottom: rect.bottom + 3)
                    : rect.grown(3, 3)
                guard let ink = r.pixels.ink(in: region, background: r.theme.background, threshold: 30) else {
                    T.expect(false, "\(scene.name): no ink for the \(name) button"); continue
                }
                T.expect(rect.grown(0.5, 0.5).contains(ink.bounds),
                         "\(scene.name): \(name) glyph \(ink.bounds) inside \(rect)")
            }
        }
        // Colours: previous red, next green, disabled blue, on white.
        for current in [1, 2] {
            var scene = SnapshotScene(orientation: .horizontal, theme: .moonLight, content: .pages)
            scene.pageCurrent = current
            var style = CandidateStyle()
            style.orientation = .horizontal
            var theme = Theme(style: style, catalog: SceneCache.catalog)
            theme.background = RGBColor(red: 255, green: 255, blue: 255)
            theme.prevPage = RGBColor(red: 255, green: 0, blue: 0)
            theme.nextPage = RGBColor(red: 0, green: 160, blue: 0)
            theme.preeditText = RGBColor(red: 0, green: 0, blue: 255)
            let r = RenderedScene(SceneFactory.build(scene, style: style, theme: theme))
            func dominant(_ rect: CGRect) -> String {
                var drop = [0, 0, 0]
                let range = r.pixels.pixelRange(rect.grown(3, 3))
                for y in range.y { for x in range.x {
                    let p = r.image.pixel(x, y)
                    drop[0] += 255 - p.r; drop[1] += 255 - p.g; drop[2] += 255 - p.b
                } }
                // The channel that dropped least is the colour of the glyph on white.
                let least = drop.enumerated().min(by: { $0.element < $1.element })!.offset
                return ["red", "green", "blue"][least]
            }
            T.expectEqual(dominant(r.layout.previousButtonRect), current == 1 ? "blue" : "red", "previous at page \(current)")
            T.expectEqual(dominant(r.layout.nextButtonRect), "green", "next at page \(current)")
        }
    }

    T.test("snapshot: high contrast with the system colours differs between light and dark") {
        let light = HighContrastPalette.systemColors(appearance: NSAppearance(named: .aqua)!)
        let dark = HighContrastPalette.systemColors(appearance: NSAppearance(named: .darkAqua)!)
        guard let light, let dark else { T.expect(false, "palette"); return }
        func luma(_ c: RGBColor) -> Int { Int(c.red) + Int(c.green) + Int(c.blue) }
        T.expect(luma(light.window) > luma(dark.window) + 300, "window colour: light \(light.window), dark \(dark.window)")
        T.expect(luma(light.windowText) < luma(dark.windowText), "text colour")
        for (name, palette) in [("light", light), ("dark", dark)] {
            var scene = SnapshotScene(orientation: .vertical, theme: .highContrast, content: .comment)
            var style = CandidateStyle()
            style.orientation = .vertical
            let theme = Theme(style: style, catalog: SceneCache.catalog).forRendering(highContrast: palette)
            scene.theme = .highContrast
            let r = RenderedScene(SceneFactory.build(scene, style: style, theme: theme))
            T.expect(SceneChecks.windowProblems(r).isEmpty, "\(name): \(SceneChecks.windowProblems(r))")
            T.expect(SceneChecks.rowProblems(r).isEmpty, "\(name): \(SceneChecks.rowProblems(r))")
            T.expect(SceneChecks.freeZoneProblems(r).isEmpty, "\(name): \(SceneChecks.freeZoneProblems(r))")
            let ratio = ColorMath.contrastRatio(r.theme.background.bgr, r.theme.text.bgr)
            T.expect(ratio >= 7, "\(name): text contrast \(ratio)")
        }
    }

    T.test("snapshot: drawing is repeatable in one process") {
        for scene in SceneFactory.matrix().prefix(14) {
            let built = SceneFactory.build(scene, catalog: SceneCache.catalog)
            let a = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style, scale: scene.scale)
            let b = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style, scale: scene.scale)
            T.expect(a.sha256 == b.sha256, "\(scene.name) rendered twice differs")
            T.expect(a.sha256 == SceneCache.scene(scene).image.sha256, "\(scene.name) differs from the cached render")
        }
    }

    T.test("snapshot: nothing is shown on the screen (no application, no window of this process)") {
        for scene in SceneFactory.matrix().prefix(3) { _ = SceneCache.scene(scene) }
        T.expect(NSApp == nil, "an NSApplication was created")
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let ours = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
        T.expectEqual(ours.count, 0, "windows of this process")
    }

    T.test("snapshot: the PNG of a scene decodes to the same pixels") {
        let r = SceneCache.scene(SnapshotScene(orientation: .vertical, theme: .moonDark, content: .comment))
        guard let data = r.image.pngData(), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            T.expect(false, "PNG data"); return
        }
        T.expectEqual(decoded.width, r.image.width)
        T.expectEqual(decoded.height, r.image.height)
        T.expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "PNG signature")
    }

    T.test("snapshot: corrected keys and a scrolled preedit line keep the window's checks") {
        for scene in SceneFactory.preeditScenes() {
            let r = SceneCache.scene(scene)
            report(scene, SceneChecks.windowProblems(r))
            report(scene, SceneChecks.rowProblems(r))
            report(scene, SceneChecks.freeZoneProblems(r))
            report(scene, SceneChecks.clipProblems(r))
            guard let preedit = r.layout.preedit else { T.expect(false, "\(scene.name): no preedit"); continue }
            for run in preedit.runs where !run.text.isEmpty {
                T.expect(r.pixels.ink(in: run.rect, background: r.theme.background, threshold: 30) != nil,
                         "\(scene.name): no ink for run \"\(run.text)\"")
            }
            switch scene.preedit {
            case .corrected:
                // Windows 1.8.3 (#64): the corrected keys are faded (not in high contrast, where every
                // key is the preedit colour) and struck through; the keys beside them are not faded.
                let corrected = preedit.runs.filter { $0.kind == .corrected }
                T.expectEqual(corrected.map(\.text).joined(), "gn", scene.name)
                guard let mark = corrected.first, let plain = preedit.runs.first(where: { $0.kind == .active }) else {
                    T.expect(false, "\(scene.name): runs \(preedit.runs.map(\.text))"); continue
                }
                let full = r.pixels.count(in: plain.rect, near: r.theme.preeditText, tolerance: 30)
                let fadedFull = r.pixels.count(in: mark.rect, near: r.theme.preeditText, tolerance: 30)
                if scene.theme == .highContrast {
                    T.expect(fadedFull > 0, "\(scene.name): the corrected keys in the preedit colour")
                } else {
                    // A few pixels where a neighbour's antialiased edge reaches in are allowed.
                    T.expect(full > 40 && fadedFull * 8 < full,
                             "\(scene.name): \(full) full-colour pixels beside, \(fadedFull) on the corrected keys")
                }
                // The stroke: one unbroken line of ink across both letters; the letters alone have
                // a gap between them on every row.
                guard let ink = r.pixels.ink(in: mark.rect, background: r.theme.background, threshold: 30) else {
                    T.expect(false, "\(scene.name): no ink for the corrected keys"); continue
                }
                let range = r.pixels.pixelRange(ink.bounds)
                var longest = 0
                for y in range.y {
                    var n = 0
                    for x in range.x {
                        let p = r.image.pixel(x, y)
                        n = WindowPixels.distance(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), r.theme.background) > 30 ? n + 1 : 0
                        longest = max(longest, n)
                    }
                }
                T.expect(Double(longest) > Double(range.x.count) * 0.75,
                         "\(scene.name): the longest line of ink is \(longest) of \(range.x.count) pixels")
            case .scrolled:
                T.expect(preedit.scrolled, "\(scene.name): scrolled")
                T.expectEqual(preedit.runs.first?.text, "\u{2026}", scene.name)
                // The end of the text shows, inside the margin.
                let right = r.layout.size.width - r.layout.config.borderWidth * 2 - r.layout.config.marginX
                T.expect((preedit.runs.last?.rect.right ?? 0) <= right + 0.5, "\(scene.name): runs end at \(preedit.runs.last?.rect.right ?? 0)")
                T.expectEqual(preedit.runs.last?.text.hasSuffix("min"), true, scene.name)
            case .plain:
                break
            }
        }
    }

    T.test("snapshot: the expanded panel's scenes keep the window's checks; its button and bar are drawn") {
        for scene in SceneFactory.panelScenes() {
            let r = SceneCache.scene(scene)
            report(scene, SceneChecks.windowProblems(r))
            if scene.backdrop != .busy {
                report(scene, SceneChecks.rowProblems(r))
                report(scene, SceneChecks.freeZoneProblems(r))
            }
            report(scene, SceneChecks.referenceInkProblems(r.built))
            report(scene, SceneChecks.clipProblems(r))
            let open = scene.panel != .closed
            T.expectEqual(r.layout.expandedOpen, open, scene.name)
            let button = r.layout.expandButtonRect
            guard button.width > 0, let ink = r.pixels.ink(in: button, background: r.theme.background, threshold: 30) else {
                T.expect(false, "\(scene.name): no button or no chevron in \(button)"); continue
            }
            T.expect(button.contains(ink.bounds), "\(scene.name): chevron \(ink.bounds) inside \(button)")
            // A "v" while closed, a "^" while open: the row of ink nearer the point is the narrower.
            @MainActor func spread(_ y: CGFloat) -> Int {
                let row = r.pixels.row(y)
                var xs: [Int] = []
                for x in r.pixels.pixelRange(ink.bounds).x {
                    let p = r.image.pixel(x, row)
                    if WindowPixels.distance(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), r.theme.background) > 60 { xs.append(x) }
                }
                return (xs.max() ?? 0) - (xs.min() ?? 0)
            }
            let upper = spread(ink.bounds.minY + 1), lower = spread(ink.bounds.maxY - 1)
            T.expect(open ? upper < lower : upper > lower, "\(scene.name): chevron rows \(upper) / \(lower)")
            if scene.theme != .highContrast && scene.backdrop == nil {
                T.expect(r.pixels.count(in: ink.bounds, near: r.theme.nextPage, tolerance: 40) > 4,
                         "\(scene.name): the chevron in the page arrow colour")
            }
            let track = r.layout.scrollbarTrackRect
            // Every open scene has more rows than show: a bar, its thumb at the top unless scrolled.
            T.expectEqual(track.height > 0, open, scene.name)
            if track.height > 0 {
                let thumb = r.layout.scrollbarThumbRect
                T.expect(track.contains(thumb), "\(scene.name): thumb \(thumb) in \(track)")
                T.expectEqual(thumb.top > track.top, scene.panel == .scrolled, "\(scene.name): thumb \(thumb) in \(track)")
                T.expect(r.pixels.ink(in: thumb.insetBy(dx: 0, dy: 2), background: r.theme.background, threshold: 20) != nil,
                         "\(scene.name): no thumb")
                // The track is fainter than the thumb (none at all in high contrast).
                let free = thumb.top - track.top > track.bottom - thumb.bottom
                    ? CGPoint(x: track.midX, y: track.top + 3) : CGPoint(x: track.midX, y: track.bottom - 3)
                let trackInk = WindowPixels.distance(r.pixels.color(atX: free.x, y: free.y), r.theme.background)
                let thumbInk = WindowPixels.distance(r.pixels.color(atX: thumb.midX, y: thumb.midY), r.theme.background)
                T.expect(trackInk * 2 < thumbInk, "\(scene.name): track \(trackInk), thumb \(thumbInk) from the background")
            }
            switch scene.panel {
            case .closed?:
                T.expect(!r.layout.expandButtonOpen && r.layout.rows.count == 5, scene.name)
                T.expect(r.layout.rows.allSatisfy { !$0.labelHidden }, scene.name)
            case .open?, .scrolled?, .learning?:
                T.expect(r.layout.expandButtonOpen, scene.name)
                T.expect(r.layout.rows.count > 10, scene.name)
                let hl = r.layout.highlighted
                T.expect(hl >= 0 && hl < r.layout.rows.count, "\(scene.name): highlight \(hl)")
                // Labels on the highlight's row only.
                let top = r.layout.rows[max(0, hl)].highlightRect.top
                for row in r.layout.rows { T.expectEqual(row.labelHidden, row.highlightRect.top != top, "\(scene.name) row \(row.index)") }
                if scene.panel == .learning {
                    T.expect(r.layout.rows.contains { !$0.gloss.isEmpty }, "\(scene.name): the band")
                    T.expect(r.layout.rows.allSatisfy { $0.gloss.isEmpty || $0.highlightRect.top == top }, scene.name)
                }
            case nil:
                break
            }
        }
    }
}
