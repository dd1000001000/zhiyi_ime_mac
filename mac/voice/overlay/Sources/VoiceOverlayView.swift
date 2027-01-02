// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Draws the voice bar and takes the clicks on its stop button. The drawing is that of render() and
// draw_microphone() in server/src/voice_overlay.cc (Windows 1.9.4), with Core Graphics and CoreText.

import AppKit
import CoreText
import Foundation

/// Everything the view draws, apart from the pointer's state which is its own.
struct VoiceOverlayContent: Equatable {
    var mode = VoiceOverlayMode.hidden
    var message = VoiceOverlayMessage.noSpeech
    /// In the place of the message's words, as one line ("" the words).
    var trouble = ""
    /// The levels as shown (smoothed), newest last.
    var levels = [Float](repeating: 0, count: voiceOverlayLevelCount)
    /// The whole text while speaking, as one line ("" none). While recognizing: the plugin's text
    /// that is kept.
    var partial = ""
    /// Listening: the seconds until the recording ends by itself (nil: not shown).
    var timeLeft: Int?
    /// A plugin recognizing.
    var wait: VoiceOverlayWait?
    /// The animation's time in seconds.
    var phase: Double = 0
    /// nil: light or dark by the view's appearance.
    var theme: VoiceOverlayPalette?
    var language = VoiceOverlayLanguage.simplified
    var fontFamily = ""

    /// English or Simplified (the tests' switch); `language` says which table.
    var english: Bool {
        get { language == .english }
        set { language = newValue ? .english : .simplified }
    }
}

/// The font of the bar and the width of a line of it.
struct VoiceOverlayType {
    let font: CTFont
    let language: VoiceOverlayLanguage
    var english: Bool { language == .english }

    init(fontFamily: String, english: Bool) {
        self.init(fontFamily: fontFamily, language: english ? .english : .simplified)
    }

    init(fontFamily: String, language: VoiceOverlayLanguage) {
        let size = VoiceOverlayMetrics.textSize
        var chosen = NSFont.systemFont(ofSize: size)
        // A family that is not installed (the configuration's Windows face) keeps the system font.
        if !fontFamily.isEmpty,
           let named = NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: fontFamily]), size: size),
           named.familyName == fontFamily {
            chosen = named
        }
        font = chosen as CTFont
        self.language = language
    }

    func line(_ text: String, color: CGColor) -> CTLine {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        // Chinese glyph forms for Chinese text, whatever the system's other languages are.
        // Traditional text in Traditional forms (Windows: Microsoft JhengHei UI and zh-tw).
        if let tag = language.textLanguage {
            attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = tag
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    func width(_ text: String) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line(text, color: .black), nil, nil, nil))
    }

    /// The baseline that centres the font's line on `middle` (y down). It does not move when an
    /// emoji or another fallback font comes into the text.
    func baseline(middle: CGFloat) -> CGFloat {
        (middle + (CTFontGetAscent(font) - CTFontGetDescent(font)) / 2).rounded()
    }
}

func voiceOverlayColor(_ bgr: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(bgr & 0xff) / 255, green: CGFloat((bgr >> 8) & 0xff) / 255,
            blue: CGFloat((bgr >> 16) & 0xff) / 255, alpha: alpha)
}

/// Channel-wise mix of two 0xBBGGRR colours, rounded to the nearest.
func voiceOverlayMix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
    var result: UInt32 = 0
    for shift: UInt32 in [0, 8, 16] {
        let x = Double((a >> shift) & 0xff), y = Double((b >> shift) & 0xff)
        result |= UInt32((x * (1 - amount) + y * amount).rounded()) << shift
    }
    return result
}

@MainActor
final class VoiceOverlayView: NSView {
    /// The stop button was clicked.
    var onStopClicked: (() -> Void)?

    private(set) var content = VoiceOverlayContent()
    private(set) var hover = false
    private(set) var pressed = false
    private var type = VoiceOverlayType(fontFamily: "", english: false)
    private var typeFamily = ""
    /// The text while speaking, the part of it that fits, and what it was fitted for.
    private var fittedFor = ""
    private(set) var fittedPartial = ""
    private var fittedRoom: CGFloat = -1

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    // The first click works although the window is never key.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The colours drawn with.
    var palette: VoiceOverlayPalette {
        if let theme = content.theme { return theme }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark ? .dark : .light
    }

    /// Takes the new content and returns the width the bar has for it.
    @discardableResult
    func apply(_ newContent: VoiceOverlayContent) -> CGFloat {
        if newContent.fontFamily != typeFamily || newContent.language != type.language {
            typeFamily = newContent.fontFamily
            type = VoiceOverlayType(fontFamily: newContent.fontFamily, language: newContent.language)
            fittedRoom = -1
        }
        if newContent.mode != content.mode { resetPointer() }
        content = newContent
        let width = barWidth
        fitPartial(width: width)
        needsDisplay = true
        return width
    }

