// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The switch keys of the Keys page: reading and writing the configuration, refusing a key twice,
// Restore defaults, the recording of a key, the notes and words, and the changes through the model.
// What the C++ code says about the same is in SwitchKeyOracleTests.swift.

import Foundation

private typealias Flag = KeyRecording.Flag

private func combo(_ text: String) -> KeyChoice { .combo(KeyShortcut.parse(text)!) }

private func object(_ members: [String: String]) -> JSONValue {
    .object(members.mapValues(JSONValue.string))
}

/// A document as the input method reports it.
private func reported(shortcuts: [String: String] = [:], taps: [String: String] = [:]) -> JSONValue {
    var keys = ["activate_ime": "disabled", "ascii_toggle": "disabled", "english_style": "Ctrl+;",
                "punct_toggle": "Ctrl+.", "shape_toggle": "Shift+Space", "voice_input": "disabled", "correct": "Ctrl+Alt+G",
                "mixed": "Ctrl+Alt+M"]
    keys.merge(shortcuts) { _, new in new }
    var switchKey = ["Shift_L": "code", "Shift_R": "code", "Control_L": "noop", "Control_R": "noop", "Caps_Lock": "clear"]
    switchKey.merge(taps) { _, new in new }
    return .object(["shortcuts": object(keys), "ascii_composer": .object(["switch_key": object(switchKey)])])
}

private func keys(shortcuts: [String: String] = [:], taps: [String: String] = [:]) -> SwitchKeys {
    SwitchKeys(document: reported(shortcuts: shortcuts, taps: taps))
}

private let defaultChoices: [KeyChoice] = [.tap(.shift, .either), combo("Ctrl+;"), combo("Ctrl+."), combo("Shift+Space"), .none, combo("Ctrl+Alt+G"), combo("Ctrl+Alt+M")]

/// What Restore defaults gives: no punctuation nor width key since Windows 1.9.5.
private let restoredChoices: [KeyChoice] = [.tap(.shift, .either), combo("Ctrl+;"), .none, .none, .none, combo("Ctrl+Alt+G"), combo("Ctrl+Alt+M")]

