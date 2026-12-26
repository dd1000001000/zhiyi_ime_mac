// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// 混输 as it is drawn: the colours of its parts, whole glyphs, nothing beside its parts; and the panel
// (never shown): its name for screen readers, clicks, and the marks that go after a moment.

import AppKit
import Foundation

@MainActor
func registerMixedSnapshotTests() {
    typealias T = TestKit

    T.test("mixed: every scene keeps the window's checks and draws every part") {
        for scene in SceneFactory.mixedScenes() {
            let r = SceneCache.scene(scene)
            let mixed = r.layout.mixed!
            var problems = SceneChecks.windowProblems(r) + SceneChecks.freeZoneProblems(r)
            if !r.layout.rows.isEmpty { problems += SceneChecks.rowProblems(r) }
            T.expect(problems.isEmpty, "\(scene.name): \(problems)")

            // The colours on this ground.
            let theme = scene.backdrop == nil ? r.built.theme : r.built.theme.forGlass()
            let ground = r.theme.background
            func color(_ paint: CandidateMixedPaint) -> RGBColor { theme.mixedColor(paint).composited(over: ground) }
            for shape in mixed.behind {
                let sample = r.pixels.color(atX: shape.rect.left + 1, y: shape.rect.midY)
                T.expect(WindowPixels.near(sample, color(shape.paint), tolerance: 3)
                             || r.pixels.count(in: shape.rect, near: color(shape.paint), tolerance: 3) > 40,
                         "\(scene.name): \(shape.paint) is \(sample), expected \(color(shape.paint))")
            }
            for shape in mixed.over where shape.paint != .keyBox && shape.paint != .caret {
                let sample = r.pixels.color(atX: shape.rect.midX, y: shape.rect.top + 0.5)
                T.expect(WindowPixels.near(sample, color(shape.paint), tolerance: 3),
                         "\(scene.name): \(shape.paint) at \(shape.rect) is \(sample), expected \(color(shape.paint))")
            }
            for shape in mixed.over where shape.paint == .caret {
                T.expect(r.pixels.count(in: shape.rect, near: color(.caret), tolerance: 3) > 10, "\(scene.name): caret")
            }
            for text in mixed.texts where !text.text.allSatisfy({ $0 == " " }) {
                let under = text.paint == .pillText ? color(.pill) : ground
                T.expect(r.pixels.ink(in: text.rect, background: under, threshold: 40) != nil, "\(scene.name): no ink for \(text.text)")
                let wanted = theme.mixedColor(text.paint)
                if text.paint != .hint || scene.scale > 1 {
                    T.expect(r.pixels.count(in: text.rect, near: wanted, tolerance: 40) > 0,
                             "\(scene.name): \(text.paint) \"\(text.text)\" not in \(wanted)")
                }
            }
        }
    }

    T.test("mixed: the glyphs fit their rows") {
        for scene in SceneFactory.mixedScenes() {
            let mixed = SceneCache.scene(scene).layout.mixed!
            for text in mixed.texts {
                let font = CandidateFontCache.shared.font(for: text.smallFont ? mixed.smallFont : mixed.font)
                guard let ink = SnapshotRenderer.inkBounds(of: text.text, font: font) else { continue }
                T.expect(ink.minY >= -0.5 && ink.maxY <= text.rect.height + 0.5 && ink.minX >= -1
                             && ink.maxX <= text.rect.width + 2.5,
                         "\(scene.name): \"\(text.text)\" ink \(ink) in \(text.rect.size)")
            }
        }
    }

    T.test("mixed: a caret in the middle moves no letter") {
        let font = FontSpec(name: "Microsoft YaHei UI", typographicPoints: 14)
        var view = SceneFactory.mixedView(.letters)
        func end(_ caret: Int) -> CGFloat {
            view.caret = caret
            let request = CandidateMixedRequest(view: view, font: font, smallFont: font)
            return calculateMixedLayout(request, measurer: AppKitTextMeasurer()).texts
                .filter { $0.paint == .text }.map(\.rect.right).max()!
        }
        let whole = end(0)
        for caret in 1..<view.text.utf16.count { T.expect(abs(end(caret) - whole) <= 1.5, "\(caret): \(end(caret)) \(whole)") }
    }

    T.test("mixed: the text reads on every ground") {
        for scene in SceneFactory.mixedScenes() {
            let r = SceneCache.scene(scene)
            let theme = scene.backdrop == nil ? r.built.theme : r.built.theme.forGlass()
            let ground = r.theme.background
            func ratio(_ text: CandidateMixedPaint, _ under: RGBColor) -> Double {
                ColorMath.contrastRatio(theme.mixedColor(text).composited(over: under).bgr, under.bgr)
            }
            let tint = theme.mixedColor(.keysFocus).composited(over: ground)
            for (name, value) in [("text", ratio(.text, ground)), ("changed", ratio(.text, tint)), ("keys", ratio(.keys, ground)),
                                  ("focused keys", ratio(.keys, tint)), ("hint", ratio(.hint, ground)),
                                  ("pill", ratio(.pillText, theme.mixedColor(.pill).composited(over: ground)))] {
                T.expect(value >= 4.5, "\(scene.name): \(name) \(value):1")
            }
            T.expect(ratio(.unsure, ground) >= 3, "\(scene.name): dots \(ratio(.unsure, ground)):1")
        }
    }

    T.test("mixed: the panel has the sentence as its name, reports clicks and drops old marks") {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [T.repositoryRoot, "--mixed-window-check"]
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = pipe
        do { try child.run() } catch { T.expect(false, "cannot start the check: \(error)"); return }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        child.waitUntilExit()
        T.expect(child.terminationStatus == 0, "the window check failed:\n" + output)
    }
}

