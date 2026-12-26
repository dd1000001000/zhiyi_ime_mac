// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Between the service's 改错 and its window (CorrectionPanel, or the stand-in of the typing check).

import AppKit
import ZhiyiBridge

extension CorrectionLimits {
    init(_ limits: ZYBCorrectionLimits) {
        self.init(enabled: limits.enabled.boolValue, maxChars: limits.maxChars, sentenceChars: limits.sentenceChars,
                  beforeChars: limits.beforeChars, afterChars: limits.afterChars)
    }
}

extension CorrectionContent {
    init(_ view: ZYBCorrectionView) {
        self.init()
        shownText = view.shownText
        runs = view.runs.map {
            CorrectionRun(range: $0.range, kind: CorrectionRun.Kind(rawValue: $0.kind.rawValue) ?? .plain, change: $0.change)
        }
        changesOn = view.changesOn.map(\.boolValue)
        current = view.current
        revealCurrent = view.revealCurrent
        working = view.notice == .working || view.notice == .loading
        notice = view.noticeText
        canApply = view.canApply
        canCopy = view.canCopy
        correctedText = view.correctedText
        messageSeconds = view.messageSeconds
        let words = view.labels
        labels = CorrectionLabels(apply: words.apply, cancel: words.cancel, copy: words.buttonCopy, skipOne: words.skipOne,
                                  skipThis: words.skipThis, restoreThis: words.restoreThis, select: words.select,
                                  space: words.space)
    }
}

@MainActor
final class BridgeCorrectionPanel: NSObject, ZYBCorrectionPanel {
    private let window: any CorrectionWindow

    init(window: any CorrectionWindow, service: ZYBService) {
        self.window = window
        super.init()
        window.onToggle = { [weak service] change in service?.correctionPanelToggled(change: change) }
        window.onApply = { [weak service] in service?.correctionPanelApply() }
        window.onClose = { [weak service] in service?.correctionPanelClosed() }
    }

    func openCorrection(at place: ZYBCorrectionPlace) {
        window.open(at: place.textRect, windowLevel: place.windowLevel)
    }
    func showCorrection(_ view: ZYBCorrectionView) { window.show(CorrectionContent(view)) }
    func hideCorrection() { window.hide() }
}
