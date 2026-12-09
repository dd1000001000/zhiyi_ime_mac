// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What is said about an engine that did not start: the text of the message boxes of the Windows
// server (server/src/server_app.cc, ServerApp::initialize and config_failure_message), which name
// the step that failed, the files it read and the error code. Besides the short notice by the caret
// ("failed to start"), which has room for none of that. The Windows boxes are in Chinese (their
// folder labels and the settings writer's line in English); the English text here is for a system
// whose first language is not Chinese.

import Foundation

/// ZYBStartStep (ZhiyiBridge.h); the raw values are the same.
enum StartStep: Int, Sendable {
    case other = 0
    case defaultConfig = 1
    case userConfig = 2
    case themes = 3
    case config = 4
    case engine = 5
    case configWriter = 6
}

struct StartFailure: Equatable, Sendable {
    var step = StartStep.other
    var errorCode = 0
    /// In the order of ZYBStartPathsErrorKey.
    var paths: [String] = []
    /// The bridge's own sentence, for a failure Windows has no box for.
    var reason = ""
    /// `reason` in Chinese (`chinese(reason:)`); empty: there is none, `reason` is shown.
    var chineseReason = ""

    /// The Chinese of the sentences the bridge has for a failure of the step `other`
    /// (mac/bridge/ZYBService.mm, ZYBCore.mm). A sentence not listed here follows a Chinese line.
    static func chinese(reason: String) -> String {
        switch reason {
        case "The service is already running.":
            return "输入引擎服务已经在运行。"
        case "Another service is running in this process.":
            return "本进程中已有另一个输入引擎服务在运行。"
        case "The engine service of this object has already been started.":
            return "这个输入引擎服务已经启动过。"
        case "The data folder or the user data folder is not set.":
            return "没有设置数据文件夹或用户数据文件夹。"
        case "The user data folder cannot be created.":
            return "无法创建用户数据文件夹。"
        case "The save worker did not start.":
            return "后台保存线程未能启动。"
        case "The service failed to start (internal error).":
            return "输入引擎启动失败（内部错误）。"
        default:
            return "输入引擎启动失败。\n\n" + reason
        }
    }

    func message(chinese: Bool) -> String {
        switch step {
        case .defaultConfig:
            return settingsMessage(chinese ? "默认配置加载失败。" : "Failed to load the default settings.",
                                   chinese: chinese)
        case .userConfig:
            return settingsMessage(chinese ? "用户配置加载失败。" : "Failed to load the user settings.",
                                   chinese: chinese)
        case .themes:
            return settingsMessage(
                chinese ? "主题配置加载失败。请检查 themes.json 的格式和主题内容。"
                        : "Failed to load the themes. Check the format and the themes of themes.json.",
                chinese: chinese)
        case .config:
            return settingsMessage(chinese ? "配置加载失败。" : "Failed to load the settings.",
                                   chinese: chinese)
        case .engine:
            let headline = chinese ? "输入引擎初始化失败。" : "The input engine failed to initialize."
            return headline + "\n" + lines(["Dict: ", "Config: ", "Data dir: ", "User data dir: "])
        case .configWriter:
            return "Failed to start config writer."
        case .other:
            return chinese && !chineseReason.isEmpty ? chineseReason : reason
        }
    }

    private func settingsMessage(_ headline: String, chinese: Bool) -> String {
        let labels = chinese ? ["默认配置: ", "用户配置: ", "主题文件: "]
                             : ["Default settings: ", "User settings: ", "Themes file: "]
        return headline + "\n" + lines(labels) + "\n" + (chinese ? "错误代码: " : "Error code: ")
            + String(errorCode)
    }

    /// A line of each label with its path, after an empty line.
    private func lines(_ labels: [String]) -> String {
        zip(labels, paths).reduce("") { $0 + "\n" + $1.0 + $1.1 }
    }
}

/// Says a failed start once: a start is tried again every few seconds while the user types, and
/// the same box must not come each time. Another reason, or a failure after a start that worked,
/// is said again.
@MainActor
final class StartFailureReporter {
    private var said: StartFailure?
    private let present: @MainActor (StartFailure) -> Void

    init(present: @escaping @MainActor (StartFailure) -> Void) {
        self.present = present
    }

    func failed(_ failure: StartFailure) {
        guard failure != said else { return }
        said = failure
        present(failure)
    }

    func started() {
        said = nil
    }
}
