// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Every state and message, light and dark, Chinese and English: pixel assertions, and golden
// hashes of this platform (golden/hashes.txt) as a regression net on top.

import AppKit
import Foundation

@MainActor
enum SnapshotRun {
    static var pngDirectory: String?
    static var updateGolden = false
}

struct Scene {
    var name: String
    var content: VoiceOverlayContent
    var dark = false
    var hover = false
    var pressed = false

    var palette: VoiceOverlayPalette { content.theme ?? (dark ? .dark : .light) }
}

private let longChinese = "下周一上午我们打算在线上讨论下一个版本的计划，请大家提前把各自负责部分的进展整理好，"
    + "到时候每个人大约有五分钟的时间说明情况，最后再一起确定时间表。"
private let longEnglish = "Please send me the notes from this morning before the meeting starts, and add the "
    + "list of open questions so that we can go through them one by one together."
private let longMixed = "表情 👨‍👩‍👧‍👦👍🏽🇨🇳 cafe\u{301} nai\u{308}ve 🏳️‍🌈1️⃣ 说话时文字实时显示 👨‍👩‍👧‍👦👍🏽🇨🇳"
    + " cafe\u{301} 𠮷野家 👨‍👩‍👧‍👦👍🏽🇨🇳🇺🇸 e\u{301}\u{302} 好的 👩🏻‍💻🧑‍🚀 結束 🏳️‍🌈👍🏽"

private func spokenLevels() -> [Float] {
    (0..<22).map { i in i % 7 == 3 ? 0 : Float(0.15 + 0.8 * abs(sin(Double(i) * 0.7))) }
}

func allScenes() -> [Scene] {
    var scenes: [Scene] = []
    for dark in [false, true] {
        for english in [false, true] {
            let suffix = "-\(english ? "en" : "zh")-\(dark ? "dark" : "light")"
            func add(_ name: String, hover: Bool = false, pressed: Bool = false,
                     _ change: (inout VoiceOverlayContent) -> Void) {
                var content = VoiceOverlayContent()
                content.english = english
                content.mode = .listening
                change(&content)
                scenes.append(Scene(name: name + suffix, content: content, dark: dark, hover: hover, pressed: pressed))
            }
            add("listening-quiet") { _ in }
            add("listening-speaking") { $0.levels = spokenLevels() }
            add("listening-hover", hover: true) { _ in }
            add("listening-pressed", pressed: true) { _ in }
            add("partial-short") { $0.levels = spokenLevels(); $0.partial = english ? "Hello there" : "你好" }
            add("partial-long") { $0.levels = spokenLevels(); $0.partial = english ? longEnglish : longChinese }
            add("partial-emoji") { $0.levels = spokenLevels(); $0.partial = longMixed }
            add("time-left") { $0.levels = spokenLevels(); $0.timeLeft = 10 }
            add("time-left-partial") {
                $0.levels = spokenLevels()
                $0.partial = english ? longEnglish : longChinese
                $0.timeLeft = 3
            }
            add("recognizing") { $0.mode = .recognizing; $0.phase = 0.2 }
            add("recognizing-plugin") {
                $0.mode = .recognizing
                $0.phase = 0.2
                $0.wait = VoiceOverlayWait(name: english ? "Echo recognizer" : "回声识别", seconds: 12)
            }
            add("recognizing-kept") {
                $0.mode = .recognizing
                $0.phase = 0.2
                $0.wait = VoiceOverlayWait(name: english ? "Echo recognizer" : "回声识别", seconds: 3)
                $0.partial = english ? longEnglish : longChinese
            }
            for message in VoiceOverlayMessage.allCases {
                add("message-\(message)") { $0.mode = .message; $0.message = message }
            }
            add("trouble") {
                $0.mode = .message
                $0.message = .pluginFailed
                $0.trouble = english ? "⚠ Echo recognizer: quota used up" : "⚠ 回声识别：额度用完"
            }
            add("trouble-long") {
                $0.mode = .message
                $0.message = .pluginFailed
                $0.trouble = "⚠ " + (english ? longEnglish + ": quota used up" : longChinese + "：额度用完")
            }
        }
    }
    return scenes
}

