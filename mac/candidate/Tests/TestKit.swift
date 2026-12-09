// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A tiny test runner: XCTest is part of Xcode and the point of these tests is to run with the
// command line tools and `swiftc` only.

import CoreGraphics
import Foundation

@MainActor
enum TestKit {
    private static var tests: [(name: String, body: @MainActor () -> Void)] = []
    private static var currentName = ""
    private static var failures: [String] = []
    private static var checks = 0
    /// The repository root, passed as the first argument by build_and_test.sh.
    static var repositoryRoot = ""

    static func test(_ name: String, _ body: @escaping @MainActor () -> Void) {
        tests.append((name, body))
    }

    static func expect(_ condition: Bool, _ message: @autoclosure () -> String = "",
                       file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if !condition {
            failures.append("\(currentName): \(file):\(line) \(message())")
        }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                          file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if actual != expected {
            failures.append("\(currentName): \(file):\(line) expected \(expected), got \(actual) \(message)")
        }
    }

    static func expectEqual(_ actual: CGFloat, _ expected: CGFloat, accuracy: CGFloat = 0.0001,
                            _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if abs(actual - expected) > accuracy {
            failures.append("\(currentName): \(file):\(line) expected \(expected), got \(actual) \(message)")
        }
    }

    static func expectRect(_ actual: CGRect, left: CGFloat, top: CGFloat, right: CGFloat, bottom: CGFloat,
                           _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let expected = CGRect(left: left, top: top, right: right, bottom: bottom)
        checks += 1
        if actual != expected {
            failures.append("\(currentName): \(file):\(line) expected rect \(expected), got \(actual) \(message)")
        }
    }

    static func run() -> Int32 {
        for test in tests {
            currentName = test.name
            let before = failures.count
            test.body()
            print((failures.count == before ? "ok    " : "FAIL  ") + test.name)
        }
        for failure in failures { print("  " + failure) }
        print("\(tests.count) tests, \(checks) checks, \(failures.count) failures")
        return failures.isEmpty ? 0 : 1
    }
}

/// A measurer without fonts: a CJK or full width character is as wide as the font is tall
/// (`size`), every other character half of that, and a line is `size + 4` points high. With the
/// 14 point candidate font (19 points) a Latin letter is 9.5 and a Chinese character 19 wide;
/// widths are rounded up to whole points by the layout.
struct FixedWidthMeasurer: TextMeasuring {
    var lineExtra: CGFloat = 4

    static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F,
             0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD:
            return true
        default:
            return false
        }
    }

    func width(of text: String, font: FontSpec) -> CGFloat {
        var total: CGFloat = 0
        for scalar in text.unicodeScalars {
            total += Self.isWide(scalar) ? font.size : font.size / 2
        }
        return total
    }

    func lineHeight(of font: FontSpec) -> CGFloat { font.size + lineExtra }
}
