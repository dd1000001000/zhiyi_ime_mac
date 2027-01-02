// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The scenes the snapshot tests draw: what the candidate window shows, built the way the panel
// builds it (`calculateCandidateWindowLayout` with the AppKit text measurer), without a panel.
// The strings are test strings, not user data.

import AppKit
import Foundation

enum SceneTheme: String, CaseIterable {
    case moonLight = "moon_light"
    case moonDark = "moon_dark"
    /// A fixed high-contrast palette (white on black, cyan highlight): the same on every machine.
    case highContrast = "high_contrast"
}

enum SceneContent: String, CaseIterable {
    case plain
    case comment
    case gloss
    case emoji
    case long
    case preedit
    case pages
}

/// What stands in for the material under a glass scene. The harness cannot render a material
/// (NSGlassEffectView and NSVisualEffectView need a window and the compositor), so the view is drawn
/// over a fixed colour, clipped to the window outline as the material is. The colours are what the
/// real glass of macOS 27 turned a black, white, red and blue desktop into (measured with the real
/// panel, once, on one machine), not a model of any material; they make the pictures and hashes
/// deterministic and give the contrast checks grounds that are about as hard as the real ones.
/// `busy` is stripes of the four, for the legibility on a restless picture.
enum SceneBackdrop: String, CaseIterable {
    case black, white, red, blue, busy

    /// The stand-in colours under a window of this appearance: one for a plain backdrop, the stripes'
    /// colours for `busy`.
    func colors(_ appearance: PanelAppearance) -> [RGBColor] {
        func c(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> RGBColor { RGBColor(red: r, green: g, blue: b) }
        let light = [c(133, 133, 133), c(240, 240, 240), c(255, 130, 115), c(125, 125, 255)]
        let dark = [c(21, 20, 19), c(115, 114, 113), c(255, 28, 19), c(17, 16, 255)]
        let all = appearance == .dark ? dark : light
        switch self {
        case .black: return [all[0]]
        case .white: return [all[1]]
        case .red: return [all[2]]
        case .blue: return [all[3]]
        case .busy: return all
        }
    }

    /// Paints the stand-in over `size` points from the top left of the current user space.
    func paint(_ context: CGContext, size: CGSize, appearance: PanelAppearance) {
        let colors = colors(appearance)
        if colors.count == 1 {
            context.setFillColor(colors[0].cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            return
        }
        let stripe: CGFloat = 5
        var x: CGFloat = 0, index = 0
        while x < size.width {
            context.setFillColor(colors[index % colors.count].cgColor)
            context.fill(CGRect(x: x, y: 0, width: stripe, height: size.height))
            x += stripe
            index += 1
        }
    }
}

/// What the preedit line of a `.preedit` scene holds besides the plain typed text.
enum ScenePreedit: String {
    case plain
    /// Keys the engine corrected, faded and struck through (Windows 1.8.3, #64).
    case corrected
    /// A line wider than the window: it scrolls to the cursor, an ellipsis at the left (#61).
    case scrolled
}

/// Issue #69: the state of the expanded candidate panel of a horizontal scene.
enum ScenePanel: String, CaseIterable {
    /// The bar with its open button.
    case closed
    /// Open, the highlight on the page's row.
    case open
    /// Open, the highlight far down: the panel scrolls, with its bar.
    case scrolled
    /// Open, learning mode: the highlight row's translations in a band under it.
    case learning
}

/// 混输: the state of the line.
enum SceneMixed: String, CaseIterable {
    /// Letters, the caret after them.
    case letters
    /// Tab was pressed and the model is loading.
    case waiting
    /// The user's own model does not work.
    case trouble
    /// The user's own model is still starting; the trouble of the run before is not shown.
    case starting
    /// A sentence with all its marks and a focused group.
    case converted
    /// The words of the focused group under the sentence.
    case words
    /// The caret in the letters.
    case correcting
    /// A sentence of several rows, the focus in one of them.
    case long
    /// A sentence with glyphs of fallback fonts, all of it unsure.
    case emoji
}

extension RGBColor {
    var cgColor: CGColor { CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255) }
}

struct SnapshotScene {
    var orientation: CandidateOrientation
    var theme: SceneTheme
    var content: SceneContent
    var scale = 2
    var fontName = "Microsoft YaHei UI"
    var fontSize = 14
    /// Overrides the items of `content`; `variant` then names the scene.
    var items: [CandidateItem]?
    var variant = ""
    var screenWidth: CGFloat = 1280
    /// The page the user is on, for `.pages` (the engine knows of more candidates after the page).
    var pageCurrent = 1
    /// A glass scene: the view draws on the glass path over this stand-in for the material; nil is the
    /// opaque path of the Windows build.
    var backdrop: SceneBackdrop?
    /// The highlighted row; nil: the second one (or the only one).
    var highlighted: Int?
    /// For `.preedit`: the typed text ends in an aux code, which matches nothing with `auxError`.
    var auxSuffix = false
    var auxError = false
    var preedit = ScenePreedit.plain
    var panel: ScenePanel?
    /// The line of 混输 above the page; only `.words` has candidates.
    var mixed: SceneMixed?

