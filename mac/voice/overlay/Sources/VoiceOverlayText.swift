// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The words of the voice bar and the cut of a long text while speaking. No AppKit.
//
// The strings are those of the voice.bar_* keys of data/ui.*.json, as on Windows
// (server/src/voice_bar_text.cc). "Microphone access is off" names the page of this system, and the
// permission and secure input messages are new. A test compares the others with the files.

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
    case pluginNotReady
    case pluginLoading
    case pluginFailed
    case pluginTimeout
    case pluginPrivate
    case pluginSettingsChanged
    case pluginLanguage
    case microphoneAsk
    case secureInput
}

struct VoiceOverlayStrings: Sendable {
    var recognizing: String
    var messages: [String]  // VoiceOverlayMessage order
    /// Appended to `recognizing` while a plugin recognizes: {0} the seconds waited, {1} its name.
    var pluginWait: String

    func text(for message: VoiceOverlayMessage) -> String { messages[Int(message.rawValue)] }

    func waitingText(seconds: Int, name: String) -> String {
        // The name last: a "{0}" inside it stays as it is.
        pluginWait.replacingOccurrences(of: "{0}", with: String(seconds))
            .replacingOccurrences(of: "{1}", with: name)
    }

    static let chinese = VoiceOverlayStrings(
        recognizing: "正在识别",
        messages: [
            "没有检测到人声", "没有识别出文字", "没有找到麦克风",
            "麦克风权限已关闭（系统设置 > 隐私与安全性 > 麦克风）",
            "麦克风无法使用", "请先在设置中下载语音模型", "语音输入未开启（设置 >“模型”页 >“语音”）",
            "请重启这个程序后再使用语音输入", "语音识别失败",
            "语音插件还不能用，请到设置里检查", "语音插件还在加载，请稍后再说", "语音插件出错了",
            "语音插件没有及时返回", "这里不能使用语音插件（密码框，或还不知道是什么输入框）",
            "语音插件的设置改了，这一段已取消", "插件不支持该语言，请在设置里换一种识别语言",
            "请允许使用麦克风，然后再按一次语音输入快捷键",
            "安全输入（如密码框）时不能使用语音输入",
        ],
        pluginWait: " {0} 秒 · {1} · Esc 取消")

    static let english = VoiceOverlayStrings(
        recognizing: "Recognizing",
        messages: [
            "No speech detected", "No text recognized", "No microphone found",
            "Microphone access is off (System Settings > Privacy & Security > Microphone)",
            "The microphone cannot be used", "Download the voice model in Settings first",
            "Voice input is off (Settings > Models > Voice)",
            "Restart this program to use voice input", "Speech recognition failed",
            "The voice plugin is not ready. Check it in Settings",
            "The voice plugin is still loading. Try again shortly", "The voice plugin failed",
            "The voice plugin did not answer in time",
            "Voice plugins are not used here (a password field, or the field is not known yet)",
            "The voice plugin settings changed; this recording was cancelled",
            "The plugin does not support this language. Choose another recognition language in Settings",
            "Allow microphone access, then press the voice input shortcut again",
            "Voice input is off during secure input (such as a password field)",
        ],
        pluginWait: " {0} s · {1} · Esc cancels")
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

/// The characters of a plugin's name that are shown (as on Windows).
let voiceOverlayPluginNameLimit = 40

/// "Recognizing 3 s · name · Esc cancels", the name cut at its end until the line fits `room`.
func voiceOverlayRecognizingLabel(_ strings: VoiceOverlayStrings, seconds: Int, name: String, room: CGFloat,
                                  width: (String) -> CGFloat) -> String {
    var shown = String(voiceOverlaySingleLine(name).prefix(voiceOverlayPluginNameLimit))
    func label(_ name: String) -> String { strings.recognizing + strings.waitingText(seconds: seconds, name: name) }
    if width(label(shown)) <= room { return label(shown) }
    while !shown.isEmpty {
        shown.removeLast()
        if width(label(shown + "\u{2026}")) <= room { break }
    }
    return label(shown + "\u{2026}")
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
