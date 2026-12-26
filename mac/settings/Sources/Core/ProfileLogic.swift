// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #78: the Profile page (个人主页). The input method counts per local day and writes
// profile_stats.json in its data folder (engine/include/cxxime/profile_stats.h has the format);
// this file works out what the page shows from the days, as settings/web/pages/profile.js does:
// the totals of a period, the streaks, a year of typing, one card for the built-in word model (all
// its versions together), a card per other model and plugin, and a few insights. Nothing here reads a file or knows a language: ProfileController loads the
// file, ProfileText turns the numbers into words, App/ProfileViews.swift draws them.
//
// Days are numbers of days since 1970-01-01 on the local calendar (H. Hinnant's civil calendar
// algorithms, as web_api_profile.cc). Unknown or broken fields count as 0, never as an error.

import Foundation

// MARK: - Days

enum ProfileDays {
    /// Days since 1970-01-01 of a calendar date.
    static func number(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y - 1 : y
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    /// The calendar date of a day number.
    static func date(_ n: Int) -> (year: Int, month: Int, day: Int) {
        let z = n + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    /// "YYYY-MM-DD", the keys of the file.
    static func text(_ n: Int) -> String {
        let (y, m, d) = date(n)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    /// A key of the file; nil for anything else.
    static func parse(_ text: String) -> Int? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        // Not a day of the calendar (2026-02-30): left out, not moved to another day.
        let n = number(y, m, d)
        return self.text(n) == text ? n : nil
    }

    /// The calendar of the file's day keys: always the Gregorian one, in the time zone of
    /// `current` (the user's calendar, whatever it is: Buddhist, Japanese, ...). Only its time zone
    /// is taken.
    static func calendar(current: Calendar = .current) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = current.timeZone
        return gregorian
    }

    /// Today, a Gregorian day in the local time zone (`current`: the user's calendar, for its time
    /// zone only).
    static func today(_ now: Date = Date(), current: Calendar = .current) -> Int {
        let c = calendar(current: current).dateComponents([.year, .month, .day], from: now)
        return number(c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// The local midnight that starts a day (the custom range's date pickers).
    static func localMidnight(_ n: Int, current: Calendar = .current) -> Date {
        let (y, m, d) = date(n)
        return calendar(current: current).date(from: DateComponents(year: y, month: m, day: d)) ?? utcDate(n)
    }

    /// 0 = Monday ... 6 = Sunday (1970-01-01 was a Thursday).
    static func weekday(_ n: Int) -> Int { ((n + 3) % 7 + 7) % 7 }

    /// The instant of the day's midnight in UTC: how ProfileText formats a day (in UTC, so the
    /// shown date is the day itself whatever the time zone).
    static func utcDate(_ n: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(n) * 86400) }
}

// MARK: - The counts

/// One scene of one provider on one day.
struct ProfileSceneCounts: Equatable, Sendable {
    var fields: [String: Double] = [:]
    /// The calls per latency bucket; nil when the file has none.
    var lat: [Double]?
}

struct ProfileDay: Equatable, Sendable {
    /// language -> method -> (han + latin)
    var typing: [String: [String: Double]] = [:]
    /// provider -> scene -> counts
    var models: [String: [String: ProfileSceneCounts]] = [:]
    var typed: Double = 0
}

enum ProfileRange: String, CaseIterable, Sendable {
    case today, yesterday, last7 = "7", last30 = "30", month, lastMonth = "last_month", custom

    var titleKey: String {
        switch self {
        case .today: return "profile.range_today"
        case .yesterday: return "profile.range_yesterday"
        case .last7: return "profile.range_7"
        case .last30: return "profile.range_30"
        case .month: return "profile.range_month"
        case .lastMonth: return "profile.range_last_month"
        case .custom: return "profile.range_custom"
        }
    }
}

enum ProfileScene: String, CaseIterable, Sendable {
    case word, sentence, next, translate, voice

    var titleKey: String { "profile.scene_" + rawValue }
}

enum ProfileHeatView: String, CaseIterable, Sendable {
    case daily, weekly, total

    var titleKey: String { "profile.view_" + rawValue }
}

/// A model or plugin that has a count: built-in ones are "builtin:<model>", plugins "plugin:<id>".
struct ProfileProvider: Equatable, Sendable, Identifiable {
    var key: String
    var plugin: Bool
    /// The built-in word model: the card above the group of the other models.
    var main: Bool
    /// The scenes it has counts in, in ProfileScene order.
    var scenes: [ProfileScene]
    var id: String { key }
}

/// Days from..to as one group of a chart.
struct ProfileGroup: Equatable, Sendable {
    var from: Int
    var to: Int
}

struct ProfileTotals: Equatable, Sendable {
    var typed: Double
    var peak: Double
    var helped: Double
    var longest: Int
    var current: Int
}

struct ProfileHeatCell: Equatable, Sendable {
    var day: Int
    var column: Int
    var row: Int
    var value: Double
    /// 0 (nothing) ... 4.
    var level: Int
}

struct ProfileHeatmap: Equatable, Sendable {
    static let columns = 53
    var start: Int
    var today: Int
    var cells: [ProfileHeatCell]
    /// The columns where a month starts, with the first day of the column.
    var months: [(column: Int, day: Int)]

    static func == (a: ProfileHeatmap, b: ProfileHeatmap) -> Bool {
        a.start == b.start && a.today == b.today && a.cells == b.cells
            && a.months.map(\.column) == b.months.map(\.column) && a.months.map(\.day) == b.months.map(\.day)
    }
}

/// The insights card, as numbers; ProfileText words them.
struct ProfileInsights: Equatable, Sendable {
    /// The method used most (next and translate are not methods here) and its share.
    var topMethod: (method: String, share: (part: Double, whole: Double))?
    /// The languages typed in, in hans, hant, en order, with their share.
    var languages: [(language: String, part: Double, whole: Double)]
    var nextTaken: Double, nextShown: Double
    var sentenceTop: Double, sentenceUse: Double
    var voice: Double
    var busiest: (day: Int, typed: Double)?

    static func == (a: ProfileInsights, b: ProfileInsights) -> Bool {
        a.topMethod?.method == b.topMethod?.method && a.topMethod?.share.part == b.topMethod?.share.part
            && a.topMethod?.share.whole == b.topMethod?.share.whole
            && a.languages.map(\.language) == b.languages.map(\.language) && a.languages.map(\.part) == b.languages.map(\.part)
            && a.nextTaken == b.nextTaken && a.nextShown == b.nextShown && a.sentenceTop == b.sentenceTop
            && a.sentenceUse == b.sentenceUse && a.voice == b.voice && a.busiest?.day == b.busiest?.day
            && a.busiest?.typed == b.busiest?.typed
    }
}

/// What the page reads: the account's name and the file.
struct ProfileSnapshot: Equatable, Sendable {
    var name: String
    var stats: JSONValue

    static let empty = ProfileSnapshot(name: "", stats: .object([:]))
}

/// The file, read once, and every number of the page worked out from it.
struct ProfileFigures: Sendable {
    let today: Int
    let firstDay: Int?
    let bounds: [Double]
    let names: [String: String]
    /// Every day of the file by number, the built-in word model's versions added up.
    let days: [Int: ProfileDay]

    init(stats: JSONValue, today: Int) {
        self.today = today
        firstDay = stats.value(at: ["first_day"])?.stringValue.flatMap(ProfileDays.parse)
        bounds = (stats.value(at: ["latency_bounds_ms"])?.arrayValue ?? []).map(Self.number)
        var names: [String: String] = [:]
        for (key, value) in stats.value(at: ["names"])?.objectValue ?? [:] {
            if let name = value.stringValue { names[key] = name }
        }
        self.names = names
        var days: [Int: ProfileDay] = [:]
        for (key, value) in stats.value(at: ["days"])?.objectValue ?? [:] {
            guard let n = ProfileDays.parse(key) else { continue }
            days[n] = Self.day(value)
        }
        Self.mergeBuiltinVersions(&days)
        self.days = days
    }

    /// The scenes of a word model.
    static let wordScenes: [ProfileScene] = [.word, .sentence, .next]

    /// Whether a key is the built-in word model on a day with these scenes. The built-in translation
    /// and voice are other models.
    private static func isWordModel(_ key: String, _ scenes: [String: ProfileSceneCounts]) -> Bool {
        key.hasPrefix("builtin:") && wordScenes.contains { scenes[$0.rawValue] != nil }
    }

    /// The order of the page's keys (JavaScript's sort).
    private static func before(_ a: String, _ b: String) -> Bool { a.utf16.lexicographicallyPrecedes(b.utf16) }

    /// The built-in word model changes its name with every version: its counts under the older
    /// names are added to the newest one's, day by day (profile.js mergeBuiltinVersions). Only
    /// here in memory: the file keeps them apart.
    static func mergeBuiltinVersions(_ days: inout [Int: ProfileDay]) {
        // The newest by date, not by name.
        var newest = ""
        for n in days.keys.sorted() {
            let names = days[n]!.models.filter { isWordModel($0.key, $0.value) }.keys.sorted(by: before)
            // On the day of an update both are there: the one not seen before is the new one.
            if let fresh = names.last(where: { $0 != newest }) { newest = fresh }
        }
        for n in days.keys {
            let names = days[n]!.models.filter { isWordModel($0.key, $0.value) }.keys.sorted(by: before)
            var sum: [String: ProfileSceneCounts]?
            for name in names {
                let scenes = days[n]!.models.removeValue(forKey: name)!
                sum = sum.map { adding(scenes, to: $0) } ?? scenes
            }
            if let sum { days[n]!.models[newest] = sum }
        }
    }

    /// Two versions' counts of one day. Of latency lists of different lengths the added one's
    /// length counts, as in profile.js.
    private static func adding(_ scenes: [String: ProfileSceneCounts],
                               to sum: [String: ProfileSceneCounts]) -> [String: ProfileSceneCounts] {
        var out = sum
        for (scene, counts) in scenes {
            var to = out[scene] ?? ProfileSceneCounts()
            for (field, v) in counts.fields { to.fields[field, default: 0] += v }
            if let lat = counts.lat {
                let old = to.lat ?? []
                to.lat = lat.enumerated().map { i, v in v + (i < old.count ? old[i] : 0) }
            }
            out[scene] = to
        }
        return out
    }

    /// A finite number, else 0 (profile.js num).
    static func number(_ value: JSONValue?) -> Double {
        switch value {
        case let .int(v)?: return Double(v)
        case let .double(v)? where v.isFinite: return v
        default: return 0
        }
    }

    private static func day(_ value: JSONValue) -> ProfileDay {
        var day = ProfileDay()
        for (language, methods) in value.value(at: ["typing"])?.objectValue ?? [:] {
            var row: [String: Double] = [:]
            for (method, counts) in methods.objectValue ?? [:] {
                let v = number(counts.value(at: ["han"])) + number(counts.value(at: ["latin"]))
                row[method] = v
                day.typed += v
            }
            day.typing[language] = row
        }
        for (provider, scenes) in value.value(at: ["models"])?.objectValue ?? [:] {
            var row: [String: ProfileSceneCounts] = [:]
            // A scene that is not an object is no scene.
            for (scene, counts) in scenes.objectValue ?? [:] where counts.isObject {
                var item = ProfileSceneCounts()
                for (field, v) in counts.objectValue ?? [:] where field != "lat" { item.fields[field] = number(v) }
                item.lat = counts.value(at: ["lat"])?.arrayValue?.map(number)
                row[scene] = item
            }
            day.models[provider] = row
        }
        return day
    }

    // MARK: Counts

    /// Characters and words typed on day n (all languages and methods).
    func typedOn(_ n: Int) -> Double { days[n]?.typed ?? 0 }

    func active(_ n: Int) -> Bool { typedOn(n) > 0 }

    /// One field of one provider's scene over from...to; provider nil = every provider.
    func modelSum(_ from: Int, _ to: Int, provider: String?, scene: ProfileScene, field: String) -> Double {
        guard from <= to else { return 0 }
        var sum = 0.0
        for n in from...to {
            guard let models = days[n]?.models else { continue }
            for (key, scenes) in models where provider == nil || key == provider {
                sum += scenes[scene.rawValue]?.fields[field] ?? 0
            }
        }
        return sum
    }

    /// The latency buckets of a provider's scene over the range, added up.
    func latencies(_ from: Int, _ to: Int, provider: String, scene: ProfileScene) -> [Double] {
        guard from <= to else { return [] }
        var sum: [Double] = []
        for n in from...to {
            guard let lat = days[n]?.models[provider]?[scene.rawValue]?.lat else { continue }
            for (i, v) in lat.enumerated() {
                if i < sum.count { sum[i] += v } else { sum.append(v) }
            }
        }
        return sum
    }

    /// The time (ms, as text) under which `q` of the calls were: bucket i holds
    /// [bounds[i-1], bounds[i]) (the first from 0), read as spread evenly over it; in the last one,
    /// past the last bound, it is "<last bound>+". nil without calls (profile.js quantile).
    static func quantile(_ buckets: [Double], bounds: [Double], _ q: Double) -> String? {
        let total = buckets.reduce(0, +)
        guard total != 0, buckets.count == bounds.count + 1 else { return nil }
        let want = q * total
        var seen = 0.0
        for i in buckets.indices {
            if buckets[i] == 0 || seen + buckets[i] < want {
                seen += buckets[i]
                continue
            }
            if i == bounds.count { return integerText(bounds[i - 1]) + "+" }
            let low = i > 0 ? bounds[i - 1] : 0
            return integerText(jsRound(low + (bounds[i] - low) * (want - seen) / buckets[i]))
        }
        return nil
    }

    /// Math.round: halves go up.
    static func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }

    static func integerText(_ x: Double) -> String {
        x == x.rounded() && abs(x) < 1e15 ? String(Int(x)) : String(x)
    }

    // MARK: The period

    /// The first and last day of a period (custom: the two days given, in order).
    func period(_ range: ProfileRange, custom: (from: Int, to: Int) = (0, 0)) -> (from: Int, to: Int) {
        let (y, m, _) = ProfileDays.date(today)
        switch range {
        case .today: return (today, today)
        case .yesterday: return (today - 1, today - 1)
        case .last7: return (today - 6, today)
        case .last30: return (today - 29, today)
        case .month: return (ProfileDays.number(y, m, 1), today)
        case .lastMonth:
            let first = m == 1 ? ProfileDays.number(y - 1, 12, 1) : ProfileDays.number(y, m - 1, 1)
            return (first, ProfileDays.number(y, m, 1) - 1)
        case .custom: return (min(custom.from, custom.to), max(custom.from, custom.to))
        }
    }

    /// Days from...to in groups of at most `bars` (a long period: several days a bar).
    static func groups(_ from: Int, _ to: Int, bars: Int) -> [ProfileGroup] {
        guard from <= to, bars > 0 else { return [] }
        let size = max(1, Int((Double(to - from + 1) / Double(bars)).rounded(.up)))
        return stride(from: from, through: to, by: size).map { ProfileGroup(from: $0, to: min(to, $0 + size - 1)) }
    }

    // MARK: The totals

    func totals(_ from: Int, _ to: Int) -> ProfileTotals {
        var total = 0.0, peak = 0.0
        if from <= to {
            for n in from...to {
                let v = typedOn(n)
                total += v
                peak = max(peak, v)
            }
        }
        // Streaks are over every day kept, not the period; today without typing yet does not
        // break the current one.
        let start = days.keys.min() ?? today
        var longest = 0, run = 0
        if start <= today {
            for d in start...today {
                run = active(d) ? run + 1 : 0
                longest = max(longest, run)
            }
        }
        var end = active(today) ? today : today - 1, current = 0
        while end >= start && active(end) {
            current += 1
            end -= 1
        }
        let helped = modelSum(from, to, provider: nil, scene: .word, field: "helped")
            + modelSum(from, to, provider: nil, scene: .sentence, field: "helped")
        return ProfileTotals(typed: total, peak: peak, helped: helped, longest: longest, current: current)
    }

    // MARK: The year

    /// A year of typing: 53 weeks (Monday first) up to today, in five levels by the quartiles of
    /// the values that are not 0.
    func heatmap(_ view: ProfileHeatView) -> ProfileHeatmap {
        let start = today - ProfileDays.weekday(today) - 52 * 7
        var raw: [(n: Int, column: Int, row: Int, day: Double, total: Double)] = []
        var weekTotals = [Double](repeating: 0, count: ProfileHeatmap.columns)
        var running = 0.0
        for n in start...today {
            let v = typedOn(n)
            let column = (n - start) / 7
            running += v
            weekTotals[column] += v
            raw.append((n, column, (n - start) % 7, v, running))
        }
        func value(_ c: (n: Int, column: Int, row: Int, day: Double, total: Double)) -> Double {
            switch view {
            case .daily: return c.day
            case .weekly: return weekTotals[c.column]
            case .total: return c.total
            }
        }
        let nonzero = raw.map(value).filter { $0 > 0 }.sorted()
        let q = [0.25, 0.5, 0.75].map { f in nonzero.isEmpty ? 0 : nonzero[Int((f * Double(nonzero.count - 1)).rounded(.down))] }
        func level(_ v: Double) -> Int { v == 0 ? 0 : v <= q[0] ? 1 : v <= q[1] ? 2 : v <= q[2] ? 3 : 4 }
        let cells = raw.map { c in
            let v = value(c)
            return ProfileHeatCell(day: c.n, column: c.column, row: c.row, value: v, level: level(v))
        }
        var months: [(column: Int, day: Int)] = []
        var lastMonth = -1
        for column in 0..<ProfileHeatmap.columns {
            let first = start + column * 7
            let month = ProfileDays.date(first).month
            if month != lastMonth && column < 51 { months.append((column, first)) }
            lastMonth = month
        }
        return ProfileHeatmap(start: start, today: today, cells: cells, months: months)
    }

    // MARK: The models

    /// Every provider that has a count (use, shown or taken), the word models first, then
    /// translation, then voice; by key within each.
    func providers() -> [ProfileProvider] {
        var seen: [String: Set<String>] = [:]
        for day in days.values {
            for (provider, scenes) in day.models {
                for (scene, counts) in scenes {
                    let f = counts.fields
                    if (f["use"] ?? 0) != 0 || (f["shown"] ?? 0) != 0 || (f["taken"] ?? 0) != 0 {
                        seen[provider, default: []].insert(scene)
                    }
                }
            }
        }
        let order = ProfileScene.allCases
        let sorted = seen.keys.sorted(by: Self.before).map { key in
            ProfileProvider(key: key, plugin: key.hasPrefix("plugin:"),
                            main: key.hasPrefix("builtin:")
                                && Self.wordScenes.contains { seen[key]?.contains($0.rawValue) == true },
                            scenes: order.filter { seen[key]?.contains($0.rawValue) == true })
        }.filter { !$0.scenes.isEmpty }
        // A stable sort by the first scene (Array.sort is not stable).
        return sorted.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element.scenes[0])!, y = order.firstIndex(of: b.element.scenes[0])!
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    // MARK: Insights

    func insights(_ from: Int, _ to: Int) -> ProfileInsights {
        var methods: [String: Double] = [:], languages: [String: Double] = [:], total = 0.0
        var busiest: (day: Int, typed: Double)?
        var voice = 0.0
        if from <= to {
            for n in from...to {
                guard let day = days[n] else { continue }
                for (language, row) in day.typing {
                    for (method, v) in row {
                        languages[language, default: 0] += v
                        total += v
                        if method != "next" && method != "translate" { methods[method, default: 0] += v }
                        if method == "voice" { voice += v }
                    }
                }
                let v = day.typed
                if v > 0 && (busiest == nil || v > busiest!.typed) { busiest = (n, v) }
            }
        }
        let methodTotal = methods.values.reduce(0, +)
        // The first in key order wins a tie (the page goes through them in the file's order).
        var top: String?
        for key in methods.keys.sorted() where top == nil || methods[key]! > methods[top!]! { top = key }
        let topMethod = top.flatMap { key -> (String, (Double, Double))? in
            methods[key]! > 0 ? (key, (methods[key]!, methodTotal)) : nil
        }
        return ProfileInsights(
            topMethod: topMethod.map { (method: $0.0, share: (part: $0.1.0, whole: $0.1.1)) },
            languages: ["hans", "hant", "en"].compactMap { l in
                (languages[l] ?? 0) > 0 ? (language: l, part: languages[l]!, whole: total) : nil
            },
            nextTaken: modelSum(from, to, provider: nil, scene: .next, field: "taken"),
            nextShown: modelSum(from, to, provider: nil, scene: .next, field: "shown"),
            sentenceTop: modelSum(from, to, provider: nil, scene: .sentence, field: "top"),
            sentenceUse: modelSum(from, to, provider: nil, scene: .sentence, field: "use"),
            voice: voice, busiest: busiest)
    }

    // MARK: The head

    /// The initials of a name: the first character of its first two words.
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "" }
        if words.count == 1 { return String(first).uppercased() }
        return (String(first) + String(words[1].first!)).uppercased()
    }

    /// Which of the five avatar colours a name has.
    static func avatarIndex(_ name: String) -> Int {
        var hash = 0
        for scalar in name.unicodeScalars { hash = (hash * 31 + Int(scalar.value)) % 997 }
        return hash % 5
    }
}

