// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Swift port of the switch keys against the C++ code itself: every shortcut the rules can be
// asked about, the spellings the file may have, the boxes of settings/switch_keys.cc over made
// configurations, reset_switch_keys, and above all the other way round: after any change the page
// makes, saved as the input method saves it (the patch merged into the user's file, loaded over
// data/default.json), the engine has exactly the keys the window showed and never falls back to its
// defaults. build_settings.sh builds the C++ side (Tests/interop/switch_key_oracle.cc).

import Foundation

private func runOracle(_ program: String, _ package: String, _ requests: [JSONValue]) -> [JSONValue] {
    let folder = makeTemporaryDirectory("switchkeys")
    let input = folder.appendingPathComponent("in.json"), output = folder.appendingPathComponent("out.json")
    try? Data(JSONValue.array(requests).serialized().utf8).write(to: input)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = [package, input.path, output.path]
    do { try process.run() } catch { return [] }
    process.waitUntilExit()
    guard process.terminationStatus == 0, let data = try? Data(contentsOf: output),
          let answers = try? JSONValue.parse(data) else { return [] }
    return answers.arrayValue ?? []
}

private func request(_ members: [String: JSONValue]) -> JSONValue { .object(members) }

/// A fixed sequence, so that a failure repeats.
private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A box of the oracle ({"tap": vk}, {"combo": text}, {}) as a KeyChoice.
private func windowsChoice(_ value: JSONValue) -> KeyChoice {
    if let vk = value.value(at: ["tap"])?.intValue {
        switch vk {
        case 0x10: return .tap(.shift, .either)
        case 0xA0: return .tap(.shift, .left)
        case 0xA1: return .tap(.shift, .right)
        case 0x11: return .tap(.control, .either)
        case 0xA2: return .tap(.control, .left)
        case 0xA3: return .tap(.control, .right)
        case 0x12: return .tap(.option, .either)
        case 0xA4: return .tap(.option, .left)
        case 0xA5: return .tap(.option, .right)
        default: return .unknown("vk \(vk)")
        }
    }
    if let text = value.value(at: ["combo"])?.stringValue {
        return KeyShortcut.parse(text).map(KeyChoice.combo) ?? .unknown(text)
    }
    return .none
}

private let comboPool = ["Ctrl+;", "Ctrl+.", "Shift+Space", "Ctrl+Space", "Ctrl+,", "Ctrl+Shift+E", "Alt+E", "F5", "F9",
                         "Ctrl+Alt+Z", "Ctrl+1"]

private func anyChoice(_ random: inout Generator) -> KeyChoice {
    switch Int.random(in: 0..<10, using: &random) {
    case 0: return .none
    case 1...5: return .tap(ModifierFamily.allCases.randomElement(using: &random)!, TapSide.allCases.randomElement(using: &random)!)
    default: return .combo(KeyShortcut.parse(comboPool.randomElement(using: &random)!)!)
    }
}

/// A change of `slot`'s box takes no tap from the voice key, nor gives the voice key a tap of another
/// switch, shown in a box or not.
@MainActor
private func expectNoTapTaken(_ keys: SwitchKeys, _ slot: SwitchSlot, _ next: SwitchKeys, _ what: String) {
    for name in SwitchKeys.tapNames {
        let before = SwitchSlot.owner(ofAction: keys.tapActions[name])
        let after = SwitchSlot.owner(ofAction: next.tapActions[name])
        if before != after && (before == .voice || after == .voice) {
            TestKit.expect(before == nil || before == slot, "\(what): \(slot) took \(name) from \(String(describing: before))")
        }
    }
}

