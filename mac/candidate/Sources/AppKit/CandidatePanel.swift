// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The candidate window: one non-activating NSPanel, created once and reused by every input
// session of the input method process. It never becomes the key or main window and never
// activates the process, so the application being typed in keeps the focus.
//
// All layout and placement rules are in Sources/Layout (pure and unit tested); this class only
// owns the window, asks AppKit for the screens and the caret, and applies the results.

import AppKit
import Foundation

@MainActor
final class CandidatePanel: NSPanel {
    /// The one candidate window of the process.
    static let shared = CandidatePanel()

    /// A candidate was clicked (`CandidateRow.index`, the position on the page).
    var onCandidateSelected: ((Int) -> Void)?
    /// The pointer is over a candidate (its index) or no longer over one (nil).
    var onCandidateHovered: ((Int?) -> Void)?
    /// A page button was clicked.
    var onPageRequested: ((CandidatePageDirection) -> Void)?
    /// Issue #69: a cell of the expanded panel after the page was clicked (its global index; the
    /// page's own candidates come through `onCandidateSelected`).
    var onGlobalCandidateSelected: ((Int) -> Void)?
    /// Issue #69: the panel's button was clicked (open / close), or the wheel stepped over the open
    /// panel (step next / previous).
    var onExpandedPanelAction: ((ExpandedPanelAction) -> Void)?

    /// 混输: a group of the sentence was clicked (its place in `CandidateMixedView.groups`). Without a
    /// handler a click on the sentence does nothing.
    var onMixedGroupSelected: ((Int) -> Void)?

    private let panelView = CandidatePanelView(frame: .zero)
    /// The content view of the window: the material behind `panelView`, made once.
    private let backdrop: PanelBackdrop
    private let measurer = AppKitTextMeasurer()
    /// What the system says about transparency and contrast; tests give their own.
    var displayOptions: () -> DisplayOptions = { DisplayOptionsObserver.current() }
    private var displayObserver: DisplayOptionsObserver?
    /// Whether the system's appearance is dark, for a style that follows it; tests give their own.
    var systemIsDark: () -> Bool = { AppearanceObserver.systemIsDark() }
    private var appearanceObserver: AppearanceObserver?
    /// What the window is drawn on now (`DisplayOptions.surface` at the last layout).
    private(set) var surface = PanelSurface.opaque

    /// Around the decoding and the first drawing of a skin's pictures; the input method connects
    /// it to the engine's crash guard before the first `configure`.
    var skinCrashGuard = SkinCrashGuard()
    private var skinPictures: SkinPictures?
    /// The skin drawn now: nil without one, and under "Increase contrast".
    private(set) var drawnSkin: SkinLook?
    private let skinOverlays = SkinOverlays()

    private(set) var style = CandidateStyle()
    private var catalog = ThemeCatalog()
    private(set) var layout = CandidateWindowLayout()

    private var input = CandidateWindowInput(page: CandidatePageInput())
    /// What the window keeps between frames: the translations' lines, the open panel's size.
    private var memory = CandidateWindowMemory()
    private var placement = CandidatePlacementTracker()
    /// Where the caret was when the window was last shown or moved, in screen coordinates.
    private var lastCaretRect: CGRect?
    /// The screen width the current layout was made for (see `currentScreenWidth`).
    private var layoutScreenWidthUsed: CGFloat = 0
    private var emphasisGeneration = 0
    private var previousPreedit: PreeditInput?
    /// 混输: the marks of changed words, and which of their timers counts.
    private var mixedMarks = CandidateMixedMarks()
    private var mixedMarksGeneration = 0