    var name: String {
        var text = "\(orientation == .vertical ? "vertical" : "horizontal")-\(theme.rawValue)-\(content.rawValue)"
        if !variant.isEmpty { text += "-" + variant }
        if auxSuffix { text += auxError ? "-auxerror" : "-aux" }
        if preedit != .plain { text += "-" + preedit.rawValue }
        if let panel { text += "-panel-" + panel.rawValue }
        if let mixed { text += "-mixed-" + mixed.rawValue }
        if let backdrop { text += "-glass-" + backdrop.rawValue }
        if content == .pages && pageCurrent != 1 { text += "-page\(pageCurrent)" }
        if scale != 2 { text += "-\(scale)x" }
        if fontName != "Microsoft YaHei UI" { text += "-" + fontName.replacingOccurrences(of: " ", with: "_") }
        if fontSize != 14 { text += "-\(fontSize)pt" }
        return text
    }
}

/// A scene with its layout computed.
struct BuiltScene {
    var scene: SnapshotScene
    var layout: CandidateWindowLayout
    var theme: Theme
    var style: CandidateStyle
    var items: [CandidateItem]
}

@MainActor
enum SceneFactory {
    static let highContrastPalette = HighContrastPalette(
        window: RGBColor(red: 0, green: 0, blue: 0), windowText: RGBColor(red: 255, green: 255, blue: 255),
        highlight: RGBColor(red: 26, green: 235, blue: 255), highlightText: RGBColor(red: 0, green: 0, blue: 0))

    static func catalog(repositoryRoot: String) -> ThemeCatalog {
        let url = URL(fileURLWithPath: repositoryRoot).appendingPathComponent("data/themes.json")
        guard let data = try? Data(contentsOf: url), let catalog = ThemeCatalog(json: data) else {
            fatalError("cannot read data/themes.json under \(repositoryRoot)")
        }
        return catalog
    }

    static func items(for content: SceneContent) -> [CandidateItem] {
        switch content {
        case .plain, .preedit, .pages:
            return ["你好", "你们", "拟好", "泥好", "尼好"].map { CandidateItem(text: $0) }
        case .comment:
            return [("你好", "nh"), ("你们", "nm"), ("拟好", "ni hao"), ("泥好", "nhao"), ("尼好", "nih")]
                .map { CandidateItem(text: $0.0, comment: $0.1) }
        case .gloss:
            let now = "n.\u{1F}now\u{1E}adv.\u{1F}at present\u{1E}adj.\u{1F}current"
            let good = "adj.\u{1F}good\u{1E}n.\u{1F}benefit"
            return [CandidateItem(text: "现在", comment: "xz", gloss: now),
                    CandidateItem(text: "好", comment: "hao", gloss: good),
                    CandidateItem(text: "你好", gloss: "int.\u{1F}hello"),
                    CandidateItem(text: "windows", gloss: "n.\u{1F}窗户")]
        case .emoji:
            return [CandidateItem(text: "😀"), CandidateItem(text: "🎉", comment: "party"),
                    CandidateItem(text: "👨‍👩‍👧"), CandidateItem(text: "🇨🇳"), CandidateItem(text: "❤️"),
                    CandidateItem(text: "好😀")]
        case .long:
            let longText = String(repeating: "这是一个非常非常长的候选词用来测试窗口宽度的限制", count: 4)
            return [CandidateItem(text: longText), CandidateItem(text: "较长的候选词用来测试宽度", comment: "cc"),
                    CandidateItem(text: "短")]
        }
    }

