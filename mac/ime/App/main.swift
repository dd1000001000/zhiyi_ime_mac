// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Entry point of the input method process. Swift 6 language mode (the whole module builds with
// -swift-version 6): the InputMethodKit overrides are nonisolated and join the @MainActor adapter
// through `onMain`, so no Swift 5 fallback is needed.
//
// Command line (the system starts the input method without arguments):
//   --register          register the bundle with the Text Input Sources, as the installer does
//                       (first as root, then as the user), and exit. Never enables it.
//   --selftest          start the engine from the bundle's data in a temporary user folder, type a
//                       word through a session, check a candidate comes back, stop; exit 0 or 1.
//   --selftest-window   the AppKit objects of the shell (candidate window, indicator) made and driven
//                       without showing anything; needs a window server connection.
//   --selftest-lifecycle  the launch and the SIGTERM exit of the process, run for real in a child
//                       process (without the IMKServer); checks that learning was flushed.
//   --headless-typing   drive the adapter with a fake text client from key scripts on standard input
//                       and print one JSON line per script (for the integration tests).
//   --data-dir PATH     with --selftest / --headless-typing: dictionaries from PATH instead of the
//                       bundle's data.

import AppKit
import Carbon
import Foundation
import ZhiyiBridge

private func optionValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

let arguments = Array(CommandLine.arguments.dropFirst())

// Run by the installer, first as root and then as the logged-in user. Registers only; the user
// enables it in System Settings. Root writes nothing under a home folder.
if arguments.contains("--register") {
    let status = TISRegisterInputSource(Bundle.main.bundleURL as CFURL)
    print("TISRegisterInputSource status=\(status)")
    ProcessExit.end(status == noErr ? 0 : 1)
}

let loadedIdentity = ProductIdentity.load()
let dataOverride = optionValue("--data-dir", in: arguments).map { URL(fileURLWithPath: $0, isDirectory: true) }

if arguments.contains("--selftest") {
    ProcessExit.end(SelfTest.run(identity: loadedIdentity, dataDirectory: dataOverride))
}

if arguments.contains("--selftest-window") {
    ProcessExit.end(SelfTestWindow.run())
}

if arguments.contains("--selftest-lifecycle") {
    ProcessExit.end(SelfTestLifecycle.run(identity: loadedIdentity, dataDirectory: dataOverride))
}

if arguments.contains("--lifecycle-child") {
    guard case .success(let identity) = loadedIdentity else { ProcessExit.end(1) }
    SelfTestLifecycle.runChild(identity: identity, dataDirectory: dataOverride)
}

if arguments.contains("--headless-typing") {
    ProcessExit.end(HeadlessTyping.run(identity: loadedIdentity, dataDirectory: dataOverride))
}

guard case .success(let identity) = loadedIdentity else {
    if case .failure(let error) = loadedIdentity {
        FileHandle.standardError.write(Data("zhiyi: \(error)\n".utf8))
    }
    ProcessExit.end(1)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
var launchOptions = LaunchOptions()
launchOptions.controlChannel = identity.controlChannel ?? ""
// The one place that asks for the system's microphone, permission and voice bar (nil in a build
// without voice input). Nothing is opened or asked until voice input is turned on and its key is
// pressed.
launchOptions.voiceDevices = ZYBSystemVoiceDevices()
launchOptions.showStartFailure = { StartFailureAlert.show(title: $0, message: $1) }
launchOptions.menuBar = { host in
    MenuBarDevices.system(identity: identity, chinese: { host.uiLanguageIsChinese })
}
let delegate = AppDelegate(identity: identity, options: launchOptions)
application.delegate = delegate
application.run()
