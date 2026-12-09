// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A small JSON value for the settings document: the configuration the engine reads and writes
// (default.json of the user) and the merge patches the settings program sends. Foundation's
// JSONSerialization hands out NSNumber, which cannot tell true from 1, so the reader is written
// out. Documents never hold `null`: in a merge patch `null` means "remove the key", and the loader
// removes nulls from what the backend returns (`strippingNulls`).

import Foundation

enum JSONValue: Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

extension JSONValue: Equatable {
    /// Numbers compare by value (`1` equals `1.0`), strings by their code points (Swift's == takes
    /// canonically equivalent texts for the same, and an edit from one to the other would not be
    /// saved); everything else structurally.
    static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.double(a), .double(b)): return a == b
        case let (.int(a), .double(b)): return Double(a) == b
        case let (.double(a), .int(b)): return a == Double(b)
        case let (.string(a), .string(b)): return a.unicodeScalars.elementsEqual(b.unicodeScalars)
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)): return a == b
        default: return false
        }
    }
}

struct JSONError: Error, Equatable, CustomStringConvertible {
    var offset: Int
    var reason: String
    var description: String { "JSON error at byte \(offset): \(reason)" }
}

// MARK: - Accessors

extension JSONValue {
    var boolValue: Bool? { if case let .bool(v) = self { return v } else { return nil } }
    var stringValue: String? { if case let .string(v) = self { return v } else { return nil } }
    var arrayValue: [JSONValue]? { if case let .array(v) = self { return v } else { return nil } }
    var objectValue: [String: JSONValue]? { if case let .object(v) = self { return v } else { return nil } }
    var intValue: Int? {
        switch self {
        case let .int(v): return v
        case let .double(v) where v == v.rounded() && abs(v) < 1e15: return Int(v)
        default: return nil
        }
    }
    var isObject: Bool { if case .object = self { return true } else { return false } }

    /// The value at `path` (object keys only), or nil when any step is missing.
    func value(at path: [String]) -> JSONValue? {
        var current = self
        for key in path {
            guard case let .object(members) = current, let next = members[key] else { return nil }
            current = next
        }
        return current
    }

    /// A copy with `newValue` at `path`; objects on the way are created (or replaced when they
    /// are not objects). An empty path replaces the whole value.
    func setting(_ path: [String], to newValue: JSONValue) -> JSONValue {
        guard let first = path.first else { return newValue }
        var members = objectValue ?? [:]
        members[first] = (members[first] ?? .object([:])).setting(Array(path.dropFirst()), to: newValue)
        return .object(members)
    }

    /// A copy without the key at `path`. Parents left empty are removed too, but only where
    /// `keepEmptyIf` says an empty object is not wanted (the default: remove them).
    func removing(_ path: [String], pruneEmptyParents: Bool = true) -> JSONValue {
        guard let first = path.first, case var .object(members) = self else { return self }
        if path.count == 1 {
            members[first] = nil
        } else if let child = members[first] {
            let updated = child.removing(Array(path.dropFirst()), pruneEmptyParents: pruneEmptyParents)
            if pruneEmptyParents, case let .object(inner) = updated, inner.isEmpty {
                members[first] = nil
            } else {
                members[first] = updated
            }
        }
        return .object(members)
    }

    /// The same value without any `null` (object members that are null are dropped, at any depth).
    func strippingNulls() -> JSONValue {
        switch self {
        case let .object(members):
            var out: [String: JSONValue] = [:]
            for (key, member) in members where member != .null { out[key] = member.strippingNulls() }
            return .object(out)
        case let .array(items):
            return .array(items.map { $0.strippingNulls() })
        default:
            return self
        }
    }
}

// MARK: - Writer

extension JSONValue {
    /// Compact JSON, keys sorted, UTF-8 (non-ASCII characters are written as they are).
    func serialized() -> String {
        var out = ""
        write(to: &out)
        return out
    }

