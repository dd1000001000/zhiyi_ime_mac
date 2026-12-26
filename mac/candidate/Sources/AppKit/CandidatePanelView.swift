// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The view of the candidate window: draws a CandidateWindowLayout and turns the mouse into
// hover, click and page callbacks. It decides nothing about the layout: every rectangle comes
// from Sources/Layout.
//
// Drawing follows the Direct2D renderer of the Windows build (ui/src/d2d_renderer.cc).

import AppKit
import Foundation

@MainActor
final class CandidatePanelView: NSView {
    /// What to draw. Set by the panel; the view redraws.
    private(set) var layout = CandidateWindowLayout()
    /// The colours drawn with: the theme given to `apply`, made glassy while `surface` is `.glass`.
    private(set) var theme = Theme()
    private var configuredTheme = Theme()
    private var style = CandidateStyle()
    /// The skin drawn (nil without one, and under "Increase contrast") and its pictures.
    private var skin: SkinLook?
    private var pictures: SkinPictures?
    /// Device pixels per point of the drawing in progress.
    private var pixelScale: CGFloat = 1

    /// What the window is drawn on. `.opaque` (the default) is the drawing of the Windows build;
    /// `.glass` draws a translucent scrim and a soft selection, for a window over a material (the
    /// panel's `PanelBackdrop` supplies the material). Set by the panel.
    var surface = PanelSurface.opaque {
        didSet {
            guard surface != oldValue else { return }
            theme = renderingTheme(configuredTheme)
            needsDisplay = true
        }
    }
    private var hover = CandidateHit.none

    /// The preedit cursor shows in its accent colour for a moment after it moved.
    var cursorEmphasized = false {
        didSet {
            if cursorEmphasized != oldValue, let rect = layout.preedit?.cursorRect, rect != .zero {
                setNeedsDisplay(rect.insetBy(dx: -2, dy: -2))
            }
        }
    }

    /// The recommendation star's animation (Sources/Layout/Sparkle.swift): how far into it the
    /// next draw is, nil at rest. A view that was told no page draws the star at rest.
    private(set) var sparkleTime: TimeInterval?
    private var sparkle = SparkleClock()
    private var sparkleTimer: Timer?
    /// The clock of the animation and the system's "Reduce motion"; tests set their own.
    var sparkleNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var reducesMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var isSparkling: Bool { sparkleTimer != nil }

    /// A candidate was clicked (`CandidateRow.index`).
    var onCandidateClicked: ((Int) -> Void)?
    /// Issue #69: a cell of the expanded panel after the page was clicked (its global index).
    var onGlobalCandidateClicked: ((Int) -> Void)?
    /// Issue #69: the panel's button was clicked, or the wheel stepped over the open panel.
    var onExpandedPanelAction: ((ExpandedPanelAction) -> Void)?
    /// A page button was clicked.
    var onPageRequested: ((CandidatePageDirection) -> Void)?
    /// 混输: a group of the sentence was clicked (its place in `CandidateMixedView.groups`).
    var onMixedGroupClicked: ((Int) -> Void)?
    /// The pointer moved onto a candidate (its index) or off all candidates (nil).
    var onHoverChanged: ((Int?) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var scrollPaging = PageScrollAccumulator()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    /// The panel never takes focus; the first click must act on the candidate.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(layout: CandidateWindowLayout, theme: Theme, style: CandidateStyle,
               skin: SkinLook? = nil, pictures: SkinPictures? = nil) {
        self.skin = theme.skinned ? skin : nil
        self.pictures = theme.skinned ? pictures : nil
        // The wheel gathers its steps afresh when the panel opens or closes.
        if layout.expandedOpen != self.layout.expandedOpen { scrollPaging.reset() }
        self.layout = layout
        configuredTheme = theme
        self.theme = renderingTheme(theme)
        self.style = style
        // The rows changed under the pointer: forget a hover that no longer exists.
        if layout.rect(for: hover) == .zero { hover = .none }
        setFrameSize(layout.size)
        needsDisplay = true
    }

    private func renderingTheme(_ theme: Theme) -> Theme {
        surface == .glass ? theme.forGlass() : theme
    }

    /// The window corner radius: 12 on the glass path, the configured one (4) on the opaque path;
    /// a skin's own on both.
    private var windowRadius: CGFloat {
        theme.skinned ? layout.config.roundCornerEx
            : PanelGlass.windowRadius(surface, configured: layout.config.roundCornerEx)
    }

