// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A tiny test runner (as mac/candidate/Tests): no XCTest, only `swiftc`.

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
        if !condition { failures.append("\(currentName): \(file):\(line) \(message())") }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String = "",
                                          file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if actual != expected {
            failures.append("\(currentName): \(file):\(line) expected \(expected), got \(actual) \(message)")
        }
    }

    static func repositoryFile(_ path: String) -> String {
        (try? String(contentsOfFile: repositoryRoot + "/" + path, encoding: .utf8)) ?? ""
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
