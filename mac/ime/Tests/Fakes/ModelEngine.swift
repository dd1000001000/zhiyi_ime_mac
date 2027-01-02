// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A small model of the engine's side of the contract, for the tests that need the engine to react
// to a whole sequence of keys (the Shift tap, the fuzz test). It is NOT the real engine: it keeps
// only the behaviour the adapter relies on, as mac/ime/README.md ("Key model") describes
// it:
//   * letters build a composition; Space and 1..5 commit a candidate, Return commits the typed
//     text, Backspace and Esc edit it, PageUp / PageDown change the page;
//   * a Shift or Control tap (its key down, then its key up, with no other key between them, a
//     key-up of any non-modifier key code included) is recognised; a Shift tap switches between
//     Chinese and English and commits the typed text;
//   * VK_CAPITAL follows the lock bit;
//   * the lock bit of any other key synchronises the lock.

import Foundation

struct ModelEngine {
    var buffer = ""
    /// The preedit starts with an already converted non-BMP character ("😀"): tests UTF-16 offsets.
    var fancyPrefix = false
    var pageIndex = 0
    var highlighted = 0
    var revision: UInt64 = 1
    var ime = ImeStatus()
    /// The "Caps_Lock: clear" binding: turning the lock on resets a composition without
    /// committing anything.
    var capsClearsComposition = false

    /// The modifier key (VK_LSHIFT ...) whose down may still become a tap.
    var pendingTap: UInt32?
    private var modifiersDown: Set<UInt32> = []
    /// Every tap recognised, as the VK of the modifier.
    private(set) var taps: [UInt32] = []
    /// Everything this engine ever answered as text to insert.
    private(set) var commits: [String] = []

    static let pageSize = 5
    private static let prefixText = "\u{1F600}"

    var isComposing: Bool { !buffer.isEmpty }

    var preeditText: String { (fancyPrefix ? Self.prefixText : "") + buffer }

    var typedText: String { preeditText }

    func pageItems() -> [String] {
        guard isComposing else { return [] }
        let words = ["候选", "\u{1F600}", "字", "词", "e"]
        return (0..<Self.pageSize).map { "\(words[$0 % words.count])\(pageIndex * Self.pageSize + $0 + 1)\(buffer.count)" }
    }

    // MARK: Answers

    private mutating func answer(commit: String = "", eaten: Bool, result: EngineResult = .accepted,
                                 status: EngineStatus = .ok) -> KeyOutput {
        var out = KeyOutput()
        out.status = status
        out.result = result
        out.eaten = eaten
        out.commitText = commit
        out.imeStatus = ime
        if !commit.isEmpty { commits.append(commit) }
        out.composing = isComposing
        if isComposing {
            var units = PreeditUnits()
            units.text = preeditText
            units.cursor = preeditText.utf16.count
            units.convertedPrefix = fancyPrefix ? Self.prefixText.utf16.count : 0
            units.focusedStart = units.convertedPrefix
            units.focusedEnd = preeditText.utf16.count
            out.displayPreedit = units
            out.logicalPreedit = units
            var page = CandidatePage()
            let items = pageItems()
            page.input = CandidatePageInput(items: items.map { CandidateItem(text: $0) },
                                            highlighted: min(highlighted, items.count - 1))
            page.pageCurrent = pageIndex + 1
            page.pageTotal = 3
            out.page = page
        }
        out.candidateRevision = revision
        return out
    }

    private mutating func commitCandidate(_ index: Int) -> KeyOutput {
        let items = pageItems()
        guard index >= 0, index < items.count else { return answer(eaten: true, status: .processFailed) }
        let text = items[index]
        endComposition()
        return answer(commit: text, eaten: true, result: .committed)
    }

    private mutating func endComposition() {
        buffer = ""
        pageIndex = 0
        highlighted = 0
        revision += 1
    }

    // MARK: Requests

