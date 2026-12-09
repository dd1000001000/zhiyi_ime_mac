// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A tiny test runner (no XCTest: the point is to run with `swiftc` and the macOS SDK only), with
// async tests, and the helpers the settings tests share: a scheduler whose time moves by hand and
// a temporary directory.

import Foundation

@MainActor
enum TestKit {
    private static var tests: [(name: String, body: @MainActor () async -> Void)] = []
    private static var currentName = ""
    private static var failures: [String] = []
    private static var checks = 0
    /// The repository root (first argument of the test program).
    static var repositoryRoot = ""
    /// A folder with the ui.*.json files of data/ and the overlays of mac/settings/Resources side
    /// by side, as the app bundle has them (second argument; build_settings.sh stages it).
    static var stagedStringsDirectory = ""

    static func test(_ name: String, _ body: @escaping @MainActor () async -> Void) {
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

    static func expectEqual(_ actual: Double, _ expected: Double, accuracy: Double, _ message: String = "",
                            file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        if abs(actual - expected) > accuracy {
            failures.append("\(currentName): \(file):\(line) expected \(expected), got \(actual) \(message)")
        }
    }

    static func fail(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        checks += 1
        failures.append("\(currentName): \(file):\(line) \(message)")
    }

    /// Runs the registered tests (those whose name contains `filter`), prints a summary, and
    /// returns the process exit status.
    static func run(filter: String?) async -> Int32 {
        var ran = 0
        for test in tests where filter == nil || test.name.contains(filter!) {
            currentName = test.name
            let before = failures.count
            await test.body()
            ran += 1
            if failures.count != before { print("FAIL \(test.name)") }
        }
        for failure in failures { print("  " + failure) }
        print("\(ran) tests, \(checks) checks, \(failures.count) failures")
        return failures.isEmpty && ran > 0 ? 0 : 1
    }

    static var testNames: [String] { tests.map(\.name) }
}

/// A scheduler whose clock only moves when the test says so.
@MainActor
final class ManualScheduler: Scheduler {
    private(set) var time: TimeInterval = 100
    private var nextID = 0
    private var items: [(id: Int, at: TimeInterval, work: @MainActor () -> Void)] = []

    var now: TimeInterval { time }
    var pendingCount: Int { items.count }
    /// When the next scheduled work is due, in seconds from now.
    var nextDelay: TimeInterval? { items.map(\.at).min().map { $0 - time } }

    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        nextID += 1
        let id = nextID
        items.append((id, time + max(0, delay), work))
        return ScheduledWork { [weak self] in self?.items.removeAll { $0.id == id } }
    }

    /// Moves the clock and runs what became due, in order of time.
    func advance(by seconds: TimeInterval) {
        let target = time + seconds
        while let next = items.filter({ $0.at <= target }).min(by: { $0.at < $1.at }) {
            items.removeAll { $0.id == next.id }
            time = max(time, next.at)
            next.work()
        }
        time = target
    }
}

/// The folders makeTemporaryDirectory made; removed when the run ends (removeTemporaryDirectories),
/// so repeated runs leave nothing in the user's temporary folder.
nonisolated(unsafe) private var temporaryDirectories: [URL] = []
private let temporaryDirectoriesLock = NSLock()

/// Under $TMPDIR when it is set (NSTemporaryDirectory() ignores it on macOS and gives the user's
/// temporary folder: a run told to keep its files elsewhere must not write there), else there.
func temporaryBase() -> URL {
    if let tmp = ProcessInfo.processInfo.environment["TMPDIR"], tmp.hasPrefix("/") {
        return URL(fileURLWithPath: tmp, isDirectory: true)
    }
    return URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
}

func makeTemporaryDirectory(_ label: String) -> URL {
    let base = temporaryBase()
    let url = base.appendingPathComponent("zhiyi-settings-\(label)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    temporaryDirectoriesLock.withLock { temporaryDirectories.append(url) }
    return url
}

func removeTemporaryDirectories() {
    let made = temporaryDirectoriesLock.withLock { () -> [URL] in
        defer { temporaryDirectories.removeAll() }
        return temporaryDirectories
    }
    for url in made {
        // A test may leave a locked file (uchg) or a closed folder (and code under test that is
        // broken on purpose, a mutant, certainly does): open everything up first.
        unlockForRemoval(url.path)
        try? FileManager.default.removeItem(at: url)
    }
}

/// Clears the user's flags and opens the folders to their owner under `path` (links not followed).
private func unlockForRemoval(_ path: String) {
    var info = stat()
    guard lstat(path, &info) == 0 else { return }
    if info.st_flags != 0 { lchflags(path, 0) }
    guard info.st_mode & S_IFMT == S_IFDIR else { return }
    chmod(path, 0o700)
    for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] { unlockForRemoval(path + "/" + name) }
}

func writeFile(_ text: String, to url: URL) {
    try? text.data(using: .utf8)!.write(to: url)
}

/// Polls until `condition` holds (async work that has no other way to be waited for).
@MainActor
func eventually(timeout: TimeInterval = 5, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

func readText(_ path: String) -> String {
    (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
}