/// The panel with a line, never shown; run in a process of its own.
@MainActor
func mixedWindowProblems() -> [String] {
    var problems: [String] = []
    func expect(_ condition: Bool, _ message: String) { if !condition { problems.append(message) } }

    let panel = CandidatePanel.shared
    var style = CandidateStyle()
    style.orientation = .horizontal
    style.mixedChangedMilliseconds = 50
    panel.configure(style: style, catalog: SceneCache.catalog)
    let view = SceneFactory.mixedView(.words)
    let page = CandidatePageInput(items: SceneFactory.mixedWords(.words), highlighted: 0)
    let plainName = panel.accessibilityLabel()
    panel.update(page: page, preedit: .plain("lihui"), mixed: view, mixedTexts: SceneFactory.mixedTexts)
    guard let mixed = panel.layout.mixed else { return ["no line"] }
    expect(panel.layout.preedit == nil, "the preedit is drawn too")
    expect(panel.accessibilityLabel() == view.text, "name \(panel.accessibilityLabel() ?? "nil")")

    func find(_ view: NSView?) -> CandidatePanelView? {
        guard let view else { return nil }
        if let found = view as? CandidatePanelView { return found }
        return view.subviews.lazy.compactMap { find($0) }.first
    }
    var groups: [Int] = [], words: [Int] = []
    func click(_ rect: CGRect) {
        guard let content = find(panel.contentView) else { return expect(false, "no view") }
        let point = content.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        content.mouseDown(with: NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
    let third = mixed.groups.first { $0.group == 3 }!.rect
    click(third)  // no handler: nothing happens
    panel.onMixedGroupSelected = { groups.append($0) }
    panel.onCandidateSelected = { words.append($0) }
    click(third)
    click(panel.layout.rows[2].textRect)
    expect(groups == [3] && words == [2], "clicks \(groups) \(words)")

    func marked() -> Bool { panel.layout.mixed?.behind.contains { $0.paint == .changed } ?? false }
    expect(marked(), "the changed word is not marked")
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
    expect(!marked(), "the mark stays")
    panel.update(page: page, mixed: view)
    expect(!marked(), "the same mark came back")

    // The next line: marked again; its timer does not touch the one after it.
    panel.update(page: CandidatePageInput(items: [CandidateItem(text: "a")]))
    expect(panel.layout.mixed == nil && (panel.accessibilityLabel() ?? "") == (plainName ?? ""), "the line ended")
    panel.update(page: page, mixed: view)
    expect(marked(), "a new line's mark")
    panel.hide()
    expect((panel.accessibilityLabel() ?? "") == (plainName ?? ""), "hidden, still named")
    expect(!panel.isVisible, "the panel was never shown")
    return problems
}