@MainActor
func registerSwitchKeyTests() {
    func strings(_ language: String) -> UIStrings {
        UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
    }

    TestKit.test("switch keys: the Mac defaults, from a document with and without the keys") {
        TestKit.expectEqual(keys().choices, defaultChoices)
        TestKit.expectEqual(SwitchKeys(document: .object([:])).choices, defaultChoices)
        TestKit.expectEqual(SwitchSlot.inputStyle.defaultShortcut.configString, "Ctrl+;", "Control+; on macOS")
        // A switch_key that is there says it all: a member that is missing does nothing.
        let only = SwitchKeys(document: .object(["ascii_composer": .object(["switch_key": object(["Shift_R": "code"])])]))
        TestKit.expectEqual(only.choice(.chineseEnglish), .tap(.shift, .right))
    }

    TestKit.test("switch keys: a box shows the combination, else the tapped modifier with its side") {
        let k = keys(shortcuts: ["ascii_toggle": "Ctrl+Shift+E", "english_style": "disabled"],
                     taps: ["Control_L": "toggle_style", "Alt_R": "toggle_punct", "Shift_L": "inline_ascii"])
        TestKit.expectEqual(k.choice(.chineseEnglish), combo("Ctrl+Shift+E"), "the combination first")
        TestKit.expectEqual(k.choice(.inputStyle), .tap(.control, .left))
        TestKit.expectEqual(k.choice(.punctuation), combo("Ctrl+."))
        TestKit.expectEqual(k.choice(.voice), .none)
        let sides = keys(shortcuts: ["punct_toggle": "disabled", "shape_toggle": "disabled"],
                         taps: ["Control_L": "toggle_punct", "Control_R": "toggle_shape"])
        TestKit.expectEqual(sides.choice(.punctuation), .tap(.control, .left))
        TestKit.expectEqual(sides.choice(.width), .tap(.control, .right))
        TestKit.expectEqual(keys(shortcuts: ["punct_toggle": "Cmd+."]).choice(.punctuation), .unknown("Cmd+."))
    }

    TestKit.test("switch keys: a key is for one switch, whichever side") {
        let k = keys()
        TestKit.expectEqual(k.refusal(.punctuation, combo("Ctrl+;")), .takenBy(.inputStyle))
        TestKit.expectEqual(k.refusal(.punctuation, combo("Shift+Space")), .takenBy(.width))
        for side in TapSide.allCases {
            TestKit.expectEqual(k.refusal(.punctuation, .tap(.shift, side)), .takenBy(.chineseEnglish), "\(side)")
        }
        TestKit.expectEqual(k.refusal(.punctuation, .tap(.control, .right)), nil)
        TestKit.expectEqual(k.refusal(.chineseEnglish, .tap(.shift, .left)), nil, "its own key, another side")
        TestKit.expectEqual(k.refusal(.inputStyle, combo("Ctrl+;")), nil, "its own combination")
        TestKit.expectEqual(k.refusal(.punctuation, .none), nil)
        let left = k.setting(.punctuation, to: .tap(.control, .left))
        TestKit.expectEqual(left.refusal(.width, .tap(.control, .right)), .takenBy(.punctuation),
                            "left and right Control are one key")
        // The voice key is refused the others' keys by the same rules.
        TestKit.expectEqual(k.refusal(.voice, combo("Ctrl+;")), .takenBy(.inputStyle))
        TestKit.expectEqual(k.refusal(.voice, combo("Shift+Space")), .takenBy(.width))
        TestKit.expectEqual(k.refusal(.voice, .tap(.shift, .right)), .takenBy(.chineseEnglish))
        TestKit.expectEqual(k.refusal(.voice, .tap(.control, .right)), nil)
        TestKit.expectEqual(k.refusal(.voice, combo("Ctrl+Alt+V")), nil)
        TestKit.expectEqual(k.refusal(.voice, .none), nil)
        TestKit.expectEqual(k.refusal(.voice, .combo(KeyShortcut(modifiers: KeyShortcut.control, virtualKey: 0x56))),
                            .notASwitchKey, "Control+V is paste")
        TestKit.expectEqual(keys(shortcuts: ["activate_ime": "Ctrl+Alt+Z"]).refusal(.voice, combo("Ctrl+Alt+Z")), .activateShortcut)
        // A modifier that is the voice key is not taken away either.
        let voice = keys(shortcuts: ["voice_input": "F9"], taps: ["Alt_R": "toggle_voice"])
        TestKit.expectEqual(voice.refusal(.width, combo("F9")), .takenBy(.voice))
        TestKit.expectEqual(voice.refusal(.width, .tap(.option, .left)), .takenBy(.voice), "a tap behind a combination")
        // The Windows activation shortcut, and keys no switch may be.
        TestKit.expectEqual(keys(shortcuts: ["activate_ime": "Ctrl+Alt+Z"]).refusal(.width, combo("Ctrl+Alt+Z")), .activateShortcut)
        TestKit.expectEqual(k.refusal(.width, .combo(KeyShortcut(modifiers: KeyShortcut.control, virtualKey: 0x43))), .notASwitchKey)
        TestKit.expectEqual(k.refusal(.width, .combo(KeyShortcut(modifiers: 0, virtualKey: 0x45))), .notASwitchKey)
    }

    TestKit.test("switch keys: setting one switch rewrites its keys and no other action") {
        let hand = keys(taps: ["Shift_L": "inline_ascii", "Shift_R": "inline_ascii", "Alt_L": "toggle_voice"])
        let punct = hand.setting(.punctuation, to: .tap(.control, .right))
        TestKit.expectEqual(punct.tapActions["Control_R"], "toggle_punct")
        TestKit.expectEqual(punct.tapActions["Control_L"], "noop")
        TestKit.expectEqual(punct.tapActions["Shift_L"], "inline_ascii", "another switch's action stays")
        TestKit.expectEqual(punct.tapActions["Alt_L"], "toggle_voice")
        TestKit.expectEqual(punct.shortcuts[.punctuation], "disabled")
        TestKit.expectEqual(punct.choice(.punctuation), .tap(.control, .right))
        let moved = hand.setting(.chineseEnglish, to: .tap(.shift, .left))
        TestKit.expectEqual(moved.tapActions["Shift_L"], "inline_ascii")
        TestKit.expectEqual(moved.tapActions["Shift_R"], "noop")
        TestKit.expectEqual(hand.setting(.chineseEnglish, to: .tap(.control, .either)).tapActions["Control_L"], "inline_ascii",
                            "the switch's own action goes with it")
        let toCombo = keys().setting(.chineseEnglish, to: combo("Ctrl+Shift+E"))
        TestKit.expectEqual(toCombo.shortcuts[.chineseEnglish], "Ctrl+Shift+E")
        TestKit.expectEqual([toCombo.tapActions["Shift_L"], toCombo.tapActions["Shift_R"]], ["noop", "noop"])
        TestKit.expectEqual(toCombo.setting(.chineseEnglish, to: .tap(.shift, .either)).tapActions["Shift_L"], "code")
        let cleared = keys().setting(.chineseEnglish, to: .none)
        TestKit.expectEqual(cleared.choice(.chineseEnglish), .none)
        TestKit.expectEqual(keys().setting(.chineseEnglish, to: .tap(.shift, .either)), keys(), "the same key changes nothing")
    }

    TestKit.test("switch keys: writing changes only what differs, and a patch carries the whole set") {
        let document = reported().setting(["theme"], to: .string("moon_dark"))
        TestKit.expectEqual(SwitchKeys(document: document).writing(to: document), document)
        let next = SwitchKeys(document: document).setting(.punctuation, to: combo("Ctrl+,"))
        let written = next.writing(to: document)
        TestKit.expectEqual(MergePatch.diff(from: document, to: written),
                            .object(["shortcuts": object(["punct_toggle": "Ctrl+,"])]))
        let patch = SwitchKeys.completing(MergePatch.diff(from: document, to: written)!, from: written)
        TestKit.expectEqual(patch, .object([
            "shortcuts": object(["ascii_toggle": "disabled", "english_style": "Ctrl+;", "punct_toggle": "Ctrl+,",
                                 "shape_toggle": "Shift+Space", "voice_input": "disabled", "correct": "Ctrl+Alt+G", "mixed": "Ctrl+Alt+M"]),
            "ascii_composer": .object(["switch_key": object(["Shift_L": "code", "Shift_R": "code", "Control_L": "noop",
                                                             "Control_R": "noop"])]),
        ]), "the voice key as it is reported, not Caps Lock, not activate_ime")
        let other: JSONValue = .object(["theme": .string("moon_light"), "shortcuts": object(["page_up": "-"])])
        TestKit.expectEqual(SwitchKeys.completing(other, from: written), other, "a patch without switch keys is as it is")
        // A document without switch_key gets it whole: one member alone would silence the others.
        let bare = SwitchKeys(document: .object([:])).setting(.punctuation, to: .tap(.control, .either))
        TestKit.expectEqual(SwitchKeys(document: bare.writing(to: .object([:]))).choices,
                            [.tap(.shift, .either), combo("Ctrl+;"), .tap(.control, .either), combo("Shift+Space"), .none, combo("Ctrl+Alt+G"), combo("Ctrl+Alt+M")])
    }

    TestKit.test("switch keys: the voice key's box takes all its keys with it") {
        // A combination in the box and a tap behind it: the input method uses both.
        let both = keys(shortcuts: ["voice_input": "F9"], taps: ["Alt_R": "toggle_voice"])
        TestKit.expectEqual(both.choice(.voice), combo("F9"))
        let cleared = both.setting(.voice, to: .none)
        TestKit.expectEqual(cleared.choice(.voice), .none)
        TestKit.expectEqual([cleared.shortcuts[.voice], cleared.tapActions["Alt_R"]], ["disabled", "noop"])
        let control = both.setting(.voice, to: .tap(.control, .right))
        TestKit.expectEqual(control.choice(.voice), .tap(.control, .right))
        TestKit.expectEqual([control.shortcuts[.voice], control.tapActions["Alt_R"], control.tapActions["Control_R"],
                             control.tapActions["Control_L"]], ["disabled", "noop", "toggle_voice", "noop"])
        TestKit.expectEqual(control.tapActions["Shift_L"], "code", "no other switch's action")
        // A change of the voice key alone writes the whole set.
        let document = reported()
        let written = SwitchKeys(document: document).setting(.voice, to: combo("F9")).writing(to: document)
        let patch = SwitchKeys.completing(MergePatch.diff(from: document, to: written)!, from: written)
        TestKit.expectEqual(patch.value(at: ["shortcuts", "voice_input"]), .string("F9"))
        TestKit.expectEqual(patch.value(at: ["shortcuts", "punct_toggle"]), .string("Ctrl+."))
        TestKit.expectEqual(patch.value(at: ["ascii_composer", "switch_key", "Shift_L"]), .string("code"))
        TestKit.expectEqual(patch.value(at: ["voice"]), nil, "tapped or held is not part of it")
    }

    TestKit.test("switch keys: a tap no box shows is not given to the voice key, nor taken from it") {
        // Written by hand: a combination in the Chinese/English box and a tap of Shift behind it.
        let hidden = keys(shortcuts: ["ascii_toggle": "F7"], taps: ["Shift_L": "inline_ascii", "Shift_R": "noop"])
        TestKit.expectEqual(hidden.choice(.chineseEnglish), combo("F7"))
        for side in TapSide.allCases {
            TestKit.expectEqual(hidden.refusal(.voice, .tap(.shift, side)), .takenBy(.chineseEnglish), "\(side)")
        }
        TestKit.expectEqual(hidden.refusal(.voice, .tap(.option, .right)), nil)
        TestKit.expectEqual(hidden.refusal(.voice, combo("F9")), nil)
        // A second modifier of a switch: its box shows the first only.
        let second = keys(shortcuts: ["punct_toggle": "disabled"],
                          taps: ["Control_R": "toggle_punct", "Alt_L": "toggle_punct"])
        TestKit.expectEqual(second.choice(.punctuation), .tap(.control, .right))
        TestKit.expectEqual(second.refusal(.voice, .tap(.option, .either)), .takenBy(.punctuation))
        // The voice key's own hidden tap is its own.
        let own = keys(shortcuts: ["voice_input": "F9"], taps: ["Alt_R": "toggle_voice"])
        TestKit.expectEqual(own.refusal(.voice, .tap(.option, .right)), nil)
        // Choosing what the box shows already changes nothing, and is not refused.
        let split = keys(shortcuts: ["voice_input": "disabled", "ascii_toggle": "F7"],
                         taps: ["Alt_L": "toggle_voice", "Alt_R": "inline_ascii"])
        TestKit.expectEqual(split.choice(.voice), .tap(.option, .left))
        TestKit.expectEqual(split.refusal(.voice, .tap(.option, .left)), nil)
        TestKit.expectEqual(split.refusal(.voice, .tap(.option, .either)), .takenBy(.chineseEnglish))
        // Clearing the box of the switch gives up its hidden tap.
        let cleared = hidden.setting(.chineseEnglish, to: .none)
        TestKit.expectEqual(cleared.refusal(.voice, .tap(.shift, .right)), nil)
        // Refused through the editor: nothing is sent.
        let (model, backend) = await loaded(reported(shortcuts: ["ascii_toggle": "F7"], taps: ["Shift_L": "inline_ascii", "Shift_R": "noop"]))
        let editor = SwitchKeysEditor()
        TestKit.expect(!editor.choose(.voice, .tap(.shift, .either), in: model))
        TestKit.expectEqual(editor.refused, .init(slot: .voice, reason: .takenBy(.chineseEnglish)))
        await model.flush()
        let patches = await backend.receivedPatches
        TestKit.expectEqual(patches.count, 0)
        TestKit.expectEqual(SwitchKeys(document: model.document).tapActions["Shift_L"], "inline_ascii")
    }

    TestKit.test("switch keys: a box that records says to press a key; why one was not taken is under the row") {
        for code in ["zh-CN", "en-US"] {
            let strings = strings(code)
            TestKit.expectEqual(SwitchKeyText.box(.tap(.shift, .either), recording: true, strings), strings("keys.press"))
            TestKit.expectEqual(SwitchKeyText.box(.tap(.shift, .either), recording: false, strings), "Shift")
        }
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SwitchKeyViews.swift")
        TestKit.expect(views.contains("SwitchKeyText.box(choice, recording: recorder.slot == slot, text.strings)"))
        // The reason's one place: the text under the row, which wraps.
        TestKit.expectEqual(views.components(separatedBy: "rejection.map { text.tr($0.textKey) }").count, 2)
        TestKit.expect(views.contains("Text(rejected)\n                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)"))
    }

    TestKit.test("switch keys: under the voice key, a combination that is to be held is said not to be") {
        TestKit.expectEqual(SwitchKeyText.holdNote(mode: "hold", voiceKey: combo("F9")), "mac.keys.voice_hold_combo")
        TestKit.expectEqual(SwitchKeyText.holdNote(mode: "tap", voiceKey: combo("F9")), nil)
        TestKit.expectEqual(SwitchKeyText.holdNote(mode: "hold", voiceKey: .tap(.option, .right)), nil)
        TestKit.expectEqual(SwitchKeyText.holdNote(mode: "hold", voiceKey: .none), nil)
        TestKit.expectEqual(SwitchSlot.voice.hintKey, "mac.keys.voice_hint")
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SwitchKeyViews.swift")
        TestKit.expect(views.contains(#"SwitchKeyText.holdNote(mode: model.string("voice.key_mode"), voiceKey: choice)"#))
        TestKit.expect(views.contains("if slot == .voice { voiceMode }"), "the menu is beside the voice key only")
        // The input method's own rule, which the note repeats.
        let rule = readText(TestKit.repositoryRoot + "/mac/core/voice_key.h")
        TestKit.expect(rule.contains("the combination is never held"))
    }

    // Windows 1.8.2 (restore_defaults of basic_view_model.cc): each page restores its own boxes. The
    // Keys page's four take their defaults and the voice key stays, unless it has a key one of them
    // now has (keys.voice_cleared); the Voice input page's restore empties the voice key.
    TestKit.test("switch keys: each page restores its own boxes, and a clash on the other page is cleared") {
        let changed = keys(shortcuts: ["ascii_toggle": "Ctrl+E", "english_style": "Ctrl+Space", "punct_toggle": "disabled",
                                       "shape_toggle": "F8", "voice_input": "F9"],
                           taps: ["Shift_L": "noop", "Shift_R": "noop", "Control_L": "toggle_punct", "Alt_R": "toggle_voice"])
        let keysPage = changed.restoringDefaults(slots: SwitchSlot.keysPage)
        TestKit.expectEqual(Array(keysPage.keys.choices.prefix(4)), Array(restoredChoices.prefix(4)))
        TestKit.expectEqual(keysPage.keys.choice(.voice), combo("F9"), "the voice key is the Voice input page's")
        TestKit.expectEqual(keysPage.keys.tapActions["Alt_R"], "toggle_voice")
        TestKit.expectEqual(keysPage.keys.tapActions["Control_L"], "noop")
        TestKit.expectEqual(keysPage.cleared, [])
        // The whole set at its defaults is still what the engine's reset is (SwitchKeyOracleTests).
        TestKit.expectEqual(changed.restoringDefaults().choices, restoredChoices)
        // A voice key on a key a restored box takes: cleared, and said.
        for clash in [keys(shortcuts: ["shape_toggle": "F8", "voice_input": "Ctrl+;", "english_style": "F6"]),
                      keys(taps: ["Shift_L": "noop", "Shift_R": "toggle_voice"])] {
            let restored = clash.restoringDefaults(slots: SwitchSlot.keysPage)
            TestKit.expectEqual(restored.cleared, [.voice])
            TestKit.expectEqual(restored.keys.choice(.voice), .none)
            TestKit.expectEqual(Array(restored.keys.choices.prefix(4)), Array(restoredChoices.prefix(4)))
        }
        TestKit.expectEqual(SwitchKeyText.clearedNote([.voice], restoredOn: .keys, strings("en-US")), strings("en-US")("keys.voice_cleared"))
        TestKit.expectEqual(SwitchKeyText.clearedNote([], restoredOn: .keys, strings("en-US")), nil)
        // The Voice input page: the voice key goes (its default is none), the others stay.
        for voiceKey in [keys(shortcuts: ["shape_toggle": "F8", "voice_input": "F9"]), keys(shortcuts: ["voice_input": "Win+H"]),
                         keys(taps: ["Alt_L": "toggle_voice"])] {
            let restored = voiceKey.restoringDefaults(slots: [.voice])
            TestKit.expectEqual(restored.keys.choice(.voice), .none)
            TestKit.expectEqual(Array(restored.keys.choices.prefix(4)), Array(voiceKey.choices.prefix(4)))
            TestKit.expectEqual(restored.cleared, [])
        }
        let english = strings("en-US")
        TestKit.expectEqual(SwitchKeyText.clearedNote([.width], restoredOn: .voice, english),
                            english.format("keys.other_cleared", [SwitchKeyText.slot(.width, english), english("nav.keys")]))
        TestKit.expectEqual(SwitchKeyText.restoreQuestion(.keys, english), english("keys.restore_confirm"))
        TestKit.expectEqual(SwitchKeyText.restoreQuestion(.voice, english), english("voice.key_restore_confirm"))
        // A key taken by a box of the other page names that page (keys.taken_on_page).
        TestKit.expectEqual(SwitchKeyText.refusal(.takenBy(.width), for: .voice, english),
                            english.format("keys.taken_on_page", [SwitchKeyText.slot(.width, english), english("nav.keys")]))
        TestKit.expectEqual(SwitchKeyText.refusal(.takenBy(.width), for: .punctuation, english),
                            english.format("keys.taken", [SwitchKeyText.slot(.width, english)]))
        for (language, none) in [("zh-CN", "中英文标点：无\n全角/半角：无"), ("zh-TW", "中英文標點：無\n全形/半形：無"),
                                 ("en-US", "Punctuation: none\nFull/half width: none")] {
            TestKit.expect(strings(language)("keys.restore_confirm").contains("Control + ;"), "the question names the Mac default")
            TestKit.expect(strings(language)("keys.restore_confirm").contains(none), "and what has no key")
        }
    }

    TestKit.test("switch keys: recording takes a combination at its key down and says why not") {
        func press(_ code: UInt16, _ flags: UInt, repeated: Bool = false) -> KeyRecording.Step {
            var recording = KeyRecording()
            return recording.keyDown(keyCode: code, flags: flags, isRepeat: repeated)
        }
        TestKit.expectEqual(press(41, Flag.control), .choose(combo("Ctrl+;")))
        TestKit.expectEqual(press(14, Flag.control | Flag.shift), .choose(combo("Ctrl+Shift+E")))
        TestKit.expectEqual(press(49, Flag.shift), .choose(combo("Shift+Space")))
        TestKit.expectEqual(press(96, 0x800000), .choose(combo("F5")), "the function flag is no modifier")
        TestKit.expectEqual(press(14, Flag.option), .choose(combo("Alt+E")))
        TestKit.expectEqual(press(14, Flag.control, repeated: true), .ignore)
        TestKit.expectEqual(press(53, 0), .cancel)
        TestKit.expectEqual(press(53, Flag.control), .reject(.unsupported))
        TestKit.expectEqual(press(14, 0), .reject(.needsCombination))
        TestKit.expectEqual(press(14, Flag.shift), .reject(.needsCombination))
        TestKit.expectEqual(press(8, Flag.control), .reject(.common), "Control+C")
        TestKit.expectEqual(press(48, Flag.control), .reject(.unsupported), "Tab")
        TestKit.expectEqual(press(111, 0), .reject(.unsupported), "F12")
        TestKit.expectEqual(press(14, Flag.command), .reject(.command))
        TestKit.expectEqual(press(14, Flag.command | Flag.control), .reject(.command))
    }

    TestKit.test("switch keys: recording takes a modifier released alone, as either side") {
        let leftShift = Flag.shift | 0x02, rightShift = Flag.shift | 0x04, rightControl = Flag.control | 0x2000
        var recording = KeyRecording()
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: leftShift), .ignore)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: 0), .choose(.tap(.shift, .either)))
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 62, flags: rightControl)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 62, flags: 0), .choose(.tap(.control, .either)))
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 61, flags: Flag.option)  // no device bits
        TestKit.expectEqual(recording.flagsChanged(keyCode: 61, flags: 0), .choose(.tap(.option, .either)))
        // Right Shift goes up while the left one stays: that is its release.
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 56, flags: leftShift)
        _ = recording.flagsChanged(keyCode: 60, flags: leftShift | rightShift)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 60, flags: leftShift), .choose(.tap(.shift, .either)))
        // Two kinds of modifier are no tap; after all are up the next tap counts again.
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 59, flags: Flag.control)
        _ = recording.flagsChanged(keyCode: 56, flags: Flag.control | Flag.shift)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: Flag.control), .ignore)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 59, flags: 0), .ignore)
        _ = recording.flagsChanged(keyCode: 59, flags: Flag.control)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 59, flags: 0), .choose(.tap(.control, .either)))
        // A key in between.
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 56, flags: leftShift)
        TestKit.expectEqual(recording.keyDown(keyCode: 14, flags: leftShift, isRepeat: false), .reject(.needsCombination))
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: 0), .ignore)
        // Command, before or after, and Caps Lock.
        recording = KeyRecording()
        TestKit.expectEqual(recording.flagsChanged(keyCode: 55, flags: Flag.command), .reject(.command))
        _ = recording.flagsChanged(keyCode: 56, flags: Flag.command | Flag.shift)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: Flag.command), .ignore)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 55, flags: 0), .ignore)
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 56, flags: Flag.shift)
        _ = recording.flagsChanged(keyCode: 55, flags: Flag.shift | Flag.command)
        _ = recording.flagsChanged(keyCode: 55, flags: Flag.shift)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: 0), .ignore, "Command came in between")
        recording = KeyRecording()
        TestKit.expectEqual(recording.flagsChanged(keyCode: 57, flags: Flag.capsLock), .reject(.unsupported))
        // A modifier held when the recording starts is no tap, and neither is one added to it.
        recording = KeyRecording(flags: Flag.control)
        _ = recording.flagsChanged(keyCode: 56, flags: Flag.control | Flag.shift)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 56, flags: Flag.control), .ignore)
        TestKit.expectEqual(recording.flagsChanged(keyCode: 59, flags: 0), .ignore)
        // Fn alone is nothing.
        recording = KeyRecording()
        TestKit.expectEqual(recording.flagsChanged(keyCode: 63, flags: 0x800000), .ignore)
    }

    TestKit.test("switch keys: no tap when a key went to macOS or another program while the modifier was down") {
        // The clock: now is 100; `last` is when the last key went down, wherever it went.
        func tap(downAt: Double, lastKeyAt last: Double, flags: UInt = Flag.control) -> (KeyRecording, KeyRecording.Step) {
            let activity = KeyboardActivity(secondsSinceKeyDown: { 100 - last }, uptime: { 100 })
            var recording = KeyRecording()
            _ = recording.flagsChanged(keyCode: 59, flags: flags, time: downAt, keyPressedSince: activity.keyPressed(since:))
            let step = recording.flagsChanged(keyCode: 59, flags: 0, time: 99, keyPressedSince: activity.keyPressed(since:))
            return (recording, step)
        }
        TestKit.expectEqual(tap(downAt: 90, lastKeyAt: 95).1, .reject(.takenElsewhere), "Control+Space went to the input sources")
        TestKit.expectEqual(tap(downAt: 90, lastKeyAt: 40).1, .choose(.tap(.control, .either)), "a key long before")
        TestKit.expectEqual(tap(downAt: 90, lastKeyAt: 89.9).1, .choose(.tap(.control, .either)), "a key just before")
        // The next tap, with no key in between, counts again.
        var (recording, step) = tap(downAt: 90, lastKeyAt: 95)
        TestKit.expectEqual(step, .reject(.takenElsewhere))
        let quiet = KeyboardActivity(secondsSinceKeyDown: { 105 - 95 }, uptime: { 105 })
        _ = recording.flagsChanged(keyCode: 59, flags: Flag.control, time: 101, keyPressedSince: quiet.keyPressed(since:))
        TestKit.expectEqual(recording.flagsChanged(keyCode: 59, flags: 0, time: 102, keyPressedSince: quiet.keyPressed(since:)),
                            .choose(.tap(.control, .either)))
        // The time asked about is that of the first modifier down, not of a later one.
        var asked: [Double] = []
        let ask: (Double) -> Bool = { asked.append($0); return false }
        recording = KeyRecording()
        _ = recording.flagsChanged(keyCode: 56, flags: Flag.shift | 0x02, time: 10, keyPressedSince: ask)
        _ = recording.flagsChanged(keyCode: 60, flags: Flag.shift | 0x06, time: 11, keyPressedSince: ask)
        _ = recording.flagsChanged(keyCode: 60, flags: Flag.shift | 0x02, time: 12, keyPressedSince: ask)
        TestKit.expectEqual(asked, [10])
        let recorder = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/KeyRecorder.swift")
        TestKit.expect(recorder.contains("CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)"))
        TestKit.expect(recorder.contains("init(activity: KeyboardActivity = .system)"), "the window's recorder asks the system")
    }

    TestKit.test("switch keys: the recorder's key table is the input method's") {
        let source = readText(TestKit.repositoryRoot + "/mac/ime/Adapter/KeyMap.swift")
        var constants: [String: UInt32] = [:]
        for match in allMatches(#"static let (\w+): UInt32 = 0x([0-9A-Fa-f]+)"#, in: source) {
            constants[match[1]] = UInt32(match[2], radix: 16)
        }
        var table: [UInt16: UInt32] = [:]
        for match in allMatches(#"\((\d+), "([A-Z0-9])"\)"#, in: source) {
            table[UInt16(match[1])!] = UInt32(Character(match[2]).asciiValue!)
        }
        for match in allMatches(#"\((\d+), VK\.(\w+)\)"#, in: source) { table[UInt16(match[1])!] = constants[match[2]] }
        let functionKeys = firstMatch(#"let functionKeys: \[UInt16\] = \[(.*?)\n        \]"#, in: source)?[1] ?? ""
        let codes = allMatches(#"(\d+),"#, in: functionKeys.replacingOccurrences(of: #"//[^\n]*"#, with: "", options: .regularExpression))
        for (offset, match) in codes.enumerated() { table[UInt16(match[1])!] = KeyShortcut.f1 + UInt32(offset) }
        TestKit.expect(table.count > 80, "read \(table.count) keys of KeyMap.swift")
        let shortcutKeys = table.filter { KeyShortcut.keyName($0.value) != nil }
        TestKit.expectEqual(KeyRecording.virtualKeys, shortcutKeys)
        TestKit.expectEqual(KeyRecording.virtualKeys[KeyRecording.escapeKeyCode], nil)
        TestKit.expectEqual(table[KeyRecording.escapeKeyCode], 0x1B)
        TestKit.expectEqual(Set(KeyRecording.virtualKeys.values).count, 26 + 10 + 11 + 11 + 1, "letters, digits, punctuation, F1-F11, Space")
    }

    TestKit.test("switch keys: 改错 has combinations only, and gives way to the others") {
        func with(_ on: Bool, _ shortcuts: [String: String] = [:]) -> SwitchKeys {
            SwitchKeys(document: reported(shortcuts: shortcuts).setting(AdvancedKeys.enable.path, to: .bool(on))
                .setting(AdvancedKeys.correct.path, to: .bool(true)))
        }
        TestKit.expectEqual(with(true).refusal(.correct, .tap(.control, .either)), .needsCombination)
        TestKit.expectEqual(with(true).refusal(.correct, combo("Ctrl+;")), .takenBy(.inputStyle))
        TestKit.expectEqual(with(true).refusal(.correct, combo("Ctrl+V")), .notASwitchKey)
        TestKit.expectEqual(with(true).setting(.correct, to: combo("Ctrl+Alt+K")).shortcuts[.correct], "Ctrl+Alt+K")
        // While it works its key is its own; while it is off, any switch may take the key.
        TestKit.expectEqual(with(true).refusal(.punctuation, combo("Ctrl+Alt+G")), .takenBy(.correct))
        TestKit.expectEqual(with(false).refusal(.punctuation, combo("Ctrl+Alt+G")), nil)
        let taken = with(false).setting(.punctuation, to: combo("Ctrl+Alt+G"))
        TestKit.expectEqual([taken.choice(.punctuation), taken.choice(.correct)], [combo("Ctrl+Alt+G"), .none])
        TestKit.expectEqual(with(true, ["activate_ime": "Ctrl+Alt+G"]).givingWay().choice(.correct), .none)
        // Its own restore; the Keys page's leaves it.
        let own = with(true, ["correct": "Ctrl+Alt+K"])
        TestKit.expectEqual(own.restoringDefaults(slots: [.correct]).keys.choice(.correct), combo("Ctrl+Alt+G"))
        TestKit.expectEqual(own.restoringDefaults(slots: SwitchSlot.keysPage).keys.choice(.correct), combo("Ctrl+Alt+K"))
        TestKit.expectEqual(with(true, ["correct": "disabled", "punct_toggle": "Ctrl+Alt+G"])
            .restoringDefaults(slots: [.correct]).keys.choice(.correct), .none, "the default key is taken")
    }

    TestKit.test("switch keys: notes for the shortcuts macOS and its programs use, none for the defaults") {
        func advice(_ text: String) -> String? { SystemShortcutAdvice.textKey(for: KeyShortcut.parse(text)!) }
        for slot in SwitchSlot.allCases {
            TestKit.expectEqual(SystemShortcutAdvice.textKey(for: slot.defaultShortcut), nil, "\(slot)")
        }
        TestKit.expectEqual(advice("Ctrl+Space"), "mac.keys.advice_input_source")
        TestKit.expectEqual(advice("Ctrl+Alt+Space"), "mac.keys.advice_input_source")
        TestKit.expectEqual(advice("F5"), "mac.keys.advice_function_key")
        TestKit.expectEqual(advice("F11"), "mac.keys.advice_function_key")
        TestKit.expectEqual(advice("Ctrl+F2"), "mac.keys.advice_keyboard_focus")
        TestKit.expectEqual(advice("Ctrl+F8"), "mac.keys.advice_keyboard_focus")
        TestKit.expectEqual(advice("Ctrl+F9"), nil)
        TestKit.expectEqual(advice("Ctrl+1"), "mac.keys.advice_desktops")
        TestKit.expectEqual(advice("Ctrl+E"), "mac.keys.advice_editing")
        TestKit.expectEqual(advice("Ctrl+`"), "mac.keys.advice_editing")
        TestKit.expectEqual(advice("Alt+E"), "mac.keys.advice_option")
        TestKit.expectEqual(advice("Alt+Shift+;"), "mac.keys.advice_option")
        TestKit.expectEqual(advice("Ctrl+Alt+E"), nil)
        TestKit.expectEqual(advice("Ctrl+Shift+E"), nil)
    }

    TestKit.test("switch keys: the words of a box, in both languages") {
        let zh = strings("zh-CN"), en = strings("en-US")
        TestKit.expectEqual(SwitchKeyText.name(of: .tap(.control, .right), zh), "右 Control")
        TestKit.expectEqual(SwitchKeyText.name(of: .tap(.option, .left), en), "Left Option")
        TestKit.expectEqual(SwitchKeyText.name(of: .tap(.shift, .either), en), "Shift")
        TestKit.expectEqual(SwitchKeyText.name(of: combo("Ctrl+Alt+Shift+E"), en), "Control + Option + Shift + E")
        TestKit.expectEqual(SwitchKeyText.name(of: .none, zh), "无")
        TestKit.expectEqual(SwitchKeyText.side(.either, of: .shift, zh), "左右都可")
        TestKit.expectEqual(SwitchKeyText.side(.left, of: .control, en), "Left Control only")
        // Windows 1.9.0 named the two switches "switch language" and "switch input method".
        TestKit.expectEqual(SwitchKeyText.refusal(.takenBy(.inputStyle), zh), "已被“切换输入方式”使用，未更改")
        TestKit.expectEqual(SwitchKeyText.refusal(.takenBy(.voice), en), "Used by \"Voice input\", not changed")
        for strings in [zh, en] {
            var keys = SwitchSlot.allCases.map(\.labelKey) + SwitchSlot.allCases.compactMap(\.hintKey)
            keys += ModifierFamily.allCases.map(\.textKey)
            keys += [KeyRecording.Rejection.unsupported, .common, .needsCombination, .command, .takenElsewhere].map(\.textKey)
            keys += ["F5", "Ctrl+Space", "Ctrl+F2", "Ctrl+1", "Ctrl+E", "Alt+E"].compactMap {
                SystemShortcutAdvice.textKey(for: KeyShortcut.parse($0)!)
            }
            for key in keys { TestKit.expect(strings.resolution(of: key).layer != nil, "\(key) in \(strings.language)") }
        }
    }

    // ---- through the model ----

    @MainActor func loaded(_ document: JSONValue) async -> (ConfigModel, FakeBackend) {
        let backend = FakeBackend(config: document)
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        return (model, backend)
    }

    TestKit.test("switch keys: a change is saved at once, whole; a refused one sends nothing") {
        let (model, backend) = await loaded(reported())
        let editor = SwitchKeysEditor()
        TestKit.expect(!editor.choose(.punctuation, combo("Ctrl+;"), in: model))
        TestKit.expectEqual(editor.refused, SwitchKeysEditor.Refused(slot: .punctuation, reason: .takenBy(.inputStyle)))
        TestKit.expect(!model.hasUnsavedChanges, "refused: nothing to save")
        TestKit.expect(editor.choose(.punctuation, combo("Ctrl+,"), in: model))
        TestKit.expectEqual(editor.refused, nil)
        await editor.checking?.value
        let patches = await backend.receivedPatches
        TestKit.expectEqual(patches.count, 1)
        TestKit.expectEqual(patches.first?.value(at: ["shortcuts", "punct_toggle"]), .string("Ctrl+,"))
        TestKit.expectEqual(patches.first?.value(at: ["shortcuts", "english_style"]), .string("Ctrl+;"), "the whole set")
        TestKit.expectEqual(patches.first?.value(at: ["ascii_composer", "switch_key", "Shift_L"]), .string("code"))
        TestKit.expectEqual(patches.first?.value(at: ["shortcuts", "voice_input"]), .string("disabled"), "as reported")
        let saved = await backend.config
        TestKit.expectEqual(SwitchKeys(document: saved).choice(.punctuation), combo("Ctrl+,"))
        TestKit.expect(!editor.notKept && !model.hasUnsavedChanges)
        // The same key again, or clearing an empty box, saves nothing.
        TestKit.expect(editor.choose(.punctuation, combo("Ctrl+,"), in: model))
        await model.flush()
        let after = await backend.receivedPatches.count
        TestKit.expectEqual(after, 1)
        // Restore defaults of the Keys page.
        TestKit.expect(editor.restoreDefaults(on: .keys, in: model))
        await editor.checking?.value
        let restored = await backend.config
        TestKit.expectEqual(SwitchKeys(document: restored).choices, restoredChoices)
        TestKit.expectEqual(restored.value(at: ["ascii_composer", "switch_key", "Caps_Lock"]), .string("clear"), "kept")
        // The Voice input page's: the voice key and how it is pressed.
        TestKit.expect(editor.choose(.voice, combo("F9"), in: model))
        model.set("voice.key_mode", .string("hold"))
        await editor.checking?.value
        TestKit.expect(editor.restoreDefaults(on: .voice, in: model))
        await editor.checking?.value
        await model.flush()
        let voice = await backend.config
        TestKit.expectEqual(SwitchKeys(document: voice).choice(.voice), .none)
        TestKit.expectEqual(model.string("voice.key_mode"), "tap")
        TestKit.expectEqual(editor.cleared, [])
    }

    TestKit.test("switch keys: under 改错 and under 混输, Restore defaults restores that key alone") {
        func own(voice: String = "disabled") -> JSONValue {
            reported(shortcuts: ["correct": "Ctrl+Alt+K", "mixed": "Ctrl+Alt+J", "voice_input": voice])
                .setting(AdvancedKeys.enable.path, to: .bool(true)).setting(AdvancedKeys.correct.path, to: .bool(true))
        }
        // A voice key on 混输's default is no concern of 改错's.
        for voice in ["disabled", "Ctrl+Alt+M"] {
            let (model, _) = await loaded(own(voice: voice)), editor = SwitchKeysEditor()
            TestKit.expect(editor.restoreDefaults(on: .playground, in: model))
            await editor.checking?.value
            let now = SwitchKeys(document: model.document)
            TestKit.expectEqual(now.choice(.correct), combo("Ctrl+Alt+G"))
            TestKit.expectEqual(now.choice(.mixed), combo("Ctrl+Alt+J"))
            TestKit.expectEqual(editor.blocked, nil)
        }
        let (model, _) = await loaded(own()), editor = SwitchKeysEditor()
        TestKit.expect(editor.restoreMixed(in: model))
        await editor.checking?.value
        let now = SwitchKeys(document: model.document)
        TestKit.expectEqual(now.choice(.mixed), combo("Ctrl+Alt+M"))
        TestKit.expectEqual(now.choice(.correct), combo("Ctrl+Alt+K"))
    }

    TestKit.test("switch keys: keys the input method did not keep are said, a failed save has its own message") {
        let (model, backend) = await loaded(reported())
        let editor = SwitchKeysEditor()
        // The engine falls back to its defaults (reset_switch_keys).
        await backend.setNormalizer { $0.setting(["shortcuts", "punct_toggle"], to: .string("Ctrl+.")) }
        TestKit.expect(editor.choose(.punctuation, combo("Ctrl+,"), in: model))
        await editor.checking?.value
        TestKit.expect(editor.notKept, "the input method kept the old key")
        TestKit.expectEqual(SwitchKeys(document: model.document).choice(.punctuation), combo("Ctrl+."), "shown as it is")
        await backend.setNormalizer(nil)
        TestKit.expect(editor.choose(.width, combo("F8"), in: model))
        TestKit.expect(!editor.notKept, "the next change takes the message away")
        await editor.checking?.value
        TestKit.expect(!editor.notKept)
        await backend.failNextPatches([.timedOut])
        TestKit.expect(editor.choose(.width, combo("F9"), in: model))
        await editor.checking?.value
        TestKit.expect(model.failure != nil && !editor.notKept)
        TestKit.expectEqual(SwitchKeys(document: model.document).choice(.width), combo("F8"), "back to what is saved")
    }

    TestKit.test("switch keys: 混输's key is a combination of its own, and says why it does nothing (Windows 1.9.6)") {
        TestKit.expectEqual(keys().mixedIssue, nil)
        TestKit.expectEqual(keys(shortcuts: ["mixed": "disabled"]).mixedIssue, "keys.mixed_required")
        TestKit.expectEqual(keys(shortcuts: ["mixed": "Ctrl+Alt+G"]).mixedIssue, "keys.mixed_conflict", "改错's")
        TestKit.expectEqual(keys(shortcuts: ["mixed": "F8", "activate_ime": "F8"]).mixedIssue, "keys.mixed_conflict")
        TestKit.expectEqual(keys(shortcuts: ["mixed": "F8", "shape_toggle": "F8"]).mixedIssue, "keys.mixed_conflict")
        // Shown with it, it stays valid for the others: only 混输 cannot be reached.
        TestKit.expectEqual(keys(shortcuts: ["mixed": "F8"]).choice(.mixed), combo("F8"))
        for language in ["zh-CN", "zh-TW", "en-US"] {
            for key in ["keys.mixed_required", "keys.mixed_conflict", "keys.mixed_reserved", "keys.mixed_restore"] {
                TestKit.expect(strings(language).resolution(of: key).layer != nil, "\(language) \(key)")
            }
        }
    }

    TestKit.test("switch keys: nothing is written before the settings are loaded") {
        let model = ConfigModel(backend: FakeBackend(), scheduler: ManualScheduler())
        let editor = SwitchKeysEditor()
        TestKit.expect(!editor.choose(.punctuation, combo("Ctrl+,"), in: model))
        TestKit.expect(!model.hasUnsavedChanges)
        TestKit.expectEqual(model.document, .object([:]))
    }

    // Windows 1.8.2: four boxes on the Keys page, the voice key's on the Voice input page; each page
    // restores its own. 1.9.0 added what the language key tapped alone does.
    TestKit.test("switch keys: the cards are on the Keys and Voice input pages and their controls call the editor") {
        let page = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/KeysPage.swift")
        TestKit.expect(page.contains("SwitchKeysCard(page: .keys)"))
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/VoicePage.swift").contains("SwitchKeysCard(page: .voice)"))
        TestKit.expectEqual(SwitchSlot.allCases.filter { $0.page == .keys }, SwitchSlot.keysPage)
        TestKit.expectEqual(SwitchSlot.allCases.filter { $0.page == .voice }, [.voice])
        let views = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/SwitchKeyViews.swift")
        TestKit.expect(views.contains("ForEach(SwitchSlot.allCases.filter { $0.page == page && $0 != .mixed })"), "the page's boxes")
        // 混输's row is among its other settings (Windows 1.9.6).
        TestKit.expect(readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/AdvancedViews.swift").contains("MixedKeyRows("))
        // Windows 1.9.0 dropped the Keys page's line that pointed to the voice key; the tap card took its place.
        TestKit.expect(!views.contains("keys.voice_moved"), "no line to the voice key")
        TestKit.expect(page.contains("TapAloneCard()") && views.contains("keys.settingShiftAction(chosen)"), "the tap card")
        TestKit.expect(views.contains("recorder.record(slot, into: editor, in: model)"), "the box")
        let recorder = readText(TestKit.repositoryRoot + "/mac/settings/Sources/App/KeyRecorder.swift")
        TestKit.expect(recorder.contains("start(slot) { slot, pressed in editor.choose(slot, pressed, in: model) }"))
        TestKit.expect(views.contains("editor.askRestore()"), "Restore defaults asks")
        TestKit.expect(views.contains("editor.choose(slot, .none, in: model)"), "clear")
        TestKit.expect(views.contains("editor.choose(slot, .tap(family, picked), in: model)"), "the side menu")
        TestKit.expectEqual(SourceReader(views).calls("restoreDefaults", prefix: "editor.").count, 1)
        TestKit.expect(views.contains("editor.restoreDefaults(on: page, in: model)"))
        TestKit.expect(views.contains(".onDisappear { if recorder.slot == slot { recorder.stop() } }"))
    }
}

extension KeyRecording {
    /// A modifier going down or up with no key anywhere else.
    fileprivate mutating func flagsChanged(keyCode: UInt16, flags: UInt) -> Step {
        flagsChanged(keyCode: keyCode, flags: flags, time: 0, keyPressedSince: { _ in false })
    }
}
