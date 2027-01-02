// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window of 改错: the text with its changes and a row of keys, by the text it is about. It never
// takes the focus, so the application keeps its selection; the keys come through the input method.
// It looks like the candidate window: its theme, font, glass and the system's display options.

import AppKit
import Foundation

@MainActor
final class CorrectionPanel: CorrectionWindow {
    var onToggle: ((Int) -> Void)?
    var onApply: (() -> Void)?
    var onClose: (() -> Void)?

    let view = CorrectionPanelView()
    private let panel: CorrectionNSPanel
    private let backdrop: PanelBackdrop
    private var textRect = CGRect.zero
    private var side = CandidatePlacementSide.unset
    private var closing: DispatchWorkItem?
    private var otherApplication: NSObjectProtocol?
    private var spoken = ""
    private var changesOn: [Bool] = []
    private let look: @MainActor () -> Theme
    private let displayOptions: @MainActor () -> DisplayOptions
    /// False in tests: everything but putting the window on the screen.
    private let ordersFront: Bool
    private var isOpen = false

    init(look: @escaping @MainActor () -> Theme = { CandidatePanel.shared.configuredLook },
         displayOptions: @escaping @MainActor () -> DisplayOptions = { DisplayOptionsObserver.current() },
         ordersFront: Bool = true) {
        self.look = look
        self.displayOptions = displayOptions
        self.ordersFront = ordersFront
        backdrop = PanelBackdrop(content: view)
        panel = CorrectionNSPanel()
        panel.contentView = backdrop
        view.onHit = { [weak self] hit in self?.clicked(hit) }
    }

    var isVisible: Bool { isOpen }
    var frame: CGRect { panel.frame }
    var canTakeFocus: Bool { panel.canBecomeKey || panel.canBecomeMain }

    func open(at textRect: CGRect, windowLevel: Int) {
        self.textRect = CaretFallback.resolved(textRect).standardized
        side = .unset
        spoken = ""
        changesOn = []
        view.scroll = 0
        panel.level = NSWindow.Level(rawValue: max(windowLevel + 1, NSWindow.Level.floating.rawValue))
    }

    func show(_ content: CorrectionContent) {
        closing?.cancel()
        closing = nil
        let screens = NSScreen.screens
        let index = screenIndex(for: textRect, in: screens.map(\.frame))
        let usable = index.map { screens[$0].visibleFrame } ?? CGRect(x: 0, y: 0, width: 1024, height: 768)
        applyLook()
        let size = view.update(content, screen: usable.size)
        let placement = calculateCandidateWindowPlacement(
            caretRect: textRect, size: size, caretGap: CorrectionLayout.textGap, bounds: usable, previousSide: side,
            pixelScale: index.map { screens[$0].backingScaleFactor } ?? 1)
        side = placement.side
        panel.setFrame(CGRect(origin: placement.origin, size: size), display: true)
        panel.invalidateShadow()
        isOpen = true
        if ordersFront { panel.orderFrontRegardless() }
        watchApplications()
        announce(content)
        if content.shownText.isEmpty, !content.working {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.onClose?() }
            }
            closing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.5, content.messageSeconds), execute: work)
        }
    }

    func hide() {
        isOpen = false
        closing?.cancel()
        closing = nil
        if let otherApplication { NSWorkspace.shared.notificationCenter.removeObserver(otherApplication) }
        otherApplication = nil
        panel.orderOut(nil)
        view.clear()  // the text is not kept
    }

    private func clicked(_ hit: CorrectionPanelView.Hit) {
        switch hit {
        case .change(let change): onToggle?(change)
        case .button(.apply): onApply?()
        case .button(.cancel): onClose?()
        case .button(.copy):
            let text = view.shown.correctedText
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            onClose?()
        case .button(.none): break
        }
    }

    /// The window is about a text of the application in front.
    private func watchApplications() {
        guard otherApplication == nil, ordersFront else { return }
        otherApplication = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onClose?() }
        }
    }

    /// The window never has the focus, so a screen reader is told what is new in it.
    private func announce(_ content: CorrectionContent) {
        let words = content.announcement(before: changesOn)
        changesOn = content.changesOn
        guard ordersFront, !words.isEmpty, words != spoken else { return }
        spoken = words
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: words,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func applyLook() {
        let options = displayOptions()
        let theme = look()
        let glass = options.surface == .glass
        backdrop.apply(surface: options.surface, radius: CorrectionLayout.radius)
        let wanted = glass ? PanelBackdrop.appearance(for: theme) : nil
        if panel.appearance?.name != wanted?.name { panel.appearance = wanted }
        let palette = options.increaseContrast
            ? HighContrastPalette.systemColors(appearance: panel.effectiveAppearance) : nil
        view.theme = glass ? theme.forGlass() : theme.forRendering(highContrast: palette)
        view.linesOnly = options.increaseContrast
        view.isDark = theme.appearance == .dark
    }
}

