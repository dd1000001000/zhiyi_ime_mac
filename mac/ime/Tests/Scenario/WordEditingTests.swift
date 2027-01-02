// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #103, one word of a sentence is changed: Up on the first candidate marks a word, the arrows
// move the mark, Down opens its words, a digit picks one, Enter commits. The engine here is a small
// model of what SessionManager does with the keys and their ups (`up_held`, a held Backspace that has
// emptied the letters): the tests show that the adapter gives it what it needs, and that the text and
// the window follow. And the menu, which must not lose what is typed.

import CoreGraphics
import Foundation

/// The sentence of an ordinary pinyin or Zhuyin composition and the word being changed.
@MainActor
private final class SentenceEngine {
    var groups = ["明天", "的", "立会"]
    let letters = "mingtiandelihui"
    let sentences = ["明天的立会", "明天的例会", "明天的利会"]
    let words = ["例会", "立会", "理会"]
    let status: ImeStatus
    private var highlighted = 0
    private var focus: Int?
    private var listed = false
    private var edited = false
    private var heldUp = false
    private var backspaces: Int?
    private var swallowing = false
    private var revision: UInt64 = 1

    init(zhuyin: Bool = false) {
        var status = ImeStatus()
        status.zhuyin = zhuyin
        status.traditional = zhuyin
        self.status = status
        edited = zhuyin
    }

    /// `deletes`: so many Backspaces empty the letters.
    func attach(to session: FakeBridgeSession, deletes: Int? = nil) {
        backspaces = deletes
        session.imeStatus = status
        session.onKeyUp = { [unowned self] key in
            if key.virtualKey == VK.up { heldUp = false }
            swallowing = false
        }
        session.onKeyDown = { [unowned self] key in answer(key) }
    }

    private func answer(_ key: EngineKey) -> KeyOutput? {
        let held = heldUp && key.virtualKey == VK.up
        heldUp = key.virtualKey == VK.up
        if swallowing, key.virtualKey == VK.back { return Reply.closed(status: status) }
        swallowing = false
        revision += 1
        switch key.virtualKey {
        case VK.up:
            if listed { listed = false } else if focus == nil, highlighted > 0 { highlighted -= 1 } else if focus == nil, !held {
                focus = groups.count - 1
            }
        case VK.down:
            if focus != nil { listed = true } else { highlighted = min(highlighted + 1, sentences.count - 1) }
        case VK.left: focus = focus.map { max(0, $0 - 1) }
        case VK.right: focus = focus.map { min(groups.count - 1, $0 + 1) }
        case VK.home where focus != nil: focus = 0
        case VK.end where focus != nil: focus = groups.count - 1
        case VK.escape:
            focus = nil
            listed = false
        case 0x31...0x33 where listed, 0x61...0x63 where listed:
            groups[focus!] = words[Int(key.virtualKey & 0xF) - 1]
            listed = false
            edited = true
        case VK.returnKey: return Reply.commit(groups.joined(), status: status)
        case VK.back where backspaces != nil:
            backspaces! -= 1
            if backspaces == 0 {
                swallowing = true
                return Reply.closed(status: status)
            }
        default: break
        }
        return page()
    }

    private func page() -> KeyOutput {
        let editing = focus != nil || (status.zhuyin && edited)
        let shown = focus == nil && !status.zhuyin ? letters : groups.joined()
        var range = 0..<shown.utf16.count
        if let focus {
            let begin = groups[..<focus].joined().utf16.count
            range = begin..<begin + groups[focus].utf16.count
        }
        let candidates = listed ? words : editing || status.zhuyin ? [] : sentences
        var out = Reply.composing(shown, cursor: editing ? range.upperBound : nil, focus: range, candidates: candidates,
                                  highlighted: listed ? 0 : highlighted, revision: revision, status: status)
        out.sentence = editing
        out.compositionOnly = status.zhuyin && !listed
        guard focus != nil else { return out }
        var view = CandidateMixedView()
        view.open = true
        view.candidateRevision = revision
        view.text = shown
        view.focus = .init(range.lowerBound, range.upperBound)
        if !status.zhuyin {
            view.keys = letters
            view.hint = listed ? .none : .converted
        }
        out.mixed = view
        return out
    }
}

