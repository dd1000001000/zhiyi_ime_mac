// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #93 (1.9.1), shuangpin's direct aux codes (methods.<lang>.shuangpin.aux_direct): the gather
// key (aux_gather_key, '/' by default, '`' when the lead key is '/') turns the last two letters of
// the input into the aux code. The engine decides all of it (PinyinProcessor::gather_starts); the
// adapter must only let the key reach it while composing, as any other key: no shortcut of its
// own for '/' or '`', the key up before the key down, Shift sent as a modifier, an eaten answer
// eaten whatever the key, and the answer applied as it is (the suffix "jz/" is a number of units
// at the end of the preedit, the candidates with their hints in the engine's order). Esc in that
// state ends the whole composition, as on Windows (the engine resets the context).

import CoreGraphics
import Foundation

@MainActor
func registerAuxDirectTests() {
    typealias T = TestKit

    /// kVK_ANSI_Slash, kVK_ANSI_Grave: literal key codes, so that a mistake in KeyMap shows.
    let slash: UInt16 = 44
    let grave: UInt16 = 50
    let v: UInt16 = 9, f: UInt16 = 3, j: UInt16 = 38

    /// The engine's answer to the gather key after "vfjz": the preedit "vf jz/" (in shuangpin the
    /// display preedit is the keys), the suffix "jz/" three units, 镇 first and two candidates of
    /// the direct aux codes after it with their hints.
    func gathered(_ key: String = "/", error: Bool = false) -> KeyOutput {
        var out = Reply.composing("vf jz\(key)", candidates: ["镇", "振", "震"],
                                  highlighted: error ? -1 : 0)
        out.displayPreedit.auxSuffix = 3
        out.logicalPreedit.auxSuffix = 3
        out.auxError = error
        out.page.input = CandidatePageInput(
            items: [CandidateItem(text: "镇", comment: "jz"), CandidateItem(text: "振", comment: "zhen · jz"),
                    CandidateItem(text: "震", comment: "zhen · jz")],
            highlighted: error ? -1 : 0)
        return out
    }

    /// Types "vfjz" with plain composing answers.
    func typeCode(_ rig: ScenarioRig) {
        rig.type(v, answer: Reply.composing("v", candidates: ["这"]))
        rig.type(f, answer: Reply.composing("vf", candidates: ["真"]))
        rig.type(j, answer: Reply.composing("vf j", candidates: ["真", "镇"]))
        rig.type(KC.z, answer: Reply.composing("vf jz", candidates: ["真", "镇"]))
    }

    T.test("aux direct (#93): the gather key '/' while composing goes to the engine, up then down, alone") {
        let rig = ScenarioRig()
        typeCode(rig)
        let mark = rig.trace.count
        T.expect(rig.type(slash, answer: gathered()), "the engine ate it: the application must not get '/'")
        let keys = rig.trace.keys(since: mark)
        T.expectEqual(keys.map(\.virtualKey), [VK.oem2, VK.oem2])
        T.expectEqual(keys.map(\.isKeyUp), [true, false])
        T.expect(keys.allSatisfy { $0.modifiers.isEmpty }, "\(keys)")
        T.expect(keys.last?.wasComposing == true)
        T.expectEqual(rig.trace.insertedTexts(since: mark), [], "nothing typed into the application")
        T.expect(!rig.trace.calls(since: mark).contains(.commit), "the composition is not ended by '/'")
        T.expectEqual(rig.client.markedString, "vf jz/")
        T.expect(rig.adapter.isComposing)
    }

    T.test("aux direct (#93): the gathered state shows the suffix and the engine's candidates as they are") {
        for error in [false, true] {
            let rig = ScenarioRig()
            typeCode(rig)
            rig.type(slash, answer: gathered(error: error))
            guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
            T.expectEqual(marked.text, "vf jz/")
            // The suffix "jz/" is the part in error when it matches nothing, else focused as the rest.
            T.expectEqual(styleMap(marked), error ? "fffeee" : "ffffff", "error \(error)")
            guard let content = rig.window.lastContent else { return T.fail("no window content") }
            // The direct aux candidates are at 2 and 3 with their hints: nothing reorders or drops them.
            T.expectEqual(content.page.items.map(\.text), ["镇", "振", "震"])
            T.expectEqual(content.page.items.map(\.comment), ["jz", "zhen · jz", "zhen · jz"])
            T.expectEqual(content.page.highlighted, error ? -1 : 0)
            T.expectEqual(content.auxError, error)
            T.expect(rig.window.isVisible)
        }
    }

    T.test("aux direct (#93): with the preedit line the window gets the suffix in bytes") {
        let rig = ScenarioRig()
        rig.settings.pinyinInCandidates = true
        typeCode(rig)
        rig.type(slash, answer: gathered())
        T.expectEqual(rig.window.lastContent?.preedit?.auxSuffixBytes, 3, "\"jz/\" is 3 bytes")
    }

    T.test("aux direct (#93): the gather key '`' (lead key '/') goes to the engine the same way") {
        let rig = ScenarioRig()
        typeCode(rig)
        let mark = rig.trace.count
        T.expect(rig.type(grave, answer: gathered("`")))
        T.expectEqual(rig.trace.keys(since: mark).map(\.virtualKey), [VK.oem3, VK.oem3])
        T.expectEqual(rig.client.markedString, "vf jz`")
        T.expectEqual(rig.trace.insertedTexts(since: mark), [])
    }

    T.test("aux direct (#93): Shift+/ is sent with Shift, the engine's answer decides") {
        // The engine never gathers with Shift (PinyinProcessor::aux_key_usable): '?' commits and
        // types its punctuation there. The adapter adds nothing of its own.
        let rig = ScenarioRig()
        typeCode(rig)
        let mark = rig.trace.count
        T.expect(rig.type(slash, FL.leftShiftDown, answer: Reply.commit("真？")))
        let downs = rig.trace.keys(since: mark).filter { !$0.isKeyUp }
        T.expectEqual(downs.map(\.virtualKey), [VK.oem2])
        T.expectEqual(downs.first?.modifiers, [.shift])
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["真？"])
        T.expect(!rig.adapter.isComposing)
    }

    T.test("aux direct (#93): a key the engine does not take while not composing passes, '/' included") {
        // Nothing composing: the engine does not gather (its '/' symbol paths are its own).
        let rig = ScenarioRig()
        T.expect(!rig.type(slash, answer: Reply.passThrough()), "the application gets '/'")
        T.expect(!rig.adapter.isComposing)
    }

    T.test("aux direct (#93): Esc in the gathered state ends the whole composition, nothing typed") {
        let rig = ScenarioRig()
        typeCode(rig)
        rig.type(slash, answer: gathered())
        let mark = rig.trace.count
        T.expect(rig.type(KC.escape, answer: Reply.closed()), "Esc is eaten")
        let downs = rig.trace.keys(since: mark).filter { !$0.isKeyUp }
        T.expectEqual(downs.map(\.virtualKey), [VK.escape], "Esc goes to the engine, not handled here")
        T.expectEqual(rig.trace.insertedTexts(since: mark).filter { !$0.isEmpty }, [], "nothing committed")
        T.expect(!rig.adapter.isComposing)
        T.expect(rig.client.markedString?.isEmpty ?? true, "the marked text is gone")
        T.expect(!rig.window.isVisible, "the window is hidden")
    }

    T.test("aux direct (#93): Backspace in the gathered state puts the letters back, as the engine answers") {
        let rig = ScenarioRig()
        typeCode(rig)
        rig.type(slash, answer: gathered())
        T.expect(rig.type(KC.delete, answer: Reply.composing("vf jz", candidates: ["真", "镇"])))
        guard let marked = rig.trace.markedTexts().last else { return T.fail("no marked text") }
        T.expectEqual(marked.text, "vf jz")
        T.expectEqual(styleMap(marked), "fffff", "no suffix any more")
        T.expectEqual(rig.window.lastContent?.page.items.map(\.text), ["真", "镇"])
    }

    T.test("aux direct (#93): Space commits the first candidate of the gathered state") {
        let rig = ScenarioRig()
        typeCode(rig)
        rig.type(slash, answer: gathered())
        let mark = rig.trace.count
        T.expect(rig.type(KC.space, answer: Reply.commit("镇")))
        T.expectEqual(rig.trace.insertedTexts(since: mark), ["镇"])
        T.expect(!rig.adapter.isComposing)
    }

    T.test("aux direct (#93): with auto pair on, '/' while composing reads no caret and moves nothing") {
        let rig = ScenarioRig()
        rig.settings.autoPairWanted = true
        typeCode(rig)
        let mark = rig.trace.count
        rig.type(slash, answer: gathered())
        T.expect(!rig.trace.contains(since: mark) { if case .moveCaret = $0 { return true }; return false },
                 "the caret is never tried while composing")
        T.expectEqual(rig.client.markedString, "vf jz/")
    }
}
