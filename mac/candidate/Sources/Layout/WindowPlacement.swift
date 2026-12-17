// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where the candidate window goes: below the text caret, above it when there is no room below,
// kept on the screen. Port of ui/src/window_position.cc (without its DPI conversions).
//
// All rectangles here are in AppKit screen coordinates: the origin is at the bottom left of the
// primary screen and y grows UPWARD. "Below the caret" therefore means a smaller y. Windows
// puts y downward; the rules are the same, mirrored. The rectangles are in points, and no
// scaling by a display's backing scale is done (a point is a point on every screen).

import CoreGraphics
import Foundation

enum CandidatePlacementSide: Equatable {
    case unset
    case below
    case above
}

struct CandidateWindowPlacement: Equatable {
    /// The bottom left corner of the window.
    var origin: CGPoint
    var side: CandidatePlacementSide
}

/// The gap between the caret and the window.
let candidateCaretGap: CGFloat = 4

/// The origin of a `size` window that is as close as possible to (`x`, `y`) and inside
/// `bounds`. A window larger than the bounds is put at the left / bottom edge. A negative size
/// counts as zero.
func clampWindowOrigin(x: CGFloat, y: CGFloat, size: CGSize, bounds: CGRect) -> CGPoint {
    let width = max(size.width, 0), height = max(size.height, 0)
    let maximumX = max(bounds.minX, bounds.maxX - width)
    let maximumY = max(bounds.minY, bounds.maxY - height)
    return CGPoint(x: max(bounds.minX, min(x, maximumX)), y: max(bounds.minY, min(y, maximumY)))
}

/// Chooses the side and the position of a `size` window for `caretRect` on the screen `bounds`.
///
/// `previousSide` is the side chosen last time for this caret: it is kept while the window still
/// fits there, so that a caret that moves by a pixel, or a window that gets taller or shorter
/// while typing, does not make the window jump between above and below. With no previous side,
/// below is preferred; if neither side fits, the side with more room is used and the window is
/// clamped to the screen. `pixelScale` snaps the result to whole device pixels (2 on a Retina
/// screen); 0 or 1 snaps to whole points. `keepSide` (issue #69, the expanded panel while open):
/// a side already chosen stays even when the window does not fit there; it is then held inside
/// the bounds.
func calculateCandidateWindowPlacement(caretRect: CGRect, size: CGSize, caretGap: CGFloat = candidateCaretGap,
                                       bounds: CGRect, previousSide: CandidatePlacementSide,
                                       pixelScale: CGFloat = 1, keepSide: Bool = false) -> CandidateWindowPlacement {
    let width = max(0, size.width), height = max(0, size.height)
    let gap = max(0, caretGap)
    let scale = pixelScale >= 1 ? pixelScale : 1
    func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    let caret = caretRect.standardized
    // The window's lower edge when it is below the caret, and when it is above it.
    let belowY = caret.minY - gap - height
    let aboveY = caret.maxY + gap
    let belowFits = belowY >= bounds.minY && belowY + height <= bounds.maxY
    let aboveFits = aboveY >= bounds.minY && aboveY + height <= bounds.maxY

    var side = previousSide
    switch side {
    case .unset:
        if belowFits {
            side = .below
        } else if aboveFits {
            side = .above
        } else {
            let roomBelow = max(0, caret.minY - gap - bounds.minY)
            let roomAbove = max(0, bounds.maxY - (caret.maxY + gap))
            side = roomBelow >= roomAbove ? .below : .above
        }
    case .below:
        if !keepSide && !belowFits && aboveFits { side = .above }
    case .above:
        if !keepSide && !aboveFits && belowFits { side = .below }
    }

    let requestedY = side == .above ? aboveY : belowY
    let origin = clampWindowOrigin(x: snap(caret.minX), y: snap(requestedY),
                                   size: CGSize(width: width, height: height), bounds: bounds)
    return CandidateWindowPlacement(origin: origin, side: side)
}