    private init() {
        backdrop = PanelBackdrop(content: panelView)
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
        acceptsMouseMovedEvents = true
        isMovableByWindowBackground = false
        animationBehavior = .none
        // `.transient`, not `.stationary`: a stationary window was lost from other full screen Spaces
        // when one of them closed (macOS 27), and showing it again did not bring it back; the
        // candidates were then missing over a full screen application.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        level = .floating

        self.contentView = backdrop
        panelView.onCandidateClicked = { [weak self] index in self?.onCandidateSelected?(index) }
        panelView.onPageRequested = { [weak self] direction in self?.onPageRequested?(direction) }
        panelView.onGlobalCandidateClicked = { [weak self] index in self?.onGlobalCandidateSelected?(index) }
        panelView.onExpandedPanelAction = { [weak self] action in self?.onExpandedPanelAction?(action) }
        panelView.onMixedGroupClicked = { [weak self] group in self?.onMixedGroupSelected?(group) }
        panelView.onHoverChanged = { [weak self] index in self?.onCandidateHovered?(index) }
        // "Reduce transparency" and "Increase contrast" change the window while it shows, without a restart.
        displayObserver = DisplayOptionsObserver { [weak self] _ in self?.relayout() }
        // The system turned light or dark: a style that follows it changes with it.
        appearanceObserver = AppearanceObserver { [weak self] in
            guard let self, self.style.followSystem else { return }
            self.relayout()
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The theme as the user chose it (following the system if they said so), before the glass or
    /// the system colours: the mode indicator takes its look from it.
    var configuredLook: Theme {
        Theme(style: style, catalog: catalog, systemIsDark: style.followSystem && systemIsDark())
    }

    // MARK: Configuration

    /// Applies the style (fonts, spacing, theme name) and the colour schemes. Called when the
    /// configuration changes; redraws if the window is showing.
    func configure(style: CandidateStyle, catalog: ThemeCatalog) {
        self.style = style
        self.catalog = catalog
        loadSkinPictures()
        relayout()
    }

    /// The pictures are decoded here, when the skin is taken, so that no key press waits for them.
    private func loadSkinPictures() {
        let wanted = style.skin.map(SkinPictures.Key.init)
        if wanted != skinPictures?.key {
            skinPictures = style.skin.map { SkinPictures($0, crashGuard: skinCrashGuard) }
        }
        skinOverlays.invalidate()  // colours, shadow and placement may have changed
    }

    // MARK: Content

    /// Sets what the window shows. Resizes the window, and moves it when it is visible so
    /// that it stays by the caret. Nothing is shown until `show(caretRect:clientWindowLevel:)`.
    ///
    /// `pageCurrent` / `pageTotal` are the page numbers of the engine (1 and 1 when unknown).
    /// `expanded`: the expanded panel as the engine describes it (issue #69); nil without one.
    /// `mixed`: the line of 混输 (`page` holds the words of its group, or nothing); while it is open
    /// `preedit` is not drawn. `mixedTexts`: the words of its hint row.
    func update(page: CandidatePageInput, pageCurrent: Int = 1, pageTotal: Int = 1,
                preedit: PreeditInput? = nil, letterLabels: Bool = false, auxError: Bool = false,
                expanded: ExpandedPanelInput? = nil, mixed: CandidateMixedView? = nil,
                mixedTexts: CandidateMixedTexts = CandidateMixedTexts()) {
        // A cursor that moved inside an unchanged preedit shows in its accent colour for a moment.
        if let preedit, let previous = previousPreedit, previous.text == preedit.text,
           previous.cursor != preedit.cursor {
            emphasizeCursor()
        } else if preedit?.text != previousPreedit?.text {
            emphasisGeneration += 1
            panelView.cursorEmphasized = false
        }
        previousPreedit = preedit

        panelView.updateSparkle(items: page.items)
        input = CandidateWindowInput(page: page, pageCurrent: pageCurrent, pageTotal: pageTotal,
                                     preedit: preedit, letterLabels: letterLabels, auxError: auxError,
                                     expanded: expanded)
        input.mixed = markChangedWords(mixed.flatMap { $0.open ? $0 : nil })
        input.mixedTexts = mixedTexts
        relayout()
    }

    /// The changed words are marked for a moment.
    private func markChangedWords(_ view: CandidateMixedView?) -> CandidateMixedView? {
        let (shown, restart) = mixedMarks.show(view)
        guard restart else { return shown }
        mixedMarksGeneration += 1
        guard let shown, !shown.changed.isEmpty else { return shown }
        let generation = mixedMarksGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(style.mixedChangedMilliseconds)) { [weak self] in
            guard let self, self.mixedMarksGeneration == generation else { return }
            self.mixedMarks.expire()
            self.input.mixed?.changed = []
            self.relayout()
        }
        return shown
    }

    /// Screen readers: the window's name is the sentence of 混输.
    private func nameWindow(_ name: String?) {
        if accessibilityLabel() != name { setAccessibilityLabel(name) }
    }

    private func emphasizeCursor() {
        emphasisGeneration += 1
        let generation = emphasisGeneration
        panelView.cursorEmphasized = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(160)) { [weak self] in
            guard let self, self.emphasisGeneration == generation else { return }
            self.panelView.cursorEmphasized = false
        }
    }