@MainActor
func registerWordEditingTests() {
    typealias T = TestKit

    /// A rig with the sentence typed. The engine is kept by the caller.
    func typed(_ engine: SentenceEngine, text: String = "", preedit: String = "composition", deletes: Int? = nil) -> ScenarioRig {
        let rig = ScenarioRig(text: text, activate: false)
        rig.settings.preeditType = preedit
        rig.adapter.activate(client: rig.client)
        engine.attach(to: rig.session, deletes: deletes)
        rig.key(KC.i)
        T.expect(rig.adapter.isComposing)
        return rig
    }

    /// The part of the marked text drawn as the marked word.
    func markedWord(_ rig: ScenarioRig) -> String? {
        guard let marked = rig.trace.markedTexts().last else { return nil }
        let units = Array(marked.text.utf16)
        return marked.segments.filter { $0.style == .focused }.map {
            String(decoding: units[$0.range.location..<NSMaxRange($0.range)], as: UTF16.self)
        }.joined()
    }

    for preedit in ["composition", "preview"] {
        T.test("edit words: one word of a pinyin sentence, end to end (\(preedit))") {
            let engine = SentenceEngine()
            let rig = typed(engine, text: "约：", preedit: preedit)
            T.expectEqual(rig.client.markedString, preedit == "preview" ? "明天的立会" : "mingtiandelihui")
            T.expect(!rig.adapter.editsSentence)
            T.expect(rig.key(KC.up))
            T.expect(rig.adapter.editsSentence)
            T.expectEqual(rig.client.markedString, "明天的立会")
            T.expectEqual(markedWord(rig), "立会")
            T.expect(rig.window.isVisible, "the line, with no candidates")
            T.expectEqual(rig.window.lastContent?.mixed?.hint, .converted)
            T.expectEqual(rig.window.lastContent?.page.items.count, 0)
            for (code, word) in [(KC.home, "明天"), (KC.right, "的"), (KC.left, "明天"), (KC.end, "立会")] {
                T.expect(rig.key(code), "\(code) is the engine's")
                T.expectEqual(markedWord(rig), word)
            }
            T.expect(rig.key(KC.down))
            T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["例会", "立会", "理会"])
            T.expectEqual(rig.client.markedString, "明天的立会", "never the highlighted word in its place")
            T.expect(rig.key(83, .numericPad), "keypad 1")
            T.expectEqual(rig.client.markedString, "明天的例会")
            T.expect(rig.key(KC.returnKey))
            T.expectEqual(rig.client.text, "约：明天的例会")
            T.expect(!rig.adapter.editsSentence && !rig.adapter.isComposing && !rig.window.isVisible)
        }
    }

    T.test("edit words: Esc goes back to the letters and their candidates") {
        let engine = SentenceEngine()
        let rig = typed(engine)
        rig.key(KC.up)
        T.expect(rig.key(KC.escape))
        T.expect(!rig.adapter.editsSentence && rig.adapter.isComposing)
        T.expectEqual(rig.client.markedString, "mingtiandelihui")
        T.expect(rig.window.lastContent?.mixed == nil)
        T.expectEqual(rig.window.lastContent?.page.items.count, 3)
    }

    T.test("edit words: a word of a Zhuyin sentence, end to end, in either style of the marked text") {
        for preedit in ["composition", "preview"] {
            let engine = SentenceEngine(zhuyin: true)
            let rig = typed(engine, preedit: preedit)
            T.expect(rig.adapter.editsSentence, "said also with no word marked")
            T.expectEqual(rig.client.markedString, "明天的立会", preedit)
            rig.key(KC.up)
            T.expectEqual(markedWord(rig), "立会", preedit)
            T.expect(rig.window.isVisible, "text and focus only, no letters and no hints")
            T.expectEqual(rig.window.lastContent?.mixed?.keys, "")
            rig.key(KC.down)
            rig.key(KC.digit1)
            T.expectEqual(rig.client.markedString, "明天的例会", preedit)
            rig.key(KC.returnKey)
            T.expectEqual(rig.client.text, "明天的例会", preedit)
        }
    }

    T.test("edit words: Up held from the third candidate stops at the first; pressed again it marks a word") {
        let engine = SentenceEngine()
        let rig = typed(engine)
        rig.key(KC.down)
        rig.key(KC.down)
        T.expectEqual(rig.window.lastContent?.page.highlighted, 2)
        rig.key(KC.up)
        for _ in 0..<6 { T.expect(rig.key(KC.up, repeat: true)) }
        T.expectEqual(rig.window.lastContent?.page.highlighted, 0)
        T.expect(!rig.adapter.editsSentence, "held")
        rig.key(KC.up)
        T.expect(rig.adapter.editsSentence, "released and pressed")
    }

    T.test("edit words: a key up goes before every new press and before no repeat") {
        let engine = SentenceEngine()
        let rig = typed(engine)
        for code in [KC.up, KC.down, KC.left, KC.right, KC.home, KC.end, KC.escape, KC.pageUp, KC.pageDown, KC.tab,
                     KC.delete, KC.forwardDelete, 83] {
            var mark = rig.trace.count
            rig.key(code)
            let keys = rig.trace.keys(since: mark).filter { $0.virtualKey != VK.noKey }
            T.expectEqual(keys.map(\.isKeyUp), [true, false], "\(code)")
            T.expect(keys.count == 2 && keys[0].virtualKey == keys[1].virtualKey, "\(code)")
            mark = rig.trace.count
            rig.key(code, repeat: true)
            T.expectEqual(rig.trace.keys(since: mark).map(\.isKeyUp), [false], "\(code) held")
        }
    }

    T.test("edit words: a held Backspace that emptied the letters leaves the document alone until released") {
        let engine = SentenceEngine()
        let rig = typed(engine, text: "昨天", deletes: 2)
        T.expect(rig.key(KC.delete))
        T.expect(rig.key(KC.delete, repeat: true))
        T.expect(!rig.adapter.isComposing)
        T.expectEqual(rig.client.text, "昨天")
        for _ in 0..<4 { T.expect(rig.key(KC.delete, repeat: true), "the application must not get it") }
        rig.session.onKeyDown = { [previous = rig.session.onKeyDown] key in
            // The model eats while it swallows; a new press is the application's.
            guard let out = previous?(key), !out.composing else { return Reply.passThrough() }
            return out
        }
        T.expect(!rig.key(KC.delete), "released and pressed again")
    }

    T.test("edit words: choosing the method in use again changes nothing") {
        let engine = SentenceEngine()
        let rig = typed(engine)
        rig.key(KC.up)
        let mark = rig.trace.count
        rig.adapter.performMenuCommand(.pinyin, client: rig.client)
        T.expectEqual(rig.trace.calls(since: mark).filter { $0 != .status }, [])
        T.expect(rig.adapter.editsSentence && rig.window.isVisible)
        T.expectEqual(rig.client.markedString, "明天的立会")
    }

    T.test("menu: what is typed is committed when the method or the language changes") {
        let commands: [(MenuCommand, Bool)] = [
            (.shuangpin, false), (.wubi, false), (.englishLetters, false), (.english, false), (.traditional, false),
            (.mixedTyping, false), (.pinyin, true), (.zhuyin, true), (.jyutping, true), (.cangjie5, true), (.cangjie3, true),
            (.quick3, true), (.array30, true), (.wubi, true), (.chinese, true),
        ]
        func isChange(_ event: TraceEvent) -> Bool {
            guard case .session(_, let call) = event else { return false }
            switch call {
            // Another method answers with the text itself (issue #115).
            case .setEnglishWords: return true
            default: return false
            }
        }
        for (command, traditional) in commands {
            for editing in [false, true] {
                let engine = SentenceEngine()
                let rig = typed(engine, text: "约：")
                if editing { rig.key(KC.up) }
                rig.session.imeStatus.englishWords = true
                if traditional {
                    rig.session.imeStatus.traditional = true
                    rig.session.imeStatus.pinyinStyle = .shuangpin
                }
                let kept = rig.client.markedString ?? ""
                let mark = rig.trace.count
                rig.adapter.performMenuCommand(command, client: rig.client)
                let what = "\(command) \(editing)"
                T.expectEqual(rig.client.text, "约：" + kept, what)
                T.expect(!rig.adapter.isComposing && rig.client.markedString == nil && !rig.window.isVisible, what)
                let insert = rig.trace.firstIndex(since: mark) { EventTrace.isInsert($0) }
                T.expect(insert != nil, "\(what): committed")
                T.expectEqual(rig.trace.calls(since: mark).filter { $0 == .commit }.count,
                              command == .englishLetters ? 1 : 0, "\(what): as typed, not the highlighted candidate")
                if let change = rig.trace.firstIndex(since: mark, where: isChange), let insert {
                    T.expect(insert < change, "\(what): committed first")
                }
            }
        }
    }

    T.test("menu bar: a click commits what is typed, a word being edited too") {
        for editing in [false, true] {
            let engine = SentenceEngine()
            let rig = typed(engine, text: "约：")
            if editing { rig.key(KC.up) }
            let kept = rig.client.markedString ?? ""
            rig.adapter.toggleChineseFromMenuBar()
            T.expectEqual(rig.client.text, "约：" + kept)
            T.expect(!rig.adapter.isComposing && !rig.adapter.editsSentence)
        }
    }

    T.test("menu: symbols and width leave what is typed open") {
        for command in [MenuCommand.englishPunct, .fullShape] {
            let engine = SentenceEngine()
            let rig = typed(engine)
            rig.key(KC.up)
            rig.adapter.performMenuCommand(command, client: rig.client)
            T.expect(rig.adapter.editsSentence && rig.window.isVisible, "\(command)")
            T.expectEqual(rig.client.markedString, "明天的立会")
        }
    }
}
