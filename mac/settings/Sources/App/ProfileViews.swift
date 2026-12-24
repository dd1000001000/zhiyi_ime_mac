// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Profile page (ProfilePage.swift): the head with the period menu, the totals,
// the year of typing (a grid drawn here), a card per model with its charts (Swift Charts), and the
// group of the other models.
// Hovering a mark shows its day and value, as the Windows page's tooltips do.

import Charts
import SwiftUI

/// The account, the day of use and the period.
struct ProfileHead: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    @State private var choosingDays = false

    /// The five avatar colours of the Windows page.
    static let avatarColors: [Color] = [.blue, .green, .orange, .purple, .teal]

    var body: some View {
        let name = profile.snapshot.name
        let words = ProfileText(strings: text.strings)
        Section {
            HStack(spacing: 12) {
                Text(ProfileFigures.initials(name))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Self.avatarColors[ProfileFigures.avatarIndex(name)].gradient))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? text.tr("nav.profile") : name).font(.title2.bold())
                    if let day = profile.dayOfUse {
                        Text(text.format("profile.day_n", [words.fmt(Double(day))])).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Menu {
                    ForEach(ProfileRange.allCases, id: \.self) { range in
                        Button(text.tr(range.titleKey)) {
                            if range == .custom {
                                choosingDays = true
                            } else {
                                profile.range = range
                            }
                        }
                    }
                } label: {
                    Text(text.tr("profile.range") + " " + words.range(profile.range, custom: profile.custom))
                }
                .fixedSize()
            }
        }
        .sheet(isPresented: $choosingDays) { ProfileDaysSheet() }
    }
}