    func resetPointer() {
        guard hover || pressed else { return }
        setHover(false)
        pressed = false
        needsDisplay = true
    }

    private var strings: VoiceOverlayStrings { .of(content.language) }

    /// "Recognizing", with a plugin also the seconds waited and its name.
    var recognizingLabel: String {
        guard let wait = content.wait else { return strings.recognizing }
        let measure = type
        return voiceOverlayRecognizingLabel(strings, seconds: wait.seconds, name: wait.name,
                                            room: VoiceOverlayMetrics.recognizingLabelRoom) { measure.width($0) }
    }

    /// The message's words, or the text given in their place, cut to its room.
    var messageText: String {
        if content.trouble.isEmpty { return strings.text(for: content.message) }
        let measure = type
        return voiceOverlayFittedMiddle(content.trouble, room: VoiceOverlayMetrics.troubleRoom) { measure.width($0) }
    }

    var barWidth: CGFloat {
        let textWidth: CGFloat
        switch content.mode {
        case .message: textWidth = type.width(messageText)
        case .recognizing where content.wait != nil: textWidth = type.width(recognizingLabel)
        default: textWidth = 0
        }
        return VoiceOverlayMetrics.width(mode: content.mode, hasPartial: !content.partial.isEmpty,
                                         textWidth: textWidth)
    }

    /// The room of the seconds left, the same for every number: that of "10" (0: they are not shown).
    var timeWidth: CGFloat {
        guard content.mode == .listening, content.timeLeft != nil else { return 0 }
        return type.width(strings.timeLeftText(seconds: 10)) + 2
    }

    // Fitted once per text, font and room, not every frame.
    private func fitPartial(width: CGFloat) {
        guard content.mode == .listening || content.mode == .recognizing, !content.partial.isEmpty else {
            fittedFor = ""
            fittedPartial = ""
            fittedRoom = -1
            return
        }
        let area = content.mode == .listening
            ? VoiceOverlayMetrics.partialText(width: width, timeWidth: timeWidth)
            : VoiceOverlayMetrics.keptText(width: width, labelWidth: type.width(recognizingLabel))
        let room = max(area.to - area.from, 0)
        if room == fittedRoom && content.partial.utf8.elementsEqual(fittedFor.utf8) { return }
        fittedFor = content.partial
        fittedRoom = room
        let measure = type
        fittedPartial = voiceOverlayFittedTail(content.partial, room: room) { measure.width($0) }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard content.mode != .hidden, let context = NSGraphicsContext.current?.cgContext else { return }
        let colors = palette
        let width = barWidth
        let height = VoiceOverlayMetrics.barHeight
        let middle = VoiceOverlayMetrics.middle

        context.saveGState()
        defer { context.restoreGState() }

        // The pill; its 1 point border is inside the window.
        let pill = CGRect(x: 0, y: 0, width: width, height: height)
        fill(context, roundedRect: pill, radius: height / 2, voiceOverlayColor(colors.background, alpha: 0.98))
        let inner = pill.insetBy(dx: 0.5, dy: 0.5)
        context.setStrokeColor(voiceOverlayColor(colors.border))
        context.setLineWidth(1)
        context.addPath(CGPath(roundedRect: inner, cornerWidth: inner.height / 2, cornerHeight: inner.height / 2,
                               transform: nil))
        context.strokePath()

        let microphone = VoiceOverlayMetrics.microphoneCenter
        let afterMicrophone = microphone.x + VoiceOverlayMetrics.button / 2
        switch content.mode {
        case .hidden:
            break
        case .listening:
            drawMicrophone(context, microphone, back: voiceOverlayColor(colors.accent),
                           fore: voiceOverlayColor(colors.accentText))
            let timeWidth = self.timeWidth
            if let seconds = content.timeLeft {
                let area = VoiceOverlayMetrics.timeText(width: width, timeWidth: timeWidth)
                drawText(context, strings.timeLeftText(seconds: seconds), from: area.from, to: area.to,
                         color: voiceOverlayColor(colors.text))
            }
            let bars = VoiceOverlayMetrics.waveBarRects(
                width: width, short: !content.partial.isEmpty || content.timeLeft != nil, levels: content.levels)
            for bar in bars {
                fill(context, roundedRect: bar, radius: 1.5, voiceOverlayColor(colors.accent, alpha: 0.9))
            }
            if !content.partial.isEmpty {
                let area = VoiceOverlayMetrics.partialText(width: width, timeWidth: timeWidth)
                drawText(context, fittedPartial, from: area.from, to: area.to, color: voiceOverlayColor(colors.text))
            }
            drawStopButton(context, VoiceOverlayMetrics.stopCenter(width: width), colors)
        case .recognizing:
            // The microphone breathes; "Recognizing" with three dots going up and down.
            let pulse = CGFloat(0.65 + 0.35 * sin(content.phase * 6))
            drawMicrophone(context, microphone, back: voiceOverlayColor(colors.accent, alpha: pulse),
                           fore: voiceOverlayColor(colors.accentText))
            let from = afterMicrophone + 14
            let label = recognizingLabel
            let labelWidth = type.width(label)
            drawText(context, label, from: from, to: from + labelWidth + 2, color: voiceOverlayColor(colors.text))
            context.setFillColor(voiceOverlayColor(colors.commentText))
            for i in 0..<3 {
                let lift = CGFloat(3 * sin(content.phase * 7 - Double(i) * 0.9))
                let center = CGPoint(x: from + labelWidth + 9 + CGFloat(i) * 8, y: middle + 1 - max(0, lift))
                context.fillEllipse(in: CGRect(x: center.x - 2.2, y: center.y - 2.2, width: 4.4, height: 4.4))
            }
            if !content.partial.isEmpty {
                let area = VoiceOverlayMetrics.keptText(width: width, labelWidth: labelWidth)
                if area.to > area.from {
                    drawText(context, fittedPartial, from: area.from, to: area.to,
                             color: voiceOverlayColor(colors.commentText))
                }
            }
        case .message:
            drawMicrophone(context, microphone,
                           back: voiceOverlayColor(voiceOverlayMix(colors.background, colors.text, 0.10)),
                           fore: voiceOverlayColor(colors.commentText))
            let area = VoiceOverlayMetrics.messageText(width: width)
            drawText(context, messageText, from: area.from, to: area.to,
                     color: voiceOverlayColor(colors.text))
        }
    }