// MARK: - Words

/// The numbers of the page in words, in the interface language.
struct ProfileText {
    let strings: UIStrings
    let locale: Locale

    init(strings: UIStrings) {
        self.strings = strings
        locale = Locale(identifier: strings.language)
    }

    func fmt(_ n: Double) -> String {
        Int(ProfileFigures.jsRound(n)).formatted(.number.locale(locale))
    }

    /// 10,000 and over in the short form (1.2万, 12K).
    func compact(_ n: Double) -> String {
        if n < 10000 { return fmt(n) }
        return n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
    }

    /// "93.5%"; "—" without a whole.
    static func pct(_ part: Double, _ whole: Double) -> String {
        guard whole > 0 else { return "—" }
        let tenths = ProfileFigures.jsRound(part / whole * 1000)
        return (tenths.truncatingRemainder(dividingBy: 10) == 0 ? String(Int(tenths / 10)) : String(tenths / 10)) + "%"
    }

    private func formatter(_ template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        // The day keys are Gregorian days: shown as such whatever the locale's own calendar is.
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter
    }

    func shortDate(_ n: Int) -> String { formatter("MMMd").string(from: ProfileDays.utcDate(n)) }
    func monthName(_ n: Int) -> String { formatter("MMM").string(from: ProfileDays.utcDate(n)) }

