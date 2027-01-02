// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Phrase templates (Windows 1.9.6): a phrase whose text defines a date and whose outputs, 1 to 8,
// write it in several ways ("${let d = weekday(1, 2)}" and "${format(d, \"MM/DD\")}"). Here: the line of
// phrases.ini that keeps one (custom_phrases.cc parse_template_record), the forms the date controls
// write and read back (settings/web/pages/phrases.js dateSource, dateOutput, dateParts, dateSettings),
// and what the dialog holds. Only the engine reads expressions and makes the outputs: the input method
// is asked (ListTools.swift evaluateTemplate).

import Foundation

extension CustomPhrases {
    /// A comment to Sogou, a phrase to us below the heading of a file the programs wrote.
    static let templateRecord = "; zhiyi-template-v1="
    static let maxOutputs = 8
    /// kMaxPhraseTemplateSourceBytes: the text and the outputs together.
    static let maxTemplateBytes = 32768

    static func isHeading(_ line: ArraySlice<UInt8>) -> Bool { line.starts(with: fileHeading.utf8) }
    static func isTemplateRecord(_ line: ArraySlice<UInt8>) -> Bool { line.starts(with: templateRecord.utf8) }

    enum Record: Equatable {
        case phrase(CustomPhrase)
        case damaged
        case badCode
    }

    /// The template of a record line. Whether its expressions can be read only the engine knows: one it
    /// cannot read is listed here all the same, so that it is not lost and can be corrected.
    static func parseTemplate(_ line: ArraySlice<UInt8>) -> Record {
        let json = line.dropFirst(templateRecord.utf8.count)
        guard json.count <= maxTemplateBytes * 6 + 512, let value = try? JSONValue.parse(Data(json)),
              let code = value.value(at: ["code"])?.stringValue, case let .int(position)? = value.value(at: ["position"]),
              (1...maxPosition).contains(position), let text = value.value(at: ["text"])?.stringValue,
              let items = value.value(at: ["outputs"])?.arrayValue, (1...maxOutputs).contains(items.count) else { return .damaged }
        let outputs = items.compactMap { $0.stringValue.map { Array($0.utf8) } }
        guard outputs.count == items.count, text.utf8.count + outputs.reduce(0, { $0 + $1.count }) <= maxTemplateBytes else {
            return .damaged
        }
        guard isValidCode(code) else { return .badCode }
        return .phrase(CustomPhrase(code: code, position: position, textBytes: Array(text.utf8), outputs: outputs))
    }

    /// The record line, byte for byte as nlohmann::json writes it.
    static func templateLine(_ phrase: CustomPhrase) -> [UInt8] {
        var out = Array(templateRecord.utf8)
        func add(_ text: String) { out += Array(text.utf8) }
        func quote(_ bytes: [UInt8]) {
            add("\"")
            for byte in bytes {
                switch byte {
                case UInt8(ascii: "\""): add("\\\"")
                case UInt8(ascii: "\\"): add("\\\\")
                case 8: add("\\b")
                case 9: add("\\t")
                case 10: add("\\n")
                case 12: add("\\f")
                case 13: add("\\r")
                case 0..<0x20: add(String(format: "\\u%04x", Int(byte)))
                default: out.append(byte)
                }
            }
            add("\"")
        }
        add("{\"code\":")
        quote(Array(phrase.code.utf8))
        add(",\"outputs\":[")
        for (index, output) in phrase.outputs.enumerated() {
            if index > 0 { add(",") }
            quote(output)
        }
        add("],\"position\":\(phrase.position),\"text\":")
        quote(phrase.textBytes)
        add("}")
        return out
    }
}

extension PhraseTime {
    /// Noon of the day, on the person's clock.
    var date: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) ?? Date()
    }

    /// The days a template can be tried on.
    static let dates = PhraseTime(year: 1, month: 1, day: 1).date...PhraseTime(year: 9999, month: 12, day: 31).date
}

