// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// `--selftest-lifecycle`: the process lifecycle of mac/ime/README.md, run for real except for the
// IMKServer (which would register a service with the system):
//   a child process (this executable with `--lifecycle-child`) goes through applicationDidFinish-
//   Launching, types a word through two sessions (one is left composing), sends itself SIGTERM,
//   and has to leave through applicationShouldTerminate: adapters closed, the engine's exit
//   sequence run. The parent then looks at what the child left in the user data folder (learning
//   saved, input state written) and at its exit status.
// Needs a window server connection (NSApplication runs in the child), like --selftest-window.

import AppKit
import Foundation
import ZhiyiBridge

@MainActor
enum SelfTestLifecycle {
    /// The parent.
    static func run(identity: Result<ProductIdentity, IdentityError>, dataDirectory: URL?) -> Int32 {
        let report = Reporter()
        guard case .success(let identity) = identity,
              let executable = Bundle.main.executableURL else {
            report.check(false, "identity and executable")
            return 1
        }
        let scratch = ScratchHome.makeIfNeeded(prefix: "zhiyi-lifecycle")
        defer { scratch?.remove() }
        let userData = URL(fileURLWithPath: ZYBService.defaultUserDataDirectory(named: identity.appSupportDirectory),
                           isDirectory: true)
        let learning = userData.appendingPathComponent("learning_pinyin.tsv")
        try? FileManager.default.removeItem(at: learning)

        let child = Process()
        child.executableURL = executable
        child.arguments = ["--lifecycle-child"] + (dataDirectory.map { ["--data-dir", $0.path] } ?? [])
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        do {
            try child.run()
        } catch {
            report.check(false, "the child starts", detail: "\(error)")
            return 1
        }
        // A watchdog: the exit sequence must not hang.
        let deadline = Date().addingTimeInterval(60)
        while child.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if child.isRunning {
            child.terminate()
            report.check(false, "the child exits within 60 seconds")
        }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in text.split(separator: "\n") where line.hasPrefix("lifecycle-child:") {
            print("  \(line)")
        }
        report.check(text.contains("lifecycle-child: typed and composing"), "the child typed through two sessions")
        report.check(text.contains("lifecycle-child: menu bar follows"),
                     "the menu bar button shows the states and switches them")
        report.check(text.contains("lifecycle-child: menu bar item removed"), "the exit takes the button away")
        report.check(child.terminationReason == .exit && child.terminationStatus == 0,
                     "the child leaves through terminate (exit 0)",
                     detail: "reason \(child.terminationReason.rawValue), status \(child.terminationStatus)")
        let saved = (try? String(contentsOf: learning, encoding: .utf8)) ?? ""
        report.check(saved.contains("你好"), "learning was flushed to disk before the exit")
        report.check(FileManager.default.fileExists(atPath: userData.appendingPathComponent("input_state.json").path),
                     "the input state was saved")
        print(report.failures == 0 ? "selftest-lifecycle: PASSED" : "selftest-lifecycle: FAILED (\(report.failures))")
        return report.failures == 0 ? 0 : 1
    }

    /// The child: the real app lifecycle without an IMKServer, ended by SIGTERM.
    static func runChild(identity: ProductIdentity, dataDirectory: URL?) -> Never {
        var options = LaunchOptions()
        options.dataDirectory = dataDirectory
        options.createsServer = false
        // A button of the test's own: nothing goes into the menu bar.
        let item = RecordingMenuBarItem()
        options.menuBar = { _ in
            MenuBarDevices(item: item, source: AlwaysSelected(), capsLock: { false })
        }
        options.afterLaunch = { environment in
            guard let first = environment.host.makeSession(), let second = environment.host.makeSession() else {
                print("lifecycle-child: no session")
                environment.host.stop()
                ProcessExit.end(3)
            }
            let report = Reporter()
            let before = item.title
            item.clicked?(.toggle)
            let after = item.title
            item.clicked?(.toggle)
            let adapter = environment.makeAdapter()
            if environment.menuBar != nil, adapter.imeStatusDidChange != nil,
               Set([before, after]) == ["中", "英"], item.title == before {
                print("lifecycle-child: menu bar follows")
            }
            environment.forget(adapter)
            SelfTest.typeWord(first, report)
            // The second session stays open with a composition: the exit has to end it.
            _ = second.focusIn()
            for letter in "ZHONG".unicodeScalars {
                _ = second.processKey(EngineKey(virtualKey: letter.value))
            }
            print(report.failures == 0 ? "lifecycle-child: typed and composing" : "lifecycle-child: typing failed")
            fflush(stdout)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                kill(getpid(), SIGTERM)
            }
        }
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = AppDelegate(identity: identity, options: options)
        application.delegate = delegate
        application.run()
        ProcessExit.end(4)  // run() does not return; terminate exits the process
    }
}

/// The menu bar button of the lifecycle child.
@MainActor
private final class RecordingMenuBarItem: MenuBarItem {
    var clicked: (@MainActor (MenuBarClick) -> Void)?
    private(set) var title = ""

    func show(title: String, lined: Bool, tooltip: String) { self.title = title }
    func hide() { title = "" }
    func remove() {
        print("lifecycle-child: menu bar item removed")
        fflush(stdout)
    }
    func popUp(_ entries: [InputMethodMenuEntry], chosen: @escaping @MainActor (MenuCommand) -> Void) {}
}

@MainActor
private final class AlwaysSelected: SelectedInputSource {
    var changed: (@MainActor () -> Void)?
    var isSelected: Bool { true }
    func stop() {}
}
