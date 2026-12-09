// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A tiny test runner (the same shape as mac/candidate/Tests/TestKit.swift): XCTest is part of
// Xcode and these tests run with the command line tools and `swiftc` only. Adds a name filter
// (`--filter text`) so that one scenario can be run alone.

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
    /// Only tests whose name contains this text run (empty: all).
    static var filter = ""

    static func test(_ name: String, _ body: @escaping @MainActor () -> Void) {
        tests.append((name, body))
    }

    static func expect(_ condition: Bool, _ message: @autoclosure () -> String = "",
                       file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if !condition {
            failures.append("\(currentName): \(shortFile(file)):\(line) \(message())")
        }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                          file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if actual != expected {
            failures.append("\(currentName): \(shortFile(file)):\(line) expected \(expected), got \(actual) \(message)")
        }
    }

    static func expectNil<T>(_ value: T?, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if let value = value {
            failures.append("\(currentName): \(shortFile(file)):\(line) expected nil, got \(value) \(message)")
        }
    }

    static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        failures.append("\(currentName): \(shortFile(file)):\(line) \(message)")
    }

    /// The current number of failures: lets a helper tell whether the checks it ran passed.
    static var failureCount: Int { failures.count }

    private static func shortFile(_ file: StaticString) -> String {
        let path = "\(file)"
        return (path as NSString).lastPathComponent
    }

    static func list() {
        for test in tests { print(test.name) }
    }

    static func run() -> Int32 {
        var ran = 0
        var failedNames: [String] = []
        for test in tests where filter.isEmpty || test.name.contains(filter) {
            currentName = test.name
            let before = failures.count
            test.body()
            ran += 1
            let ok = failures.count == before
            if !ok { failedNames.append(test.name) }
            print((ok ? "ok    " : "FAIL  ") + test.name)
        }
        for failure in failures { print("  " + failure) }
        print("\(ran) tests, \(checks) checks, \(failures.count) failures in \(failedNames.count) tests")
        return failures.isEmpty ? 0 : 1
    }
}
