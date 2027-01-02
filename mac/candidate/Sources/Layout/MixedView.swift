// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输, and a sentence whose words are being edited (issue #103, in every method): what the
// candidate window is told of the line being typed (MixedView,
// shared/include/cxxime/mixed_view.h), the words of its hint row, and how long the changed words
// stay marked. The window shows the line above the page of candidates, which are then the words of
// one group.

import Foundation

/// The line of 混输, or the sentence whose words are edited. Every position counts UTF-16 units of the text it is in.
struct CandidateMixedView: Equatable {
    struct Span: Equatable {
        var begin = 0
        var end = 0

        init(_ begin: Int = 0, _ end: Int = 0) {
            self.begin = begin
            self.end = end
        }

        var isEmpty: Bool { end <= begin }
        func contains(_ position: Int) -> Bool { begin <= position && position < end }
    }
    enum Hint: Equatable { case none, convert, converted, correcting }
    enum Notice: Equatable { case none, loading, notUsed, starting }

    /// There is a line. The window ignores a view that is not open.
    var open = false
    /// The session's candidate revision when the view was made: it goes with the page of that revision.
    var candidateRevision: UInt64 = 0
    /// The typed letters above the sentence; "" while nothing is converted.
    var keys = ""
    /// The letters of the focused group in `keys`.
    var focusedKeys = Span()
    /// The caret in `keys` while they are corrected.
    var keysCaret: Int?
    /// The letters, the sentence, or the sentence and new letters.
    var text = ""
    /// The caret in `text`; nil once it is converted.
    var caret: Int?
    /// The focused group in `text`; empty: none.
    var focus = Span()
    /// Where each group begins in `text`, in order. A long line breaks there first.
    var groups: [Int] = []
    /// A dotted line: the model is not sure.
    var unsure: [Span] = []
    /// A solid line: the user picked it.
    var fixed: [Span] = []
    /// Marked for a moment: the model has just changed it.
    var changed: [Span] = []
    /// `.none` while the words of a group are listed.
    var hint = Hint.none
    var notice = Notice.none
    /// The user's own model (a plugin) does not work, "⚠ name：why"; "" when it does. In the place of
    /// the notice, unless that is `.loading` or `.starting` (it is of the run before).
    var trouble = ""

    init() {}
}

/// The words of the hint row in the language of the interface ("mixed.*" of data/ui.*.json);
/// English for a word the table lacks.
struct CandidateMixedTexts: Equatable {
    var convert = "Convert"
    var commit = "Insert"
    var change = "Change word"
    var correct = "Fix letters"
    var letters = "Back to letters"
    var done = "Done"
    var cancel = "Cancel"
    var loading = "Waiting for the advanced model"
    var notUsed = "Advanced model not used this time"
    var starting = "The plugin is still starting"

    init() {}

    /// `lookup` gives the text of a key such as "mixed.hint_convert", or nil.
    init(lookup: (String) -> String?) {
        func take(_ key: String, _ text: inout String) {
            if let found = lookup("mixed." + key), !found.isEmpty { text = found }
        }
        take("hint_convert", &convert)
        take("hint_commit", &commit)
        take("hint_change", &change)
        take("hint_correct", &correct)
        take("hint_letters", &letters)
        take("hint_done", &done)
        take("hint_cancel", &cancel)
        take("notice_loading", &loading)
        take("notice_not_used", &notUsed)
        take("notice_starting", &starting)
    }
}

/// The marks of changed words show for a moment (CandidateWindow::set_mixed): the same marks again
/// do not start anew.
struct CandidateMixedMarks: Equatable {
    /// The marks as last given, shown or not.
    private var given: [CandidateMixedView.Span] = []
    private var over = true

    init() {}

    /// The view to draw. `restart`: other marks than before, so the time starts now (when there are
    /// any) or a running one is of no use.
    mutating func show(_ view: CandidateMixedView?) -> (view: CandidateMixedView?, restart: Bool) {
        let changed = view?.changed ?? []
        let restart = changed != given
        if restart {
            given = changed
            over = changed.isEmpty
        }
        var shown = view
        if over { shown?.changed = [] }
        return (shown, restart)
    }

    /// The time is up.
    mutating func expire() { over = true }
}