    mutating func process(_ key: EngineKey) -> KeyOutput {
        let vk = key.virtualKey
        if vk != VK.capital {
            ime.capsLock = key.modifiers.contains(.capsLock)
        }
        if vk == VK.capital {
            if !key.isKeyUp { ime.capsLock = key.modifiers.contains(.capsLock) }
            if !key.isKeyUp, ime.capsLock, capsClearsComposition, isComposing { endComposition() }
            return answer(eaten: true, result: .accepted)
        }
        if (VK.leftShift...VK.rightMenu).contains(vk) {
            return processModifier(vk, isUp: key.isKeyUp)
        }
        // Any other key code, a key up and VK.noKey included, ends a pending tap.
        pendingTap = nil
        if key.isKeyUp { return answer(eaten: false, result: .rejected) }

        let withoutLock = !key.modifiers.contains(.control) && !key.modifiers.contains(.alt)
        if !ime.chineseMode { return answer(eaten: false, result: .rejected) }
        if (0x41...0x5A).contains(vk) && withoutLock {
            guard let scalar = Unicode.Scalar(vk + 0x20) else { return answer(eaten: false) }
            buffer.append(Character(scalar))
            pageIndex = 0
            highlighted = 0
            revision += 1
            return answer(eaten: true)
        }
        guard isComposing else { return answer(eaten: false, result: .rejected) }
        guard withoutLock else { return answer(eaten: true, result: .rejected, status: .processFailed) }
        switch vk {
        case VK.space:
            return commitCandidate(highlighted)
        case 0x31...0x35:
            return commitCandidate(Int(vk) - 0x31)
        case VK.returnKey:
            let text = typedText
            endComposition()
            return answer(commit: text, eaten: true, result: .committed)
        case VK.back:
            buffer.removeLast()
            pageIndex = 0
            highlighted = 0
            revision += 1
            return answer(eaten: true)
        case VK.escape:
            endComposition()
            return answer(eaten: true)
        case VK.next:
            pageIndex = min(pageIndex + 1, 2)
            highlighted = 0
            revision += 1
            return answer(eaten: true)
        case VK.prior:
            pageIndex = max(pageIndex - 1, 0)
            highlighted = 0
            revision += 1
            return answer(eaten: true)
        case VK.down:
            highlighted = min(highlighted + 1, Self.pageSize - 1)
            return answer(eaten: true)
        case VK.up:
            highlighted = max(highlighted - 1, 0)
            return answer(eaten: true)
        case VK.left, VK.right, VK.home, VK.end:
            return answer(eaten: true)
        default:
            return answer(eaten: true, result: .rejected, status: .processFailed)
        }
    }

    private mutating func processModifier(_ vk: UInt32, isUp: Bool) -> KeyOutput {
        if !isUp {
            pendingTap = modifiersDown.isEmpty ? vk : nil
            modifiersDown.insert(vk)
            return answer(eaten: false, result: .rejected)
        }
        let isTap = pendingTap == vk
        pendingTap = nil
        modifiersDown.remove(vk)
        guard isTap else { return answer(eaten: false, result: .rejected) }
        taps.append(vk)
        if vk == VK.leftShift || vk == VK.rightShift {
            ime.chineseMode.toggle()
            let text = typedText
            let wasComposing = isComposing
            if wasComposing { endComposition() }
            return answer(commit: wasComposing ? text : "", eaten: false, result: .switchInputMode)
        }
        return answer(eaten: false, result: .rejected)
    }

    /// The engine forgets every modifier (a session that lost the focus).
    mutating func forgetModifiers() {
        modifiersDown.removeAll()
        pendingTap = nil
    }

    mutating func selectCandidate(index: Int, revision clicked: UInt64) -> KeyOutput {
        guard isComposing else { return answer(eaten: false) }
        if clicked != revision { return answer(eaten: false, result: .rejected, status: .staleCandidate) }
        return commitCandidate(index)
    }

    mutating func commitComposition() -> KeyOutput {
        guard isComposing else { return answer(eaten: false) }
        let text = typedText
        endComposition()
        return answer(commit: text, eaten: false, result: .committed)
    }

    mutating func clearComposition() -> KeyOutput {
        endComposition()
        return answer(eaten: false)
    }

    mutating func refresh() -> KeyOutput { answer(eaten: false) }

    /// The engine's dictionaries were swapped under an open composition (a reload): the engine
    /// carries the composition over (`keepComposition`, what macOS does for pinyin, Wubi and the
    /// U / V and symbol compositions: the letters, the page the user is on and the highlighted
    /// candidate by its index) or forgets it (a composition that cannot be read again, and the
    /// Windows engine). The page is asked of the new dictionaries either way (revision).
    mutating func reload(keepComposition: Bool) {
        if !keepComposition, isComposing {
            buffer = ""
            pageIndex = 0
            highlighted = 0
        }
        revision += 1
    }

    /// Issue #62: as SessionManager::set_language with every language ticked (Next: Simplified,
    /// English, Traditional).
    mutating func setLanguage(_ language: Language) -> KeyOutput {
        var wanted = language
        if wanted == .next {
            switch ime.language {
            case .simplified: wanted = .english
            case .english: wanted = .traditional
            default: wanted = .simplified
            }
        }
        guard wanted != ime.language else { return answer(eaten: false) }
        ime.traditional = wanted == .traditional
        return setChineseMode(wanted != .english)
    }

    mutating func setChineseMode(_ chinese: Bool) -> KeyOutput {
        ime.chineseMode = chinese
        return commitAsTyped()
    }

    mutating func commitAsTyped() -> KeyOutput {
        guard isComposing else { return answer(eaten: false) }
        let text = typedText
        endComposition()
        return answer(commit: text, eaten: false, result: .committed)
    }
}
