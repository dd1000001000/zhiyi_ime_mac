// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// What is said about an engine that did not start (Adapter/StartFailure.swift): the text of the
// Windows server's message boxes (server/src/server_app.cc), and that a box comes once.

import Foundation

@MainActor
func registerStartFailureTests() {
    typealias T = TestKit

    let settings = ["/d/default.json", "/u/default.json", "/d/themes.json"]

    T.test("start failure: a settings file, as the Windows box words it") {
        let failure = StartFailure(step: .userConfig, errorCode: 13, paths: settings, reason: "unused")
        T.expectEqual(failure.message(chinese: true),
                      "用户配置加载失败。\n\n默认配置: /d/default.json\n用户配置: /u/default.json\n"
                          + "主题文件: /d/themes.json\n错误代码: 13")
        T.expectEqual(failure.message(chinese: false),
                      "Failed to load the user settings.\n\nDefault settings: /d/default.json\n"
                          + "User settings: /u/default.json\nThemes file: /d/themes.json\nError code: 13")
        let headlines: [(StartStep, String)] = [
            (.defaultConfig, "默认配置加载失败。"), (.userConfig, "用户配置加载失败。"),
            (.themes, "主题配置加载失败。请检查 themes.json 的格式和主题内容。"), (.config, "配置加载失败。"),
        ]
        for (step, headline) in headlines {
            let text = StartFailure(step: step, paths: settings).message(chinese: true)
            T.expect(text.hasPrefix(headline + "\n\n默认配置: "), text)
        }
    }

    T.test("start failure: the engine, the settings writer and the rest") {
        let engine = StartFailure(step: .engine, paths: ["/d/pinyin.dict.bin", "/d/default.json", "/d/", "/u/"])
        T.expectEqual(engine.message(chinese: true),
                      "输入引擎初始化失败。\n\nDict: /d/pinyin.dict.bin\nConfig: /d/default.json\n"
                          + "Data dir: /d/\nUser data dir: /u/")
        T.expect(engine.message(chinese: false).hasPrefix("The input engine failed to initialize.\n\nDict: "))
        T.expectEqual(StartFailure(step: .configWriter).message(chinese: true), "Failed to start config writer.")
        T.expectEqual(StartFailure(reason: "The save worker did not start.").message(chinese: true),
                      "The save worker did not start.")
        // The raw values are ZYBStartStep's (ZhiyiBridge.h).
        T.expectEqual([StartStep.other, .defaultConfig, .userConfig, .themes, .config, .engine, .configWriter]
            .map(\.rawValue), [0, 1, 2, 3, 4, 5, 6])
    }

    T.test("start failure: a failure with no Windows box is said in Chinese on a Chinese system") {
        let sentences = [
            "The service is already running.",
            "Another service is running in this process.",
            "The engine service of this object has already been started.",
            "The data folder or the user data folder is not set.",
            "The user data folder cannot be created.",
            "The save worker did not start.",
            "The service failed to start (internal error).",
        ]
        // They are the bridge's, word for word.
        let bridge = ["mac/bridge/ZYBCore.mm", "mac/bridge/ZYBService.mm"].map {
            (try? String(contentsOfFile: TestKit.repositoryRoot + "/" + $0, encoding: .utf8)) ?? ""
        }.joined()
        let unknown = StartFailure.chinese(reason: "")
        var translations = Set<String>()
        for sentence in sentences {
            T.expect(bridge.contains("\"\(sentence)\""), "not a sentence of the bridge: \(sentence)")
            let chinese = StartFailure.chinese(reason: sentence)
            T.expect(!chinese.hasPrefix(unknown) && !chinese.contains(sentence), chinese)
            translations.insert(chinese)
            let failure = StartFailure(reason: sentence, chineseReason: chinese)
            T.expectEqual(failure.message(chinese: true), chinese)
            T.expectEqual(failure.message(chinese: false), sentence)
        }
        T.expectEqual(translations.count, sentences.count, "each says its own")
        // A sentence added later still comes after a Chinese line.
        T.expectEqual(StartFailure.chinese(reason: "Something new."), "输入引擎启动失败。\n\nSomething new.")
    }

    T.test("start failure: said once, again for another reason or after a start that worked") {
        var said: [StartFailure] = []
        let reporter = StartFailureReporter { said.append($0) }
        let first = StartFailure(step: .engine, paths: ["/d/pinyin.dict.bin"])
        let other = StartFailure(step: .userConfig, errorCode: 1, paths: settings)
        reporter.failed(first)
        reporter.failed(first)  // the retry a few seconds later
        T.expectEqual(said, [first])
        reporter.failed(other)
        T.expectEqual(said, [first, other])
        reporter.started()
        reporter.failed(other)
        T.expectEqual(said, [first, other, other])
    }
}