    func span(_ from: Int, _ to: Int) -> String {
        from == to ? shortDate(from) : shortDate(from) + " – " + shortDate(to)
    }

    func group(_ g: ProfileGroup) -> String { span(g.from, g.to) }

    func range(_ range: ProfileRange, custom: (from: Int, to: Int)) -> String {
        range == .custom ? span(min(custom.from, custom.to), max(custom.from, custom.to)) : strings(range.titleKey)
    }

    func providerName(_ key: String, names: [String: String]) -> String {
        let id = key.firstIndex(of: ":").map { String(key[key.index(after: $0)...]) } ?? key
        if key.hasPrefix("plugin:") { return names[key] ?? id }
        if id.hasPrefix("qwen") { return "Qwen3-ASR-0.6B" }
        switch id {
        case "translator": return strings("profile.model_translator")
        case "sensevoice": return "SenseVoice-Small"
        default: return id.replacingOccurrences(of: "_", with: "-")
        }
    }

    static let methodKeys = [
        "full": "profile.m_full", "shuangpin": "profile.m_shuangpin", "zhuyin": "profile.m_zhuyin",
        "jyutping": "profile.m_jyutping", "wubi": "profile.m_wubi", "english": "profile.m_english", "mixed": "profile.m_mixed",
        "voice": "profile.m_voice",
    ]