/// Draws the content and finds what a click is on.
@MainActor
final class CorrectionPanelView: NSView {
    enum Hit: Equatable {
        case change(Int)
        case button(CorrectionRowPart.Target)
    }

    var theme = Theme()
    /// "Increase contrast": the lines alone tell the changes.
    var linesOnly = false
    var isDark = false
    var scroll: CGFloat = 0
    var onHit: ((Hit) -> Void)?
    private(set) var shown = CorrectionContent()

    private struct Part {
        var part: CorrectionRowPart
        var keyWidth: CGFloat
        var labelWidth: CGFloat
        var rect = CGRect.zero
        /// A notice on lines of its own.
        var wraps = false
    }
    private var row: [Part] = []
    private var layout: CorrectionLayout?
    private let storage = NSTextStorage()
    private let manager = NSLayoutManager()
    private let container = NSTextContainer()
    private var hover: Hit?
    private var pressed: Hit?

    init() {
        super.init(frame: .zero)
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved,
                                                             .mouseEnteredAndExited], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func clear() {
        shown = CorrectionContent()
        storage.setAttributedString(NSAttributedString())
        row = []
        layout = nil
        hover = nil
        pressed = nil
        scroll = 0
    }

    /// Lays `content` out for a screen of this usable size and gives the size of the window.
    func update(_ content: CorrectionContent, screen: CGSize) -> CGSize {
        shown = content
        let textSize = CorrectionLayout.textSize(fontPoints: theme.fontSize)
        var laidOut: CGSize?
        if content.shownText.isEmpty {
            storage.setAttributedString(NSAttributedString())
        } else {
            storage.setAttributedString(attributed(content, size: textSize))
            container.size = CGSize(width: CorrectionLayout.textWidth(screenWidth: screen.width),
                                    height: .greatestFiniteMagnitude)
            manager.ensureLayout(for: container)
            laidOut = manager.usedRect(for: container).size
        }
        row = CorrectionRowPart.row(of: content).map {
            Part(part: $0, keyWidth: $0.key.isEmpty ? 0 : rowText($0.key, .black).size().width,
                 labelWidth: $0.label.isEmpty ? 0 : rowText($0.label, .black).size().width)
        }
        var x = CorrectionLayout.padding.width
        for index in row.indices {
            let part = row[index]
            let key = part.keyWidth > 0 ? part.keyWidth + 2 * CorrectionLayout.keyPadding : 0
            let gap = key > 0 && part.labelWidth > 0 ? CorrectionLayout.labelGap : 0
            row[index].rect = CGRect(x: x, y: 0, width: key + gap + part.labelWidth,
                                     height: CorrectionLayout.rowHeight)
            x += key + gap + part.labelWidth + CorrectionLayout.buttonGap
        }
        var rowWidth = max(0, x - CorrectionLayout.buttonGap - CorrectionLayout.padding.width)
        var rowHeight = CorrectionLayout.rowHeight
        // A long notice (why a plugin did not work): it wraps above the keys, so that both are seen.
        let room = CorrectionLayout.textWidth(screenWidth: screen.width)
        if rowWidth > room, let notice = row.first, notice.part.key.isEmpty, notice.labelWidth > 0 {
            let height = rowText(notice.part.label, .black).boundingRect(
                with: CGSize(width: room, height: .greatestFiniteMagnitude), options: Self.wrapping).height.rounded(.up)
            let left = row.dropFirst().first.map { $0.rect.minX - CorrectionLayout.padding.width } ?? 0
            for index in row.indices.dropFirst() { row[index].rect.origin.x -= left }
            row[0].wraps = true
            row[0].rect.size = CGSize(width: room, height: height)
            rowWidth = room
            rowHeight = CorrectionLayout.rowHeight(wrappedNotice: height, keys: row.count > 1)
        }
        let result = CorrectionLayout(text: laidOut, textSize: textSize, rowWidth: rowWidth, rowHeight: rowHeight,
                                      screen: screen)
        let bottom = result.size.height - CorrectionLayout.padding.height
        for index in row.indices {
            row[index].rect.origin.y = row[index].wraps ? bottom - rowHeight : bottom - CorrectionLayout.rowHeight
        }
        layout = result
        let boxes = boxes(of: content.current)
        if content.revealCurrent, let first = boxes.first, let last = boxes.last {
            scroll = result.scroll(scroll, reveal: first.minY...max(first.minY, last.maxY))
        } else {
            scroll = result.scroll(scroll)
        }
        needsDisplay = true
        return result.size
    }