/// A view in the scene's state, in no window.
@MainActor
func makeView(_ scene: Scene) -> VoiceOverlayView {
    let view = VoiceOverlayView(frame: .zero)
    view.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
    let width = view.apply(scene.content)
    view.frame = CGRect(x: 0, y: 0, width: width, height: VoiceOverlayMetrics.barHeight)
    let stop = VoiceOverlayMetrics.stopCenter(width: width)
    if scene.hover { view.mouseMoved(with: mouseEvent(.mouseMoved, view: view, at: stop)) }
    if scene.pressed { view.mouseDown(with: mouseEvent(.leftMouseDown, view: view, at: stop)) }
    return view
}

@MainActor
private func checkBar(_ scene: Scene, _ view: VoiceOverlayView, _ image: SnapshotImage) {
    typealias T = TestKit
    let name = scene.name
    let colors = scene.palette
    let width = view.barWidth
    let height = VoiceOverlayMetrics.barHeight
    // Transparent outside the pill: the margin, and the rounded off corners.
    for point in [CGPoint(x: -4, y: 26), CGPoint(x: width + 3, y: 26), CGPoint(x: width / 2, y: -3),
                  CGPoint(x: width / 2, y: height + 3), CGPoint(x: 1, y: 1), CGPoint(x: width - 2, y: height - 2),
                  CGPoint(x: 2, y: height - 3), CGPoint(x: width - 3, y: 2)] {
        T.expectEqual(image.at(point.x, point.y).a, 0, "\(name): \(point) is transparent")
    }
    T.expect(image.isColor(width / 2, 0.25, colors.border), "\(name): border at the top")
    T.expect(image.isColor(width / 2, height - 0.75, colors.border), "\(name): border at the bottom")
    T.expect(image.isColor(width / 2, 4, colors.background), "\(name): background")

    // The microphone's circle, left of its capsule.
    let microphone = VoiceOverlayMetrics.microphoneCenter
    switch scene.content.mode {
    case .listening:
        T.expect(image.isColor(microphone.x - 12, microphone.y, colors.accent), "\(name): microphone circle")
        T.expect(image.isColor(microphone.x, microphone.y - 4, colors.accentText), "\(name): microphone")
        // The holder is a bowl below the capsule's middle, not a cap above it: its point at 45
        // degrees is drawn (clear of the capsule and the stem), the mirrored point is not.
        T.expect(!image.isColor(microphone.x - 4.75, microphone.y + 2.75, colors.accent, tolerance: 40),
                 "\(name): the holder")
        T.expect(image.isColor(microphone.x - 4.75, microphone.y - 6.75, colors.accent), "\(name): nothing above")
    case .message:
        let back = voiceOverlayMix(colors.background, colors.text, 0.10)
        T.expect(image.isColor(microphone.x - 12, microphone.y, back), "\(name): grey microphone circle")
        T.expect(image.isColor(microphone.x, microphone.y - 4, colors.commentText), "\(name): grey microphone")
    default:
        break
    }

    let stop = VoiceOverlayMetrics.stopCenter(width: width)
    if scene.content.mode == .listening {
        let amount = scene.pressed ? 0.24 : scene.hover ? 0.16 : 0.08
        T.expect(image.isColor(stop.x - 11, stop.y, voiceOverlayMix(colors.background, colors.text, amount), tolerance: 3),
                 "\(name): stop circle")
        T.expect(image.isColor(stop.x, stop.y, colors.text), "\(name): stop square")
        let bars = VoiceOverlayMetrics.waveBarRects(
            width: width, short: !scene.content.partial.isEmpty || scene.content.timeLeft != nil,
            levels: scene.content.levels)
        if scene.content.timeLeft != nil {
            let area = VoiceOverlayMetrics.timeText(width: width, timeWidth: view.timeWidth)
            let room = CGRect(x: area.from, y: 14, width: area.to - area.from, height: 24)
            T.expect(image.inkCount(room, back: colors.background) > 50, "\(name): the seconds left")
            T.expect(area.from > (bars.last?.maxX ?? 0) + 2, "\(name): right of the waveform")
            for gap in [CGRect(x: area.from - 8, y: 8, width: 6, height: 36),
                        CGRect(x: area.to + 2, y: 8, width: 8, height: 36)] where gap.minX > (bars.last?.maxX ?? 0) {
                T.expectEqual(image.inkCount(gap, back: colors.background), 0, "\(name): clear beside them")
            }
        }
        for (i, bar) in bars.enumerated() {
            T.expect(!image.isColor(bar.midX, bar.midY, colors.background, tolerance: 20), "\(name): bar \(i)")
            T.expect(image.isColor(bar.midX, bar.minY - 1.5, colors.background), "\(name): above bar \(i)")
            T.expect(image.isColor(bar.midX, bar.maxY + 1.5, colors.background), "\(name): below bar \(i)")
        }
    } else {
        T.expect(image.isColor(width - 10, 26, colors.background), "\(name): no stop button")
    }

    let type = VoiceOverlayType(fontFamily: scene.content.fontFamily, english: scene.content.english)
    let strings: VoiceOverlayStrings = scene.content.english ? .english : .chinese
    switch scene.content.mode {
    case .message:
        let text = view.messageText
        if scene.content.trouble.isEmpty {
            T.expectEqual(text, strings.text(for: scene.content.message), name)
        } else {
            T.expect(width <= 560 && text.hasPrefix("⚠ ") && text.hasSuffix(scene.content.english ? "up" : "完"),
                     "\(name): \(text)")
        }
        let area = VoiceOverlayMetrics.messageText(width: width)
        T.expect(type.width(text) <= area.to - area.from, "\(name): the whole message fits")
        T.expect(image.inkCount(CGRect(x: area.from, y: 14, width: area.to - area.from, height: 24),
                                back: colors.background) > 100, "\(name): text")
        T.expectEqual(image.inkCount(CGRect(x: area.to + 2, y: 14, width: width - area.to - 6, height: 24),
                                     back: colors.background), 0, "\(name): nothing right of the text")
    case .recognizing:
        T.expect(image.inkCount(CGRect(x: 57, y: 14, width: type.width(strings.recognizing), height: 24),
                                back: colors.background) > 100, "\(name): label")
        let dots = 57 + type.width(strings.recognizing) + 5
        T.expect(image.inkCount(CGRect(x: dots, y: 18, width: 24, height: 14), back: colors.background) > 30,
                 "\(name): dots")
    case .listening where !scene.content.partial.isEmpty:
        let area = VoiceOverlayMetrics.partialText(width: width, timeWidth: view.timeWidth)
        let fitted = view.fittedPartial
        T.expect(type.width(fitted) <= area.to - area.from, "\(name): the text fits")
        T.expect(image.inkCount(CGRect(x: area.from, y: 14, width: min(type.width(fitted), area.to - area.from),
                                       height: 24), back: colors.background) > 50, "\(name): text")
        // Clear space before the stop button's circle.
        let next = view.timeWidth > 0 ? area.to + 12 : stop.x - 17
        T.expectEqual(image.inkCount(CGRect(x: area.to + 2, y: 8, width: next - area.to - 4, height: 36),
                                     back: colors.background), 0, "\(name): nothing between the text and what follows it")
    default:
        break
    }
}

