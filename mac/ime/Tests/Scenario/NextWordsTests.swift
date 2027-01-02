// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Next words (README "Composition model" 9, docs/next-words.md): after a commit the engine
// computes the words that may follow on a worker and notifies; the adapter takes that refresh even
// though nothing is composing, shows the page by the caret with no marked text, lets the engine
// handle the keys (a main-row digit types a word, Esc closes and is eaten, Shift / Control alone
// keep it, keypad digits type digits, any other key closes it and goes on), and closes it,
// telling the engine (`clearComposition`), on every path where the engine sees no key: Command,
// a key with no engine code, secure input, commitComposition:, deactivation, another adapter, a
// menu command, a Chinese / English switch that commits nothing, a moved selection, no caret
// rectangle. Which commits are awaited follows SessionManager (a key or modifier event, a picked
// next word; not commitComposition, the menu's switch or a click on a candidate). After each close
// a digit must not pick a word nobody sees: the fake session keeps the words as the engine does
// (FakeBridgeSession `modelsNextWords`), so a word left there would be typed by the digit.

import CoreGraphics
import Foundation

@MainActor
func registerNextWordsTests() {
    typealias T = TestKit

    // Key codes not in KC.
    let digit3: UInt16 = 20, digit0: UInt16 = 29, keypad1: UInt16 = 83, keyC = KC.c

    var english = ImeStatus()
    english.chineseMode = false
    let englishStatus = english

    /// A rig whose settings show next words and whose session keeps them as the engine does.
    func rig(text: String = "", caret: Int? = nil, english: Bool = false, shows: Bool = true) -> ScenarioRig {
        let rig = ScenarioRig(text: text, caret: caret ?? text.utf16.count, activate: false)
        rig.settings.showsNextWords = shows
        rig.sessions.configure = { session in
            session.modelsNextWords = true
            session.imeStatus.chineseMode = !english
        }
        rig.adapter.activate(client: rig.client)
        return rig
    }

    /// "ni" then Space commits 你 (the engine starts computing next words).
    func commit(_ rig: ScenarioRig, _ word: String = "你") {
        rig.startComposition("ni", candidates: [word, "尼"])
        rig.type(KC.space, answer: Reply.commit(word))
    }

    /// A commit, then the worker's words arrive and the adapter shows them.
    func showWords(_ rig: ScenarioRig, _ words: [String] = ["好", "们", "的"]) {
        commit(rig)
        T.expect(rig.session.finishNextWords(words), "the engine kept the words")
        T.expect(rig.adapter.isPredicting, "next words shown")
    }

    /// The digit 1 types nothing of the words: the engine held none any more.
    func expectDigitPicksNothing(_ rig: ScenarioRig, _ words: [String] = ["好", "们", "的"],
                                 _ what: String) {
        let mark = rig.trace.count
        rig.key(KC.digit1)
        let inserted = rig.trace.insertedTexts(since: mark)
        T.expect(!inserted.contains(where: { words.contains($0) }), "\(what): a digit typed \(inserted)")
        T.expect(rig.session.heldNextWords.isEmpty, "\(what): the engine still holds \(rig.session.heldNextWords)")
    }

    // MARK: Showing them

    T.test("next words: a commit awaits them; the refresh that follows shows them by the caret, no marked text") {
        let rig = rig(text: "我")
        commit(rig)
        T.expectEqual(rig.client.text, "我你")
        T.expect(rig.adapter.isAwaitingNextWords, "a commit with nothing open awaits next words")
        T.expect(!rig.window.isVisible, "the commit's own answer has no page")
        let mark = rig.trace.count
        T.expect(rig.session.finishNextWords(["好", "们"]))
        T.expect(rig.trace.calls(since: mark).contains(.refresh), "the adapter asks for the page")
        T.expect(rig.window.isVisible)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["好", "们"])
        T.expect(rig.window.lastContent?.preedit == nil, "no preedit line")
        T.expect(!rig.trace.since(mark).contains { EventTrace.isMark($0) }, "no marked text")
        T.expect(rig.adapter.isPredicting && !rig.adapter.isComposing && !rig.adapter.isAwaitingNextWords)
        // By the caret: the rectangle of the selection (after 我你, index 2).
        T.expectEqual(rig.window.lastCaretRect, FakeTextClient.defaultRect(2))
        T.expectEqual(rig.client.text, "我你", "the field is untouched")
    }

    T.test("next words: shown after a commit far from the start of the text (TextEdit: no rectangle past the end)") {
        // With no marked text InputMethodKit counts the index from the selection, so the caret is
        // index 0; asking for the selection's document index (and the four before it) asks for
        // characters past the end of the text, which TextEdit answers with a zero rectangle.
        let rig = rig(text: "今天的天气预报说")
        rig.client.lineRectProvider = { [unowned client = rig.client] index in
            index <= client.text.utf16.count ? FakeTextClient.defaultRect(index) : nil
        }
        commit(rig)
        T.expectEqual(rig.client.text, "今天的天气预报说你")
        T.expect(rig.session.finishNextWords(["好", "们"]))
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "next words shown")
        T.expectEqual(rig.window.lastCaretRect, FakeTextClient.defaultRect(9))
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["好", "们"])
    }

    T.test("next words: off in this adapter's settings, words the engine sends anyway are not shown and are dropped") {
        // A commit awaits next words whatever the adapter's settings say: if it awaited nothing with
        // them off, the engine, whose settings may be newer or parse where this copy did not, would
        // keep words nobody saw for the next digit.
        let rig = rig(text: "我", shows: false)
        commit(rig)
        T.expect(rig.adapter.isAwaitingNextWords, "awaited: the engine decides whether they come")
        let mark = rig.trace.count
        T.expect(rig.session.finishNextWords(["好", "们"]))
        T.expect(rig.trace.calls(since: mark).contains(.refresh), "the refresh is taken")
        T.expect(rig.trace.calls(since: mark).contains(.clear), "the engine forgets them")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting, "not shown")
        T.expect(!rig.trace.since(mark).contains { if case .windowShow = $0 { return true } else { return false } })
        expectDigitPicksNothing(rig, ["好", "们"], "with next words off here")
        T.expectEqual(rig.client.text, "我你", "no word typed")
    }

    T.test("next words: off in this adapter's settings, a page in the answer to a modifier is not shown either") {
        let rig = rig(text: "我", shows: false)
        commit(rig)
        T.expect(rig.session.finishNextWords(["好", "们"], notify: false))
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)  // its answer carries the page
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        rig.modifier(KC.leftShift, [])
        expectDigitPicksNothing(rig, ["好", "们"], "after the modifier")
    }

    T.test("next words: the engine computes none after commitComposition (Command, commitComposition:): nothing awaited") {
        let rig = rig()
        rig.startComposition("ni", candidates: ["你"])
        rig.key(keyC, FL.leftCommandDown)
        T.expectEqual(rig.client.text, "ni")
        T.expect(!rig.adapter.isAwaitingNextWords, "after the Command key's commit")
        rig.startComposition("ni", candidates: ["你"])
        rig.adapter.commitComposition(client: rig.client)
        T.expect(!rig.adapter.isAwaitingNextWords, "after commitComposition:")
        let mark = rig.trace.count
        rig.key(KC.digit1)
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "no clear before the digit")
    }

    T.test("next words: the commit of a switch to English (the menu while composing) awaits nothing") {
        let rig = rig()
        rig.startComposition("ni", candidates: ["你"])
        rig.adapter.performMenuCommand(.english, client: rig.client)
        T.expectEqual(rig.client.text, "ni")
        T.expect(!rig.adapter.isAwaitingNextWords)
    }

    T.test("next words: a raw commit that leaves a composition open awaits nothing") {
        let rig = rig()
        rig.startComposition("ni", candidates: ["你"])
        rig.type(KC.comma, answer: Reply.composing("hao", candidates: ["好"], commit: "你，"))
        T.expect(!rig.adapter.isAwaitingNextWords)
    }

    T.test("next words: an empty page shows nothing") {
        let rig = rig()
        commit(rig)
        var empty = Reply.closed(eaten: false)
        empty.predicting = true
        rig.session.modelsNextWords = false
        rig.session.refreshAnswer = empty
        rig.adapter.candidatesDidChange()
        T.expect(!rig.window.isVisible)
        T.expect(!rig.adapter.isPredicting)
    }

    // MARK: The keys (docs/next-words.md, session_manager.cc process_key)

    T.test("next words: a main-row digit types the word shown, is eaten, and the next page follows") {
        let rig = rig(text: "我")
        showWords(rig)
        T.expect(rig.key(KC.digit2), "the digit is eaten")
        T.expectEqual(rig.client.text, "我你们")
        T.expect(!rig.window.isVisible, "the page goes until the next one comes")
        T.expect(rig.adapter.isAwaitingNextWords, "the next page is awaited")
        T.expect(rig.session.finishNextWords(["是", "在"]))
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["是", "在"])
        T.expect(rig.key(digit0) == false, "0 is the tenth word: there is none, the digit passes")
        T.expectEqual(rig.client.text, "我你们")
        T.expect(!rig.window.isVisible)
    }

    T.test("next words: digits pick visible words only") {
        let rig = rig()
        showWords(rig, ["好", "们"])
        T.expect(!rig.key(digit3), "a digit past the page is not the engine's: it types itself")
        T.expect(!rig.trace.insertedTexts().contains("好") && !rig.trace.insertedTexts().contains("们"))
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们"], "after the digit past the page")
    }

    T.test("next words: English words get a space") {
        let rig = rig(english: true)
        rig.type(KC.h, answer: Reply.composing("hello", candidates: ["hello"], status: englishStatus))
        rig.type(KC.space, answer: Reply.commit("hello ", status: englishStatus))
        T.expect(rig.session.finishNextWords(["world", "there"]))
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "shown")
        T.expect(rig.key(KC.digit1))
        T.expectEqual(rig.client.text, "hello world ")
    }

    T.test("next words: Esc closes them and is eaten") {
        let rig = rig()
        showWords(rig)
        T.expect(rig.key(KC.escape), "Esc is eaten")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after Esc")
    }

    T.test("next words: Shift or Control alone keeps them") {
        let rig = rig()
        showWords(rig)
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        rig.modifier(KC.leftControl, FL.leftControlDown)
        rig.modifier(KC.leftControl, [])
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "still shown")
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "nothing closed")
        T.expect(rig.key(KC.digit1))
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["好"])
    }

    T.test("next words: keypad digits type digits and close them") {
        let rig = rig()
        showWords(rig)
        T.expect(!rig.key(keypad1), "the keypad digit goes to the application")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after a keypad digit")
    }

    T.test("next words: any other key closes them and is handled as usual (a letter starts pinyin)") {
        let rig = rig()
        showWords(rig)
        T.expect(rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"])))
        T.expect(rig.adapter.isComposing && !rig.adapter.isPredicting)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["你"])
        T.expectEqual(rig.client.markedString, "n")
        T.expect(rig.session.heldNextWords.isEmpty)
    }

    T.test("next words: a click on a word types it") {
        let rig = rig()
        showWords(rig)
        let mark = rig.trace.count
        rig.window.userClicksCandidate(2)
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["的"])
        T.expect(rig.adapter.isAwaitingNextWords)
    }

    // MARK: Which commits bring them (SessionManager: process_key and commit_next_word only)

    /// English word completion: "hel" is open with the completion "hello", then Shift is tapped and
    /// the engine answers the release with `commit` in Chinese mode (a switch key of style
    /// "candidate", or with `raw` of style "code").
    func switchInEnglishWord(_ rig: ScenarioRig, commit: String, raw: Bool = false) {
        rig.type(KC.h, answer: Reply.composing("hel", candidates: ["hello"], status: englishStatus))
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.session.commitsAreRaw = raw
        rig.session.keyUpScript = [Reply.commit(commit, eaten: false)]
        rig.modifier(KC.leftShift, [])
        T.expectEqual(rig.client.text, commit, "the switch committed")
        T.expect(!rig.adapter.isComposing)
    }

    T.test("next words: a switch key of style candidate commits an English completion: its Chinese words are awaited and shown") {
        let rig = rig(english: true)
        let mark = rig.trace.count
        switchInEnglishWord(rig, commit: "hello")
        T.expect(rig.adapter.isAwaitingNextWords, "the engine computes them: they are awaited")
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        T.expect(rig.session.finishNextWords(["好", "们"]), "the engine kept the words")
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "no page nobody sees")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["好", "们"])
        T.expect(rig.key(KC.digit1), "the digit picks the word shown")
        T.expectEqual(rig.client.text, "hello好")
    }

    T.test("next words: after that switch, a digit or Esc before the notification finds no words") {
        for (code, what) in [(KC.digit1, "digit"), (KC.escape, "Esc")] {
            let rig = rig(english: true)
            switchInEnglishWord(rig, commit: "hello")
            T.expect(rig.session.finishNextWords(["好", "们"], notify: false))
            let mark = rig.trace.count
            T.expect(!rig.key(code), "\(what) is the application's")
            T.expect(rig.trace.insertedTexts(since: mark).isEmpty, "\(what): \(rig.trace.insertedTexts(since: mark))")
            T.expect(rig.session.heldNextWords.isEmpty)
        }
    }

    T.test("next words: after that switch, with next words off here, the words are dropped") {
        let rig = rig(english: true, shows: false)
        switchInEnglishWord(rig, commit: "hello")
        T.expect(rig.session.finishNextWords(["好"]))
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        T.expect(rig.session.heldNextWords.isEmpty, "the engine forgot them")
    }

    T.test("next words: a second switch before the words of the first one's commit arrive drops them") {
        let rig = rig(english: true)
        switchInEnglishWord(rig, commit: "hello")
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.session.keyUpScript = [Reply.closed(eaten: false, status: englishStatus)]
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, [])
        T.expect(rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        T.expect(!rig.session.finishNextWords(["好"]), "the late words are dropped")
        T.expect(!rig.window.isVisible)
    }

    T.test("next words: a switch key of style code commits letters: nothing comes, Esc is not eaten") {
        let rig = rig(english: true)
        switchInEnglishWord(rig, commit: "hel", raw: true)
        T.expect(!rig.session.finishNextWords(["好"]), "the engine asked for none")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        T.expect(!rig.key(KC.escape))
    }

    T.test("next words: a held switch shortcut that commits: no clearComposition between its key down and its repeat") {
        // Engine::clear_composition forgets that the shortcut is down: its repeat would switch back.
        let rig = rig(english: true)
        rig.type(KC.h, answer: Reply.composing("hel", candidates: ["hello"], status: englishStatus))
        rig.session.commitsAreRaw = true
        let mark = rig.trace.count
        rig.type(KC.space, FL.leftControlDown, answer: Reply.commit("hel"))
        rig.session.keyScript = [Reply.closed()]  // the engine swallows the repeat
        rig.key(KC.space, FL.leftControlDown, repeat: true)
        T.expectEqual(rig.client.text, "hel")
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
    }

    T.test("next words: a held switch shortcut while they are shown: they go, with no clearComposition") {
        let rig = rig()
        showWords(rig)
        let mark = rig.trace.count
        rig.type(KC.space, FL.leftControlDown, answer: Reply.closed(status: englishStatus))
        rig.session.keyScript = [Reply.closed(status: englishStatus)]  // the engine swallows the repeat
        rig.key(KC.space, FL.leftControlDown, repeat: true)
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after the shortcut")
    }

    // The engine remembers a held learning-mode digit or switch key until clearComposition.
    for (code, flags, what) in [(KC.digit1, FL.leftControlDown, "Control+1"), (KC.digit1, [], "a digit"),
                                (KC.escape, [], "Esc")] {
        T.test("next words race: before the auto-repeat of \(what) they are dropped without clearComposition") {
            let rig = rig(text: "我")
            rig.session.learningMode = true
            rig.session.nextWordGlosses = ["好": "good"]
            commit(rig)
            T.expect(rig.session.finishNextWords(["好"], notify: false))
            let mark = rig.trace.count
            T.expect(!rig.key(code, flags, repeat: true))
            T.expect(rig.trace.insertedTexts(since: mark).isEmpty, "\(rig.trace.insertedTexts(since: mark))")
            T.expect(rig.session.heldNextWords.isEmpty, "the engine forgot them")
            let calls = rig.trace.calls(since: mark)
            T.expect(!calls.contains(.clear), "\(calls)")
            let drop = calls.firstIndex(of: .commit)
            let down = calls.firstIndex { if case .key(let key) = $0 { return !key.isKeyUp } else { return false } }
            T.expect(drop != nil && down != nil && drop! < down!, "dropped before the key: \(calls)")
        }
    }

    T.test("next words: Caps Lock that commits in Chinese mode: the engine computes none, Esc is not eaten") {
        let rig = rig()
        rig.startComposition("ni", candidates: ["你"])
        var caps = englishStatus  // the engine reports English mode while the lock is on
        caps.capsLock = true
        rig.session.keyScript = [Reply.commit("你", eaten: false, status: caps)]
        rig.modifier(KC.capsLock, FL.capsOn)
        T.expectEqual(rig.client.text, "你")
        T.expect(!rig.session.finishNextWords(["好"]), "no trailing space in English mode: none")
        T.expect(!rig.window.isVisible)
        T.expect(!rig.key(KC.escape, FL.capsOn))
    }

    T.test("next words: a commit made by a page button awaits them (it is a key to the engine)") {
        let rig = rig()
        rig.startComposition("ni", candidates: ["你"])
        rig.session.keyScript = [Reply.commit("你")]
        rig.window.userClicksPage(.next)
        T.expectEqual(rig.client.text, "你")
        T.expect(rig.session.finishNextWords(["好"]))
        T.expect(rig.window.isVisible && rig.adapter.isPredicting)
    }

    /// Every path that commits where the engine computes no next words: nothing is awaited, so no
    /// close or digit has anything to clear.
    let commitsWithoutNextWords: [(String, (ScenarioRig) -> Void)] = [
        ("a click on a candidate", { $0.window.userClicksCandidate(0) }),
        ("menu: English", { $0.adapter.performMenuCommand(.english, client: $0.client) }),
        ("menu: Wubi", { $0.adapter.performMenuCommand(.wubi, client: $0.client) }),
        ("Command key", { $0.key(keyC, FL.leftCommandDown) }),
        ("key with no engine code", { $0.key(KC.eisu) }),
        ("commitComposition", { $0.adapter.commitComposition(client: $0.client) }),
        ("deactivate", { $0.adapter.deactivate(client: $0.client) }),
        ("another adapter", { rig in
            let other = rig.makeAdapter(factory: FakeSessionFactory(trace: rig.trace))
            other.activate(client: rig.makeClient("B"))
        }),
        ("another client", { rig in
            rig.modifier(KC.leftShift, FL.leftShiftDown, client: rig.makeClient("B"))
        }),
        ("close", { $0.adapter.close() }),
    ]

    for (name, commitBy) in commitsWithoutNextWords {
        T.test("next words: the commit by \(name) awaits none") {
            let rig = rig()
            rig.startComposition("ni", candidates: ["你"])
            let session = rig.session
            let mark = rig.trace.count
            commitBy(rig)
            T.expect(!rig.trace.insertedTexts(since: mark).isEmpty, "\(name) committed")
            T.expect(!rig.adapter.isAwaitingNextWords, "nothing awaited")
            T.expect(!rig.trace.calls(of: session.sessionID, since: mark).contains(.clear),
                     "no clear: \(rig.trace.calls(since: mark))")
            T.expect(!session.finishNextWords(["好"]), "the engine asked for none")
        }
    }

    T.test("next words: the commit of a switch to Chinese from the menu awaits none") {
        let rig = rig(english: true)
        rig.type(KC.h, answer: Reply.composing("hel", candidates: ["hello"], status: englishStatus))
        let mark = rig.trace.count
        rig.adapter.performMenuCommand(.chinese, client: rig.client)
        T.expectEqual(rig.client.text, "hel")
        T.expect(!rig.adapter.isAwaitingNextWords)
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
    }

    // MARK: Picking one after another

    T.test("next words: picks one after another: each next page is picked from, by digit and by click") {
        let rig = rig(text: "我")
        showWords(rig, ["好", "们"])
        T.expect(rig.key(KC.digit2))
        T.expect(rig.session.finishNextWords(["是", "在"]))
        T.expect(rig.key(KC.digit1), "the second page's digit picks")
        T.expectEqual(rig.client.text, "我你们是")
        T.expect(rig.session.finishNextWords(["的", "了"]))
        T.expect(rig.key(KC.digit2), "and the third page's")
        T.expect(rig.session.finishNextWords(["吗"]))
        rig.window.userClicksCandidate(0)
        T.expectEqual(rig.client.text, "我你们是了吗")
    }

    // MARK: Learning mode (Control+digit types the translation)

    /// A rig in learning mode with translations for 好 and 十.
    func learningRig(swapped: Bool = false) -> ScenarioRig {
        let rig = rig(text: "我")
        rig.session.learningMode = true
        rig.session.digitsTypeTranslation = swapped
        rig.session.nextWordGlosses = ["好": "good", "十": "ten"]
        return rig
    }

    T.test("next words, learning mode: Control+digit types the translation of a word shown") {
        let rig = learningRig()
        showWords(rig)
        T.expect(rig.key(KC.digit1, FL.leftControlDown))
        T.expectEqual(rig.client.text, "我你good")
        T.expect(rig.session.finishNextWords(["们"]))
        T.expect(rig.key(KC.digit1, FL.leftControlDown), "no translation yet: eaten, the page stays")
        T.expectEqual(rig.client.text, "我你good")
        T.expect(rig.window.isVisible && rig.adapter.isPredicting)
    }

    let ten = ["好", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
    for (swapped, code, digit) in [(false, KC.digit1, "1"), (false, digit0, "0"), (true, KC.digit1, "1")] {
        let label = swapped ? ", keys swapped" : ""
        T.test("next words race, learning mode\(label): Control+\(digit) before the notification types nothing") {
            let rig = learningRig(swapped: swapped)
            commit(rig)
            T.expect(rig.session.finishNextWords(ten, notify: false), "stored, not yet told")
            let mark = rig.trace.count
            T.expect(!rig.key(code, FL.leftControlDown), "the key is the application's")
            T.expect(rig.trace.insertedTexts(since: mark).isEmpty, "\(rig.trace.insertedTexts(since: mark))")
            let calls = rig.trace.calls(since: mark)
            let clear = calls.firstIndex(of: .clear)
            let down = calls.firstIndex { if case .key(let key) = $0 { return !key.isKeyUp } else { return false } }
            T.expect(clear != nil && down != nil && clear! < down!, "dropped before the key: \(calls)")
            T.expect(rig.session.heldNextWords.isEmpty)
        }
    }

    // MARK: No window

    T.test("next words: shown ones that a modifier's answer finds no caret rectangle for go, and the engine forgets them") {
        let rig = rig()
        showWords(rig)
        rig.client.lineRectProvider = { _ in nil }
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)  // its answer carries the page again
        T.expect(rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        rig.modifier(KC.leftShift, [])
        rig.client.lineRectProvider = { FakeTextClient.defaultRect($0) }
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after no caret at a modifier")
    }

    T.test("next words: cancelComposition of an adapter that does not own the window forgets the page too") {
        // An adapter that yielded has closed its words; only a page request that still reaches it
        // can give it a page while another adapter owns the window.
        let rig = rig()
        showWords(rig)
        let other = rig.makeAdapter(factory: FakeSessionFactory(trace: rig.trace))
        other.activate(client: rig.makeClient("B"))
        rig.session.keyScript = [Reply.predicting(["好"])]
        rig.adapter.pageRequested(.next)
        T.expect(rig.adapter.isPredicting, "set up: a page on the adapter that yielded")
        let mark = rig.trace.count
        rig.adapter.cancelComposition(client: rig.client)
        T.expect(!rig.adapter.isPredicting && !rig.adapter.isAwaitingNextWords)
        T.expect(!rig.trace.since(mark).contains { if case .windowHide = $0 { return true } else { return false } },
                 "the window is the other adapter's")
    }

    T.test("next words: no caret rectangle, no window, and the engine forgets them") {
        let rig = rig()
        commit(rig)
        rig.client.lineRectProvider = { _ in nil }
        let mark = rig.trace.count
        T.expect(rig.session.finishNextWords(["好", "们"]))
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        T.expect(!rig.trace.since(mark).contains { if case .windowShow = $0 { return true } else { return false } })
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        rig.client.lineRectProvider = { FakeTextClient.defaultRect($0) }
        expectDigitPicksNothing(rig, ["好", "们"], "after no caret")
    }

    // MARK: Closing them where the engine sees no key

    /// Each path closes shown next words with `clearComposition`, hides the window, and leaves
    /// nothing a digit could pick. `restore` puts the rig back to where a digit reaches the engine.
    let closePaths: [(String, (ScenarioRig) -> Void, (ScenarioRig) -> Void)] = [
        ("Command key", { $0.key(keyC, FL.leftCommandDown) }, { _ in }),
        ("key with no engine code", { $0.key(KC.eisu) }, { _ in }),
        ("secure input", { rig in rig.client.secure = true; rig.key(KC.n) }, { $0.client.secure = false }),
        ("commitComposition", { $0.adapter.commitComposition(client: $0.client) }, { _ in }),
        ("cancelComposition", { $0.adapter.cancelComposition(client: $0.client) }, { _ in }),
        ("deactivate", { $0.adapter.deactivate(client: $0.client) }, { $0.adapter.activate(client: $0.client) }),
        ("another adapter", { rig in
            let other = rig.makeAdapter(factory: FakeSessionFactory(trace: rig.trace))
            other.activate(client: rig.makeClient("B"))
        }, { $0.adapter.activate(client: $0.client) }),
        ("menu: English", { $0.adapter.performMenuCommand(.english, client: $0.client) },
         { $0.adapter.performMenuCommand(.chinese, client: $0.client) }),
        ("menu: full width", { $0.adapter.performMenuCommand(.fullShape, client: $0.client) }, { _ in }),
        ("selection moved", { rig in rig.client.moveSelection(to: 0); rig.key(KC.left) }, { _ in }),
        ("another client", { rig in
            // Its selection is where the words were shown (no move), and a modifier alone would
            // keep the words: only the change of client closes them.
            let other = rig.makeClient("B", text: "我你")
            rig.modifier(KC.leftShift, FL.leftShiftDown, client: other)
            rig.modifier(KC.leftShift, [], client: other)
        }, { _ in }),
        ("activate again", { $0.adapter.activate(client: $0.client) }, { _ in }),
    ]

    for (name, close, restore) in closePaths {
        T.test("next words close: \(name) tells the engine and hides them; a later digit picks nothing") {
            let rig = rig(text: "我")
            showWords(rig)
            let session = rig.session
            let mark = rig.trace.count
            close(rig)
            T.expect(rig.trace.calls(of: session.sessionID, since: mark).contains(.clear),
                     "clearComposition: \(rig.trace.calls(since: mark))")
            T.expect(!rig.adapter.isPredicting, "not predicting")
            T.expect(session.heldNextWords.isEmpty, "the engine forgot them")
            T.expect(!(rig.window.isVisible && rig.window.lastContent?.page.items.map(\.text) == ["好", "们", "的"]),
                     "the page is not on screen")
            restore(rig)
            expectDigitPicksNothing(rig, ["好", "们", "的"], name)
        }

        T.test("next words close: \(name) also drops words still being computed") {
            let rig = rig(text: "我")
            commit(rig)
            let session = rig.session
            close(rig)
            T.expect(!rig.adapter.isAwaitingNextWords, "nothing awaited")
            T.expect(!session.finishNextWords(["好", "们", "的"]), "the engine drops the late words")
            T.expect(!rig.adapter.isPredicting && !(rig.window.lastContent?.page.items.map(\.text) == ["好", "们", "的"] && rig.window.isVisible))
            restore(rig)
            expectDigitPicksNothing(rig, ["好", "们", "的"], name)
        }
    }

    T.test("next words close: a Shift tap that switches to English drops words still being computed") {
        // The engine drops shown words at the switch itself, but not a request on its worker (it
        // moves the generation only when it held words): the adapter tells it.
        let rig = rig()
        commit(rig)
        var english = ImeStatus()
        english.chineseMode = false
        rig.session.keyUpScript = [Reply.closed(eaten: false, status: english)]
        let mark = rig.trace.count
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        T.expect(rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        T.expect(!rig.session.finishNextWords(["好"]), "the late words are dropped")
        T.expect(!rig.window.isVisible)
    }

    T.test("next words close: a Shift tap that switches to English closes shown ones") {
        let rig = rig()
        showWords(rig)
        var english = ImeStatus()
        english.chineseMode = false
        rig.session.keyUpScript = [Reply.closed(eaten: false, status: english)]
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        rig.modifier(KC.leftShift, [])
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after the switch")
    }

    // MARK: The selection

    T.test("next words: a selection moved since they were shown closes them at the next key, which goes on") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        T.expect(rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"])))
        let calls = rig.trace.calls(since: mark)
        let clear = calls.firstIndex(of: .clear)
        let down = calls.firstIndex { if case .key(let key) = $0 { return !key.isKeyUp && key.virtualKey == vkLetter("N") } else { return false } }
        T.expect(clear != nil && down != nil && clear! < down!, "closed before the key: \(calls)")
        T.expect(rig.adapter.isComposing, "the key starts pinyin as usual")
    }

    T.test("next words: a selection moved since they were shown closes them at a refresh") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.adapter.candidatesDidChange()
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.trace.calls(since: mark).contains(.refresh), "not refreshed")
        T.expect(!rig.window.isVisible)
    }

    T.test("next words: a selection moved since they were shown makes a click pick nothing") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.window.userClicksCandidate(0)
        T.expect(!rig.trace.calls(since: mark).contains { if case .select = $0 { return true } else { return false } })
        T.expect(rig.trace.insertedTexts(since: mark).isEmpty)
        T.expect(!rig.window.isVisible)
    }

    T.test("next words: the selection where they were shown keeps them; one the application does not tell is not judged") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.adapter.candidatesDidChange()  // the same place: shown again
        T.expect(rig.window.isVisible && rig.adapter.isPredicting)
        // The application stops telling its selection: no conclusion, the digit picks.
        rig.client.tellsSelection = false
        T.expect(rig.key(KC.digit1))
        T.expectEqual(rig.client.text, "我你好")
    }

    T.test("next words: a selection moved since they were shown closes them at a modifier, whose answer would show them again") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.client.moveSelection(to: 0)
        let mark = rig.trace.count
        rig.modifier(KC.leftOption, FL.leftOptionDown)
        rig.modifier(KC.leftOption, [])
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        expectDigitPicksNothing(rig, ["好", "们", "的"], "after Option")
        T.expectEqual(rig.client.text, "我你", "no word typed")
    }

    T.test("next words: a selection extended from where they were shown (same start) closes them") {
        // "我|好": the commit makes "我你|好"; Shift+Right then selects 好 (the start stays at 2).
        let rig = rig(text: "我好", caret: 1)
        commit(rig)
        T.expect(rig.session.finishNextWords(["们", "的"]))
        T.expect(rig.adapter.isPredicting)
        rig.client.moveSelection(to: 2, length: 1)
        let mark = rig.trace.count
        rig.key(KC.digit1)
        T.expect(rig.trace.calls(since: mark).contains(.clear))
        T.expect(!rig.trace.insertedTexts(since: mark).contains("们"), "\(rig.trace.insertedTexts(since: mark))")
    }

    // MARK: Refreshes that come late

    T.test("next words: a refresh that comes after a key that went to the engine shows nothing") {
        // The worker finished before the key, the notification runs after it: the engine dropped
        // the words at the key, and the adapter, which no longer awaits them, does not ask.
        let rig = rig()
        commit(rig)
        T.expect(rig.session.finishNextWords(["好"], notify: false))
        T.expect(!rig.key(KC.returnKey), "Return goes to the application")
        let mark = rig.trace.count
        rig.session.candidatesDidChange?()
        T.expect(!rig.trace.calls(since: mark).contains(.refresh), "not awaited any more")
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
    }

    // The worker stores the words before it notifies, and the notification waits for the main
    // queue (SessionManager::next_words_done, ZYBCore.mm): a key can reach the engine while it
    // holds words nobody has seen. A digit must not type one, Esc must not be eaten.
    for shows in [true, false] {
        let label = shows ? "" : " (next words off here)"
        T.test("next words race\(label): a digit before the notification types no word, the late refresh shows nothing") {
            let rig = rig(text: "我", shows: shows)
            commit(rig)
            T.expect(rig.session.finishNextWords(["好", "们"], notify: false), "stored, not yet told")
            let mark = rig.trace.count
            T.expect(!rig.key(KC.digit1), "the digit is the application's")
            T.expect(!rig.trace.insertedTexts(since: mark).contains("好"), "\(rig.trace.insertedTexts(since: mark))")
            T.expectEqual(rig.client.text, "我你", "no word typed")
            let calls = rig.trace.calls(since: mark)
            let clear = calls.firstIndex(of: .clear)
            let down = calls.firstIndex { if case .key(let key) = $0 { return !key.isKeyUp } else { return false } }
            T.expect(clear != nil && down != nil && clear! < down!, "dropped before the key: \(calls)")
            T.expect(rig.session.heldNextWords.isEmpty)
            let late = rig.trace.count
            rig.session.candidatesDidChange?()
            T.expect(!rig.trace.calls(since: late).contains(.refresh), "not awaited any more")
            T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        }

        T.test("next words race\(label): Esc before the notification is not eaten") {
            let rig = rig(shows: shows)
            commit(rig)
            T.expect(rig.session.finishNextWords(["好", "们"], notify: false))
            T.expect(!rig.key(KC.escape), "Esc goes to the application: nothing was shown")
            T.expect(rig.session.heldNextWords.isEmpty)
            T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        }

        T.test("next words race\(label): a digit while the worker still computes drops its result") {
            let rig = rig(shows: shows)
            commit(rig)
            T.expect(!rig.key(digit0))
            T.expect(!rig.session.finishNextWords(["好"]), "the request is for an earlier place")
            expectDigitPicksNothing(rig, ["好"], "after the worker")
        }
    }

    T.test("next words race: 0 (the tenth word) before the notification types no word either") {
        let rig = rig()
        commit(rig)
        let ten = ["一", "二", "三", "四", "五", "六", "七", "八", "九", "十"]
        T.expect(rig.session.finishNextWords(ten, notify: false))
        let mark = rig.trace.count
        T.expect(!rig.key(digit0))
        T.expect(!rig.trace.insertedTexts(since: mark).contains("十"), "\(rig.trace.insertedTexts(since: mark))")
    }

    T.test("next words race: only digits and Esc drop them first; other keys reach the engine, which drops them") {
        let rig = rig()
        commit(rig)
        T.expect(rig.session.finishNextWords(["好"], notify: false))
        let mark = rig.trace.count
        rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"]))
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "no clear before a letter: \(rig.trace.calls(since: mark))")
        T.expect(rig.adapter.isComposing && rig.session.heldNextWords.isEmpty)
    }

    T.test("next words race: no clear before a digit or Esc when no commit came before") {
        let rig = rig()
        let mark = rig.trace.count
        rig.key(KC.digit1)
        rig.key(KC.escape)
        T.expect(!rig.trace.calls(since: mark).contains(.clear), "\(rig.trace.calls(since: mark))")
        // Nor for the second digit after a commit: the first ended the wait.
        commit(rig)
        rig.key(KC.digit1)
        let second = rig.trace.count
        rig.key(KC.digit2)
        T.expect(!rig.trace.calls(since: second).contains(.clear))
    }

    T.test("next words: a late refresh after a letter refreshes the composition, not the words") {
        let rig = rig()
        commit(rig)
        T.expect(rig.session.finishNextWords(["好"], notify: false))
        rig.type(KC.n, answer: Reply.composing("n", candidates: ["你"]))
        rig.session.candidatesDidChange?()
        T.expect(rig.adapter.isComposing && !rig.adapter.isPredicting)
        T.expectEqual(rig.client.markedString, "n")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["你"])
    }

    T.test("next words: the refresh of an adapter that is not the active one is not taken") {
        let rig = rig()
        commit(rig)
        let other = rig.makeAdapter(factory: FakeSessionFactory(trace: rig.trace))
        other.activate(client: rig.makeClient("B"))
        let mark = rig.trace.count
        rig.adapter.candidatesDidChange()
        T.expect(!rig.trace.calls(since: mark).contains(.refresh))
    }

    // MARK: Words that come late

    /// The words come after `move`: not shown, the engine forgets them, a digit is a digit.
    func expectDropped(_ rig: ScenarioRig, _ what: String, _ move: () -> Void) {
        T.expect(rig.adapter.isAwaitingNextWords, "\(what): awaited")
        move()
        let mark = rig.trace.count
        T.expect(rig.session.finishNextWords(["好", "们"]), what)
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting && !rig.adapter.isAwaitingNextWords, "\(what): shown")
        T.expect(rig.trace.calls(since: mark).contains(.clear), "\(what): the engine forgets them")
        expectDigitPicksNothing(rig, ["好", "们"], what)
    }

    func expectShown(_ rig: ScenarioRig, _ what: String) {
        T.expect(rig.session.finishNextWords(["好", "们"]), what)
        T.expect(rig.window.isVisible && rig.adapter.isPredicting, "\(what): not shown")
    }

    T.test("late next words: not shown when the caret has moved since the commit") {
        let moved = rig(text: "我想说")
        commit(moved)
        expectDropped(moved, "a click") { moved.client.moveSelection(to: 1) }
        let selected = rig(text: "我想说")
        commit(selected)
        expectDropped(selected, "a selection") { selected.client.moveSelection(to: 0, length: 4) }
        let written = rig(text: "我想说")
        commit(written)
        expectDropped(written, "text of the application") { written.client.typeDirectly("嗯") }
    }

    T.test("late next words: not shown in another input box of the same program") {
        let rig = rig()
        commit(rig)
        expectDropped(rig, "another box") { rig.client.clientIdentifierValue = "client-A2" }
    }

    T.test("late next words: not shown after a picked word when the caret has moved") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.key(KC.digit1)
        T.expectEqual(rig.client.text, "我你好")
        expectDropped(rig, "after the picked word") { rig.client.moveSelection(to: 0) }
    }

    T.test("late next words: shown after a picked word where the caret stayed") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.key(KC.digit1)
        expectShown(rig, "after the picked word")
    }

    T.test("late next words: the answer to a modifier does not show them at the new caret") {
        let rig = rig(text: "我")
        commit(rig)
        T.expect(rig.session.finishNextWords(["好", "们"], notify: false))
        rig.client.moveSelection(to: 0)
        rig.modifier(KC.leftShift, FL.leftShiftDown)
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting)
        rig.modifier(KC.leftShift, [])
        expectDigitPicksNothing(rig, ["好", "们"], "after the modifier")
    }

    T.test("late next words: a program that tells its selection late or not at all is not judged") {
        // It still tells the selection from before the commit when the commit was inserted.
        let late = rig(text: "我")
        late.startComposition("ni", candidates: ["你"])
        late.client.selectionAnswer = NSRange(location: 1, length: 0)
        late.type(KC.space, answer: Reply.commit("你们好"))
        late.client.selectionAnswer = nil
        expectShown(late, "a late one")
        let silent = rig(text: "我")
        silent.client.tellsSelection = false
        commit(silent)
        T.expect(silent.session.finishNextWords(["好"]))
        T.expect(!silent.trace.calls().contains(.clear) || silent.adapter.isPredicting || !silent.window.isVisible)
        let quiet = rig(text: "我")
        commit(quiet)
        quiet.client.selectionAnswer = NSRange(location: NSNotFound, length: 0)
        T.expect(quiet.session.finishNextWords(["好"]))
        T.expect(!quiet.adapter.isAwaitingNextWords)
        let unmarked = rig(text: "我")
        unmarked.client.tellsMarkedRange = false
        commit(unmarked)
        unmarked.client.moveSelection(to: 0)
        expectShown(unmarked, "where the commit went in is not known")
    }

    T.test("late next words: a page that takes the place of the shown one is shown") {
        let rig = rig(text: "我")
        showWords(rig)
        rig.session.replaceNextWords(["好吗", "们"])
        T.expect(rig.adapter.isPredicting)
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["好吗", "们"])
        rig.client.moveSelection(to: 0)
        rig.session.replaceNextWords(["呢"])
        T.expect(!rig.window.isVisible && !rig.adapter.isPredicting, "the caret has moved")
        expectDigitPicksNothing(rig, ["呢"], "replaced after the move")
    }

    // MARK: The engine is told the window

    T.test("next words: the key after them tells the engine the window and its words") {
        let rig = rig()
        showWords(rig)
        let mark = rig.trace.count
        rig.key(KC.digit1)
        let down = rig.trace.keys(since: mark).first { !$0.isKeyUp }
        T.expect(down?.candidateWindowVisible == true)
        T.expectEqual(down?.visibleCandidateCount, 3)
        T.expectEqual(down?.wasComposing, false)
    }
}