    private func relayout() {
        var effectiveInput = input
        let width = currentScreenWidth()
        layoutScreenWidthUsed = width
        effectiveInput.screenWidth = width
        // Glass, or exactly the opaque drawing of the Windows build. The glass window takes the
        // appearance of the theme (the system's would give a light theme the dark material in a dark
        // system); the opaque one the system's, as before, and the "Increase contrast" colours with it.
        let options = displayOptions()
        let skinPass = SkinPass(look: configuredLook, style: style, options: options, pictures: skinPictures)
        surface = skinPass.surface
        drawnSkin = skinPass.skin
        let configuredTheme = skinPass.theme
        effectiveInput.preeditIcon = skinPass.preeditIcon
        // The system's shadow is that of the window's pixels; a skin draws its own.
        hasShadow = drawnSkin == nil
        let wanted = surface == .glass ? PanelBackdrop.appearance(for: configuredTheme) : nil
        if appearance?.name != wanted?.name { appearance = wanted }
        let palette = options.increaseContrast
            ? HighContrastPalette.systemColors(appearance: effectiveAppearance) : nil
        let theme = configuredTheme.forRendering(highContrast: palette)
        memory.prepare(&effectiveInput, style: style)
        layout = calculateCandidateWindowLayout(effectiveInput, style: style, theme: theme,
                                                measurer: measurer)
        // The expanded panel just opened: as many grid rows as fit by the caret (at least two),
        // then laid out again with them. Its width stays from now on.
        if memory.record(layout, fitGridRows: { [self] in fittedGridRows($0) }) {
            memory.prepare(&effectiveInput, style: style)
            layout = calculateCandidateWindowLayout(effectiveInput, style: style, theme: theme,
                                                    measurer: measurer)
            _ = memory.record(layout, fitGridRows: { $0.gridRows })
        }
        backdrop.apply(surface: surface,
                       radius: style.skinApplied ? layout.config.roundCornerEx : PanelGlass.cornerRadius)
        panelView.surface = surface
        panelView.apply(layout: layout, theme: theme, style: style, skin: drawnSkin, pictures: skinPictures)

        nameWindow(layout.mixed?.sentence)

        let size = layout.size
        if isVisible, let caret = lastCaretRect, let origin = placementOrigin(for: caret, size: size) {
            setFrame(CGRect(origin: origin, size: size), display: true)
        } else {
            setContentSize(size)
        }
        invalidateShadow()
        updateSkinOverlays()
    }

    /// The shadow and the decorations of a skin, around the visible window.
    private func updateSkinOverlays() {
        let frames = screens()
        guard isVisible, let skin = drawnSkin, skin.hasOverlays, let pictures = skinPictures,
              let index = screenIndex(for: frame, in: frames) else {
            skinOverlays.hide()
            return
        }
        // Decorations under the Dock or the menu bar are not shown (Windows 1.8.2: the work area).
        skinOverlays.show(around: self, skin: skin, pictures: pictures,
                          scale: NSScreen.screens[index].backingScaleFactor,
                          monitor: NSScreen.screens[index].visibleFrame,
                          aboveCaret: placement.side == .above, caret: lastCaretRect,
                          cornerRadius: layout.config.roundCornerEx)
    }