    static func build(_ scene: SnapshotScene, catalog: ThemeCatalog) -> BuiltScene {
        var style = CandidateStyle()
        style.orientation = scene.orientation
        style.fontName = scene.fontName
        style.fontSize = scene.fontSize
        style.themeName = scene.theme == .highContrast ? "moon_light" : scene.theme.rawValue
        var theme = Theme(style: style, catalog: catalog)
        if scene.theme == .highContrast { theme = theme.forRendering(highContrast: highContrastPalette) }
        return build(scene, style: style, theme: theme)
    }

    static func build(_ scene: SnapshotScene, style: CandidateStyle, theme: Theme) -> BuiltScene {
        let list = scene.items ?? (scene.mixed.map(mixedWords) ?? items(for: scene.content))
        var page = CandidatePageInput(items: list, highlighted: scene.highlighted ?? min(1, list.count - 1))
        let paged = scene.content == .pages
        page.extent = CandidateExtent(knownCount: list.count + (paged ? 10 : 0),
                                      state: paged ? .hasMore : .exhausted, complete: !paged)
        var input = CandidateWindowInput(page: page, screenWidth: scene.screenWidth)
        if scene.content == .preedit {
            switch scene.preedit {
            case .plain:
                input.preedit = PreeditInput(text: "nihao", cursor: 2, convertedPrefix: 0, focusedStart: 0,
                                             focusedEnd: 5)
            case .corrected:
                // Made-up input for the drawing: two keys of a syllable are marked.
                input.preedit = PreeditInput(text: "zhogn'guo", cursor: 9, focusedStart: 0, focusedEnd: 5,
                                             hasSyllableBoundaries: true, correctedKeys: [KeyRange(3, 5)])
            case .scrolled:
                let text = Array(repeating: "zhong'hua'ren'min", count: 12).joined(separator: "'")
                input.preedit = PreeditInput(text: text, cursor: text.utf8.count, hasSyllableBoundaries: true)
            }
        }
        if let mixed = scene.mixed {
            input.mixed = mixedView(mixed)
            input.mixedTexts = mixedTexts
        }
        if let panel = scene.panel { input.expanded = panelView(panel, page: list) }
        if scene.auxSuffix {
            input.preedit = PreeditInput(text: "nihao;ab", cursor: 8, focusedStart: 0, focusedEnd: 5,
                                         auxSuffixBytes: 3)
            input.auxError = scene.auxError
        }
        if scene.content == .pages {
            input.pageCurrent = scene.pageCurrent
            input.pageTotal = scene.pageCurrent
        }
        let layout = calculateCandidateWindowLayout(input, style: style, theme: theme,
                                                    measurer: AppKitTextMeasurer())
        return BuiltScene(scene: scene, layout: layout, theme: theme, style: style, items: list)
    }

    static let mixedTexts: CandidateMixedTexts = {
        let url = URL(fileURLWithPath: TestKit.repositoryRoot).appendingPathComponent("data/ui.zh-CN.json")
        guard let data = try? Data(contentsOf: url), let table = JSONValue.parse(data) else {
            fatalError("cannot read data/ui.zh-CN.json")
        }
        return CandidateMixedTexts { table[$0]?.stringValue }
    }()

    static func mixedWords(_ state: SceneMixed) -> [CandidateItem] {
        state == .words ? ["例会", "立会", "理会", "离会", "lihui"].map { CandidateItem(text: $0) } : []
    }

