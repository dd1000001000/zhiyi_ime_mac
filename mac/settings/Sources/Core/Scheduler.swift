// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The clock of the debounce. A protocol so that tests move time by hand: no test of the settings
// model sleeps, so none of them depends on how busy the machine is. MainScheduler, the clock the
// app uses, is tested with the real clock in Tests/SchedulerTests.swift (lower bounds only).

import Foundation

@MainActor
final class ScheduledWork {
    private var action: (@MainActor () -> Void)?
    init(cancel: @escaping @MainActor () -> Void) { action = cancel }
    func cancel() {
        action?()
        action = nil
    }
}

@MainActor
protocol Scheduler: AnyObject {
    /// Seconds on a clock that only moves forward.
    var now: TimeInterval { get }
    /// Runs `work` on the main actor after `delay` seconds, unless cancelled first.
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork
}

/// The real clock.
@MainActor
final class MainScheduler: Scheduler {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledWork {
        let task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, delay) * 1_000_000_000))
            if !Task.isCancelled { work() }
        }
        return ScheduledWork { task.cancel() }
    }
}