    func methodName(_ method: String) -> String {
        if method.hasPrefix("table:") { return strings("profile.m_table") + " " + method.dropFirst(6) }
        return Self.methodKeys[method].map { strings($0) } ?? method
    }

    /// The rows of the insights card: (title, value).
    func insights(_ i: ProfileInsights) -> [(String, String)] {
        let languages = i.languages.map { strings("profile.lang_" + $0.language) + " " + Self.pct($0.part, $0.whole) }
        return [
            ("profile.top_method", i.topMethod.map { methodName($0.method) + " · " + Self.pct($0.share.part, $0.share.whole) } ?? "—"),
            ("profile.languages", languages.isEmpty ? "—" : languages.joined(separator: " · ")),
            ("profile.next_rate", Self.pct(i.nextTaken, i.nextShown)),
            ("profile.sentence_rate", Self.pct(i.sentenceTop, i.sentenceUse)),
            ("profile.voice_typed", i.voice > 0 ? strings.format("profile.chars", [fmt(i.voice)]) : "—"),
            ("profile.best_day", i.busiest.map { shortDate($0.day) + " · " + strings.format("profile.chars", [fmt($0.typed)]) } ?? "—"),
        ].map { (strings($0.0), $0.1) }
    }

    /// The small line under a model's card: its counts, its speed and its timeouts.
    func cardLine(_ f: ProfileFigures, provider: String, scene: ProfileScene, from: Int, to: Int) -> String {
        func sum(_ field: String) -> Double { f.modelSum(from, to, provider: provider, scene: scene, field: field) }
        var line: [String] = []
        switch scene {
        case .word, .sentence:
            line = [strings.format("profile.line_use", [fmt(sum("use"))]), strings.format("profile.line_top", [fmt(sum("top"))]),
                    strings.format("profile.line_helped", [fmt(sum("helped"))])]
        case .next:
            line = [strings.format("profile.line_shown", [fmt(sum("shown"))]), strings.format("profile.line_taken", [fmt(sum("taken"))]),
                    strings.format("profile.line_first", [fmt(sum("first"))])]
        case .translate: break
        case .voice: line = [strings.format("profile.line_use", [fmt(sum("use"))])]
        }
        let lat = f.latencies(from, to, provider: provider, scene: scene)
        if let p50 = ProfileFigures.quantile(lat, bounds: f.bounds, 0.5) {
            line.append(strings.format("profile.line_speed", [p50, ProfileFigures.quantile(lat, bounds: f.bounds, 0.95) ?? ""]))
        }
        let timeouts = sum("timeout")
        if timeouts != 0 { line.append(strings.format("profile.line_timeout", [fmt(timeouts)])) }
        return line.joined(separator: " · ")
    }
}

