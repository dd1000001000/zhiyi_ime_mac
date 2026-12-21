// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The input method this settings program is inside of
// (<input method>.app/Contents/Helpers/ZhiyiSettings.app, mac/package/build_app.sh), for two
// things the control channel cannot answer:
//
//  * whether the app was packaged with the context recommendation model (the General page greys its
//    switches without it), by the rule the engine uses to find it (engine/src/laya_rerank.cc
//    missing_model_file);
//  * starting the input method when nothing answers: InputMethodStarter
//    asks the system to open that app, as the input method opens this program (mac/ime/App/Menu.swift).
//    What opens it and what says it runs are closures (NSWorkspace in SettingsApp.swift), so the
//    tests start nothing.

import Combine
import Foundation

struct InputMethodHost: Equatable, Sendable {
    /// The input method's bundle.
    var url: URL
    var bundleIdentifier: String
    /// The control channel it serves (its Info.plist's ZhiyiControlChannel).
    var channel: String

    static let settingsIdentifierSuffix = ".settings"
    /// kOneGraphFiles of engine/src/laya/reranker.cpp.
    static let oneGraphModelFiles = ["laya.feather.onnx", "laya.one.next.slim.onnx", "laya.one.next.w8.onnx",
                                     "laya.one.w4.onnx", "laya.one.fused.int8g.onnx", "laya.one.int8g.onnx"]
    /// The defaults of LayaConfig (engine/include/cxxime/config.h).
    static let defaultModelDirectory = "laya"
    static let defaultWholeGraph = "laya.int8g.onnx"

    /// The folder of the dictionaries of the input method at `app` (its bundle):
    /// Contents/Resources/<ZhiyiDataSubdir of its Info.plist>, as the input method finds it
    /// (mac/ime/App/Identity.swift bundledDataDirectory); "data" (mac/package/product.env) when the
    /// key is missing or empty.
    static func dataDirectory(ofInputMethodAt app: URL) -> URL {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist"))
        let named = info?["ZhiyiDataSubdir"] as? String
        let subdirectory = named.flatMap { $0.isEmpty ? nil : $0 } ?? defaultDataSubdirectory
        return contents.appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent(subdirectory, isDirectory: true)
    }

    /// DATA_SUBDIR of mac/package/product.env.
    static let defaultDataSubdirectory = "data"

    /// The input method around the settings program at `settingsBundle`, or nil when it is not
    /// inside one (a build directory, a copy): the path, the identifier that goes with this
    /// program's and the InputMethodKit key must all say so.
    static func locate(settingsBundle: URL, settingsIdentifier: String?) -> InputMethodHost? {
        let app = settingsBundle.resolvingSymlinksInPath().standardizedFileURL
        let helpers = app.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let host = contents.deletingLastPathComponent()
        guard app.pathExtension == "app", helpers.lastPathComponent == "Helpers",
              contents.lastPathComponent == "Contents", host.pathExtension == "app",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              info["CFBundlePackageType"] as? String == "APPL",
              let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty,
              settingsIdentifier == identifier + settingsIdentifierSuffix,
              let connection = info["InputMethodConnectionName"] as? String, !connection.isEmpty else { return nil }
        return InputMethodHost(url: host, bundleIdentifier: identifier, channel: info["ZhiyiControlChannel"] as? String ?? "")
    }

    /// Whether the app has what the engine needs to load the model the configuration names:
    /// tokenizer.json, the whole graph or a one graph with its vocabulary, and ONNX Runtime.
    /// An empty or missing name is the engine's default.
    func hasContextModel(modelDirectory: String?, wholeGraph: String?) -> Bool {
        func named(_ value: String?, or fallback: String) -> String {
            guard let value, !value.isEmpty else { return fallback }
            return value
        }
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let directory = named(modelDirectory, or: Self.defaultModelDirectory)
        let model = directory.hasPrefix("/") ? URL(fileURLWithPath: directory, isDirectory: true)
            : contents.appendingPathComponent("Resources", isDirectory: true).appendingPathComponent(directory, isDirectory: true)
        func isFile(_ url: URL) -> Bool {
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        }
        func has(_ name: String) -> Bool { isFile(model.appendingPathComponent(name)) }
        guard has("tokenizer.json"),
              has(named(wholeGraph, or: Self.defaultWholeGraph))
                || (Self.oneGraphModelFiles.contains(where: has) && has("unified_vocab.json")) else { return false }
        return isFile(contents.appendingPathComponent("Frameworks/libonnxruntime.dylib"))
    }
}

/// "Start the Input Method" of the "not running" pane.
@MainActor
final class InputMethodStarter: ObservableObject {
    enum State: Equatable {
        case idle
        /// A process of it exists and does not answer: nothing is started.
        case alreadyRunning
        case starting
        /// The system did not open it.
        case failed(String)
        /// Opened, and the window still has no answer.
        case noAnswer
    }

    @Published private(set) var state: State = .idle
    let host: InputMethodHost
    private let isRunning: @MainActor () -> Bool
    /// Opens the app at the URL; the error's text, or nil.
    private let open: @MainActor (URL) async -> String?
    /// How long the input method may take to answer before the pane says it did not. The window
    /// connects by itself (ConfigModel.receive), which takes the pane away.
    private let answerTime: @MainActor () async -> Void

    init(host: InputMethodHost, isRunning: @escaping @MainActor () -> Bool,
         open: @escaping @MainActor (URL) async -> String?,
         answerTime: @escaping @MainActor () async -> Void = { try? await Task.sleep(nanoseconds: 10_000_000_000) }) {
        self.host = host
        self.isRunning = isRunning
        self.open = open
        self.answerTime = answerTime
    }

    /// The starter of the input method around this program, or nil when there is none to offer:
    /// not inside an input method, or the window was told to talk to another channel or socket
    /// than the one that input method serves.
    nonisolated static func host(for arguments: [String], settingsBundle: URL, settingsIdentifier: String?,
                     channel: String?) -> InputMethodHost? {
        guard !arguments.contains("--control-socket"), !arguments.contains("--channel"),
              let host = InputMethodHost.locate(settingsBundle: settingsBundle, settingsIdentifier: settingsIdentifier),
              let channel, !channel.isEmpty, host.channel == channel else { return nil }
        return host
    }

    var canStart: Bool { state != .starting }

    func start() async {
        guard canStart else { return }
        if isRunning() {
            state = .alreadyRunning
            return
        }
        state = .starting
        if let error = await open(host.url) {
            state = .failed(error)
            return
        }
        await answerTime()
        state = .noAnswer
    }

    /// What the pane says under the button; nil when nothing.
    var message: ErrorMessage? {
        switch state {
        case .idle: return nil
        case .alreadyRunning: return ErrorMessage(key: "mac.not_running.already_running")
        case .starting: return ErrorMessage(key: "mac.not_running.starting")
        case let .failed(error): return ErrorMessage(key: "mac.not_running.start_failed", args: [error])
        case .noAnswer: return ErrorMessage(key: "mac.not_running.no_answer")
        }
    }
}
