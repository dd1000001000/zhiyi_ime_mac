// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// How the process ends. The context model loads on a thread of its own; `exit` destroys ONNX
// Runtime's static objects, and a load still under way then crashes the process (SIGSEGV at exit).
// So every end that goes through `exit` waits for that load first: `end` for the exits of the app's
// own code, `prepare` for -[NSApplication terminate:] (AppDelegate.applicationWillTerminate), which
// calls `exit` itself. No code of the app calls `exit` any other way. A signal that is not handled
// destroys nothing and needs no wait; SIGTERM and SIGINT end in `terminate:` (AppDelegate).
//
// The wait comes after the engine's exit sequence (ServiceHost.stop: learning is on disk, the
// continuation and next-words workers are joined, the settings writer is drained, and none of them
// can start another load). It is bounded: a load that has not ended after `modelLoadLimit` seconds
// (a normal one takes well under a second) is left alone and the process ends with `_exit`, which
// runs no static destructor and no atexit handler; stdio is flushed first. Nothing of the user's is
// lost by that. The limit stays under the 10 s the install scripts wait after SIGTERM.

import Foundation
import ZhiyiBridge

@MainActor
enum ProcessExit {
    static let modelLoadLimit: TimeInterval = 8

    /// Returns when `exit` may run; otherwise ends the process here, with `status`.
    static func prepare(status: Int32) {
        if ZYBService.finishModelLoadsForExit(timeout: modelLoadLimit) { return }
        Log.error("the context model is still loading: ending without it")
        fflush(stdout)
        fflush(stderr)
        _exit(status)
    }

    static func end(_ status: Int32) -> Never {
        prepare(status: status)
        exit(status)
    }
}
