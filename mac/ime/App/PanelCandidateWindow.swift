// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The adapter's CandidateWindow over CandidatePanel (mac/candidate), the one non-activating panel
// of the process. The click handlers belong to one owner at a time (the adapter that is active):
// `setHandlers` replaces the previous owner's, `clearHandlers` removes them only for the owner that
// has them, so an adapter that lost the focus cannot take them away from the one that gained it.

import AppKit
import Foundation
import ZhiyiBridge

/// The window as AppEnvironment uses it: what the adapters need, and the settings' look. (A check
/// puts a made-up one in: Tests/voice/wiring.swift.)
@MainActor
protocol ConfigurableCandidateWindow: CandidateWindow {
    func configure(style: CandidateStyle, catalog: ThemeCatalog)
    /// The words of the line of 混输 in the language of the interface.
    func setMixedTexts(_ texts: CandidateMixedTexts)
}

extension ConfigurableCandidateWindow {
    func setMixedTexts(_ texts: CandidateMixedTexts) {}
}

@MainActor
final class PanelCandidateWindow: ConfigurableCandidateWindow {
    private let panel: CandidatePanel
    private weak var handlerOwner: AnyObject?
    private var shownCount = 0
    private var mixedTexts = CandidateMixedTexts()

    init(panel: CandidatePanel = .shared) {
        self.panel = panel
        // The engine's crash guard (a marker file) around the window's own work on a skin's
        // pictures: a process that dies in there starts the next time with them off.
        panel.skinCrashGuard = SkinCrashGuard(begin: { ZYBService.beginSkinImageUse($0) },
                                              end: { ZYBService.endSkinImageUse($0) })
    }

    /// Applies the style and the themes (a settings change redraws a visible window).
    func configure(style: CandidateStyle, catalog: ThemeCatalog) {
        panel.configure(style: style, catalog: catalog)
        shownCount = panel.layout.row0Count
    }

    func setMixedTexts(_ texts: CandidateMixedTexts) { mixedTexts = texts }

    var isVisible: Bool { panel.isVisible }

    var shownFrame: CGRect? { panel.isVisible ? panel.frame : nil }

    /// What the last `update` put on the window: the candidates of the page's row the layout kept
    /// (a horizontal layout can drop candidates that do not fit). With the expanded panel open it
    /// is still the page's row (row 0): the layout's rows then hold the grid's cells as well.
    var displayedCandidateCount: Int { shownCount }

    /// CandidatePanel draws the expanded panel (issue #69) and reports its cells, button and wheel.
    var supportsExpandedPanel: Bool { true }

    func update(_ content: CandidateWindowContent) {
        panel.update(page: content.page, pageCurrent: content.pageCurrent,
                     pageTotal: content.pageTotal, preedit: content.preedit,
                     letterLabels: content.letterLabels, auxError: content.auxError,
                     expanded: content.expanded, mixed: content.mixed, mixedTexts: mixedTexts)
        shownCount = panel.layout.row0Count
    }

    func show(caretRect: CGRect, clientWindowLevel: Int) {
        // No usable rectangle (a new field, an application that gives none): by the pointer, not
        // at the corner of the primary screen.
        let resolved = CaretFallback.resolved(caretRect)
        panel.show(caretRect: resolved, clientWindowLevel: clientWindowLevel)
        let f = panel.frame
        Log.geometry("show caret=\(caretRect.origin.x),\(caretRect.origin.y),\(caretRect.size.width),\(caretRect.size.height) used=\(resolved.origin.x),\(resolved.origin.y) frame=\(f.origin.x),\(f.origin.y),\(f.size.width),\(f.size.height) level=\(clientWindowLevel)")
    }

    func move(toCaretRect caretRect: CGRect) {
        panel.move(toCaretRect: caretRect)
        let f = panel.frame
        Log.geometry("move caret=\(caretRect.origin.x),\(caretRect.origin.y),\(caretRect.size.width),\(caretRect.size.height) frame=\(f.origin.x),\(f.origin.y),\(f.size.width),\(f.size.height)")
    }

    func hide() {
        panel.hide()
    }

    func resetPlacement() {
        panel.resetPlacement()
    }

    func setHandlers(owner: AnyObject,
                     onCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onPageRequested: @escaping @MainActor (CandidatePageDirection) -> Void,
                     onGlobalCandidateSelected: @escaping @MainActor (Int) -> Void,
                     onExpandedPanelAction: @escaping @MainActor (ExpandedPanelAction) -> Void) {
        handlerOwner = owner
        // The panel calls its closures on the main thread (AppKit events).
        panel.onCandidateSelected = { index in
            MainActor.assumeIsolated { onCandidateSelected(index) }
        }
        panel.onPageRequested = { direction in
            MainActor.assumeIsolated { onPageRequested(direction) }
        }
        panel.onGlobalCandidateSelected = { index in
            MainActor.assumeIsolated { onGlobalCandidateSelected(index) }
        }
        panel.onExpandedPanelAction = { action in
            MainActor.assumeIsolated { onExpandedPanelAction(action) }
        }
    }

    func clearHandlers(owner: AnyObject) {
        guard handlerOwner === owner else { return }
        handlerOwner = nil
        panel.onCandidateSelected = nil
        panel.onPageRequested = nil
        panel.onGlobalCandidateSelected = nil
        panel.onExpandedPanelAction = nil
    }
}