/// The index of the screen a rectangle belongs to: the one it overlaps most, else the nearest.
/// A caret has no width (and little height), so each side counts as at least one point. Nil when
/// there are no screens.
func screenIndex(for rect: CGRect, in screens: [CGRect]) -> Int? {
    guard !screens.isEmpty else { return nil }
    let standard = rect.standardized
    let target = CGRect(x: standard.minX, y: standard.minY,
                        width: max(standard.width, 1), height: max(standard.height, 1))
    var best: Int? = nil
    var bestArea: CGFloat = 0
    for (index, screen) in screens.enumerated() {
        let overlap = screen.intersection(target)
        let area = overlap.isNull ? 0 : overlap.width * overlap.height
        if area > bestArea {
            best = index
            bestArea = area
        }
    }
    if let best { return best }
    var nearest = 0
    var nearestDistance = CGFloat.greatestFiniteMagnitude
    for (index, screen) in screens.enumerated() {
        let dx = max(screen.minX - target.maxX, 0, target.minX - screen.maxX)
        let dy = max(screen.minY - target.maxY, 0, target.minY - screen.maxY)
        let distance = dx * dx + dy * dy
        if distance < nearestDistance {
            nearest = index
            nearestDistance = distance
        }
    }
    return nearest
}

/// The width of the screen a caret is on, for the candidate window's width limit; `fallback` when
/// there are no screens (or the width is not positive). The screen is chosen by its frame
/// (`screens`); the width is that of its usable area (`usable`, parallel to `screens`: the visible
/// frame, as Windows 1.8.2 takes the work area), or of the frame when `usable` is nil or of
/// another length.
func layoutScreenWidth(caretRect: CGRect, screens: [CGRect], usable: [CGRect]? = nil,
                       fallback: CGFloat) -> CGFloat {
    guard let index = screenIndex(for: caretRect, in: screens) else { return fallback }
    let area = (usable?.count == screens.count ? usable?[index] : nil) ?? screens[index]
    return area.width > 0 ? area.width : fallback
}

/// Issue #69: the grid rows of the expanded panel as it opens (fit_expanded_panel,
/// ui/src/window_position.cc). `fullHeight` is the window with `wanted` grid rows, each row
/// `rowPitch` of it. On the side the window is on (below the caret when unset) as many rows as fit,
/// at least `minRows`; only when `minRows` do not fit below the caret but fit above it does the
/// window go above. Above the caret it grows up, its bottom kept (y up: its origin stays).
func fitExpandedPanel(caretRect: CGRect, fullHeight: CGFloat, rowPitch: CGFloat, wanted: Int, minRows: Int,
                      caretGap: CGFloat = candidateCaretGap, bounds: CGRect,
                      side: CandidatePlacementSide) -> (gridRows: Int, side: CandidatePlacementSide) {
    let gap = max(0, caretGap)
    let caret = caretRect.standardized
    let least = min(max(minRows, 1), max(1, wanted))
    func height(_ rows: Int) -> CGFloat { fullHeight - CGFloat(wanted - rows) * max(0, rowPitch) }
    func fitsBelow(_ rows: Int) -> Bool { caret.minY - gap - height(rows) >= bounds.minY }
    func fitsAbove(_ rows: Int) -> Bool { caret.maxY + gap + height(rows) <= bounds.maxY }
    func mostRows(_ fits: (Int) -> Bool) -> Int {
        var rows = wanted
        while rows >= least {
            if fits(rows) { return rows }
            rows -= 1
        }
        return 0
    }
    if side == .above {
        let rows = mostRows(fitsAbove)
        return (rows > 0 ? rows : least, .above)
    }
    let below = mostRows(fitsBelow)
    if below > 0 { return (below, .below) }
    let above = mostRows(fitsAbove)
    if above > 0 { return (above, .above) }
    return (least, .below)
}

/// Where the short mode indicator ("中" / "英") goes: the same rules as the candidate window
/// (below the caret, above it when there is no room, kept on the screen) without a side memory.
/// `screens` are the frames (to find the caret's screen), `usable` the parallel usable areas as
/// for `CandidatePlacementTracker.place`. Nil when there are no screens.
func calculateIndicatorOrigin(caretRect: CGRect, size: CGSize, screens: [CGRect], usable: [CGRect]? = nil,
                              pixelScale: CGFloat = 1) -> CGPoint? {
    var tracker = CandidatePlacementTracker()
    return tracker.place(caretRect: caretRect, size: size, screens: screens, usable: usable,
                         pixelScale: pixelScale)?.origin
}