@MainActor
func registerSnapshotTests() {
    typealias T = TestKit

    T.test("snapshot: every state and message, light and dark, zh and en") {
        let scenes = allScenes()
        T.expectEqual(scenes.count, 4 * (14 + VoiceOverlayMessage.allCases.count))
        for scene in scenes {
            let view = makeView(scene)
            T.expect(view.window == nil)
            checkBar(scene, view, SnapshotRenderer.render(view))
        }
        // The scale of a screen that is not Retina.
        for scene in scenes where scene.name.hasSuffix("zh-light") && !scene.name.hasPrefix("listening-") {
            let view = makeView(scene)
            let image = SnapshotRenderer.render(view, scale: 1)
            T.expectEqual(image.at(1, 1).a, 0, "\(scene.name) at 1x")
            T.expect(image.isColor(view.barWidth / 2, 4, scene.palette.background), "\(scene.name) at 1x")
        }
    }

    T.test("snapshot: the text while speaking shows its end, with whole characters") {
        for scene in allScenes() where scene.name.hasPrefix("partial-long") || scene.name.hasPrefix("partial-emoji") {
            let view = makeView(scene)
            let fitted = view.fittedPartial
            T.expect(fitted.hasPrefix("\u{2026}"), "\(scene.name): \(fitted)")
            let tail = String(fitted.unicodeScalars.dropFirst())
            let kept = Array(tail).count
            T.expectEqual(Array(tail.utf8), Array(String(Array(scene.content.partial).suffix(kept)).utf8), scene.name)
            let area = VoiceOverlayMetrics.partialText(width: view.barWidth)
            let type = VoiceOverlayType(fontFamily: "", english: scene.content.english)
            let longer = "\u{2026}" + String(Array(scene.content.partial).suffix(kept + 1))
            T.expect(type.width(longer) > area.to - area.from, "\(scene.name): one more would not fit")
        }
        // Real measurements at every room: no cluster is ever cut apart.
        let type = VoiceOverlayType(fontFamily: "", english: false)
        let characters = Array(longMixed)
        var kept = 0
        for room in stride(from: CGFloat(0), through: type.width(longMixed) + 4, by: 3) {
            let fitted = voiceOverlayFittedTail(longMixed, room: room) { type.width($0) }
            if fitted == longMixed { continue }
            let tail = String(fitted.unicodeScalars.dropFirst())
            let count = Array(tail).count
            T.expectEqual(Array(tail.utf8), Array(String(characters.suffix(count)).utf8), "room \(room)")
            T.expect(count >= kept, "more room never shows less")
            kept = count
        }
    }

    T.test("snapshot: the seconds left have one room for every number, and the text gives way") {
        for english in [false, true] {
            var content = VoiceOverlayContent()
            content.mode = .listening
            content.english = english
            content.partial = english ? longEnglish : longChinese
            let without = makeView(Scene(name: "no time", content: content))
            T.expectEqual(without.timeWidth, 0)
            let type = VoiceOverlayType(fontFamily: "", english: english)
            let strings: VoiceOverlayStrings = english ? .english : .chinese
            var rooms: Set<CGFloat> = []
            var texts: Set<String> = []
            for seconds in 1...10 {
                content.timeLeft = seconds
                let view = makeView(Scene(name: "time", content: content))
                rooms.insert(view.timeWidth)
                texts.insert(view.fittedPartial)
                T.expect(type.width(strings.timeLeftText(seconds: seconds)) <= view.timeWidth, "\(seconds) fits")
                T.expect(view.barWidth == 560 && view.fittedPartial.count < without.fittedPartial.count)
            }
            T.expect(rooms.count == 1 && texts.count == 1, "nothing jumps: \(rooms) \(texts)")
            content.partial = ""
            T.expectEqual(makeView(Scene(name: "no text", content: content)).barWidth, 236)
        }
    }

    T.test("snapshot: the given theme and font, and the appearance without a theme") {
        var content = VoiceOverlayContent()
        content.mode = .listening
        content.theme = VoiceOverlayPalette(background: 0x204060, border: 0x00ff00, text: 0xffffff,
                                            commentText: 0x808080, accent: 0x0000ff, accentText: 0x00ffff)
        for dark in [false, true] {
            let scene = Scene(name: "theme", content: content, dark: dark)
            let view = makeView(scene)
            checkBar(scene, view, SnapshotRenderer.render(view))
        }
        content.theme = nil
        let light = SnapshotRenderer.render(makeView(Scene(name: "a", content: content))).sha256
        let dark = SnapshotRenderer.render(makeView(Scene(name: "b", content: content, dark: true))).sha256
        T.expect(light != dark)
        T.expectEqual(CTFontCopyFamilyName(VoiceOverlayType(fontFamily: "Menlo", english: true).font) as String, "Menlo")
        let system = CTFontCopyFamilyName(VoiceOverlayType(fontFamily: "", english: true).font) as String
        T.expectEqual(CTFontCopyFamilyName(VoiceOverlayType(fontFamily: "No Such Family", english: true).font) as String,
                      system)
        content.mode = .message
        content.fontFamily = "Menlo"
        content.english = true
        content.message = .noSpeech
        let menlo = makeView(Scene(name: "menlo", content: content))
        content.fontFamily = ""
        T.expect(menlo.barWidth != makeView(Scene(name: "system", content: content)).barWidth)
    }

    T.test("snapshot: the animation moves") {
        var content = VoiceOverlayContent()
        content.mode = .recognizing
        content.phase = 0
        let first = SnapshotRenderer.render(makeView(Scene(name: "p0", content: content))).sha256
        content.phase = 0.25
        T.expect(first != SnapshotRenderer.render(makeView(Scene(name: "p1", content: content))).sha256)
    }
}

