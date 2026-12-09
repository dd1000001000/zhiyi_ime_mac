// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// InputMethodKit is not annotated for Swift concurrency: its callbacks are plain Objective-C
// methods. IMK delivers them on the main thread; the adapter and the bridge are @MainActor. This
// is the one place that joins the two. On the main thread it assumes the isolation; from any
// other thread (not seen so far, not ruled out) it hops to the main queue and waits, which cannot
// deadlock as long as the main thread never waits for the IMK thread.

import Foundation

private struct Unchecked<T>: @unchecked Sendable {
    var value: T
}

func onMain<T>(_ body: @MainActor () -> T) -> T {
    if Thread.isMainThread {
        return MainActor.assumeIsolated { Unchecked(value: body()) }.value
    }
    var result: Unchecked<T>?
    DispatchQueue.main.sync {
        result = MainActor.assumeIsolated { Unchecked(value: body()) }
    }
    return result!.value
}
