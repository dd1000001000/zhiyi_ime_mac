// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The words of the voice bar and the cut of a long text while speaking. No AppKit.
//
// The strings are those of the voice.bar_* keys of data/ui.*.json, as on Windows
// (server/src/voice_bar_text.cc). "Microphone access is off" names the page of this system,
// "no voice plugin here" names what refuses one on macOS (no switch allows it there: SessionEntry::may_use_plugins),
// and the permission and secure input messages are new. A test compares the others with the files.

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
    case ownVoiceNotFound
    case shortened
    case microphoneAsk
    case secureInput
}

struct VoiceOverlayStrings: Sendable {
    var recognizing: String
    var messages: [String]  // VoiceOverlayMessage order
    /// Appended to `recognizing` while a plugin recognizes: {0} the seconds waited, {1} its name.
    var pluginWait: String
    /// The recording ends by itself in {0} seconds.
    var timeLeft: String

    func text(for message: VoiceOverlayMessage) -> String { messages[Int(message.rawValue)] }

    func waitingText(seconds: Int, name: String) -> String {
        // The name last: a "{0}" inside it stays as it is.
        pluginWait.replacingOccurrences(of: "{0}", with: String(seconds))
            .replacingOccurrences(of: "{1}", with: name)
    }

    func timeLeftText(seconds: Int) -> String {
        timeLeft.replacingOccurrences(of: "{0}", with: String(seconds))
    }

    static let chinese = VoiceOverlayStrings(
        recognizing: "正在识别",
        messages: [
            "没有检测到人声", "没有识别出文字", "没有找到麦克风",
            "麦克风权限已关闭（系统设置 > 隐私与安全性 > 麦克风）",
            "麦克风无法使用", "请先在设置中下载语音模型", "语音输入未开启（设置 > 语音输入）",
            "请重启这个程序后再使用语音输入", "语音识别失败",
            "语音插件还不能用，请到设置里检查", "语音插件还在加载，请稍后再说", "语音插件出错了",
            "语音插件没有及时返回", "密码框、终端和认不出的程序里不能用语音插件",
            "语音插件的设置改了，这一段已取消", "插件不支持该语言，请在设置里换一种识别语言",
            "没有听到你的声音，可以在设置里重录声音样本",
            "说得太长，只打出了前面一段",
            "请允许使用麦克风，然后再按一次语音输入快捷键",
            "安全输入（如密码框）时不能使用语音输入",
        ],
        pluginWait: " {0} 秒 · {1} · Esc 取消",
        timeLeft: "还剩 {0} 秒")

    static let english = VoiceOverlayStrings(
        recognizing: "Recognizing",
        messages: [
            "No speech detected", "No text recognized", "No microphone found",
            "Microphone access is off (System Settings > Privacy & Security > Microphone)",
            "The microphone cannot be used", "Download the voice model in Settings first",
            "Voice input is off (Settings > Voice input)",
            "Restart this program to use voice input", "Speech recognition failed",
            "The voice plugin is not ready. Check it in Settings",
            "The voice plugin is still loading. Try again shortly", "The voice plugin failed",
            "The voice plugin did not answer in time",
            "Voice plugins are not used in password fields, terminals or unknown programs",
            "The voice plugin settings changed; this recording was cancelled",
            "The plugin does not support this language. Choose another recognition language in Settings",
            "Your voice was not heard. You can record the sample again in Settings",
            "Too long, only the beginning was typed",
            "Allow microphone access, then press the voice input shortcut again",
            "Voice input is off during secure input (such as a password field)",
        ],
        pluginWait: " {0} s · {1} · Esc cancels",
        timeLeft: "{0} s left")