    static func mixedView(_ state: SceneMixed) -> CandidateMixedView {
        var view = CandidateMixedView()
        view.open = true
        func span(_ part: String, _ text: String) -> CandidateMixedView.Span {
            guard let range = text.range(of: part) else { return CandidateMixedView.Span() }
            return CandidateMixedView.Span(range.lowerBound.utf16Offset(in: text), range.upperBound.utf16Offset(in: text))
        }
        switch state {
        case .letters, .waiting, .trouble, .starting:
            view.text = "mingtian de lihui gaidao 3 dian"
            view.caret = state == .waiting ? 14 : view.text.utf16.count
            view.hint = .convert
            if state == .waiting { view.notice = .loading }
            if state == .starting { view.notice = .starting }
            if state == .trouble || state == .starting { view.trouble = "⚠ 我的模型：连不上服务器" }
        case .converted, .words, .correcting:
            view.keys = "mingtian de lihui gaidao 3 dian, fa wo slides"
            view.text = "明天的例会改到 3 点，发我 slides"
            view.groups = ["明天", "的", "例会", "改到", "3", "点", "，", "发", "我", "slides"].map { span($0, view.text).begin }
            view.focus = span("例会", view.text)
            view.focusedKeys = span("lihui", view.keys)
            view.fixed = [span("明天", view.text)]
            view.unsure = [span("改到", view.text), span("slides", view.text)]
            view.changed = [span("发", view.text)]
            view.hint = state == .converted ? .converted : state == .words ? .none : .correcting
            if state == .correcting { view.keysCaret = view.focusedKeys.end }
        case .long:
            let words = ["明天", "上午的", "例会", "改到", "三点", "，", "你先", "把", " slides ", "发给", "我", "，", "我再",
                         "看一下", " budget ", "那一页", "，", "没有", "问题", "就", "发给", "大家"]
            let all = words + ["。"] + words
            view.text = all.joined()
            var at = 0
            for word in all { view.groups.append(at); at += word.utf16.count }
            view.keys = String(repeating: "mingtian shangwu de lihui gaidao san dian, ni xian ba slides fa gei wo ", count: 2)
            view.focus = span("看一下", view.text)
            view.focusedKeys = span("shangwu", view.keys)
            view.unsure = [span(" budget ", view.text), span("没有", view.text)]
            view.hint = .converted
            view.notice = .notUsed
        case .emoji:
            view.keys = "hao kaixin"
            view.text = "好开心😀∑㊣မြန်မာ的一天"
            view.unsure = [CandidateMixedView.Span(0, view.text.utf16.count)]
            view.hint = .converted
        }
        return view
    }

    /// The line of 混输: each state in the three themes and both layouts, glass, the
    /// expanded panel under it, a narrow screen, other sizes and the 1x scale.
    static func mixedScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        func add(_ state: SceneMixed, _ theme: SceneTheme = .moonLight, _ orientation: CandidateOrientation = .horizontal,
                 _ change: (inout SnapshotScene) -> Void = { _ in }) {
            var scene = SnapshotScene(orientation: orientation, theme: theme, content: .plain)
            scene.mixed = state
            scene.highlighted = 0
            change(&scene)
            scenes.append(scene)
        }
        for theme in SceneTheme.allCases {
            for state in SceneMixed.allCases { add(state, theme) }
            add(.words, theme, .vertical)
            add(.words, theme) { $0.panel = .open }
        }
        for (theme, backdrop) in [(SceneTheme.moonDark, SceneBackdrop.blue), (.moonLight, .white)] {
            for state in [SceneMixed.converted, .correcting, .words] { add(state, theme) { $0.backdrop = backdrop } }
        }
        add(.long) { $0.screenWidth = 420; $0.variant = "narrow" }
        add(.converted) { $0.scale = 1 }
        add(.correcting) { $0.fontSize = 25 }
        return scenes
    }

    /// The words of the expanded panel after the page, some long enough to take two or three cells.
    static let panelWords = ["中国", "中华人民共和国", "钟", "种", "重", "众", "忠", "终", "中间", "中心",
                             "中文输入法", "仲", "衷", "盅", "中午", "中学", "中央", "钟表", "种子", "重要",
                             "众多", "忠诚", "终于", "肿", "中秋节快乐", "冢", "踵", "中国人民", "中途", "中和",
                             "终点", "种类", "重量", "众人", "忠实"]
    static let panelGloss = "n.\u{1F}middle\u{1E}adj.\u{1F}central"

