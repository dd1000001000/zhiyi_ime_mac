// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The pixel assertions that hold for every scene, as functions that return what is wrong (an
// empty list: nothing). The tests call them for the matrix of scenes and for the special ones.

import AppKit
import Foundation

@MainActor
final class RenderedScene {
    let built: BuiltScene
    let image: SnapshotImage
    let pixels: WindowPixels

    init(_ built: BuiltScene) {
        self.built = built
        image = SnapshotRenderer.render(layout: built.layout, theme: built.theme, style: built.style,
                                        scale: built.scene.scale, backdrop: built.scene.backdrop)
        pixels = WindowPixels(image: image, windowSize: built.layout.size)
    }

    var layout: CandidateWindowLayout { built.layout }

    /// The colours the pixels should have. For an opaque scene the theme itself; for a glass scene
    /// over a plain backdrop the same theme with every translucent colour laid over what is under it
    /// (the scrim over the stand-in, the selection over that), so that the checks that compare pixels
    /// with colours hold for both. Over `busy` there is no one colour: those scenes are not checked
    /// against it.
    var theme: Theme { built.expectedTheme }

    /// The colour of the line under the preedit as drawn.
    var dividerColor: RGBColor { built.expectedDivider }

    /// The window corner radius of the scene's path.
    var cornerRadius: CGFloat {
        PanelGlass.windowRadius(built.scene.backdrop == nil ? .opaque : .glass,
                                configured: built.layout.config.roundCornerEx)
    }
}

extension BuiltScene {
    /// See `RenderedScene.theme`.
    var expectedTheme: Theme {
        guard let backdrop = scene.backdrop else { return theme }
        let glass = theme.forGlass()
        let ground = backdrop.colors(theme.appearance)[0]
        var result = theme
        result.background = glass.background.composited(over: ground)
        result.border = glass.border.composited(over: result.background)
        result.hilitedBack = glass.hilitedBack.composited(over: result.background)
        return result
    }

    var expectedDivider: RGBColor {
        guard scene.backdrop != nil else { return theme.preeditDivider }
        return theme.forGlass().preeditDivider.composited(over: expectedTheme.background)
    }
}

@MainActor
enum SceneChecks {
    /// The font the view draws candidate text with.
    static func candidateFont(_ style: CandidateStyle) -> NSFont {
        CandidateFontCache.shared.font(for: FontSpec(name: style.fontName, typographicPoints: style.fontSize))
    }

    static func glossFont(_ style: CandidateStyle) -> NSFont {
        CandidateFontCache.shared.font(for: FontSpec(
            name: style.fontName, typographicPoints: glossFontPoint(fontSize: style.fontSize)))
    }

    /// Colours of the window itself: the border, the background in a corner of free space, and a
    /// transparent canvas around the window.
    static func windowProblems(_ r: RenderedScene) -> [String] {
        var problems: [String] = []
        let size = r.layout.size
        if let bad = r.pixels.firstOpaquePixelOutsideWindow() {
            problems.append("a pixel outside the window is not transparent: (\(bad.x), \(bad.y)) \(bad.color)")
        }
        let border = r.layout.config.borderWidth
        if border > 0 {
            let top = r.pixels.color(atX: size.width / 2, y: border / 2)
            let left = r.pixels.color(atX: border / 2, y: size.height / 2)
            for (name, p) in [("top", top), ("left", left)] where !WindowPixels.near(p, r.theme.border, tolerance: 3) {
                problems.append("\(name) border is \(p), expected \(r.theme.border)")
            }
        }
        // The rounded corner: the very corner pixel is outside the outline.
        let corner = r.pixels.color(atX: 0.1, y: 0.1)
        if r.cornerRadius >= 3 && corner.a > 40 {
            problems.append("window corner pixel is not rounded off: \(corner)")
        }
        let free = r.pixels.color(atX: 5.5, y: size.height / 2)
        if !WindowPixels.near(free, r.theme.background, tolerance: 2) {
            problems.append("free window area is \(free), expected background \(r.theme.background)")
        }
        return problems
    }

    /// Rectangles the window fills with something (rows, page buttons, the expanded panel's button
    /// and scroll bar, the preedit part).
    static func occupiedRects(_ layout: CandidateWindowLayout) -> [CGRect] {
        var rects = layout.rows.map { $0.highlightRect.grown(1.5, 1.5) }
        for rect in [layout.expandButtonRect, layout.scrollbarTrackRect] where rect.width > 0 {
            rects.append(rect.grown(1.5, 1.5))
        }
        if layout.showsPageButtons {
            rects.append(layout.previousButtonRect.grown(1.5, 1.5))
            rects.append(layout.nextButtonRect.grown(1.5, 1.5))
        }
        if let preedit = layout.preedit, !layout.preeditText.isEmpty {
            let dividerY = preedit.rect.bottom + (layout.config.spacing / 3).rounded(.down) + 2
            rects.append(CGRect(left: 0, top: 0, right: layout.size.width, bottom: dividerY))
        }
        if let mixed = layout.mixed {
            rects += mixed.behind.map { $0.rect.grown(0.5, 0.5) } + mixed.over.map { $0.rect.grown(0.5, 0.5) }
                + mixed.texts.map { $0.rect.settingRight($0.rect.right + 2) }
        }
        return rects
    }