/// The day a date template is about.
struct TemplateDay: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case week, days

        var titleKey: String { self == .week ? "phrases.weekday" : "phrases.relative_day" }
    }

    var kind = Kind.week
    /// -1 last week, 0 this one, 1 the next.
    var week = 1
    /// 1 Monday ... 7 Sunday.
    var weekday = 2
    /// Days from today, as it is typed.
    var offset = "0"

    static let maxOffset = 3_660_000

    var offsetDays: Int? {
        let typed = offset.trimmingCharacters(in: .whitespaces)
        guard typed.range(of: "^-?[0-9]{1,7}$", options: .regularExpression) != nil, let days = Int(typed),
              abs(days) <= Self.maxOffset else { return nil }
        return days
    }

    /// How many days after `today` it is; the controls show the week's dates with it.
    func days(from today: PhraseTime) -> Int {
        kind == .days ? offsetDays ?? 0 : week * 7 + weekday - 1 - (today.weekday + 6) % 7
    }
}

enum TemplateSource {
    /// An output the date controls can show: a date in `format`, and what stands around it.
    struct Parts: Equatable, Sendable {
        var format: String
        var before = ""
        var after = ""
    }

    static func text(_ day: TemplateDay) -> String? {
        switch day.kind {
        case .week: return "${let d = weekday(\(day.week), \(day.weekday))}"
        case .days: return day.offsetDays.map { "${let d = addDays(today(), \($0))}" }
        }
    }

    static func output(_ parts: Parts) -> String {
        parts.before + "${format(d, " + JSONValue.string(parts.format).serialized() + ")}" + parts.after
    }

    /// A typed text as an output has it: every "$" twice.
    static func literal(_ text: String) -> String { text.replacingOccurrences(of: "$", with: "$$") }

    /// nil: something the controls cannot show as it is.
    static func parts(of output: String) -> Parts? {
        let bytes = Array(output.utf8)
        let dollar = UInt8(ascii: "$"), brace = UInt8(ascii: "{")
        var at = 0
        // "$$" is a dollar; the first "${" is the expression.
        while at < bytes.count, !(bytes[at] == dollar && at + 1 < bytes.count && bytes[at + 1] == brace) {
            at += bytes[at] == dollar && at + 1 < bytes.count && bytes[at + 1] == dollar ? 2 : 1
        }
        let opening = Array("${format(d, ".utf8), closing = Array(")}".utf8)
        guard at < bytes.count, bytes[at...].starts(with: opening) else { return nil }
        let start = at + opening.count
        guard start < bytes.count, bytes[start] == UInt8(ascii: "\"") else { return nil }
        var end = start + 1
        while end < bytes.count, bytes[end] != UInt8(ascii: "\"") { end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1 }
        guard end < bytes.count, bytes[(end + 1)...].starts(with: closing),
              let format = (try? JSONValue.parse(Data(bytes[start...end])))?.stringValue else { return nil }
        func text(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }
        let found = Parts(format: format, before: text(bytes[..<at]), after: text(bytes[(end + 1 + closing.count)...]))
        guard !found.after.replacingOccurrences(of: "$$", with: "").contains("${"),
              !format.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }),
              Self.output(found).utf8.elementsEqual(output.utf8) else { return nil }
        return found
    }

    /// The day `text` is about; nil: an expression of the user's own.
    static func day(of text: String) -> TemplateDay? {
        func numbers(_ pattern: String) -> [Int]? {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
        }
        var day = TemplateDay()
        if let found = numbers(#"\A\$\{let d = weekday\((-1|0|1), ([1-7])\)\}\z"#), found.count == 2 {
            (day.week, day.weekday) = (found[0], found[1])
        } else if let found = numbers(#"\A\$\{let d = addDays\(today\(\), (-?[0-9]{1,7})\)\}\z"#), found.count == 1 {
            day.kind = .days
            day.offset = String(found[0])
        } else {
            return nil
        }
        return Self.text(day) == text ? day : nil
    }

    /// A phrase with the variables of "#" ("#$year"): as a template it would mean something else.
    static func hasOldVariables(_ text: String) -> Bool {
        text.hasPrefix("#") && text.range(of: #"\$[A-Za-z]"#, options: .regularExpression) != nil
    }

    /// The formats offered, with their names.
    static func formats(_ strings: UIStrings) -> [(name: String, format: String)] {
        [(strings("phrases.long_format_name"), strings("phrases.long_format")), ("YYYY-MM-DD", "YYYY-MM-DD"),
         (strings("phrases.date_month_day"), strings("phrases.short_format")), ("MM/DD", "MM/DD"),
         (strings("phrases.date_digits"), "YYYYMMDD")]
    }
}