    // MARK: The recommendation star

    /// The window has a new page (not a new layout of the same one): a newly recommended word
    /// plays the animation. As CandidateWindow::update_sparkle.
    func updateSparkle(items: [CandidateItem]) {
        sparkle.show(items, now: sparkleNow(), reducesMotion: reducesMotion())
        sparkleTime = sparkle.time(at: sparkleNow())
        if !sparkle.isRunning {
            stopSparkleTimer()
        } else if sparkleTimer == nil {
            let timer = Timer(timeInterval: sparkleFrameInterval, repeats: true) { [weak self] timer in
                guard let self else { return timer.invalidate() }
                MainActor.assumeIsolated { self.tickSparkle() }
            }
            RunLoop.main.add(timer, forMode: .common)
            sparkleTimer = timer
        }
    }

    /// One frame; the last one leaves the star at rest and ends the timer.
    func tickSparkle() {
        sparkleTime = sparkle.time(at: sparkleNow())
        if !sparkle.isRunning { stopSparkleTimer() }
        for row in layout.rows where row.recommended {
            setNeedsDisplay(row.highlightRect.union(row.markRect).insetBy(dx: -2, dy: -2))
        }
    }

    private func stopSparkleTimer() {
        sparkleTimer?.invalidate()
        sparkleTimer = nil
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    private func setHover(_ target: CandidateHit) {
        guard target != hover else { return }
        let old = hover
        hover = target
        for rect in [layout.rect(for: old), layout.rect(for: target)] where rect != .zero {
            setNeedsDisplay(rect.insetBy(dx: -1, dy: -1))
        }
        if case .candidate(let index) = target {
            onHoverChanged?(index)
        } else if case .candidate = old {
            onHoverChanged?(nil)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        setHover(layout.hit(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        setHover(layout.hit(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        setHover(.none)
    }

    override func mouseDown(with event: NSEvent) {
        switch layout.clickAction(at: convert(event.locationInWindow, from: nil)) {
        case .candidate(let index): onCandidateClicked?(index)
        case .globalCandidate(let global): onGlobalCandidateClicked?(global)
        case .expandButton: onExpandedPanelAction?(layout.expandButtonAction)
        case .previousPage: onPageRequested?(.previous)
        case .nextPage: onPageRequested?(.next)
        case .mixedGroup(let group): onMixedGroupClicked?(group)
        case .none: break
        }
    }

    /// The wheel and the trackpad turn the page (a macOS addition: the Windows window has no wheel
    /// handling while closed). Over the open expanded panel they step the highlight one candidate
    /// a step instead, as Windows does (issue #69). A scroll the window cannot act on (no page that
    /// way, nothing shown) goes on to the next responder as it was.
    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) { scrollPaging.reset() }
        if layout.expandedOpen, let action = onExpandedPanelAction {
            let momentum = !event.momentumPhase.isEmpty
            if let direction = scrollPaging.add(deltaY: event.scrollingDeltaY,
                                                precise: event.hasPreciseScrollingDeltas, momentum: momentum) {
                action(.step(direction))
            }
            return
        }
        guard let wanted = PageScrollAccumulator.direction(forDeltaY: event.scrollingDeltaY),
              layout.canPage(wanted) else {
            scrollPaging.reset()
            super.scrollWheel(with: event)
            return
        }
        let momentum = !event.momentumPhase.isEmpty
        if let direction = scrollPaging.add(deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                            momentum: momentum), layout.canPage(direction) {
            onPageRequested?(direction)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        defer { context.restoreGraphicsState() }

        let cfg = layout.config
        let radius = windowRadius
        pixelScale = max(1, abs(context.cgContext.convertToDeviceSpace(CGSize(width: 1, height: 0)).width))
        // The scrim (and a skin's box) may be translucent: a part that is drawn again (the pointer
        // moved over a row) must not lie on what is already there.
        if surface == .glass || theme.skinned { context.cgContext.clear(dirtyRect) }
        let windowPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
        drawBox(windowPath, radius: radius)
        windowPath.addClip()

        let fonts = CandidateFontCache.shared
        let candidateFont = fonts.font(for: FontSpec(name: style.fontName, typographicPoints: style.fontSize))
        let glossFont = fonts.font(for: FontSpec(
            name: style.fontName, typographicPoints: glossFontPoint(fontSize: style.fontSize)))
        let navigationFont = fonts.font(for: FontSpec(name: style.fontName, typographicPoints: 9))

        if let preedit = layout.preedit, !layout.preeditText.isEmpty {
            drawPreedit(preedit)
        }
        if let mixed = layout.mixed { drawMixed(mixed) }
        for row in layout.rows {
            drawRow(row, font: candidateFont, glossFont: glossFont)
        }
        if layout.showsPageButtons { drawPageButtons(font: navigationFont) }
        drawExpandedPanelParts()

        if cfg.borderWidth > 0 {
            let inset = cfg.borderWidth / 2
            // With a skin the outer edge of the border is the box's rounded shape.
            let edge = theme.skinned ? max(0, radius - inset) : radius
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset),
                                    xRadius: edge, yRadius: edge)
            path.lineWidth = cfg.borderWidth
            theme.border.nsColor.setStroke()
            path.stroke()
        }
    }

    /// The box: a skin's picture, else the background colour.
    private func drawBox(_ path: NSBezierPath, radius: CGFloat) {
        var picture: CGImage?
        if let skin, let spec = skin.background, let pictures {
            pictures.firstDraw(.box, scale: pixelScale) {
                picture = pictures.boxPicture(spec, width: pixels(bounds.width), height: pixels(bounds.height),
                                              scale: pixelScale, fill: theme.background,
                                              radius: pixels(radius))
                if let picture { draw(picture, in: bounds) }
            }
        }
        // The window server gives the clicks on a clear pixel to what is under it: the least alpha
        // keeps hover, clicks and the paging arrows on the whole box of a see-through skin.
        if theme.skinned && (picture != nil || theme.background.alpha < 255) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.compositingOperation = .destinationOver
            NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1.0 / 255).setFill()
            path.fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if picture == nil {
            theme.background.nsColor.setFill()
            path.fill()
        }
    }

    private func pixels(_ points: CGFloat) -> Int { Int((points * pixelScale).rounded()) }

    /// A picture drawn upright into `rect` of this flipped view, a pixel on a pixel when it was
    /// made for the size.
    private func draw(_ image: CGImage, in rect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    /// The skin's picture as the selection of a row; false when there is none to draw.
    private func drawHighlightPicture(_ rect: CGRect) -> Bool {
        guard let skin, let spec = skin.highlight, let pictures else { return false }
        var drawn = false
        pictures.firstDraw(.box, scale: pixelScale) {
            guard let picture = pictures.highlightPicture(spec, width: pixels(rect.width),
                                                          height: pixels(rect.height), scale: pixelScale)
            else { return }
            draw(picture, in: rect)
            drawn = true
        }
        return drawn
    }

    private func drawPreeditIcon(_ rect: CGRect) {
        guard rect.width > 0, let pictures, let icon = pictures.icon else { return }
        pictures.firstDraw(.box, scale: pixelScale) {
            if let picture = pictures.scaled(icon, width: pixels(rect.width), height: pixels(rect.height)) {
                draw(picture, in: rect)
            }
        }
    }

    /// Draws one line of text with its top at the rectangle's top, clipped to the rectangle;
    /// `struckThrough` draws a line through it in the same colour.
    private func drawText(_ text: String, in rect: CGRect, font: NSFont, color: RGBColor,
                          struckThrough: Bool = false) {
        guard !text.isEmpty, rect.width > 0, rect.height > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color.nsColor]
        if struckThrough {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            attributes[.strikethroughColor] = color.nsColor
        }
        NSAttributedString(string: text, attributes: attributes).draw(at: rect.origin)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// How far below its rectangle's top a smaller text starts, to sit on the candidate's baseline.
    static func baselineShift(_ font: NSFont, _ small: NSFont) -> CGFloat {
        max(0, font.ascender.rounded() - small.ascender.rounded())
    }

    private func drawRow(_ row: CandidateRow, font: NSFont, glossFont: NSFont) {
        let cfg = layout.config
        let highlighted = row.index == layout.highlighted
        let hovered = hover == .candidate(row.index)
        let recommended = row.recommended && row.markRect.width > 0
        let box = NSBezierPath(roundedRect: row.highlightRect, xRadius: cfg.roundCorner, yRadius: cfg.roundCorner)

        // A skin's highlight picture is the selection, recommended or not; the recommendation then
        // shows as the light wash and the coloured star on it.
        let pictured = highlighted && drawHighlightPicture(row.highlightRect)
        let gradientSelection = highlighted && !pictured
        if highlighted && !recommended && !pictured {
            theme.hilitedBack.nsColor.setFill()
            box.fill()
        } else if hovered && !highlighted && !(theme.builtIn && recommended) {
            // The built-in look never puts the hover tint on the recommendation's wash.
            theme.hoverBack.nsColor.setFill()
            box.fill()
        }
        if recommended { drawRecommendationWash(box, highlighted: gradientSelection) }

        // A solid selection turns every text of the row into its own colours; the soft selection of
        // a glass window keeps the text colour for the label and the word (`hilitedText` is the
        // text colour there) and only softens the comment and the gloss.
        let onSelection = theme.selectedAnnotationText
            ?? (theme.softSelection ? theme.selectedCommentText : theme.hilitedText)
        // The built-in look's labels and comments are smaller and sit on the candidate's baseline.
        let labelFont = CandidateFontCache.shared.font(for: TypeScale.font(
            name: style.fontName, points: style.fontSize, scale: theme.typeScale.label))
        let commentFont = CandidateFontCache.shared.font(for: TypeScale.font(
            name: style.fontName, points: style.fontSize, scale: theme.typeScale.comment))
        func onBaseline(_ rect: CGRect, _ small: NSFont) -> CGRect {
            let shift = Self.baselineShift(font, small)
            return CGRect(x: rect.minX, y: rect.minY + shift, width: rect.width, height: rect.height - shift)
        }
        // The expanded panel labels the highlight's row only; the others keep the room.
        if !row.labelHidden {
            drawText(row.label, in: onBaseline(row.labelRect, labelFont), font: labelFont,
                     color: highlighted ? (theme.selectedLabelText ?? theme.hilitedText) : theme.labelText)
        }
        // An aux code that matches nothing greys the list.
        drawText(row.text, in: row.textRect, font: font,
                 color: highlighted ? theme.hilitedText
                     : (layout.candidatesGreyed ? (theme.greyedText ?? theme.commentText) : theme.text))
        if !row.comment.isEmpty {
            drawText(row.comment, in: onBaseline(row.commentRect, commentFont), font: commentFont,
                     color: highlighted ? onSelection
                         : (hovered && !theme.builtIn ? theme.text : theme.commentText))
        }
        // One line in the vertical layout, the wrapped lines of the horizontal one.
        for line in row.glossLines {
            drawText(line.text, in: line.rect, font: glossFont,
                     color: highlighted ? onSelection : theme.commentText)
        }
        if recommended { drawRecommendationStar(in: row.markRect, highlighted: gradientSelection) }
    }

    private func drawPreedit(_ preedit: PreeditGeometry) {
        let fonts = CandidateFontCache.shared
        let font = fonts.font(for: FontSpec(name: theme.fontName, typographicPoints: theme.preeditFontSize))

        // No box around the focused part (Windows 1.8.3): it is set off by gaps only.
        for run in preedit.runs {
            var color: RGBColor
            switch run.kind {
            case .converted: color = theme.text
            case .separator: color = theme.preeditSeparator
            case .active: color = theme.preeditText
            case .auxSuffix: color = theme.preeditCursor
            case .auxError: color = theme.auxErrorText
            // Issue #64: the preedit colour at half its alpha.
            case .corrected: color = Self.faded(theme.preeditText)
            }
            // "Increase contrast": every run in the preedit colour; the corrected keys keep only
            // their line.
            if theme.highContrast { color = theme.preeditText }
            drawText(run.text, in: run.rect, font: font, color: color, struckThrough: run.kind == .corrected)
        }
        drawPreeditIcon(preedit.iconRect)
        if preedit.cursorRect.width > 0 {
            var color = theme.preeditCursor
            if !theme.highContrast && preedit.cursorInFocus && !cursorEmphasized { color = theme.preeditCursorIdle }
            color.nsColor.setFill()
            NSBezierPath(rect: preedit.cursorRect).fill()
        }

        // The line under the preedit.
        let cfg = layout.config
        let y = layout.preedit?.rect.bottom ?? 0
        let lineY = y + (cfg.spacing / 3).rounded(.down) + 0.5
        let line = NSBezierPath()
        line.move(to: NSPoint(x: cfg.marginX + 2, y: lineY))
        line.line(to: NSPoint(x: bounds.width - cfg.marginX - 2, y: lineY))
        line.lineWidth = 1
        theme.preeditDivider.nsColor.setStroke()
        line.stroke()
    }

    /// 混输: the shapes and texts as they are placed.
    private func drawMixed(_ mixed: CandidateMixedLayout) {
        func draw(_ shape: CandidateMixedShape) {
            let color = theme.mixedColor(shape.paint).nsColor
            if shape.paint == .keyBox {
                let box = NSBezierPath(roundedRect: shape.rect.insetBy(dx: 0.5, dy: 0.5),
                                       xRadius: shape.radius, yRadius: shape.radius)
                box.lineWidth = 1
                color.setStroke()
                box.stroke()
                return
            }
            color.setFill()
            NSBezierPath(roundedRect: shape.rect, xRadius: shape.radius, yRadius: shape.radius).fill()
        }
        let fonts = CandidateFontCache.shared
        let font = fonts.font(for: mixed.font), smallFont = fonts.font(for: mixed.smallFont)
        mixed.behind.forEach(draw)
        for text in mixed.texts {
            // Glyphs may reach a little over their advance.
            drawText(text.text, in: text.rect.settingRight(text.rect.right + 2),
                     font: text.smallFont ? smallFont : font, color: theme.mixedColor(text.paint))
        }
        mixed.over.forEach(draw)
    }

    /// The colour of corrected keys (issue #64): `color` at half its alpha.
    static func faded(_ color: RGBColor) -> RGBColor {
        color.withAlpha(UInt8((Double(color.alpha) * 0.5).rounded()))
    }

    private func drawPageButtons(font: NSFont) {
        let cfg = layout.config
        let radius = cfg.roundCorner > 2 ? cfg.roundCorner - 1 : 1
        let buttons: [(rect: CGRect, glyph: String, enabled: Bool, target: CandidateHit, color: RGBColor)] = [
            (layout.previousButtonRect, "<", layout.pageCurrent > 1, .previousPage, theme.prevPage),
            (layout.nextButtonRect, ">", layout.pageCurrent < layout.pageTotal, .nextPage, theme.nextPage),
        ]
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        for button in buttons {
            let hovered = button.enabled && hover == button.target
            if hovered {
                theme.hilitedBack.nsColor.setFill()
                NSBezierPath(roundedRect: button.rect, xRadius: radius, yRadius: radius).fill()
            }
            // A disabled button is dimmed to the preedit colour.
            let color = hovered ? theme.hilitedText : (button.enabled ? button.color : theme.preeditText)
            let attributed = NSAttributedString(string: button.glyph, attributes: [
                .font: font, .foregroundColor: color.nsColor, .paragraphStyle: paragraph,
            ])
            let height = font.ascender - font.descender
            let textRect = CGRect(x: button.rect.minX, y: button.rect.minY + (button.rect.height - height) / 2,
                                  width: button.rect.width, height: height)
            attributed.draw(in: textRect)
        }
    }

    /// Issue #69: the expanded panel's scroll bar, a thin rounded thumb over a fainter track in the
    /// text colour (under "Increase contrast" the thumb alone, in the full text colour), and the
    /// open / close button, a chevron down (opens) or up (closes) in the page buttons' colour
    /// (draw_expanded_panel_parts, ui/src/d2d_renderer.cc).
    private func drawExpandedPanelParts() {
        let track = layout.scrollbarTrackRect
        if track.width > 0 && track.height > 0 {
            let radius = track.width / 2
            if !theme.highContrast {
                theme.text.withAlpha(26).nsColor.setFill()
                NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
            }
            let thumb = layout.scrollbarThumbRect
            if thumb.height > 0 {
                theme.text.withAlpha(theme.highContrast ? 255 : 102).nsColor.setFill()
                NSBezierPath(roundedRect: thumb, xRadius: radius, yRadius: radius).fill()
            }
        }
        let button = layout.expandButtonRect
        guard button.width > 0 else { return }
        if hover == .expandButton {
            theme.hoverBack.nsColor.setFill()
            NSBezierPath(roundedRect: button, xRadius: 4, yRadius: 4).fill()
        }
        // In a 10 x 10 box: 1.6,3.3 to 5,6.7 to 8.4,3.3, upside down when open (the view is flipped).
        let left = button.midX - 5
        let top = button.midY - 5
        let up = layout.expandButtonOpen
        func at(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: left + x, y: top + (up ? 10 - y : y)) }
        let chevron = NSBezierPath()
        chevron.move(to: at(1.6, 3.3))
        chevron.line(to: at(5, 6.7))
        chevron.line(to: at(8.4, 3.3))
        chevron.lineWidth = 1.7
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        theme.nextPage.nsColor.setStroke()
        chevron.stroke()
    }

    // MARK: Reranking mark (builds that carry the reranking model)

    private static let recommendBlue = RGBColor(red: 66, green: 133, blue: 255)
    private static let recommendPurple = RGBColor(red: 156, green: 104, blue: 255)

    private func drawRecommendationWash(_ box: NSBezierPath, highlighted: Bool) {
        if let colors = theme.recommendation {
            let opacity = highlighted ? 1 : CGFloat(colors.washOpacity)
            let from = highlighted ? colors.selectedFrom : colors.from
            let to = highlighted ? colors.selectedTo : colors.to
            NSGradient(colors: [from.nsColor.withAlphaComponent(opacity), to.nsColor.withAlphaComponent(opacity)])?
                .draw(in: box, angle: -45)
            return
        }
        let from = highlighted ? RGBColor(red: 52, green: 112, blue: 240) : Self.recommendBlue
        let to = highlighted ? RGBColor(red: 128, green: 82, blue: 236) : Self.recommendPurple
        let luma = 0.2126 * Double(theme.background.red) + 0.7152 * Double(theme.background.green)
            + 0.0722 * Double(theme.background.blue)
        // On the glass path the selected row stays soft too: a stronger wash, not the solid gradient.
        let opacity: CGFloat = theme.glass
            ? CGFloat(PanelGlass.washAlpha(theme.appearance, selected: highlighted))
            : (highlighted ? 1 : (luma < 128 ? 0.26 : 0.13))
        guard let gradient = NSGradient(colors: [from.nsColor.withAlphaComponent(opacity),
                                                 to.nsColor.withAlphaComponent(opacity)]) else { return }
        // Blue at the bottom left to purple at the top right; the view is flipped.
        gradient.draw(in: box, angle: -45)
    }

    /// A four point star with curved sides, as it is at `sparkleTime`.
    private func drawRecommendationStar(in mark: CGRect, highlighted: Bool) {
        let star = sparkleStar(in: mark, time: sparkleTime)
        let radius = star.radius
        guard radius >= 0.5 else { return }
        let cx = star.center.x
        let cy = star.center.y
        func point(_ along: CGFloat, _ tip: Int, _ alongNext: CGFloat, _ next: Int) -> NSPoint {
            let a = star.angle - CGFloat.pi / 2 + CGFloat(tip) * CGFloat.pi / 2
            let b = star.angle - CGFloat.pi / 2 + CGFloat(next) * CGFloat.pi / 2
            return NSPoint(x: cx + radius * (along * cos(a) + alongNext * cos(b)),
                           y: cy + radius * (along * sin(a) + alongNext * sin(b)))
        }
        let path = NSBezierPath()
        path.move(to: point(1, 0, 0, 1))
        for k in 0..<4 {
            let next = (k + 1) % 4
            path.curve(to: point(1, next, 0, k), controlPoint1: point(0.22, k, 0.07, next),
                       controlPoint2: point(0.07, k, 0.22, next))
        }
        path.close()
        if let colors = theme.recommendation {
            let from = highlighted ? colors.selectedStarFrom : colors.starFrom
            let to = highlighted ? colors.selectedStarTo : colors.starTo
            NSGradient(colors: [from.nsColor, to.nsColor])?.draw(in: path, angle: -45)
            return
        }
        // White on the solid gradient; on the soft wash of a light window white would vanish.
        let white = highlighted && !(theme.glass && theme.appearance == .light)
        (white ? NSColor(white: 1, alpha: 0.96) : Self.recommendPurple.nsColor).setFill()
        path.fill()
    }
}