    /// No ink in the free part of the window: the background, exactly, away from the border and the
    /// rounded corners. Catches text that was not clipped to its row.
    static func freeZoneProblems(_ r: RenderedScene) -> [String] {
        let size = r.layout.size
        let occupied = occupiedRects(r.layout)
        let inset = r.layout.config.borderWidth + r.cornerRadius + 1
        let zone = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
        let range = r.pixels.pixelRange(zone)
        var bad = 0
        var first: String?
        for y in range.y {
            for x in range.x {
                let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(r.image.scale) - CGFloat(SnapshotRenderer.margin),
                                    y: (CGFloat(y) + 0.5) / CGFloat(r.image.scale) - CGFloat(SnapshotRenderer.margin))
                if occupied.contains(where: { $0.contains(point) }) { continue }
                let p = r.image.pixel(x, y)
                if !WindowPixels.near(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), r.theme.background, tolerance: 2) {
                    bad += 1
                    if first == nil { first = "(\(point.x), \(point.y)) is rgba(\(p.r),\(p.g),\(p.b),\(p.a))" }
                }
            }
        }
        return bad == 0 ? [] : ["\(bad) pixels outside the rows are not the background, first \(first ?? "")"]
    }

    /// The background of a row as drawn: the highlight colour for the highlighted one.
    static func rowBackground(_ r: RenderedScene, _ row: CandidateRow) -> RGBColor {
        row.index == r.layout.highlighted ? r.theme.hilitedBack : r.theme.background
    }

    /// The rectangles that hold text in a row; a hidden label (the expanded panel's rows away from
    /// the highlight) holds none.
    static func elementRects(_ row: CandidateRow) -> [(name: String, rect: CGRect)] {
        [("label", row.labelHidden ? .zero : row.labelRect), ("text", row.textRect), ("comment", row.commentRect),
         ("gloss", row.glossRect)].filter { $0.rect != .zero }
    }

    /// Rows: the highlight colour where it should be, the background elsewhere, ink in every
    /// element, and ink only inside the element rectangles.
    static func rowProblems(_ r: RenderedScene) -> [String] {
        var problems: [String] = []
        if r.layout.rows.isEmpty { return ["no rows"] }
        let highlighted = r.layout.highlighted
        for row in r.layout.rows {
            let hl = row.highlightRect
            let background = rowBackground(r, row)
            let sample = r.pixels.color(atX: hl.left + 2, y: hl.midY)
            if !WindowPixels.near(sample, background, tolerance: 2) {
                problems.append("row \(row.index): left padding is \(sample), expected \(background)"
                                + (row.index == highlighted ? " (highlight)" : " (background)"))
            }
            if row.index == highlighted {
                let share = r.pixels.count(in: hl, near: r.theme.hilitedBack)
                let total = r.pixels.pixelRange(hl).x.count * r.pixels.pixelRange(hl).y.count
                if Double(share) < Double(total) * 0.5 {
                    problems.append("row \(row.index): only \(share) of \(total) pixels have the highlight colour")
                }
            }
            for element in elementRects(row) {
                if r.pixels.ink(in: element.rect, background: background) == nil {
                    problems.append("row \(row.index): no ink in the \(element.name) rectangle \(element.rect)")
                }
            }
            // Ink inside the highlight rectangle but outside every element rectangle: the corners of
            // the rounded highlight are skipped.
            let radius = r.layout.config.roundCorner
            let allowed = elementRects(row).map { $0.rect.grown(0.5, 0.5) }
                + (row.markRect.width > 0 ? [row.markRect.grown(0.5, 0.5)] : [])
            let range = r.pixels.pixelRange(hl)
            var stray = 0
            for y in range.y {
                for x in range.x {
                    let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(r.image.scale) - CGFloat(SnapshotRenderer.margin),
                                        y: (CGFloat(y) + 0.5) / CGFloat(r.image.scale) - CGFloat(SnapshotRenderer.margin))
                    let nearCorner = (point.x < hl.left + radius + 1 || point.x > hl.right - radius - 1)
                        && (point.y < hl.top + radius + 1 || point.y > hl.bottom - radius - 1)
                    if nearCorner || allowed.contains(where: { $0.contains(point) }) { continue }
                    let p = r.image.pixel(x, y)
                    if !WindowPixels.near(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), background, tolerance: 2) { stray += 1 }
                }
            }
            if stray > 0 { problems.append("row \(row.index): \(stray) pixels of ink outside the text rectangles") }
        }
        return problems
    }

    /// The glyphs of every element, drawn alone and without a clip, fit its rectangle: nothing the
    /// view draws at the rectangle's origin is cut off at the top, left, right or bottom. Vertical
    /// text columns that the layout clamped to the window width are cut on purpose: `allowClampedRight`.
    static func referenceInkProblems(_ built: BuiltScene, allowClampedRight: Bool = false) -> [String] {
        var problems: [String] = []
        let font = candidateFont(built.style), gloss = glossFont(built.style)
        let tolerance: CGFloat = 0.3
        // The built-in look's labels and comments are smaller and start lower, on the baseline.
        let scale = built.theme.typeScale
        let label = CandidateFontCache.shared.font(for: TypeScale.font(
            name: built.style.fontName, points: built.style.fontSize, scale: scale.label))
        let comment = CandidateFontCache.shared.font(for: TypeScale.font(
            name: built.style.fontName, points: built.style.fontSize, scale: scale.comment))
        func lowered(_ rect: CGRect, _ small: NSFont) -> CGRect {
            let shift = CandidatePanelView.baselineShift(font, small)
            return rect == .zero ? rect
                : CGRect(x: rect.minX, y: rect.minY + shift, width: rect.width, height: rect.height - shift)
        }
        for row in built.layout.rows {
            let elements: [(String, String, CGRect, NSFont)] = [
                ("label", row.labelHidden ? "" : row.label, lowered(row.labelRect, label), label),
                ("text", row.text, row.textRect, font),
                ("comment", row.comment, lowered(row.commentRect, comment), comment),
                ("gloss", row.gloss, row.glossRect, gloss),
            ]
            for (name, text, rect, f) in elements where rect != .zero && !text.isEmpty {
                guard let ink = SnapshotRenderer.inkBounds(of: text, font: f) else { continue }
                let rightOK = allowClampedRight && (name == "text" || name == "comment")
                if ink.minY < -tolerance { problems.append("row \(row.index) \(name) \"\(text)\": ink \(ink.minY) above the top of its rectangle") }
                if ink.minX < -tolerance { problems.append("row \(row.index) \(name) \"\(text)\": ink \(ink.minX) left of its rectangle") }
                if ink.maxY > rect.height + tolerance {
                    problems.append("row \(row.index) \(name) \"\(text)\": ink reaches \(ink.maxY), the rectangle is \(rect.height) high")
                }
                if !rightOK && ink.maxX > rect.width + tolerance {
                    problems.append("row \(row.index) \(name) \"\(text)\": ink reaches \(ink.maxX), the rectangle is \(rect.width) wide")
                }
            }
        }
        return problems
    }

    /// The same layout with every text rectangle 24 points wider and taller (same origins, so the
    /// text sits where it was): it draws the same pixels when no glyph was cut off at the right or
    /// bottom edge of its rectangle.
    static func loosened(_ layout: CandidateWindowLayout) -> CandidateWindowLayout {
        var result = layout
        func grow(_ rect: CGRect) -> CGRect {
            rect == .zero ? rect : CGRect(x: rect.minX, y: rect.minY, width: rect.width + 24, height: rect.height + 24)
        }
        result.rows = layout.rows.map { row in
            var r = row
            r.labelRect = grow(row.labelRect)
            r.textRect = grow(row.textRect)
            r.commentRect = grow(row.commentRect)
            r.glossRect = grow(row.glossRect)
            return r
        }
        return result
    }

    static func clipProblems(_ r: RenderedScene) -> [String] {
        let loose = SnapshotRenderer.render(layout: loosened(r.layout), theme: r.built.theme, style: r.built.style,
                                            scale: r.built.scene.scale, backdrop: r.built.scene.backdrop)
        if loose.pixels == r.image.pixels { return [] }
        var differing = 0
        var first: (Int, Int)?
        for i in stride(from: 0, to: loose.pixels.count, by: 4)
        where loose.pixels[i..<i + 4] != r.image.pixels[i..<i + 4] {
            differing += 1
            if first == nil { first = ((i / 4) % loose.width, (i / 4) / loose.width) }
        }
        let scale = r.image.scale
        let f = first.map { "(\($0.0 / scale - SnapshotRenderer.margin), \($0.1 / scale - SnapshotRenderer.margin)) pt" } ?? ""
        return ["\(differing) pixels change when the text rectangles are made larger: text is clipped, first at \(f)"]
    }
}