// MARK: - The sample

/// The made-up year of `--selftest` and `--fake-backend` (web_api_profile.cc sample_stats): 300
/// days of typing ending today, the same every time (a fixed generator), with days off, the
/// built-in word model (updated 20 days ago), the translator and a voice model; no plugin. Never the user's file.
/// Unlike the Windows sample, weekends are the real Saturdays and Sundays.
enum ProfileSample {
    static let name = "Zhiyi Test"

    static func stats(today: Int) -> JSONValue {
        var seed: UInt32 = 78
        func next(_ lo: Int, _ hi: Int) -> Int {
            seed = seed &* 1664525 &+ 1013904223
            return lo + Int((seed >> 8) % UInt32(hi - lo + 1))
        }
        func counts(_ pairs: KeyValuePairs<String, Int>) -> JSONValue {
            var object: [String: JSONValue] = [:]
            for (key, value) in pairs { object[key] = .int(value) }
            return .object(object)
        }
        func lat(_ values: [Int]) -> JSONValue { .array(values.map(JSONValue.int)) }
        var days: [String: JSONValue] = [:]
        for day in (today - 299)...today {
            let weekend = ProfileDays.weekday(day) >= 5
            if next(0, 99) < (weekend ? 45 : 10) { continue }  // a day off
            let volume = next(weekend ? 200 : 900, weekend ? 2500 : 7000)
            var hans: [String: JSONValue] = [:]
            hans["full"] = counts(["han": volume, "latin": volume / next(25, 60), "commits": volume / 3])
            var voice: (han: Int, commits: Int)?
            if next(0, 9) < 3 {
                voice = (next(80, 600), next(3, 20))
                hans["voice"] = counts(["han": voice!.han, "commits": voice!.commits])
            }
            hans["next"] = counts(["han": volume / next(12, 20), "commits": volume / 30])
            var typing: [String: JSONValue] = ["hans": .object(hans)]
            if next(0, 9) < 2 {
                typing["hant"] = .object(["zhuyin": counts(["han": next(50, 900), "commits": next(20, 200)])])
            }
            typing["en"] = .object(["english": counts(["latin": next(20, 400), "commits": next(10, 200)])])
            let model = day < today - 20 ? "builtin:zhiyi_feather_1212" : "builtin:zhiyi_feather_1222"
            let words = volume / 4, sentences = volume / 25, shown = volume / 3
            let taken = shown * next(10, 17) / 100
            var word = counts(["use": words, "top": words * next(88, 95) / 100, "helped": words * next(3, 7) / 100])
            let sentence = counts(["use": sentences, "top": sentences * next(52, 70) / 100, "helped": sentences * next(8, 16) / 100])
            let nextCounts = counts(["shown": shown, "taken": taken, "first": taken * next(50, 70) / 100])
            word = word.setting(["lat"], to: lat([0, words / 6, words / 2, words / 4, words / 20, words / 100, 0, 0, 0]))
            var models: [String: JSONValue] = [model: .object(["word": word, "sentence": sentence, "next": nextCounts])]
            if next(0, 9) < 3 {
                let pages = next(2, 30)
                models["builtin:translator"] = .object(["translate": .object([
                    "use": .int(pages), "lat": lat([0, 0, 0, 0, 0, pages / 4, pages / 2, pages - pages / 4 - pages / 2, 0]),
                ])])
            }
            if let voice {
                models["builtin:sensevoice"] = .object(["voice": .object([
                    "use": .int(voice.commits), "han": .int(voice.han),
                    "lat": lat([0, 0, 0, 0, 0, 0, voice.commits / 3, voice.commits - voice.commits / 3, 0]),
                ])])
            }
            days[ProfileDays.text(day)] = .object(["typing": .object(typing), "models": .object(models)])
        }
        return .object([
            "version": .int(1), "first_day": .string(ProfileDays.text(today - 299)),
            "latency_bounds_ms": lat([2, 5, 10, 20, 50, 100, 200, 500]),
            "names": .object([:]), "days": .object(days),
        ])
    }
}
