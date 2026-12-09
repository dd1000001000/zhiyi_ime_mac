// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The strings against the Windows sources, the cut of a long text, the state rules, the geometry
// and the placement.

import CoreGraphics
import Foundation
import ZhiyiVoiceOverlayC

/// The L"..." literals between `start` and the next "};" of the Windows source.
@MainActor
private func windowsStrings(_ source: String, after start: String) -> [String] {
    guard let from = source.range(of: start), let to = source.range(of: "};", range: from.upperBound..<source.endIndex)
    else { return [] }
    var result: [String] = []
    var rest = source[from.upperBound..<to.lowerBound]
    while let open = rest.range(of: "L\""), let close = rest[open.upperBound...].firstIndex(of: "\"") {
        result.append(String(rest[open.upperBound..<close]))
        rest = rest[rest.index(after: close)...]
    }
    return result
}

@MainActor
func registerTextTests() {
    typealias T = TestKit

    T.test("strings: the Windows ones, but for the Windows settings page") {
        let source = T.repositoryFile("server/src/voice_overlay.cc")
        for (name, mine) in [("kChinese", VoiceOverlayStrings.chinese), ("kEnglish", VoiceOverlayStrings.english)] {
            let windows = windowsStrings(source, after: "const Strings \(name) = {")
            T.expectEqual(windows.count, 10, "recognizing and nine messages in voice_overlay.cc")
            guard windows.count == 10 else { continue }
            T.expectEqual(mine.recognizing, windows[0])
            T.expectEqual(mine.messages.count, VoiceOverlayMessage.allCases.count)
            for i in 0..<9 {
                if i == Int(VoiceOverlayMessage.microphoneDenied.rawValue) {
                    T.expect(windows[i + 1].contains("Windows"), "the Windows string names Windows")
                    T.expect(!mine.messages[i].contains("Windows"), mine.messages[i])
                } else {
                    T.expectEqual(mine.messages[i], windows[i + 1])
                }
            }
            for text in mine.messages { T.expect(!text.isEmpty && !text.contains("Windows"), text) }
        }
    }

    T.test("messages: the order of VoiceOverlay::Message, and the values of the C header") {
        let header = T.repositoryFile("server/src/voice_overlay.h")
        guard let from = header.range(of: "enum class Message {"),
              let to = header.range(of: "};", range: from.upperBound..<header.endIndex) else {
            T.expect(false, "enum class Message not found")
            return
        }
        let names = header[from.upperBound..<to.lowerBound].split(separator: "\n").compactMap { line -> String? in
            let word = line.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter }
            return word.hasPrefix("k") ? String(word.dropFirst()).lowercased() : nil
        }
        let mine = VoiceOverlayMessage.allCases.prefix(9).map { "\($0)".lowercased() }
        T.expectEqual(mine, names)
        let constants = [ZY_VOICE_MESSAGE_NO_SPEECH, ZY_VOICE_MESSAGE_NO_TEXT, ZY_VOICE_MESSAGE_NO_MICROPHONE,
                         ZY_VOICE_MESSAGE_MICROPHONE_DENIED, ZY_VOICE_MESSAGE_MICROPHONE_FAILED,
                         ZY_VOICE_MESSAGE_NO_MODEL, ZY_VOICE_MESSAGE_DISABLED, ZY_VOICE_MESSAGE_RESTART_PROGRAM,
                         ZY_VOICE_MESSAGE_FAILED, ZY_VOICE_MESSAGE_MICROPHONE_ASK,
                         ZY_VOICE_MESSAGE_SECURE_INPUT].map { Int32($0) }
        T.expectEqual(constants, VoiceOverlayMessage.allCases.map(\.rawValue))
    }

    T.test("language: ui.language, else the system's") {
        for chinese in [false, true] {
            T.expect(voiceOverlayUsesEnglish(uiLanguage: "en-US", systemPrefersChinese: chinese))
            T.expect(!voiceOverlayUsesEnglish(uiLanguage: "zh-CN", systemPrefersChinese: chinese))
            T.expectEqual(voiceOverlayUsesEnglish(uiLanguage: "auto", systemPrefersChinese: chinese), !chinese)
            T.expectEqual(voiceOverlayUsesEnglish(uiLanguage: "", systemPrefersChinese: chinese), !chinese)
        }
    }

    T.test("tail: whole characters only, as few cut as possible") {
        // Width in scalars: a cut inside a cluster would give a better fit, and must not happen.
        let width: (String) -> CGFloat = { CGFloat($0.unicodeScalars.count) }
        let samples = [
            "abcdefghij",
            "说话的时候文字实时显示在语音条上",
            "a👨‍👩‍👧‍👦b👍🏽c🇨🇳🇺🇸d",
            "cafe\u{301} nai\u{308}ve e\u{301}\u{302}\u{303} x",
            "한글 \u{1100}\u{1161}\u{11A8} क्षि กำลัง",
            "𠮷野家𠮷𠮷",
            "1️⃣2️⃣ #️⃣ 🏳️‍🌈",
        ]
        for text in samples {
            let characters = Array(text)
            for room in 0...text.unicodeScalars.count + 1 {
                let fitted = voiceOverlayFittedTail(text, room: CGFloat(room), width: width)
                if width(text) <= CGFloat(room) {
                    T.expectEqual(fitted, text)
                    continue
                }
                T.expect(fitted.hasPrefix("\u{2026}"), fitted)
                let tail = String(fitted.unicodeScalars.dropFirst())
                let kept = Array(tail).count
                T.expect(kept < characters.count, "something was cut")
                // Bytes, not canonical equivalence: exactly the last `kept` clusters of the text.
                T.expectEqual(Array(tail.utf8), Array(String(characters.suffix(kept)).utf8), "room \(room) of \(text)")
                if room >= 1 {
                    T.expect(width(fitted) <= CGFloat(room), "\(fitted) is wider than \(room)")
                    let longer = "\u{2026}" + String(characters.suffix(kept + 1))
                    T.expect(kept + 1 >= characters.count || width(longer) > CGFloat(room),
                             "one more character would fit in \(room): \(longer)")
                } else {
                    T.expectEqual(fitted, "\u{2026}")
                }
            }
        }
        T.expectEqual(voiceOverlayFittedTail("", room: 0, width: width), "")
        T.expectEqual(voiceOverlaySingleLine("a\nb\r\nc\td\u{2028}e"), "a b c d e")
    }
}

