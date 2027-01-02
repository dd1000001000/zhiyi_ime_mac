// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The date and time variables of a quick phrase that starts with "#" (docs/custom-phrases.md): what the
// phrase would type now, and "Insert date" of the phrase's dialog (settings/web/pages/phrases.js,
// Windows 1.9.5). expand is a port of expand_custom_phrase of engine/src/custom_phrases.cc, on bytes like
// CustomPhrases.swift; Tests/PhraseOracleTests.swift compares the two.

import Foundation

/// A moment as the C++ std::tm has it.
struct PhraseTime: Equatable, Sendable {
    var year = 1970, month = 1, day = 1, hour = 0, minute = 0, second = 0
    /// 0: Sunday.
    var weekday = 4

    init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        weekday = Self.weekday(ofDay: Self.days(year, month, day))
    }

    /// The person's clock, in the calendar of the engine (localtime: Gregorian whatever the system's is).
    init(_ date: Date = Date(), zone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        self.init(year: p.year ?? 1970, month: p.month ?? 1, day: p.day ?? 1, hour: p.hour ?? 0, minute: p.minute ?? 0,
                  second: p.second ?? 0)
    }

    private static func floorDivide(_ a: Int, _ b: Int) -> Int { (a >= 0 ? a : a - (b - 1)) / b }

    /// Days since 1970-01-01 (days_from_civil).
    static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = floorDivide(y, 400)
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    private static func weekday(ofDay z: Int) -> Int { ((z % 7) + 7 + 4) % 7 }  // 1970-01-01 was a Thursday

    /// Moved by whole days; the time of day stays (shift_days, civil_from_days).
    func shifted(by days: Int) -> PhraseTime {
        let z = Self.days(year, month, day) + days + 719_468
        let era = Self.floorDivide(z, 146_097)
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let month = mp < 10 ? mp + 3 : mp - 9
        return PhraseTime(year: yoe + era * 400 + (month <= 2 ? 1 : 0), month: month, day: doy - (153 * mp + 2) / 5 + 1,
                          hour: hour, minute: minute, second: second)
    }

    /// ISO 8601: weeks begin on Monday and belong to the year of their Thursday (iso_week).
    var isoWeek: Int {
        let thursday = shifted(by: 3 - (Self.weekday(ofDay: Self.days(year, month, day)) + 6) % 7)
        return (Self.days(thursday.year, thursday.month, thursday.day) - Self.days(thursday.year, 1, 1)) / 7 + 1
    }
}

enum PhraseDates {
    /// kMaxCustomPhraseDayOffset.
    static let maxDayOffset = 3650