/// The memory of the placement between calls: the side chosen last time, and the screen it was
/// chosen on. It survives hiding the window and only ends with `reset()` (a new input context),
/// or when the caret moves to another screen.
struct CandidatePlacementTracker {
    private(set) var side = CandidatePlacementSide.unset
    private(set) var screen: Int? = nil

    mutating func reset() {
        side = .unset
        screen = nil
    }

    /// Places a `size` window for `caretRect`. `screens` are the screens' frames; nil when there
    /// are none (then the window is not moved).
    ///
    /// `usable` is parallel to `screens` and gives the part of each screen the window may cover
    /// (on macOS the visible frame: the Dock and the menu bar are drawn over a floating panel).
    /// The screen is chosen from `screens`; the side and the clamp use `usable[index]`. Nil, or an
    /// array of another length, means the whole frame.
    /// `keepSide`: the expanded panel is open, and does not jump to the other side.
    mutating func place(caretRect: CGRect, size: CGSize, screens: [CGRect], usable: [CGRect]? = nil,
                        pixelScale: CGFloat = 1, keepSide: Bool = false) -> CandidateWindowPlacement? {
        guard let bounds = bounds(caretRect: caretRect, screens: screens, usable: usable) else { return nil }
        let placement = calculateCandidateWindowPlacement(
            caretRect: caretRect, size: size, bounds: bounds, previousSide: side,
            pixelScale: pixelScale, keepSide: keepSide)
        side = placement.side
        return placement
    }

    /// Issue #69: how many grid rows the expanded panel shows as it opens (`fitExpandedPanel`), on
    /// the caret's screen; the side it settles on is remembered. Nil when there are no screens.
    mutating func fitExpandedRows(caretRect: CGRect, fullHeight: CGFloat, rowPitch: CGFloat, wanted: Int,
                                  screens: [CGRect], usable: [CGRect]? = nil) -> Int? {
        guard let bounds = bounds(caretRect: caretRect, screens: screens, usable: usable) else { return nil }
        let fit = fitExpandedPanel(caretRect: caretRect, fullHeight: fullHeight, rowPitch: rowPitch,
                                   wanted: wanted, minRows: ExpandedPanelLimits.minGridRows,
                                   bounds: bounds, side: side)
        side = fit.side
        return fit.gridRows
    }

    /// The area the window goes in for `caretRect`; a caret on another screen forgets the side.
    private mutating func bounds(caretRect: CGRect, screens: [CGRect], usable: [CGRect]?) -> CGRect? {
        guard let index = screenIndex(for: caretRect, in: screens) else { return nil }
        if screen != index {
            side = .unset
            screen = index
        }
        return (usable?.count == screens.count ? usable?[index] : nil) ?? screens[index]
    }
}

/// The caret rectangle of an input client. `IMKTextInput.attributes(forCharacterIndex:
/// lineHeightRectangle:)` returns a zero rectangle in some applications and at some positions
/// (an empty line, the end of the text): this asks again for the characters before the caret
/// until it gets a usable rectangle.
///
/// `rectForIndex` returns the rectangle for a character index (nil or a zero / non-finite
/// rectangle: unusable). At most `maximumLookBack` earlier characters are tried; the rectangle
/// of an earlier character is a position on the same line, so its right edge is returned for it
/// (the caret is after that character).
func resolveCaretRect(cursorIndex: Int, maximumLookBack: Int = 8,
                      rectForIndex: (Int) -> CGRect?) -> CGRect? {
    func usable(_ rect: CGRect?) -> CGRect? {
        guard let rect, rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite else { return nil }
        if rect.origin == .zero && rect.size == .zero { return nil }
        return rect
    }
    if let direct = usable(rectForIndex(cursorIndex)) { return direct }
    var index = cursorIndex - 1
    var tried = 0
    while index >= 0 && tried < maximumLookBack {
        if let rect = usable(rectForIndex(index)) {
            let standard = rect.standardized
            return CGRect(x: standard.maxX, y: standard.minY, width: 0, height: standard.height)
        }
        index -= 1
        tried += 1
    }
    return nil
}