    private func fill(_ context: CGContext, roundedRect rect: CGRect, radius: CGFloat, _ color: CGColor) {
        let corner = min(radius, rect.width / 2, rect.height / 2)
        context.setFillColor(color)
        context.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.fillPath()
    }

    /// One line from `from`, clipped at `to` (a point of slack for the rounding of the width).
    private func drawText(_ context: CGContext, _ text: String, from: CGFloat, to: CGFloat, color: CGColor) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(x: from - 1, y: 0, width: to - from + 2, height: VoiceOverlayMetrics.barHeight))
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: from, y: type.baseline(middle: VoiceOverlayMetrics.middle))
        CTLineDraw(type.line(text, color: color), context)
    }

    /// A microphone drawn in a filled circle: a capsule, its holder and a stand.
    private func drawMicrophone(_ context: CGContext, _ c: CGPoint, back: CGColor, fore: CGColor) {
        let radius = VoiceOverlayMetrics.button / 2
        context.setFillColor(back)
        context.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        fill(context, roundedRect: CGRect(x: c.x - 3.2, y: c.y - 9, width: 6.4, height: 11.5), radius: 3.2, fore)
        context.setStrokeColor(fore)
        context.setLineWidth(1.6)
        // The lower half circle, from the left end through the bottom to the right end (y down:
        // decreasing angles from 180 to 0 degrees pass 90, which points down).
        context.addArc(center: CGPoint(x: c.x, y: c.y - 2), radius: 6.5, startAngle: .pi, endAngle: 0, clockwise: true)
        context.strokePath()
        context.move(to: CGPoint(x: c.x, y: c.y + 4.5))
        context.addLine(to: CGPoint(x: c.x, y: c.y + 8))
        context.move(to: CGPoint(x: c.x - 3.5, y: c.y + 8))
        context.addLine(to: CGPoint(x: c.x + 3.5, y: c.y + 8))
        context.strokePath()
    }

    /// A square in a circle.
    private func drawStopButton(_ context: CGContext, _ c: CGPoint, _ colors: VoiceOverlayPalette) {
        let radius = VoiceOverlayMetrics.button / 2
        let amount = pressed ? 0.24 : hover ? 0.16 : 0.08
        context.setFillColor(voiceOverlayColor(voiceOverlayMix(colors.background, colors.text, amount)))
        context.fillEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
        fill(context, roundedRect: CGRect(x: c.x - 5.5, y: c.y - 5.5, width: 11, height: 11), radius: 2,
             voiceOverlayColor(colors.text))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Pointer

    private func isOverStop(_ event: NSEvent) -> Bool {
        guard content.mode == .listening else { return false }
        return VoiceOverlayMetrics.isOverStop(convert(event.locationInWindow, from: nil), width: barWidth)
    }

    private func setHover(_ now: Bool) {
        guard now != hover else { return }
        hover = now
        needsDisplay = true
        (now ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseEntered(with event: NSEvent) { setHover(isOverStop(event)) }
    override func mouseMoved(with event: NSEvent) { setHover(isOverStop(event)) }

    override func mouseExited(with event: NSEvent) {
        setHover(false)
        if pressed {
            pressed = false
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        pressed = isOverStop(event)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let clicked = pressed && isOverStop(event)
        pressed = false
        needsDisplay = true
        if clicked { onStopClicked?() }
    }
}
