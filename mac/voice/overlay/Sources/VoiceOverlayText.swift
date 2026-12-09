// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The words of the voice bar and the cut of a long text while speaking. No AppKit.
//
// The strings are those of server/src/voice_overlay.cc (they are not in data/ui.*.json). The one
// that names a Windows page ("microphone access is off") points to System Settings here, and the
// permission and secure input messages are new. A test compares the others with the Windows
// source.

import CoreGraphics
import Foundation

/// VoiceOverlay::Message and the macOS additions; the raw values are ZY_VOICE_MESSAGE_*.
enum VoiceOverlayMessage: Int32, CaseIterable, Sendable {
    case noSpeech = 0
    case noText
    case noMicrophone
    case microphoneDenied
    case microphoneFailed
    case noModel
    case disabled
    case restartProgram
    case failed
    case microphoneAsk
    case secureInput
}

struct VoiceOverlayStrings: Sendable {
    var recognizing: String
    var messages: [String]  // VoiceOverlayMessage order

    func text(for message: VoiceOverlayMessage) -> String { messages[Int(message.rawValue)] }

    static let chinese = VoiceOverlayStrings(
        recognizing: "正在识别",
        messages: [
            "没有检测到人声", "没有识别出文字", "没有找到麦克风",
            "麦克风权限已关闭（系统设置 > 隐私与安全性 > 麦克风）",
            "麦克风无法使用", "请先在设置中下载语音模型", "语音输入未开启（设置 > 语音输入）",
            "请重启这个程序后再使用语音输入", "语音识别失败",
            "请允许使用麦克风，然后再按一次语音输入快捷键",
            "安全输入（如密码框）时不能使用语音输入",
        ])

    static let english = VoiceOverlayStrings(
        recognizing: "Recognizing",
        messages: [
            "No speech detected", "No text recognized", "No microphone found",
            "Microphone access is off (System Settings > Privacy & Security > Microphone)",
            "The microphone cannot be used", "Download the voice model in Settings first",
            "Voice input is off (Settings > Voice input)",
            "Restart this program to use voice input", "Speech recognition failed",
            "Allow microphone access, then press the voice input shortcut again",
            "Voice input is off during secure input (such as a password field)",
        ])
}

/// english_ui of the Windows window: ui.language, else the system's language.
func voiceOverlayUsesEnglish(uiLanguage: String, systemPrefersChinese: Bool) -> Bool {
    if uiLanguage.hasPrefix("en") { return true }
    if uiLanguage.hasPrefix("zh") { return false }
    return !systemPrefersChinese
}

/// The text while speaking as one line: line breaks and tabs become spaces.
func voiceOverlaySingleLine(_ text: String) -> String {
    String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
}

/// The part of `text` that is shown in `room` points: all of it when it fits, else "…" and its end,
/// with as few characters cut from the start as possible (found by halving, as on Windows). A
/// character here is a grapheme cluster, so an emoji sequence, a flag, a surrogate pair or a letter
/// with its combining marks is never cut apart (Windows only keeps surrogate pairs whole).
func voiceOverlayFittedTail(_ text: String, room: CGFloat, width: (String) -> CGFloat) -> String {
    if width(text) <= room { return text }
    let characters = Array(text)
    func tail(_ cut: Int) -> String { "\u{2026}" + String(characters[cut...]) }
    var low = 1, high = characters.count
    while low < high {
        let middle = (low + high) / 2
        if width(tail(middle)) > room { low = middle + 1 } else { high = middle }
    }
    return tail(low)
}