/// The custom period: two days.
struct ProfileDaysSheet: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    @Environment(\.dismiss) private var dismiss
    @State private var from = Date()
    @State private var to = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text.tr("profile.range_custom")).font(.headline)
            DatePicker(text.tr("profile.custom_from"), selection: $from, displayedComponents: .date)
            DatePicker(text.tr("profile.custom_to"), selection: $to, displayedComponents: .date)
            HStack {
                Spacer()
                Button(text.tr("button.cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(text.tr("button.ok")) {
                    profile.choose(from: ProfileDays.today(from), to: ProfileDays.today(to))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        .onAppear {
            let period = profile.period
            from = Self.date(period.from)
            to = Self.date(period.to)
        }
    }

    /// Local midnight of a day (a Gregorian day, whatever the user's calendar).
    static func date(_ n: Int) -> Date { ProfileDays.localMidnight(n) }
}

struct ProfileTotalsRow: View {
    @EnvironmentObject var text: Localizer
    let totals: ProfileTotals
    let words: ProfileText

    var body: some View {
        HStack(alignment: .top) {
            tile(words.compact(totals.typed), "profile.typed")
            tile(words.fmt(totals.peak), "profile.peak")
            tile(words.fmt(totals.helped), "profile.helped")
            tile(text.format("profile.days", [words.fmt(Double(totals.longest))]), "profile.longest")
            tile(text.format("profile.days", [words.fmt(Double(totals.current))]), "profile.current")
        }
    }

    private func tile(_ value: String, _ key: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(text.tr(key)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A year of typing: 53 columns of weeks, Monday on top.
struct ProfileActivity: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    let words: ProfileText
    @State private var hovered: ProfileHeatCell?

    static let rows = 7

    var body: some View {
        let map = profile.figures.heatmap(profile.heatView)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(text.tr("profile.activity")).font(.headline)
                Spacer()
                Picker(text.tr("profile.activity"), selection: $profile.heatView) {
                    ForEach(ProfileHeatView.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ProfileHeatGrid(map: map, words: words, hovered: $hovered)
                .frame(height: 118)
                .accessibilityLabel(text.tr("profile.activity"))
            Text(hovered.map { tip($0, map) } ?? " ")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func tip(_ cell: ProfileHeatCell, _ map: ProfileHeatmap) -> String {
        let when: String
        if profile.heatView == .weekly {
            let first = map.start + cell.column * 7
            when = words.span(first, min(map.today, first + 6))
        } else {
            when = words.shortDate(cell.day)
        }
        return when + " · " + text.format("profile.chars", [words.fmt(cell.value)])
    }
}

/// The grid itself, drawn in one Canvas; the cell under the pointer is passed up.
struct ProfileHeatGrid: View {
    let map: ProfileHeatmap
    let words: ProfileText
    @Binding var hovered: ProfileHeatCell?

    static let top: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let step = min(geometry.size.width / CGFloat(ProfileHeatmap.columns), (geometry.size.height - Self.top) / 7)
            let cell = step * 0.8
            Canvas { context, _ in
                for month in map.months {
                    context.draw(Text(words.monthName(month.day)).font(.system(size: 9)).foregroundColor(.secondary),
                                 at: CGPoint(x: CGFloat(month.column) * step, y: 6), anchor: .leading)
                }
                for c in map.cells {
                    let rect = CGRect(x: CGFloat(c.column) * step, y: Self.top + CGFloat(c.row) * step, width: cell, height: cell)
                    context.fill(Path(roundedRect: rect, cornerRadius: cell * 0.22), with: .color(Self.color(c.level)))
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    let column = Int(point.x / step), row = Int((point.y - Self.top) / step)
                    hovered = point.y < Self.top ? nil : map.cells.first { $0.column == column && $0.row == row }
                case .ended:
                    hovered = nil
                }
            }
        }
    }

    static func color(_ level: Int) -> Color {
        switch level {
        case 0: return Color.secondary.opacity(0.15)
        case 1: return Color.accentColor.opacity(0.3)
        case 2: return Color.accentColor.opacity(0.5)
        case 3: return Color.accentColor.opacity(0.75)
        default: return Color.accentColor
        }
    }
}

/// One model's or plugin's card, for the scene chosen on it.
struct ProfileModelCard: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    let provider: ProfileProvider
    let words: ProfileText

    private var scene: ProfileScene { profile.scene(of: provider) }
    private var period: (from: Int, to: Int) { profile.period }

    private func sum(_ field: String) -> Double {
        profile.figures.modelSum(period.from, period.to, provider: provider.key, scene: scene, field: field)
    }

    private func per(_ field: String) -> (ProfileGroup) -> Double {
        let f = profile.figures, key = provider.key, scene = self.scene
        return { g in f.modelSum(g.from, g.to, provider: key, scene: scene, field: field) }
    }

    private func times(_ v: Double) -> String { text.format("profile.times", [words.fmt(v)]) }
    private func chars(_ v: Double) -> String { text.format("profile.line_chars", [words.fmt(v)]) }

    var body: some View {
        let f = profile.figures
        let scene = self.scene
        let period = self.period
        let groups = ProfileFigures.groups(period.from, period.to, bars: 60)
        let name = words.providerName(provider.key, names: f.names)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(name).font(.headline)
                if !provider.plugin {
                    Text(text.tr("profile.builtin")).font(.caption)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                }
                Spacer()
                if provider.scenes.count > 1 {
                    Picker(name, selection: Binding(get: { scene }, set: { profile.scenes[provider.key] = $0 })) {
                        ForEach(provider.scenes, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            switch scene {
            case .word, .sentence:
                HStack(alignment: .top, spacing: 16) {
                    ProfileRateChart(title: text.tr("profile.rate_top"), value: ProfileText.pct(sum("top"), sum("use")),
                                     groups: groups, part: per("top"), whole: per("use"), words: words)
                    ProfileBarChart(title: text.tr("profile.bars_helped"),
                                    value: times(sum("helped")) + " · " + ProfileText.pct(sum("helped"), sum("use")),
                                    groups: groups, value: per("helped"), unit: times, words: words)
                }
            case .next:
                HStack(alignment: .top, spacing: 16) {
                    ProfileRateChart(title: text.tr("profile.rate_taken"), value: ProfileText.pct(sum("taken"), sum("shown")),
                                     groups: groups, part: per("taken"), whole: per("shown"), words: words)
                    ProfileBarChart(title: text.tr("profile.bars_taken"), value: times(sum("taken")),
                                    groups: groups, value: per("taken"), unit: times, words: words)
                }
            case .translate:
                ProfileBarChart(title: text.tr("profile.bars_use"), value: times(sum("use")),
                                groups: groups, value: per("use"), unit: times, words: words)
            case .voice:
                ProfileBarChart(title: text.tr("profile.bars_chars"), value: chars(sum("han")),
                                groups: groups, value: per("han"), unit: chars, words: words)
            }
            let line = words.cardLine(f, provider: provider.key, scene: scene, from: period.from, to: period.to)
            if !line.isEmpty { Text(line).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .padding(.vertical, 4)
    }
}

/// Translation, voice and the plugins, folded until asked for: the system's disclosure group, so
/// that VoiceOver and the keyboard have its triangle.
struct ProfileOthers: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var profile: ProfileController
    @EnvironmentObject var router: Router
    let providers: [ProfileProvider]
    let words: ProfileText

    var body: some View {
        DisclosureGroup(isExpanded: $profile.othersShown) {
            VStack(alignment: .leading, spacing: 18) {
                ForEach(providers) { provider in ProfileModelCard(provider: provider, words: words) }
                if !providers.contains(where: \.plugin) {
                    HStack {
                        Text(text.tr("profile.no_plugins")).foregroundStyle(.secondary)
                        Button(text.tr("profile.browse")) { router.show(.models, anchor: "") }
                            .buttonStyle(.link)
                    }
                }
            }
            // Without it the first text of a row is missing when the page is drawn into a bitmap.
            .compositingGroup()
        } label: {
            // The heading is the search's place: the whole group can be taller than the window.
            Text(text.tr("profile.others")).font(.headline)
                .searchAnchor("profile-plugins")
                .contentShape(Rectangle())
                .onTapGesture { profile.othersShown.toggle() }
        }
    }
}

/// A box's title, its number, and what the pointer is on.
private struct ProfileBoxHead: View {
    let title: String
    let value: String
    let hover: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Text(value).bold().monospacedDigit()
            Spacer()
            if let hover { Text(hover).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}

/// A rate per group (part / whole) as a line over an area, from an automatic floor to 100%;
/// groups without a whole are left out.
struct ProfileRateChart: View {
    let title: String
    let value: String
    let groups: [ProfileGroup]
    let part: (ProfileGroup) -> Double
    let whole: (ProfileGroup) -> Double
    let words: ProfileText
    @State private var hovered: Int?

    var body: some View {
        let points = groups.enumerated().compactMap { index, g -> (index: Int, rate: Double)? in
            let w = whole(g)
            return w > 0 ? (index, part(g) / w) : nil
        }
        let low = points.map(\.rate).min() ?? 0
        let floor = max(0, ((low * 100 - 5) / 10).rounded(.down) * 10) / 100
        let shown = hovered.flatMap { i in points.first { $0.index == i } }
        VStack(alignment: .leading, spacing: 6) {
            ProfileBoxHead(title: title, value: value,
                           hover: shown.map { words.group(groups[$0.index]) + " · " + ProfileText.pct($0.rate, 1) })
            Chart {
                ForEach(points, id: \.index) { p in
                    AreaMark(x: .value("day", p.index), yStart: .value("rate", floor), yEnd: .value("rate", p.rate))
                        .foregroundStyle(Color.accentColor.opacity(0.15))
                    LineMark(x: .value("day", p.index), y: .value("rate", p.rate))
                        .foregroundStyle(Color.accentColor)
                    if points.count == 1 || p.index == hovered {
                        PointMark(x: .value("day", p.index), y: .value("rate", p.rate)).foregroundStyle(Color.accentColor)
                    }
                }
            }
            .chartYScale(domain: floor...1)
            .chartXScale(domain: -0.5...(Double(max(1, groups.count)) - 0.5))
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(values: [floor, 1]) { value in
                    AxisGridLine()
                    AxisValueLabel { Text(ProfileText.pct(value.as(Double.self) ?? 0, 1)) }
                }
            }
            .chartOverlay { proxy in ProfileChartHover(proxy: proxy, count: groups.count, hovered: $hovered) }
            .frame(height: 120)
        }
        .frame(maxWidth: .infinity)
    }
}

/// A bar per group.
struct ProfileBarChart: View {
    let title: String
    let value: String
    let groups: [ProfileGroup]
    let barValue: (ProfileGroup) -> Double
    let unit: (Double) -> String
    let words: ProfileText
    @State private var hovered: Int?

    init(title: String, value: String, groups: [ProfileGroup], value barValue: @escaping (ProfileGroup) -> Double,
         unit: @escaping (Double) -> String, words: ProfileText) {
        self.title = title
        self.value = value
        self.groups = groups
        self.barValue = barValue
        self.unit = unit
        self.words = words
    }

    var body: some View {
        let values = groups.map(barValue)
        VStack(alignment: .leading, spacing: 6) {
            ProfileBoxHead(title: title, value: value,
                           hover: hovered.flatMap { i in values.indices.contains(i) ? words.group(groups[i]) + " · " + unit(values[i]) : nil })
            Chart {
                ForEach(Array(values.enumerated()), id: \.offset) { index, v in
                    BarMark(x: .value("day", index), y: .value("count", v))
                        .foregroundStyle(index == hovered ? Color.accentColor : Color.accentColor.opacity(0.7))
                        .cornerRadius(2)
                }
            }
            .chartXScale(domain: -0.5...(Double(max(1, groups.count)) - 0.5))
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartOverlay { proxy in ProfileChartHover(proxy: proxy, count: groups.count, hovered: $hovered) }
            .frame(height: 120)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The group under the pointer.
private struct ProfileChartHover: View {
    let proxy: ChartProxy
    let count: Int
    @Binding var hovered: Int?

    var body: some View {
        GeometryReader { geometry in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(point):
                        guard let frame = proxy.plotFrame.map({ geometry[$0] }),
                              let x = proxy.value(atX: point.x - frame.origin.x, as: Double.self) else { return }
                        let index = Int(x.rounded())
                        hovered = index >= 0 && index < count ? index : nil
                    case .ended:
                        hovered = nil
                    }
                }
        }
    }
}