@MainActor
func registerStateTests() {
    typealias T = TestKit

    T.test("state: the rules of the Windows functions") {
        var state = VoiceOverlayState()
        T.expectEqual(state.mode, .hidden)
        T.expect(!state.showPartial("x"), "text before listening is ignored")
        T.expect(state.showListening())
        state.addLevel(0.5, speaking: true)
        state.addLevel(0.9, speaking: false)
        state.addLevel(7, speaking: true)
        state.addLevel(.nan, speaking: true)
        state.addLevel(-1, speaking: true)
        T.expectEqual(state.levels.count, 22)
        T.expectEqual(Array(state.levels.suffix(5)), [0.5, 0, 1, 0, 0])
        for _ in 0..<30 { state.addLevel(0.25, speaking: true) }
        T.expectEqual(state.levels, [Float](repeating: 0.25, count: 22))
        T.expect(state.showPartial("one"))
        T.expect(!state.showPartial("one"), "the same text again")
        let serial = state.serial
        T.expect(state.showPartial("one two"))
        T.expectEqual(state.serial, serial, "text does not restart the animation")
        T.expect(state.showRecognizing())
        T.expect(!state.showPartial("late"), "text after listening is ignored")
        T.expect(state.showListening())
        T.expectEqual(state.partial, "")
        T.expectEqual(state.levels, [Float](repeating: 0, count: 22))
        T.expect(state.showMessage(.noText))
        let first = state.serial
        T.expect(state.showMessage(.noText))
        T.expect(state.serial != first, "the same message again starts its time again")
        T.expect(state.hide())
        T.expectEqual(state.mode, .hidden)
    }

    T.test("store: queued updates are coalesced, an old message time does nothing") {
        let store = VoiceOverlayStore()
        T.expect(store.update { $0.showListening() })
        T.expect(!store.update { $0.showRecognizing() }, "one update is queued already")
        T.expectEqual(store.takeForUpdate().mode, .recognizing)
        T.expect(store.update { $0.showMessage(.failed) })
        let first = store.takeForUpdate().serial
        _ = store.update { $0.showMessage(.noSpeech) }
        T.expect(!store.expireMessage(serial: first))
        T.expectEqual(store.state.mode, .message)
        T.expect(store.expireMessage(serial: store.state.serial))
        T.expectEqual(store.state.mode, .hidden)
        _ = store.update { $0.showListening() }
        T.expect(!store.expireMessage(serial: store.state.serial))
        T.expectEqual(store.state.mode, .listening)
    }
}

