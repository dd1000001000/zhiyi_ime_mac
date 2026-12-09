// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A tiny test runner: XCTest is part of Xcode and the point of these tests is to run with the
// command line tools and `swiftc` only. Same idea as mac/candidate/Tests/TestKit.swift, plus a
// name filter and a list mode (arguments after the repository root).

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
    static var filter: String?
    static var listOnly = false

    static func parseArguments(_ arguments: [String]) {
        var index = 1
        if index < arguments.count, !arguments[index].hasPrefix("--") {
            repositoryRoot = arguments[index]
            index += 1
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--filter":
                index += 1
                if index < arguments.count { filter = arguments[index] }
            case "--list":
                listOnly = true
            default:
                break
            }
            index += 1
        }
    }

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
        if let value {
            failures.append("\(currentName): \(shortFile(file)):\(line) expected nil, got \(value) \(message)")
        }
    }

    static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        failures.append("\(currentName): \(shortFile(file)):\(line) \(message)")
    }

    private static func shortFile(_ file: StaticString) -> String {
        let text = "\(file)"
        return text.split(separator: "/").last.map(String.init) ?? text
    }

    static func run() -> Int32 {
        let selected = tests.filter { filter == nil || $0.name.contains(filter!) }
        if listOnly {
            for test in selected { print(test.name) }
            return 0
        }
        var red = 0
        for test in selected {
            currentName = test.name
            let before = failures.count
            test.body()
            let ok = failures.count == before
            if !ok { red += 1 }
            print((ok ? "ok    " : "FAIL  ") + test.name)
        }
        for failure in failures { print("  " + failure) }
        print("\(selected.count) tests, \(checks) checks, \(failures.count) failures, \(red) red")
        return failures.isEmpty ? 0 : 1
    }
}
