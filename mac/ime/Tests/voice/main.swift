// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The program of the headless voice cases (build_and_check.sh): the input method's own sources with
// this file in place of App/main.swift, and a made-up microphone, permission, recognizers, voice bar
// and 高级模型. It only does --headless-typing and --wiring-check (wiring.swift).

import Foundation
import ZhiyiBridge

@MainActor
private final class FakeVoice: HeadlessVoice {
    var devices: ZYBVoiceDevices { ZYTVoiceWorld.devices() }
    func prepare(_ configuration: ZYBServiceConfiguration) { ZYTVoiceWorld.prepare(configuration) }
    func engineStarted() { ZYTVoiceWorld.installModels() }
    func command(_ name: String) -> Bool { ZYTVoiceWorld.command(name) }
    func report() -> [String: Any] { ZYTVoiceWorld.report() }
    func engineWillStop() { ZYTVoiceWorld.waitForAnswers() }
}

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.contains("--headless-typing") || arguments.contains("--wiring-check") else {
    FileHandle.standardError.write(Data("zhiyi-voice-typing: only --headless-typing or --wiring-check\n".utf8))
    ProcessExit.end(2)
}
var dataDirectory: URL?
if let index = arguments.firstIndex(of: "--data-dir"), index + 1 < arguments.count {
    dataDirectory = URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
}
if arguments.contains("--wiring-check") {
    ProcessExit.end(WiringCheck.run(identity: ProductIdentity.load(), dataDirectory: dataDirectory))
}
ProcessExit.end(HeadlessTyping.run(identity: ProductIdentity.load(), dataDirectory: dataDirectory,
                                   voice: FakeVoice()))