    // MARK: Text

    private var grey: NSColor { theme.commentText.nsColor }
    private var removed: NSColor {
        linesOnly ? theme.text.nsColor : isDark ? RGBColor(red: 0xFF, green: 0x8A, blue: 0x80).nsColor : RGBColor(red: 0xB3, green: 0x26, blue: 0x1E).nsColor
    }
    private var added: NSColor {
        linesOnly ? theme.text.nsColor : isDark ? RGBColor(red: 0x7D, green: 0xD6, blue: 0x9A).nsColor : RGBColor(red: 0x0B, green: 0x6B, blue: 0x3A).nsColor
    }

    private func attributed(_ content: CorrectionContent, size: CGFloat) -> NSAttributedString {
        let font = CandidateFontCache.shared.font(for: FontSpec(name: theme.fontName, size: size))
        let text = NSMutableAttributedString(string: content.shownText,
                                             attributes: [.font: font, .foregroundColor: theme.text.nsColor])
        for run in content.runs where run.range.location >= 0 && NSMaxRange(run.range) <= text.length {
            switch run.kind {
            case .plain, .number: break
            case .grey, .numberOff: text.addAttribute(.foregroundColor, value: grey, range: run.range)
            case .removed:
                text.addAttributes([.foregroundColor: removed, .strikethroughColor: removed,
                                    .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: run.range)
            case .added:
                text.addAttributes([.foregroundColor: added, .underlineColor: added,
                                    .underlineStyle: NSUnderlineStyle.single.rawValue], range: run.range)
            }
        }
        return text
    }

    private static let wrapping: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private func rowText(_ text: String, _ color: NSColor) -> NSAttributedString {
        let font = CandidateFontCache.shared.font(for: FontSpec(name: theme.fontName, size: CorrectionLayout.rowFontSize))
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    /// Where a change stands in the text, a box for each line it is on.
    private func boxes(of change: Int) -> [CGRect] {
        var boxes: [CGRect] = []
        for run in shown.runs where change >= 0 && run.change == change && NSMaxRange(run.range) <= storage.length {
            let glyphs = manager.glyphRange(forCharacterRange: run.range, actualCharacterRange: nil)
            let none = NSRange(location: NSNotFound, length: 0)
            manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: none, in: container) { rect, _ in
                if let last = boxes.last, rect.minY < last.maxY - 1 {
                    boxes[boxes.count - 1] = last.union(rect)
                } else {
                    boxes.append(rect)
                }
            }
        }
        return boxes
    }

    private var textArea: CGRect {
        CGRect(x: CorrectionLayout.padding.width, y: CorrectionLayout.padding.height,
               width: bounds.width - 2 * CorrectionLayout.padding.width, height: layout?.seen ?? 0)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                   xRadius: CorrectionLayout.radius, yRadius: CorrectionLayout.radius)
        theme.background.nsColor.setFill()
        outline.fill()
        theme.border.nsColor.setStroke()
        outline.stroke()
        guard let layout else { return }
        if storage.length > 0 { drawText(layout) }
        for part in row { draw(part) }
    }

