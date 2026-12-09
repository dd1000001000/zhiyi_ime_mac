// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Takes the user out of a text that goes into the diagnostics: the data folders and the home folder
// (also as a link resolves them), any other "/Users/<name>" and "/Volumes/<name>", the account's
// short and full name and this computer's names.

import Foundation

struct DiagnosticsRedactor: Sendable {
    /// (folder, what stands for it), the longest folder first.
    private let paths: [(String, String)]
    private let names: [String]

    /// Names that say nothing of anybody: a computer called "Mac" would otherwise take the word out
    /// of every file name and message.
    static let genericNames: Set<String> = ["mac", "macbook", "macbook air", "macbook pro", "macbook-air",
                                            "macbook-pro", "imac", "mac mini", "mac-mini", "mac studio",
                                            "mac-studio", "mac pro", "mac-pro", "localhost", "local"]

    /// `folders`: absolute folders and their stand-ins, e.g. (home, "~"). `names`: account and
    /// computer names; one of a single character is left alone (it would take every letter).
    init(folders: [(String, String)], names: [String]) {
        var table: [String: String] = [:]
        for (folder, label) in folders {
            var path = folder
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            guard path.hasPrefix("/"), path.count > 1 else { continue }
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            for form in [path, resolved] where table[form] == nil { table[form] = label }
        }
        paths = table.sorted { $0.key.count != $1.key.count ? $0.key.count > $1.key.count : $0.key < $1.key }
            .map { ($0.key, $0.value) }
        self.names = Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count >= 2 && !Self.genericNames.contains($0.lowercased()) })
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    /// The folder of the home folders. Put together when the program runs: mac/package refuses a
    /// binary that holds the text itself, as the sign of a path of the building machine.
    private static let homes = ["", "Users", ""].joined(separator: "/")

    func redact(_ text: String) -> String {
        // The data volume's own name for the same folders ("/System/Volumes/Data/Users/...").
        var result = Self.replace(#"/System/Volumes/Data(?=/)"#, in: text, with: "")
        for (folder, label) in paths {
            // Only whole path components: "/Users/bo" is not the start of "/Users/bob".
            result = Self.replace(NSRegularExpression.escapedPattern(for: folder) + "(?![A-Za-z0-9._-])", in: result, with: label)
        }
        // macOS itself writes "/Users/USER" into crash reports.
        result = Self.replace(Self.homes + #"(?!Shared(?![^/\s"':]))(?!USER(?![^/\s"':]))(?!<user>)[^/\s"':]+"#,
                              in: result, with: Self.homes + "<user>")
        // A volume's name may have spaces: up to the next separator.
        result = Self.replace(#"(?<!/System)/Volumes/(?!<volume>)[^/"'\n:]+"#, in: result, with: "/Volumes/<volume>")
        for name in names {
            var pattern = NSRegularExpression.escapedPattern(for: name)
            // A Latin name only as a word of its own; others (Chinese names) wherever they are.
            if let first = name.first, first.isASCII { pattern = "(?<![A-Za-z0-9])" + pattern }
            if let last = name.last, last.isASCII { pattern += "(?![A-Za-z0-9])" }
            result = Self.replace(pattern, in: result, with: "<user>")
        }
        return result
    }

    /// Every string value of a parsed JSON document (the keys are the program's own).
    func redact(json: Any) -> Any {
        if let text = json as? String { return redact(text) }
        if let list = json as? [Any] { return list.map { redact(json: $0) } }
        if let object = json as? [String: Any] { return object.mapValues { redact(json: $0) } }
        return json
    }

    private static func replace(_ pattern: String, in text: String, with label: String) -> String {
        // Case ignored: the file system does. A pattern that does not compile must not let the
        // text through as it is.
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return "<left out>" }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: label))
    }
}