    /// The star of a newly recommended word is playing its animation (for --selftest-window).
    var isSparkling: Bool { panelView.isSparkling }

    // MARK: Showing

    /// Shows the window by the caret. `caretRect` is in screen coordinates (the rectangle
    /// IMKTextInput gives, y upward); `clientWindowLevel` is the level of the window of the
    /// application being typed in: the panel goes one above it, and never below floating.
    func show(caretRect: CGRect, clientWindowLevel: Int) {
        level = NSWindow.Level(rawValue: max(clientWindowLevel + 1, NSWindow.Level.floating.rawValue))
        lastCaretRect = caretRect
        relayoutIfScreenWidthChanged()
        if let origin = placementOrigin(for: caretRect, size: layout.size) {
            setFrame(CGRect(origin: origin, size: layout.size), display: false)
        }
        nameWindow(layout.mixed?.sentence)
        orderFrontRegardless()
        panelView.needsDisplay = true
        updateSkinOverlays()
    }

    /// Moves a visible window to follow the caret.
    func move(toCaretRect caretRect: CGRect) {
        lastCaretRect = caretRect
        guard isVisible else { return }
        relayoutIfScreenWidthChanged()
        guard let origin = placementOrigin(for: caretRect, size: layout.size) else { return }
        setFrameOrigin(origin)
        updateSkinOverlays()
    }

    func hide() {
        skinOverlays.hide()
        orderOut(nil)
        memory.hidden()
        _ = markChangedWords(nil)
        nameWindow(nil)
    }

    /// Forgets above / below, for a new input context. Hiding the window does not do this: the
    /// window then comes back on the side it was on.
    func resetPlacement() {
        placement.reset()
        lastCaretRect = nil
    }

    // MARK: Screens

    private func screens() -> [CGRect] { NSScreen.screens.map(\.frame) }

    /// The areas of the screens the window may cover: not under the Dock or the menu bar, which
    /// are drawn above a floating panel.
    private func usableAreas() -> [CGRect] { NSScreen.screens.map(\.visibleFrame) }

    /// The width of the visible area of the screen the caret is on (the main screen without a
    /// caret), for the width limit of the layout.
    private func currentScreenWidth() -> CGFloat {
        let fallback = NSScreen.main?.visibleFrame.width ?? usableAreas().first?.width ?? 0
        guard let caret = lastCaretRect else { return fallback }
        return layoutScreenWidth(caretRect: caret, screens: screens(), usable: usableAreas(), fallback: fallback)
    }

    /// The grid rows of a panel that just opened that fit by the caret (`fitExpandedPanel`); the
    /// rows laid out when there is no caret yet.
    private func fittedGridRows(_ layout: CandidateWindowLayout) -> Int {
        guard let caret = lastCaretRect else { return layout.gridRows }
        return placement.fitExpandedRows(caretRect: caret, fullHeight: layout.size.height,
                                         rowPitch: layout.gridRowPitch, wanted: layout.gridRows,
                                         screens: screens(), usable: usableAreas()) ?? layout.gridRows
    }

    /// The caret moved to a screen of another width: the width limit of the layout changes.
    private func relayoutIfScreenWidthChanged() {
        if currentScreenWidth() != layoutScreenWidthUsed { relayout() }
    }

    private func placementOrigin(for caretRect: CGRect, size: CGSize) -> CGPoint? {
        let frames = screens()
        let scale = screenIndex(for: caretRect, in: frames).map { NSScreen.screens[$0].backingScaleFactor } ?? 1
        // The open expanded panel keeps its side: it grows away from the caret instead.
        return placement.place(caretRect: caretRect, size: size, screens: frames, usable: usableAreas(),
                               pixelScale: scale, keepSide: layout.expandedOpen)?.origin
    }
}
