// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #69: the expanded candidate panel of the horizontal layout as the engine describes it, the
// two things the window can ask of it, and the numbers of its cells. Port of ExpandedCandidateView
// and ExpandedCellPlace (shared/include/cxxime/candidate.h), ExpandedPanelAction
// (shared/include/cxxime/ipc_protocol.h), the panel's limits (input_limits.h) and the part of
// shared/include/cxxime/expanded_cells.h the window needs to size a cell. The engine places the
// candidates (rows and spans); nothing here computes them again.
//
// One type for the adapter and the window: KeyOutput and CandidateWindowContent carry an
// `ExpandedPanelInput`, and a click or a wheel step comes back as an `ExpandedPanelAction`.

import Foundation

/// Where a cell of the expanded panel goes: its row (0: the page's row on top), its first column
/// and the columns it takes.
struct ExpandedCellPlace: Equatable {
    var row = 0
    var column = 0
    var span = 1

    init(row: Int = 0, column: Int = 0, span: Int = 1) {
        self.row = row
        self.column = column
        self.span = span
    }
}

/// The expanded panel as the window draws it (ExpandedCandidateView). Candidates are numbered by
/// their global index: the page shown is `row0Offset ..< gridOffset`, the candidates after it
/// follow. The rows flow: from `row0Offset` on, each row takes the candidates that fit in
/// `columns` cells, a long one taking several.
struct ExpandedPanelInput: Equatable {
    /// The engine's panel revision: equal revisions, equal views.
    var revision: UInt64 = 0
    /// The session's candidate revision when the view was made: a click on a cell sends it back,
    /// so that a list that changed in between is not picked from (0: any).
    var candidateRevision: UInt64 = 0
    /// The panel is on for this session (style.expand_on_down, horizontal, a window that draws it):
    /// the closed bar keeps the button's room, so its width does not change when `expandable`
    /// does (#81).
    var allowed = false
    /// Closed: Down (or the button) would open it; the bar shows the button.
    var expandable = false
    var open = false
    /// Cells per row (the page size, 1 - 10).
    var columns = 0
    /// The global index of row 0's first candidate (the page's offset).
    var row0Offset = 0
    /// The window's visible count (the page's candidates).
    var row0Count = 0
    /// The global index of the first candidate after the page.
    var gridOffset = 0
    /// The global index of the highlight; -1 for none.
    var highlighted = -1
    /// The global index of `cells[0]` (a row's first candidate).
    var firstIndex = 0
    /// The first row the engine wants on screen (0: row 0 on top).
    var scrollRow = 0
    /// Rows known so far (the scroll bar's length).
    var knownRows = 0
    /// The list may hold rows after `knownRows`.
    var hasMore = false
    /// At most `expandedCandidateCapacity` candidates from `firstIndex` on: text, comment,
    /// recommended, and in learning mode the gloss of the highlighted row's cells.
    var cells: [CandidateItem] = []
    /// `places[i]` is where `cells[i]` goes.
    var places: [ExpandedCellPlace] = []

    init() {}

    /// The row of the highlight; -1 when the panel is closed or the highlight is not among its
    /// cells (expanded_view_highlight_row). Learning mode shows the translations of this row only.
    var highlightRow: Int {
        guard open else { return -1 }
        let at = highlighted - firstIndex
        guard at >= 0, at < cells.count, at < places.count else { return -1 }
        return places[at].row
    }
}

/// What the window asks of the panel (ExpandedPanelAction; the raw values are the protocol's).
enum ExpandedPanelAction: UInt32, Equatable {
    /// The button while the panel is closed (as Down would).
    case open = 1
    /// The button while it is open (as the first Esc).
    case close = 2
    /// Wheel down: the next candidate (as Tab).
    case stepNext = 3
    /// Wheel up: the previous candidate (as Shift+Tab).
    case stepPrevious = 4
}

/// The panel's limits (shared/include/cxxime/input_limits.h).
enum ExpandedPanelLimits {
    /// The most candidates the grid gets at a time.
    static let candidateCapacity = 50
    /// Rows on screen, row 0 counted; the grid rows under row 0; the fewest grid rows the window
    /// shows when there is no room by the caret.
    static let visibleRows = 5
    static let visibleGridRows = visibleRows - 1
    static let minGridRows = 2
    /// The most cells of a row (kCandidateCapacity).
    static let maximumColumns = 10
}

/// One cell holds this many display units (three Chinese characters; expanded_cells.h).
let expandedCellUnits = 6

/// A comment counts at this percentage of the text size (the built-in look's comment font, 0.74).
let expandedHintPercent = 74

/// A comment character's advance in thousandths of an em at the text size, as the engine counts it
/// (expanded_hint_advance): printable ASCII as Microsoft YaHei UI draws it plus 50, the middle dot
/// the same, a pinyin vowel with a tone mark (and ü) as its plain vowel, anything else a full em.
/// The window checks its own font against these numbers (`expandedUnitWidth`).
func expandedHintAdvance(_ codePoint: UInt32) -> Int {
    let ascii: [Int] = [
        296, 313, 436, 638, 586, 890, 870, 256, 334, 334, 455, 742, 241, 433, 241, 427,
        586, 586, 586, 586, 586, 586, 586, 586, 586, 586, 241, 241, 742, 742, 742, 483,
        1031, 704, 627, 669, 762, 550, 531, 744, 773, 294, 396, 635, 513, 977, 813, 815,
        612, 815, 653, 577, 573, 747, 676, 1018, 645, 604, 620, 334, 416, 334, 742, 448,
        295, 553, 639, 501, 640, 567, 347, 640, 616, 266, 267, 544, 266, 937, 616, 636,
        639, 640, 382, 463, 373, 616, 525, 790, 507, 529, 492, 334, 269, 334, 742,
    ]
    let margin = 50
    var cp = codePoint
    switch cp {  // the tone marks of pinyin, and ü
    case 0x0101, 0x00E1, 0x01CE, 0x00E0: cp = 0x61  // a
    case 0x0113, 0x00E9, 0x011B, 0x00E8: cp = 0x65  // e
    case 0x012B, 0x00ED, 0x01D0, 0x00EC: cp = 0x69  // i
    case 0x014D, 0x00F3, 0x01D2, 0x00F2: cp = 0x6F  // o
    case 0x016B, 0x00FA, 0x01D4, 0x00F9, 0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC: cp = 0x75  // u
    case 0x00B7: return 241 + margin  // the middle dot of "shi · R"
    default: break
    }
    if cp >= 0x20 && cp <= 0x7E { return ascii[Int(cp - 0x20)] + margin }
    return 1000 + margin
}