/// The template of the Add / Edit dialog.
struct TemplateDraft: Equatable, Sendable {
    /// One output, with a number of its own so that a row stays the same one when it moves.
    struct Output: Equatable, Sendable, Identifiable {
        let id: Int
        var source: String
        /// What it types on the preview day, or what is wrong with it.
        var result = ""
        var isWrong = false
    }

    var text: String
    var outputs: [Output]
    var day = TemplateDay()
    /// The preview's day ("2026-12-31").
    var reference: PhraseTime
    /// The outputs shown are of the template as it is, and it can be saved.
    var isValid = false
    /// What is wrong with the shared part or the day.
    var problem: LocalText?
    private var nextID: Int

    init(text: String, outputs: [String], reference: PhraseTime = PhraseTime()) {
        self.text = text
        self.outputs = outputs.enumerated().map { Output(id: $0.offset, source: $0.element) }
        self.reference = reference
        nextID = outputs.count
        day = TemplateSource.day(of: text) ?? TemplateDay()
    }

    /// The date controls can show it and write it back as it is.
    var fitsDate: Bool { TemplateSource.day(of: text) != nil && outputs.allSatisfy { TemplateSource.parts(of: $0.source) != nil } }
    /// The day of the chosen week, for the button of a weekday.
    func date(ofWeekday weekday: Int) -> PhraseTime {
        reference.shifted(by: TemplateDay(week: day.week, weekday: weekday).days(from: reference))
    }

    var canAddOutput: Bool { outputs.count < CustomPhrases.maxOutputs }

    mutating func addOutput(_ source: String) {
        guard canAddOutput else { return }
        outputs.append(Output(id: nextID, source: source))
        nextID += 1
    }

    mutating func moveOutput(_ index: Int, by step: Int) {
        guard outputs.indices.contains(index), outputs.indices.contains(index + step) else { return }
        outputs.swapAt(index, index + step)
    }

    mutating func removeOutput(_ index: Int) {
        if outputs.count > 1, outputs.indices.contains(index) { outputs.remove(at: index) }
    }

    /// What the input method is asked: a new one when any of it changes.
    struct Question: Equatable, Sendable {
        var text: String
        var outputs: [String]
        var date: String
        /// The chosen day, which `check` writes into the text; nil: the text is the person's own.
        var day: TemplateDay?
    }

    func question(byDate: Bool) -> Question {
        Question(text: text, outputs: outputs.map(\.source),
                 date: String(format: "%04d-%02d-%02d", reference.year, reference.month, reference.day),
                 day: byDate ? day : nil)
    }

    private mutating func clearResults() {
        isValid = false
        problem = nil
        for index in outputs.indices { (outputs[index].result, outputs[index].isWrong) = ("", false) }
    }

    /// What can be said without the input method (phrases.js sync); true: it is to be asked.
    mutating func check(byDate: Bool, _ strings: UIStrings) -> Bool {
        clearResults()
        if byDate {
            guard let source = TemplateSource.text(day) else {
                problem = .key("phrases.invalid_offset")
                return false
            }
            text = source
        }
        if let empty = outputs.firstIndex(where: { output in
            let typed = byDate ? TemplateSource.parts(of: output.source)?.format ?? "" : output.source
            return typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            outputs[empty].result = strings.format("phrases.empty_output", [String(empty + 1)])
            outputs[empty].isWrong = true
            return false
        }
        return true
    }

    mutating func show(_ result: PhraseTemplateResult, _ strings: UIStrings) {
        clearResults()
        if let found = result.problem {
            let part = found.output > 0 ? strings.format("phrases.output", [String(found.output)]) : strings("phrases.definitions")
            let message = strings.format("phrases.problem", [part, String(found.line), String(found.column), strings(found.key)])
            if outputs.indices.contains(found.output - 1) {
                outputs[found.output - 1].result = message
                outputs[found.output - 1].isWrong = true
            } else {
                problem = .literal(message)
            }
            return
        }
        guard result.texts.count == outputs.count else {
            problem = .key("web.invalid_value")
            return
        }
        for index in outputs.indices { outputs[index].result = result.texts[index] }
        isValid = true
    }
}