/// "macOS 26A434 arm64": glyphs and curves are only comparable on the same system.
private func platformKey() -> String {
    var size = 0
    sysctlbyname("kern.osversion", nil, &size, nil, 0)
    var buffer = [CChar](repeating: 0, count: max(size, 1))
    sysctlbyname("kern.osversion", &buffer, &size, nil, 0)
    let build = String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    #if arch(arm64)
    return "macOS \(build) arm64"
    #else
    return "macOS \(build) x86_64"
    #endif
}

@MainActor
func goldenHashes() -> [String: String] {
    var result: [String: String] = [:]
    for scene in allScenes() {
        let image = SnapshotRenderer.render(makeView(scene))
        result[scene.name] = image.sha256
        if let directory = SnapshotRun.pngDirectory {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try? image.pngData()?.write(to: URL(fileURLWithPath: directory).appendingPathComponent(scene.name + ".png"))
        }
    }
    return result
}

@MainActor
func registerGoldenTests() {
    typealias T = TestKit

    // golden/hashes.txt: "[platform]" lines start a section, below it "scene hash" lines.
    T.test("snapshot: golden hashes of this platform") {
        let url = URL(fileURLWithPath: T.repositoryRoot + "/mac/voice/overlay/golden/hashes.txt")
        var sections: [String: [String]] = [:]
        var current: String?
        for line in ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n") {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("[") {
                current = String(line.dropFirst().dropLast())
                sections[current!] = []
            } else if let current {
                sections[current]!.append(String(line))
            }
        }
        let platform = platformKey()
        let mine = goldenHashes().map { "\($0.key) \($0.value)" }.sorted()
        if SnapshotRun.updateGolden {
            sections[platform] = mine
            var text = "# Golden hashes of the voice bar snapshots, one section per macOS build and architecture.\n"
                + "# Regenerate: mac/voice/overlay/build_and_test.sh --update-golden\n"
            for key in sections.keys.sorted() { text += "\n[\(key)]\n" + sections[key]!.joined(separator: "\n") + "\n" }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { T.expect(false, "\(error)") }
            print("golden: wrote \(mine.count) hashes for [\(platform)]")
            return
        }
        guard let golden = sections[platform] else {
            print("golden: no section for [\(platform)]: \(mine.count) scenes NOT compared (pixel assertions still ran)")
            return
        }
        let differing = Set(golden).symmetricDifference(mine).map { String($0.prefix { $0 != " " }) }
        T.expect(differing.isEmpty, "golden hashes differ: \(Set(differing).sorted())")
        print("golden: compared \(mine.count) scenes for [\(platform)]")
    }
}