    private static let digits = ["〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
    private static let weekdays = ["日", "一", "二", "三", "四", "五", "六"]

    /// 0 零, 3 三, 13 十三, 22 二十二 (chinese_number).
    private static func number(_ n: Int) -> String {
        if n == 0 { return "零" }
        if n < 10 { return digits[n] }
        return (n / 10 == 1 ? "" : digits[n / 10]) + "十" + (n % 10 == 0 ? "" : digits[n % 10])
    }
    /// 2 零二, 15 十五 (chinese_two_digits).
    private static func twoDigits(_ n: Int) -> String { n < 10 ? "零" + (n == 0 ? "零" : digits[n]) : number(n) }
    private static func eachDigit(_ text: String) -> String { text.utf8.map { digits[Int($0) - 48] }.joined() }
    private static func two(_ n: Int) -> String { (n % 100 < 10 ? "0" : "") + String(n % 100) }

    /// Longer names first ($year_yy_cn before $year_yy before $year).
    private static func variables(_ t: PhraseTime) -> [(name: [UInt8], value: String)] {
        let half = t.hour % 12 == 0 ? 12 : t.hour % 12
        return [
            ("$year_yy_cn", eachDigit(two(t.year % 100))), ("$year_cn", eachDigit(String(t.year))),
            ("$year_yy", two(t.year % 100)), ("$year", String(t.year)),
            ("$month_mm", two(t.month)), ("$month_cn", number(t.month)), ("$month", String(t.month)),
            ("$day_dd", two(t.day)), ("$day_cn", number(t.day)), ("$day", String(t.day)),
            ("$weekday_cn", weekdays[t.weekday]), ("$weekday", String(t.weekday)),
            ("$week_cn", number(t.isoWeek)), ("$week", two(t.isoWeek)),
            ("$fullhour_cn", number(t.hour)), ("$fullhour", two(t.hour)),
            ("$halfhour_cn", number(half)), ("$halfhour", two(half)),
            ("$ampm_cn", t.hour < 12 ? "上午" : "下午"), ("$ampm", t.hour < 12 ? "AM" : "PM"),
            ("$minute_cn", twoDigits(t.minute)), ("$minute", two(t.minute)),
            ("$second_cn", twoDigits(t.second)), ("$second", two(t.second)),
        ].map { (Array($0.0.utf8), $0.1) }
    }

    /// A day offset "[+N]" / "[-N]" at `at`: its length and the days; nil: none there (parse_day_offset).
    private static func dayOffset(_ text: [UInt8], at: Int) -> (length: Int, days: Int)? {
        guard at + 3 < text.count, text[at] == UInt8(ascii: "["),
              text[at + 1] == UInt8(ascii: "+") || text[at + 1] == UInt8(ascii: "-") else { return nil }
        var i = at + 2, n = 0
        while i < text.count, text[i] >= 48, text[i] <= 57, i - at - 2 < 5 {
            n = n * 10 + Int(text[i] - 48)
            i += 1
        }
        guard i > at + 2, i < text.count, text[i] == UInt8(ascii: "]"), n <= maxDayOffset else { return nil }
        return (i + 1 - at, text[at + 1] == UInt8(ascii: "-") ? -n : n)
    }

    /// What the phrase types at `now`; `filled`: a variable was replaced.
    static func expand(_ text: [UInt8], at now: PhraseTime) -> (text: [UInt8], filled: Bool) {
        guard text.first == UInt8(ascii: "#") else { return (text, false) }
        let offset = dayOffset(text, at: 1)
        let variables = variables(offset.map { now.shifted(by: $0.days) } ?? now)
        var out: [UInt8] = []
        var filled = false
        var i = 1 + (offset?.length ?? 0)
        while i < text.count {
            if text[i] == UInt8(ascii: "$"), let found = variables.first(where: { text[i...].starts(with: $0.name) }) {
                out += Array(found.value.utf8)
                i += found.name.count
                filled = true
            } else {
                out.append(text[i])
                i += 1
            }
        }
        return (out, filled)
    }

    /// What the dialog's phrase would type now; nil when it has no variables (phrases.expand).
    static func preview(_ typed: String, at now: PhraseTime = PhraseTime()) -> String? {
        let result = expand(PhraseDraft.fileText(typed), at: now)
        return result.filled ? String(decoding: result.text, as: UTF8.self) : nil
    }

    // MARK: "Insert date"

    struct Item: Equatable, Sendable {
        var titleKey: String
        var variables: String
    }

    /// What the menu offers; `language`: the window's ("en-US" writes dates with "-").
    static func items(language: String) -> [Item] {
        let english = language.hasPrefix("en")
        return [
            Item(titleKey: "phrases.date_full", variables: english ? "$year-$month_mm-$day_dd" : "$year年$month月$day日"),
            Item(titleKey: "phrases.date_month_day", variables: english ? "$month_mm-$day_dd" : "$month月$day日"),
            Item(titleKey: "phrases.date_digits", variables: "$year$month_mm$day_dd"),
            Item(titleKey: "phrases.date_week", variables: "$week"),
            Item(titleKey: "phrases.date_weekday", variables: "星期$weekday_cn"),
            Item(titleKey: "phrases.date_time", variables: "$fullhour:$minute"),
        ]
    }

    /// Where the variables go in `text` with the caret or selection `selection` (UTF-16): after the "#"
    /// (and its day offset, "#[+1]") a phrase with variables starts with; `addsMark`: the "#" is put first,
    /// and `range` is of the text with it.
    static func insertion(in text: String, selection: NSRange) -> (addsMark: Bool, range: NSRange) {
        let whole = text as NSString
        let start = whole.range(of: #"^(#(\[[+-][0-9]+\])?)?"#, options: .regularExpression).length
        let from = max(start, min(selection.location, whole.length))
        let to = max(start, min(selection.location + selection.length, whole.length))
        return (start == 0, NSRange(location: start == 0 ? from + 1 : from, length: to - from))
    }
}