@MainActor
func registerLayoutTests() {
    typealias T = TestKit
    typealias M = VoiceOverlayMetrics

    T.test("palette: the light and dark colours are moon_light and moon_dark of data/themes.json") {
        let data = Data(T.repositoryFile("data/themes.json").utf8)
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let schemes = root?["preset_color_schemes"] as? [String: [String: Any]]
        for (name, palette) in [("moon_light", VoiceOverlayPalette.light), ("moon_dark", VoiceOverlayPalette.dark)] {
            guard let s = schemes?[name] else { T.expect(false, "no \(name)"); continue }
            func color(_ key: String) -> UInt32 { UInt32((s[key] as? Int) ?? -1 & 0xffffff) }
            T.expectEqual(palette.background, color("back_color"))
            T.expectEqual(palette.border, color("border_color"))
            T.expectEqual(palette.text, color("candidate_text_color"))
            T.expectEqual(palette.commentText, color("comment_text_color"))
            T.expectEqual(palette.accent, color("hilited_candidate_back_color"))
            T.expectEqual(palette.accentText, color("hilited_candidate_text_color"))
        }
    }

    T.test("layout: the Windows sizes") {
        T.expectEqual(M.width(mode: .listening, hasPartial: false, messageTextWidth: 0), 236)
        T.expectEqual(M.width(mode: .listening, hasPartial: true, messageTextWidth: 0), 560)
        T.expectEqual(M.width(mode: .recognizing, hasPartial: true, messageTextWidth: 0), 236)
        T.expectEqual(M.width(mode: .message, hasPartial: false, messageTextWidth: 10), 200)
        T.expectEqual(M.width(mode: .message, hasPartial: false, messageTextWidth: 250), 9 + 34 + 12 + 250 + 22)
        T.expectEqual(M.width(mode: .message, hasPartial: false, messageTextWidth: 900), 560)
        T.expectEqual(M.microphoneCenter, CGPoint(x: 26, y: 26))
        T.expectEqual(M.stopCenter(width: 236), CGPoint(x: 210, y: 26))
        T.expect(M.isOverStop(CGPoint(x: 210, y: 26), width: 236))
        T.expect(M.isOverStop(CGPoint(x: 210 - 19, y: 26), width: 236))
        T.expect(!M.isOverStop(CGPoint(x: 210 - 19.5, y: 26), width: 236))
        T.expect(!M.isOverStop(CGPoint(x: 210 - 15, y: 26 - 15), width: 236), "a circle, not a square")
        var levels = [Float](repeating: 0, count: 22)
        levels[21] = 1
        let quiet = M.waveBarRects(width: 236, hasPartial: false, levels: levels)
        T.expectEqual(quiet.count, 22)
        T.expectEqual(quiet[0].height, 3, "a dot where nobody spoke")
        T.expectEqual(quiet[21].height, 33)
        let short = M.waveBarRects(width: 560, hasPartial: true, levels: levels)
        T.expectEqual(short.count, 8)
        T.expectEqual(short[7].height, 33, "the newest levels")
        T.expect(M.partialText(width: 560).from > short[7].maxX)
        T.expect(M.partialText(width: 560).to < M.stopCenter(width: 560).x - 17)
        T.expectEqual(voiceOverlaySmoothedLevels(wanted: [1, 0, 0.5], shown: [0, 1, 0.5]), [1, 0.82, 0.5])
    }

    T.test("placement: the bottom of the caret's screen") {
        let main = VoiceOverlayScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                      visibleFrame: CGRect(x: 0, y: 70, width: 1512, height: 874))
        let left = VoiceOverlayScreen(frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080),
                                      visibleFrame: CGRect(x: -1920, y: -200, width: 1920, height: 1055))
        let screens = [main, left]
        func index(_ caret: CGRect?, focused: Int? = nil) -> Int? {
            voiceOverlayScreenIndex(caret: caret, screens: screens, focused: focused)
        }
        T.expectEqual(index(CGRect(x: 100, y: 100, width: 0, height: 18)), 0)
        T.expectEqual(index(CGRect(x: -500, y: 400, width: 1, height: 18), focused: 0), 1, "the caret wins")
        T.expectEqual(index(CGRect(x: -3000, y: 0, width: 1, height: 18)), 1, "the nearest")
        T.expectEqual(index(CGRect(x: 3000, y: 0, width: 1, height: 18)), 0, "the nearest")
        T.expectEqual(index(nil, focused: 1), 1)
        T.expectEqual(index(nil, focused: 9), 0)
        T.expectEqual(index(nil), 0)
        T.expectEqual(voiceOverlayScreenIndex(caret: nil, screens: [], focused: 0), nil)
        T.expectEqual(voiceOverlayFrame(width: 236, visibleFrame: main.visibleFrame),
                      CGRect(x: 638, y: 142, width: 236, height: 52))
        T.expectEqual(voiceOverlayFrame(width: 560, visibleFrame: left.visibleFrame),
                      CGRect(x: -1240, y: -128, width: 560, height: 52))
        T.expectEqual(voiceOverlayFrame(width: 236, visibleFrame: CGRect(x: 0, y: 0, width: 800, height: 90)).minY, 38)
        T.expect(VoiceOverlayAnchor(x: 0, y: 0, width: 0, height: 0, clientWindowLevel: 0) == nil)
        T.expect(VoiceOverlayAnchor(x: .infinity, y: 0, width: 1, height: 1, clientWindowLevel: 0) == nil)
        T.expect(VoiceOverlayAnchor(x: 0, y: 0, width: 0, height: 18, clientWindowLevel: 0) != nil)
    }
}