@MainActor
func registerSwitchKeyOracleTests(oracle: String) {
    func package() -> String { TestKit.repositoryRoot + "/data/default.json" }

    func load(_ users: [JSONValue], op: String = "load") -> [JSONValue] {
        runOracle(oracle, package(), users.map { request(["op": .string(op), "user": $0]) })
    }

    TestKit.test("switch key oracle: every shortcut is judged as the engine judges it") {
        var shortcuts: [KeyShortcut] = []
        for modifiers in UInt32(0)...9 {
            for key in UInt32(0)...255 { shortcuts.append(KeyShortcut(modifiers: modifiers, virtualKey: key)) }
        }
        let answers = runOracle(oracle, package(), shortcuts.map {
            request(["op": .string("rules"), "modifiers": .int(Int($0.modifiers)), "key": .int(Int($0.virtualKey))])
        })
        TestKit.expectEqual(answers.count, shortcuts.count)
        var wrong: [String] = []
        for (shortcut, answer) in zip(shortcuts, answers) {
            if answer.value(at: ["valid"]) != .bool(shortcut.isValid) || answer.value(at: ["common"]) != .bool(shortcut.isCommonAppShortcut)
                || answer.value(at: ["switch"]) != .bool(shortcut.isValidSwitchKey)
                || answer.value(at: ["text"]) != .string(shortcut.configString) {
                wrong.append("\(shortcut)")
            }
        }
        TestKit.expectEqual(wrong.count, 0, "differ: \(wrong.prefix(5))")
    }

    TestKit.test("switch key oracle: the spellings the engine reads are the ones the page reads") {
        var texts = ["", "disabled", " DisAbled ", "Ctrl+;", "ctrl_;", " ctrl + shift + e ", "Ctrl+Ctrl+A", "Ctrl", "Ctrl+",
                     "+A", "A", "A+B", "Ctrl++A", "Ctrl+F1", "Ctrl+F01", "Ctrl+F11", "Ctrl+F12", "Ctrl+F0", "F", "F5", "Cmd+A",
                     "Ctrl+Space", "Alt+Shift+Space", "Shift+/", "Ctrl+\\", "Ctrl+'", "Ctrl+=", "Ctrl+-", "Ctrl+_", "Control+A",
                     "Option+A", "Ctrl+é", "Ctrl+\t.", "Ctrl+\n.", "Ctrl+10", "disabled+A"]
        var random = Generator(state: 7)
        let tokens = ["Ctrl", "Alt", "Shift", "+", "+", "_", " ", "A", "z", "5", ";", ".", "Space", "F", "1", "disabled", "-", "="]
        for _ in 0..<2000 {
            texts.append((0..<Int.random(in: 1...6, using: &random)).map { _ in tokens.randomElement(using: &random)! }.joined())
        }
        let answers = runOracle(oracle, package(), texts.map { request(["op": .string("parse"), "text": .string($0)]) })
        TestKit.expectEqual(answers.count, texts.count)
        var read = 0
        for (text, answer) in zip(texts, answers) {
            let mine = KeyShortcut.parse(text)
            TestKit.expectEqual(answer.value(at: ["ok"]), .bool(mine != nil), "\(text.debugDescription)")
            if let mine {
                read += 1
                TestKit.expectEqual(answer.value(at: ["modifiers"])?.intValue, Int(mine.modifiers), text.debugDescription)
                TestKit.expectEqual(answer.value(at: ["key"])?.intValue, Int(mine.virtualKey), text.debugDescription)
            }
        }
        TestKit.expect(read > 100, "only \(read) of the spellings are shortcuts: the generator is too wild")
    }

    TestKit.test("switch key oracle: the defaults are the engine's, and Restore defaults is reset_switch_keys") {
        guard let first = load([.object([:])]).first, let document = first.value(at: ["document"]) else {
            TestKit.fail("the oracle did not answer")
            return
        }
        let defaults = SwitchKeys(document: document)
        TestKit.expectEqual(defaults.choices, SwitchKeys(document: .object([:])).choices)
        for slot in SwitchSlot.allCases {
            TestKit.expectEqual(document.value(at: ["shortcuts", slot.shortcutName]), .string(slot.defaultShortcut.configString),
                                "the macOS default of \(slot)")
        }
        let changed: JSONValue = .object([
            "shortcuts": .object(["english_style": .string("F6"), "punct_toggle": .string("disabled"), "ascii_toggle": .string("F7")]),
            "ascii_composer": .object(["switch_key": .object(["Control_L": .string("toggle_punct"), "Shift_L": .string("noop"),
                                                              "Alt_R": .string("toggle_shape"), "Alt_L": .string("toggle_voice")])]),
        ]).setting(["shortcuts", "voice_input"], to: .string("F9"))
        let both = load([changed]) + load([changed], op: "reset")
        guard both.count == 2, let before = both[0].value(at: ["document"]), let reset = both[1].value(at: ["document"]) else {
            TestKit.fail("the oracle did not answer")
            return
        }
        TestKit.expectEqual(SwitchKeys(document: before).choice(.voice), .combo(KeyShortcut.parse("F9")!), "there is one to clear")
        let mine = SwitchKeys(document: before).restoringDefaults()
        let theirs = SwitchKeys(document: reset)
        TestKit.expectEqual(mine.choices, theirs.choices)
        for name in SwitchKeys.tapNames {
            TestKit.expectEqual(mine.tapActions[name] ?? "noop", theirs.tapActions[name] ?? "noop", name)
        }
    }

    TestKit.test("switch key oracle: the boxes read a configuration as settings/switch_keys.cc does") {
        var random = Generator(state: 11)
        let actions = ["noop", "code", "inline_ascii", "clear", "set_ascii_mode", "append", "toggle_style", "toggle_punct",
                       "toggle_shape", "toggle_voice", "something else"]
        var users: [JSONValue] = []
        for _ in 0..<1500 {
            var user = JSONValue.object([:])
            // 改错's key counts only while it is on.
            if Bool.random(using: &random) {
                user = user.setting(AdvancedKeys.enable.path, to: .bool(true)).setting(AdvancedKeys.correct.path, to: .bool(true))
            }
            for name in SwitchKeys.tapNames where Bool.random(using: &random) {
                user = user.setting(["ascii_composer", "switch_key", name], to: .string(actions.randomElement(using: &random)!))
            }
            for slot in SwitchSlot.allCases where Int.random(in: 0..<4, using: &random) == 0 {
                let text = (comboPool + ["disabled", "disabled", "ctrl_e", "Ctrl+C", "nonsense"]).randomElement(using: &random)!
                user = user.setting(["shortcuts", slot.shortcutName], to: .string(text))
            }
            users.append(user)
        }
        let answers = load(users)
        TestKit.expectEqual(answers.count, users.count)
        var taps = 0
        for (user, answer) in zip(users, answers) {
            guard let document = answer.value(at: ["document"]), let boxes = answer.value(at: ["choices"])?.arrayValue else {
                TestKit.fail("no answer for \(user)")
                continue
            }
            let expected = boxes.map(windowsChoice)
            TestKit.expectEqual(SwitchKeys(document: document).choices, expected, "\(user)")
            taps += expected.filter { if case .tap = $0 { return true } else { return false } }.count
        }
        TestKit.expect(taps > 500, "only \(taps) tapped boxes were compared")
    }

    TestKit.test("switch key oracle: after any change the engine has the keys the window showed") {
        // The user's file starts with a voice key and a hand-written action.
        var starts: [JSONValue] = [.object([:])]
        starts.append(.object(["shortcuts": .object(["voice_input": .string("F9")]),
                               "ascii_composer": .object(["switch_key": .object(["Alt_R": .string("toggle_voice"),
                                                                                 "Shift_L": .string("inline_ascii")])])]))
        // A hand-edited set the engine throws away (Control+Z is no switch key).
        starts.append(.object(["shortcuts": .object(["english_style": .string("Ctrl+Z"), "punct_toggle": .string("F6")])]))
        // A voice key the engine cannot take resets all the keys, until a change writes over it.
        for bad in ["Ctrl+F12", "Win+H", "Ctrl+."] {
            starts.append(.object(["shortcuts": .object(["voice_input": .string(bad)])]))
        }
        // 改错 on: its key counts in every rule.
        starts.append(JSONValue.object([:]).setting(AdvancedKeys.enable.path, to: .bool(true)).setting(AdvancedKeys.correct.path, to: .bool(true)))
        // Hand-written taps behind combinations: no box shows them.
        starts.append(.object(["shortcuts": .object(["ascii_toggle": .string("F7"), "punct_toggle": .string("F6")]),
                               "ascii_composer": .object(["switch_key": .object(["Shift_L": .string("inline_ascii"),
                                                                                 "Shift_R": .string("noop"),
                                                                                 "Control_R": .string("toggle_punct")])])]))
        var random = Generator(state: 23)
        for (index, start) in starts.enumerated() {
            var user = start
            guard var document = load([user]).first?.value(at: ["document"]) else {
                TestKit.fail("the oracle did not answer")
                continue
            }
            // Every tap in every box of the file as it is: what random changes would soon clear.
            let first = SwitchKeys(document: document)
            for slot in SwitchSlot.allCases {
                for family in ModifierFamily.allCases {
                    for side in TapSide.allCases where first.refusal(slot, .tap(family, side)) == nil {
                        expectNoTapTaken(first, slot, first.setting(slot, to: .tap(family, side)), "start \(index), \(family) \(side)")
                    }
                }
            }
            var changes = 0, refusals = 0, voiceChanges = 0
            var attempts = 0
            while changes < 80 && attempts < 600 {
                attempts += 1
                let keys = SwitchKeys(document: document)
                let next: SwitchKeys
                if Int.random(in: 0..<20, using: &random) == 0 {
                    next = keys.restoringDefaults()
                } else {
                    let slot = SwitchSlot.allCases.randomElement(using: &random)!
                    let choice = anyChoice(&random)
                    if keys.refusal(slot, choice) != nil {
                        refusals += 1
                        continue
                    }
                    next = keys.setting(slot, to: choice)
                    if slot == .voice && choice != keys.choice(slot) { voiceChanges += 1 }
                    TestKit.expectEqual(next.choice(slot), choice, "start \(index): \(slot) shows what was chosen")
                    expectNoTapTaken(keys, slot, next, "start \(index)")
                    for other in SwitchSlot.allCases where other != slot {
                        // A modifier that another box hid behind its combination may move to this one.
                        if other == .correct && keys.correctResting && choice.clashes(with: keys.choice(other)) {
                            TestKit.expectEqual(next.choice(other), .none, "start \(index): 改错 is off, so its key gives way")
                        } else if keys.choice(other) != .none {
                            TestKit.expectEqual(next.choice(other), keys.choice(other), "start \(index): \(other) is left alone")
                        }
                    }
                }
                let written = next.writing(to: document)
                guard let diff = MergePatch.diff(from: document, to: written) else { continue }
                changes += 1
                user = MergePatch.apply(SwitchKeys.completing(diff, from: written), to: user)
                guard let answer = load([user]).first, let saved = answer.value(at: ["document"]),
                      let boxes = answer.value(at: ["choices"])?.arrayValue else {
                    TestKit.fail("the oracle did not answer")
                    return
                }
                TestKit.expectEqual(boxes.map(windowsChoice), next.choices, "start \(index), change \(changes): \(user)")
                TestKit.expectEqual(answer.value(at: ["valid"]), .bool(true), "start \(index), change \(changes): \(user)")
                document = saved
            }
            TestKit.expect(changes == 80 && refusals > 10 && voiceChanges > 5,
                           "start \(index): \(changes) changes, \(refusals) refusals, \(voiceChanges) of the voice key")
        }
    }

    // ---- voice.* (engine/src/config.cc) ----

    let voiceKeys = ConfigSchema.voiceSpecs + [ConfigSchema.spec(for: VoiceKeys.keyMode)!]

    TestKit.test("voice oracle: the page's defaults and every value it writes are the engine's") {
        var users: [JSONValue] = [.object([:])]
        var wanted: [(ConfigKey, JSONValue)] = []
        for spec in voiceKeys {
            let values: [JSONValue]
            switch spec.kind {
            case .bool: values = [.bool(true), .bool(false)]
            case let .choice(options): values = options.map(JSONValue.string)
            default: values = []
            }
            TestKit.expect(values.count >= 2, "\(spec.key)")
            for value in values {
                wanted.append((spec.key, value))
                users.append(JSONValue.object([:]).setting(spec.key.path, to: value))
            }
        }
        let answers = load(users)
        TestKit.expectEqual(answers.count, users.count)
        guard answers.count == users.count, let defaults = answers[0].value(at: ["document"]) else { return }
        for spec in voiceKeys {
            TestKit.expectEqual(defaults.value(at: spec.key.path), spec.defaultValue, "the default of \(spec.key)")
        }
        for (answer, (key, value)) in zip(answers.dropFirst(), wanted) {
            TestKit.expectEqual(answer.value(at: ["document"])?.value(at: key.path), value, "\(key) = \(value)")
        }
    }

    TestKit.test("voice oracle: a model, language or key mode the page does not offer is read as the page takes it") {
        let odd = ["", "qwen3-asr", "Qwen3-ASR", "qwen", "sensevoice", "SenseVoice", "hold", "Hold", "tap", "zh", "ZH", "ja", "auto", "x"]
        let users = odd.map { text in
            JSONValue.object(["voice": .object(["model": .string(text), "language": .string(text), "key_mode": .string(text)])])
        }
        let answers = load(users)
        TestKit.expectEqual(answers.count, odd.count)
        for (text, answer) in zip(odd, answers) {
            let voice = answer.value(at: ["document", "voice"])
            TestKit.expectEqual(voice?.value(at: ["model"]), .string(VoiceModelKind.named(text).rawValue), "model \(text)")
            // The window shows what is reported: always a value its menus have.
            for name in ["model", "language", "key_mode"] {
                let reported = voice?.value(at: [name]) ?? .null
                TestKit.expect(ConfigSchema.spec(for: ConfigKey("voice." + name))!.accepts(reported), "\(name) \(text): \(reported)")
            }
        }
    }

    TestKit.test("voice oracle: what the page saves is what the engine then has, and the rest of the section stays") {
        // A file with what the page has no control for.
        let start: JSONValue = .object(["voice": .object(["device": .string("10de-2684"), "max_seconds": .int(90),
                                                          "auto_stop_ms": .int(0), "min_gpu_memory_mb": .int(2000)])])
        guard let loaded = load([start]).first?.value(at: ["document"]) else {
            TestKit.fail("the oracle did not answer")
            return
        }
        let backend = FakeBackend(config: loaded)
        let model = ConfigModel(backend: backend, scheduler: ManualScheduler())
        await model.load()
        let chosen: [(String, JSONValue)] = [("voice.model", .string("qwen3-asr")), ("voice.enable", .bool(true)),
                                             ("voice.language", .string("yue")), ("voice.itn", .bool(false)),
                                             ("voice.key_mode", .string("hold"))]
        for (key, value) in chosen { TestKit.expect(model.set(key, value), key) }
        let editor = SwitchKeysEditor()
        TestKit.expect(editor.choose(.voice, .tap(.option, .right), in: model))
        await editor.checking?.value
        await model.flush()
        let user = await backend.receivedPatches.reduce(start) { MergePatch.apply($1, to: $0) }
        guard let answer = load([user]).first, let saved = answer.value(at: ["document"]) else {
            TestKit.fail("the oracle did not answer")
            return
        }
        for (key, value) in chosen { TestKit.expectEqual(saved.value(at: ConfigKey(key).path), value, key) }
        TestKit.expectEqual(SwitchKeys(document: saved).choice(.voice), .tap(.option, .right))
        TestKit.expectEqual(saved.value(at: ["ascii_composer", "switch_key", "Alt_R"]), .string("toggle_voice"))
        TestKit.expectEqual(answer.value(at: ["valid"]), .bool(true))
        for name in ["device", "max_seconds", "auto_stop_ms", "min_gpu_memory_mb"] {
            TestKit.expectEqual(saved.value(at: ["voice", name]), start.value(at: ["voice", name]), "kept: \(name)")
        }
    }
}
