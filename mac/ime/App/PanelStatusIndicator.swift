// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The short "中" / "英" / "大写" by the caret when the state changes: the macOS stand-in for the
// Windows taskbar indicator. One small non-activating panel for the whole process, shown for about
// 0.8 seconds; a call while it shows replaces the text and restarts the time.
//
// It looks like the candidate window: the same glass (a material under a scrim of the theme's
// background colour, the appearance of the theme) and the colours of the chosen theme. With "Reduce
// transparency" or "Increase contrast" it is what it was before the glass: the window colour of the
// system at 95 % and a thin separator line. The options are read each time it shows.

import AppKit
import Foundation

@MainActor
final class PanelStatusIndicator: StatusIndicator {
    /// How long the text stays.
    static let displayDuration: TimeInterval = 0.8

    private let panel: IndicatorPanel
    private let backdrop: PanelBackdrop
    private let box: NSView
    private let label: NSTextField
    private var generation = 0
    /// The theme the user chose (the candidate window's) and the system's display options.
    private let look: @MainActor () -> Theme
    private let displayOptions: @MainActor () -> DisplayOptions

    init(look: @escaping @MainActor () -> Theme = { CandidatePanel.shared.configuredLook },
         displayOptions: @escaping @MainActor () -> DisplayOptions = { DisplayOptionsObserver.current() }) {
        self.look = look
        self.displayOptions = displayOptions
        label = NSTextField(labelWithString: "")
        label.font = NSFont.systemFont(ofSize: 16, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1

        box = NSView(frame: .zero)
        box.wantsLayer = true
        box.layer?.cornerRadius = Self.opaqueCornerRadius
        box.layer?.masksToBounds = true
        box.layer?.borderWidth = 0.5
        box.addSubview(label)

        // The container is made once; the material goes behind the box and away again with the options.
        backdrop = PanelBackdrop(content: box)
        panel = IndicatorPanel()
        panel.contentView = backdrop
    }

    /// The corner radius before the glass; the glass path has the candidate window's.
    private static let opaqueCornerRadius: CGFloat = 6

    func show(_ text: String, caretRect: CGRect, clientWindowLevel: Int) {
        generation += 1
        let current = generation

        label.stringValue = text
        let textSize = label.intrinsicContentSize
        let size = CGSize(width: ceil(max(textSize.width + 20, 36)), height: ceil(textSize.height + 12))
        label.frame = CGRect(x: 10, y: 6, width: size.width - 20, height: textSize.height)
        panel.setContentSize(size)
        applyLook()

        panel.level = NSWindow.Level(rawValue: max(clientWindowLevel + 1, NSWindow.Level.floating.rawValue))
        panel.setFrameOrigin(origin(for: caretRect, size: size))
        panel.orderFrontRegardless()

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.displayDuration) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    func hide() {
        generation += 1
        panel.orderOut(nil)
    }

    /// Glass (the theme's colours over the material) or the opaque look of before, by the display
    /// options of this moment. The appearance is the theme's on glass and the system's otherwise,
    /// and the colours of the opaque look follow it at the moment of showing.
    private func applyLook() {
        guard let layer = box.layer else { return }
        let surface = displayOptions().surface
        backdrop.apply(surface: surface)
        if surface == .glass {
            let theme = look()
            let glass = theme.forGlass()
            let wanted = PanelBackdrop.appearance(for: theme)
            if panel.appearance?.name != wanted?.name { panel.appearance = wanted }
            layer.cornerRadius = PanelGlass.windowRadius(.glass, configured: Self.opaqueCornerRadius)
            layer.backgroundColor = glass.background.nsColor.cgColor
            layer.borderColor = glass.border.nsColor.cgColor
            label.textColor = glass.text.nsColor
        } else {
            if panel.appearance != nil { panel.appearance = nil }
            layer.cornerRadius = Self.opaqueCornerRadius
            label.textColor = .labelColor
            panel.effectiveAppearance.performAsCurrentDrawingAppearance {
                layer.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.95).cgColor
                layer.borderColor = NSColor.separatorColor.cgColor
            }
        }
        panel.invalidateShadow()
    }

    /// Just below the caret line, left aligned with it; above it when there is no room below; by the
    /// pointer when the application gave no usable rectangle; kept inside the visible part of the
    /// screen. The rules are `calculateIndicatorOrigin` (mac/candidate, unit tested): this only
    /// supplies the screens.
    private func origin(for caretRect: CGRect, size: CGSize) -> CGPoint {
        let anchor = CaretFallback.resolved(caretRect).standardized
        let screens = NSScreen.screens
        let scale = screenIndex(for: anchor, in: screens.map(\.frame)).map { screens[$0].backingScaleFactor } ?? 1
        return calculateIndicatorOrigin(caretRect: anchor, size: size, screens: screens.map(\.frame),
                                        usable: screens.map(\.visibleFrame), pixelScale: scale)
            ?? CGPoint(x: anchor.minX, y: anchor.minY - size.height - candidateCaretGap)
    }
}

/// A panel that never takes the focus: the application being typed in keeps it.
private final class IndicatorPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        worksWhenModal = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        animationBehavior = .none
        // `.transient`, not `.stationary`: see CandidatePanel.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = .floating
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