    /// data/ui.zh-TW.json (Windows 1.9.0 voice_bar_text("zh-TW")), with this system's pages named
    /// as in `chinese`.
    static let traditional = VoiceOverlayStrings(
        recognizing: "正在辨識",
        messages: [
            "沒有偵測到人聲", "沒有辨識出文字", "沒有找到麥克風",
            "麥克風權限已關閉（系統設定 > 隱私權與安全性 > 麥克風）",
            "麥克風無法使用", "請先在設定中下載語音模型", "語音輸入未開啟（設定 > 語音輸入）",
            "請重新啟動這個程式後再使用語音輸入", "語音辨識失敗",
            "語音外掛還不能用，請到設定裡檢查", "語音外掛還在載入，請稍後再說", "語音外掛出錯了",
            "語音外掛沒有及時回應", "密碼框、終端機和認不出的程式裡不能用語音外掛",
            "語音外掛的設定改了，這一段已取消", "外掛不支援該語言，請在設定裡換一種辨識語言",
            "沒有聽到你的聲音，可以在設定裡重錄聲音樣本",
            "說得太長，只打出了前面一段",
            "請允許使用麥克風，然後再按一次語音輸入快捷鍵",
            "安全輸入（如密碼框）時不能使用語音輸入",
        ],
        pluginWait: " {0} 秒 · {1} · Esc 取消",
        timeLeft: "還剩 {0} 秒")

    static func of(_ language: VoiceOverlayLanguage) -> VoiceOverlayStrings {
        switch language {
        case .simplified: return .chinese
        case .traditional: return .traditional
        case .english: return .english
        }
    }
}

/// The string table of the bar: cxxime::ime_ui_table (shared/include/cxxime/ui_language.h),
/// "zh-CN", "zh-TW" or "en-US".
enum VoiceOverlayLanguage: Equatable, Sendable {
    case simplified, traditional, english

    /// The CoreText language of the text (Chinese glyph forms for Chinese text, whatever the
    /// system's other languages are); nil for English.
    var textLanguage: String? {
        switch self {
        case .simplified: return "zh-Hans"
        case .traditional: return "zh-Hant"
        case .english: return nil
        }
    }
}

/// ime_ui_table of the Windows window: ui.language when it names Chinese or English, else the
/// system's language (`systemLocale`, as Locale.preferredLanguages gives it: "zh-Hant-TW").
/// Traditional for zh-TW, zh-HK, zh-MO and zh-Hant (ui_table_for_locale), Simplified for any other
/// Chinese, English for the rest.
func voiceOverlayLanguage(uiLanguage: String, systemLocale: String) -> VoiceOverlayLanguage {
    let code = uiLanguage.hasPrefix("zh") || uiLanguage.hasPrefix("en") ? uiLanguage : systemLocale
    guard code == "zh" || code.hasPrefix("zh-") else { return .english }
    for traditional in ["zh-TW", "zh-HK", "zh-MO", "zh-Hant"] where code.hasPrefix(traditional) {
        return .traditional
    }
    return .simplified
}

/// english_ui of the Windows window: ui.language, else the system's language.
func voiceOverlayUsesEnglish(uiLanguage: String, systemPrefersChinese: Bool) -> Bool {
    voiceOverlayLanguage(uiLanguage: uiLanguage, systemLocale: systemPrefersChinese ? "zh-Hans" : "en") == .english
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

/// All of `text` when it fits `room`, else its start and its end around "…", with as few characters
/// (grapheme clusters) cut as possible: of "⚠ plugin: why" both the name and the reason stay.
func voiceOverlayFittedMiddle(_ text: String, room: CGFloat, width: (String) -> CGFloat) -> String {
    if width(text) <= room { return text }
    let characters = Array(text)
    func around(_ kept: Int) -> String {
        String(characters[..<((kept + 1) / 2)]) + "\u{2026}" + String(characters[(characters.count - kept / 2)...])
    }
    var low = 0, high = max(characters.count - 1, 0)
    while low < high {
        let middle = (low + high + 1) / 2
        if width(around(middle)) > room { high = middle - 1 } else { low = middle }
    }
    return around(low)
}