    private func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case let .bool(v): out += v ? "true" : "false"
        case let .int(v): out += String(v)
        case let .double(v):
            // JSON has no NaN or infinity; a settings value never is one, so write null.
            out += v.isFinite ? String(v) : "null"
        case let .string(v): JSONValue.writeString(v, to: &out)
        case let .array(items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(to: &out)
            }
            out += "]"
        case let .object(members):
            out += "{"
            for (index, key) in members.keys.sorted().enumerated() {
                if index > 0 { out += "," }
                JSONValue.writeString(key, to: &out)
                out += ":"
                members[key]!.write(to: &out)
            }
            out += "}"
        }
    }

    private static func writeString(_ text: String, to out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}

// MARK: - Reader

extension JSONValue {
    static let maxDepth = 64

    static func parse(_ text: String) throws -> JSONValue {
        try parse(Data(text.utf8))
    }

    /// RFC 8259: one value and nothing after it; no comments, no trailing commas, no leading
    /// zeros, no unescaped control characters in strings; at most `maxDepth` levels.
    static func parse(_ data: Data) throws -> JSONValue {
        var reader = Reader(bytes: [UInt8](data))
        if reader.bytes.starts(with: [0xEF, 0xBB, 0xBF]) { reader.position = 3 }  // UTF-8 BOM
        reader.skipSpace()
        let value = try reader.readValue(depth: 0)
        reader.skipSpace()
        if reader.position != reader.bytes.count { throw reader.fail("text after the value") }
        return value
    }

    private struct Reader {
        let bytes: [UInt8]
        var position = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        func fail(_ reason: String) -> JSONError { JSONError(offset: position, reason: reason) }

        mutating func skipSpace() {
            while position < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[position]) { position += 1 }
        }

        mutating func readValue(depth: Int) throws -> JSONValue {
            guard depth <= JSONValue.maxDepth else { throw fail("nested too deeply") }
            guard position < bytes.count else { throw fail("unexpected end") }
            switch bytes[position] {
            case UInt8(ascii: "{"): return try readObject(depth: depth)
            case UInt8(ascii: "["): return try readArray(depth: depth)
            case UInt8(ascii: "\""): return .string(try readString())
            case UInt8(ascii: "t"): try expect("true"); return .bool(true)
            case UInt8(ascii: "f"): try expect("false"); return .bool(false)
            case UInt8(ascii: "n"): try expect("null"); return .null
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"): return try readNumber()
            default: throw fail("unexpected character")
            }
        }

        mutating func expect(_ word: String) throws {
            let letters = Array(word.utf8)
            guard position + letters.count <= bytes.count,
                  Array(bytes[position..<position + letters.count]) == letters else { throw fail("bad literal") }
            position += letters.count
        }

        mutating func readObject(depth: Int) throws -> JSONValue {
            position += 1
            var members: [String: JSONValue] = [:]
            skipSpace()
            if position < bytes.count, bytes[position] == UInt8(ascii: "}") { position += 1; return .object(members) }
            while true {
                skipSpace()
                guard position < bytes.count, bytes[position] == UInt8(ascii: "\"") else { throw fail("expected a key") }
                let key = try readString()
                skipSpace()
                guard position < bytes.count, bytes[position] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                position += 1
                skipSpace()
                members[key] = try readValue(depth: depth + 1)  // a repeated key: the last one wins
                skipSpace()
                guard position < bytes.count else { throw fail("unexpected end") }
                if bytes[position] == UInt8(ascii: ",") { position += 1; continue }
                if bytes[position] == UInt8(ascii: "}") { position += 1; return .object(members) }
                throw fail("expected ',' or '}'")
            }
        }

        mutating func readArray(depth: Int) throws -> JSONValue {
            position += 1
            var items: [JSONValue] = []
            skipSpace()
            if position < bytes.count, bytes[position] == UInt8(ascii: "]") { position += 1; return .array(items) }
            while true {
                skipSpace()
                items.append(try readValue(depth: depth + 1))
                skipSpace()
                guard position < bytes.count else { throw fail("unexpected end") }
                if bytes[position] == UInt8(ascii: ",") { position += 1; continue }
                if bytes[position] == UInt8(ascii: "]") { position += 1; return .array(items) }
                throw fail("expected ',' or ']'")
            }
        }