    /// The view the engine gives of the page `page` and `panelWords` after it, five columns, packed
    /// as the engine packs them (pack_expanded_rows: a cell that does not fit starts the next row).
    static func panelView(_ panel: ScenePanel, page: [CandidateItem]) -> ExpandedPanelInput {
        var view = ExpandedPanelInput()
        view.allowed = true
        view.expandable = true
        view.open = panel != .closed
        view.columns = 5
        view.row0Count = page.count
        view.gridOffset = page.count
        var cells = page
        for word in panelWords {
            cells.append(CandidateItem(text: word, gloss: panel == .learning ? panelGloss : ""))
        }
        var used = 0, row = 0
        for (i, cell) in cells.enumerated() {
            if i < page.count {
                view.places.append(ExpandedCellPlace(row: 0, column: i, span: 1))
                continue
            }
            if i == page.count { row = 1; used = 0 }
            let span = min(view.columns, max(1, (cell.text.count * 2 + 5) / 6))
            if used + span > view.columns { row += 1; used = 0 }
            view.places.append(ExpandedCellPlace(row: row, column: used, span: span))
            used += span
        }
        view.cells = cells
        view.knownRows = row + 1
        view.highlighted = panel == .scrolled ? cells.count - 3 : panel == .learning ? page.count + 1 : 1
        return view
    }

    /// The expanded panel's scenes: each state in the three themes, the open panel under the preedit
    /// line, and on the glass path.
    static func panelScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for panel in ScenePanel.allCases {
            for theme in SceneTheme.allCases {
                var scene = SnapshotScene(orientation: .horizontal, theme: theme, content: .plain)
                scene.panel = panel
                scenes.append(scene)
            }
        }
        var typed = SnapshotScene(orientation: .horizontal, theme: .moonLight, content: .preedit)
        typed.panel = .open
        scenes.append(typed)
        for (theme, backdrop) in [(SceneTheme.moonDark, SceneBackdrop.blue), (.moonLight, .white)] {
            for panel in [ScenePanel.closed, .scrolled] {
                var glass = SnapshotScene(orientation: .horizontal, theme: theme, content: .plain, backdrop: backdrop)
                glass.panel = panel
                scenes.append(glass)
            }
        }
        return scenes
    }

    /// Corrected keys and a scrolled line, both orientations and themes.
    static func preeditScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for variant in [ScenePreedit.corrected, .scrolled] {
            for orientation in [CandidateOrientation.vertical, .horizontal] {
                for theme in SceneTheme.allCases {
                    var scene = SnapshotScene(orientation: orientation, theme: theme, content: .preedit)
                    scene.preedit = variant
                    scenes.append(scene)
                }
            }
        }
        return scenes
    }

    /// The typed text with an aux code, matching and not, and page 2 of a greyed list.
    static func auxScenes() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            for theme in SceneTheme.allCases {
                for error in [false, true] {
                    var scene = SnapshotScene(orientation: orientation, theme: theme, content: .preedit)
                    scene.auxSuffix = true
                    scene.auxError = error
                    scenes.append(scene)
                }
            }
        }
        var page = SnapshotScene(orientation: .horizontal, theme: .moonLight, content: .pages)
        page.pageCurrent = 2
        page.auxSuffix = true
        page.auxError = true
        scenes.append(page)
        var glass = SnapshotScene(orientation: .vertical, theme: .moonDark, content: .preedit, backdrop: .blue)
        glass.auxSuffix = true
        glass.auxError = true
        scenes.append(glass)
        return scenes
    }

    /// Every orientation x theme x content.
    static func matrix() -> [SnapshotScene] {
        var scenes: [SnapshotScene] = []
        for orientation in [CandidateOrientation.vertical, .horizontal] {
            for theme in SceneTheme.allCases {
                for content in SceneContent.allCases {
                    scenes.append(SnapshotScene(orientation: orientation, theme: theme, content: content))
                }
            }
        }
        return scenes
    }
}