    private func drawText(_ layout: CorrectionLayout) {
        let area = textArea
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: area.insetBy(dx: -CorrectionLayout.padding.width / 2, dy: 0)).addClip()
        let origin = CGPoint(x: area.minX, y: area.minY - scroll)
        for box in boxes(of: shown.current) {  // the present change: a frame, so not by colour alone
            let frame = NSBezierPath(roundedRect: box.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -2, dy: 1),
                                     xRadius: 4, yRadius: 4)
            theme.text.nsColor.withAlphaComponent(0.10).setFill()
            frame.fill()
            theme.text.nsColor.setStroke()
            frame.lineWidth = 1.5
            frame.stroke()
        }
        let visible = CGRect(x: 0, y: scroll, width: container.size.width, height: layout.seen)
        manager.drawGlyphs(forGlyphRange: manager.glyphRange(forBoundingRect: visible, in: container), at: origin)
        NSGraphicsContext.restoreGraphicsState()
        if let bar = layout.scrollBar(at: scroll) {
            theme.border.nsColor.setFill()
            NSBezierPath(roundedRect: CGRect(x: bounds.width - 8, y: area.minY + bar.top, width: 3, height: bar.length),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    private func draw(_ part: Part) {
        let lit = part.part.target != .none && hover == .button(part.part.target)
        var x = part.rect.minX
        func word(_ text: NSAttributedString) {
            text.draw(at: CGPoint(x: x, y: part.rect.minY + (part.rect.height - text.size().height) / 2))
        }
        if part.keyWidth > 0 {
            let key = CGRect(x: x, y: part.rect.minY, width: part.keyWidth + 2 * CorrectionLayout.keyPadding,
                             height: part.rect.height)
            (lit ? theme.text.nsColor : grey).setStroke()
            NSBezierPath(roundedRect: key.insetBy(dx: 0.5, dy: 2.5), xRadius: 4, yRadius: 4).stroke()
            x += CorrectionLayout.keyPadding
            word(rowText(part.part.key, theme.text.nsColor))
            x = key.maxX + CorrectionLayout.labelGap
        }
        // A notice that is the whole window reads as text, the row's words as hints.
        if part.labelWidth > 0 {
            let text = rowText(part.part.label, lit || shown.shownText.isEmpty ? theme.text.nsColor : grey)
            if part.wraps { text.draw(with: part.rect, options: Self.wrapping) } else { word(text) }
        }
    }

    // MARK: Mouse

    func hit(at point: CGPoint) -> Hit? {
        if let part = row.first(where: { $0.part.target != .none && $0.rect.contains(point) }) {
            return .button(part.part.target)
        }
        guard storage.length > 0, textArea.contains(point) else { return nil }
        let place = CGPoint(x: point.x - textArea.minX, y: point.y - textArea.minY + scroll)
        let glyph = manager.glyphIndex(for: place, in: container)
        let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
        guard box.contains(place) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        guard let run = shown.runs.first(where: { NSLocationInRange(index, $0.range) }), run.change >= 0 else { return nil }
        return .change(run.change)
    }

    /// The middle of a button, or of a change's first box: for tests and the screen reader.
    func rect(of hit: Hit) -> CGRect? {
        switch hit {
        case .button(let target): return row.first { $0.part.target == target }?.rect
        case .change(let change):
            return boxes(of: change).first?.offsetBy(dx: textArea.minX, dy: textArea.minY - scroll)
        }
    }

    private func hover(_ event: NSEvent) {
        let next = hit(at: convert(event.locationInWindow, from: nil))
        (next == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        guard next != hover else { return }
        hover = next
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) { hover(event) }
    override func mouseEntered(with event: NSEvent) { hover(event) }
    override func mouseExited(with event: NSEvent) {
        hover = nil
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) { pressed = hit(at: convert(event.locationInWindow, from: nil)) }
    override func mouseUp(with event: NSEvent) {
        let released = hit(at: convert(event.locationInWindow, from: nil))
        let down = pressed
        pressed = nil
        if let released, released == down { onHit?(released) }
    }
    override func scrollWheel(with event: NSEvent) {
        let step = event.hasPreciseScrollingDeltas ? 1 : CorrectionLayout.wheelStep
        scrollText(by: -event.scrollingDeltaY * step)
    }

    func scrollText(by distance: CGFloat) {
        guard let layout else { return }
        let next = layout.scroll(scroll + distance)
        guard next != scroll else { return }
        scroll = next
        needsDisplay = true
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any]? {
        var children: [Any] = []
        func add(_ role: NSAccessibility.Role, _ label: String, _ rect: CGRect, _ hit: Hit?, value: Any? = nil) {
            let element = CorrectionElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(role)
            element.setAccessibilityLabel(label)
            element.setAccessibilityValue(value)
            element.setAccessibilityFrameInParentSpace(
                CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height))
            if let hit { element.press = { [weak self] in self?.onHit?(hit) } }
            children.append(element)
        }
        if !shown.shownText.isEmpty { add(.staticText, shown.shownText, textArea, nil, value: shown.shownText) }
        if !shown.canCopy, !shown.working {
            for (change, on) in shown.changesOn.enumerated() {
                if let rect = rect(of: .change(change)) {
                    add(.checkBox, shown.spoken(change: change), rect, .change(change), value: on ? 1 : 0)
                }
            }
        }
        for part in row {
            let words = part.part.label.isEmpty ? part.part.key : part.part.label
            let isButton = part.part.target != .none
            add(isButton ? .button : .staticText, isButton ? words : "\(part.part.key) \(words)".trimmingCharacters(in: .whitespaces),
                part.rect, isButton ? .button(part.part.target) : nil)
        }
        return children
    }
}

private final class CorrectionElement: NSAccessibilityElement {
    var press: (@MainActor () -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        MainActor.assumeIsolated { press() }
        return true
    }
}

/// A panel that never takes the focus.
private final class CorrectionNSPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        worksWhenModal = true
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = .floating
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