        mutating func readHex4() throws -> UInt32 {
            guard position + 4 <= bytes.count else { throw fail("short \\u escape") }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let byte = bytes[position]
                let digit: UInt32
                switch byte {
                case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = UInt32(byte - UInt8(ascii: "0"))
                case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(byte - UInt8(ascii: "a")) + 10
                case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(byte - UInt8(ascii: "A")) + 10
                default: throw fail("bad \\u escape")
                }
                value = value * 16 + digit
                position += 1
            }
            return value
        }

        mutating func readString() throws -> String {
            position += 1  // the opening quote
            var scalars = String.UnicodeScalarView()
            var raw: [UInt8] = []  // a run of unescaped UTF-8
            func flush(_ reader: Reader) throws {
                if raw.isEmpty { return }
                guard let text = String(validatingUTF8CString: raw) else { throw reader.fail("invalid UTF-8") }
                scalars.append(contentsOf: text.unicodeScalars)
                raw.removeAll()
            }
            while true {
                guard position < bytes.count else { throw fail("unterminated string") }
                let byte = bytes[position]
                if byte == UInt8(ascii: "\"") {
                    try flush(self)
                    position += 1
                    return String(scalars)
                }
                if byte < 0x20 { throw fail("control character in a string") }
                if byte != UInt8(ascii: "\\") { raw.append(byte); position += 1; continue }
                try flush(self)
                position += 1
                guard position < bytes.count else { throw fail("unterminated escape") }
                let escape = bytes[position]
                position += 1
                switch escape {
                case UInt8(ascii: "\""): scalars.append("\"")
                case UInt8(ascii: "\\"): scalars.append("\\")
                case UInt8(ascii: "/"): scalars.append("/")
                case UInt8(ascii: "b"): scalars.append("\u{08}")
                case UInt8(ascii: "f"): scalars.append("\u{0C}")
                case UInt8(ascii: "n"): scalars.append("\n")
                case UInt8(ascii: "r"): scalars.append("\r")
                case UInt8(ascii: "t"): scalars.append("\t")
                case UInt8(ascii: "u"):
                    var code = try readHex4()
                    if (0xD800...0xDBFF).contains(code) {  // a surrogate pair
                        guard position + 2 <= bytes.count, bytes[position] == UInt8(ascii: "\\"),
                              bytes[position + 1] == UInt8(ascii: "u") else { throw fail("lone high surrogate") }
                        position += 2
                        let low = try readHex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw fail("bad surrogate pair") }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00...0xDFFF).contains(code) {
                        throw fail("lone low surrogate")
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw fail("bad code point") }
                    scalars.append(scalar)
                default: throw fail("bad escape")
                }
            }
        }

        mutating func readNumber() throws -> JSONValue {
            let start = position
            if bytes[position] == UInt8(ascii: "-") { position += 1 }
            guard position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) else {
                throw fail("digit expected")
            }
            if bytes[position] == UInt8(ascii: "0") {
                position += 1
                if position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) {
                    throw fail("leading zero")
                }
            } else {
                while position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) { position += 1 }
            }
            var isInteger = true
            if position < bytes.count, bytes[position] == UInt8(ascii: ".") {
                isInteger = false
                position += 1
                let digits = position
                while position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) { position += 1 }
                if position == digits { throw fail("digit expected after '.'") }
            }
            if position < bytes.count, bytes[position] == UInt8(ascii: "e") || bytes[position] == UInt8(ascii: "E") {
                isInteger = false
                position += 1
                if position < bytes.count, bytes[position] == UInt8(ascii: "+") || bytes[position] == UInt8(ascii: "-") { position += 1 }
                let digits = position
                while position < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[position]) { position += 1 }
                if position == digits { throw fail("digit expected in the exponent") }
            }
            let text = String(decoding: bytes[start..<position], as: UTF8.self)
            if isInteger, let integer = Int(text) { return .int(integer) }
            guard let number = Double(text), number.isFinite else { throw fail("number out of range") }
            return .double(number)
        }
    }
}

private extension String {
    /// UTF-8 validation of a byte run (`String(decoding:)` repairs invalid input, so what it gives
    /// is compared with the bytes). Not `String(data:encoding:)`: that drops a leading U+FEFF, which
    /// inside a JSON string is a character of the value.
    init?(validatingUTF8CString bytes: [UInt8]) {
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.utf8.elementsEqual(bytes) else { return nil }
        self = text
    }
}
