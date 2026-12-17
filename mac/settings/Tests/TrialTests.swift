// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The trial runs of the translation model and of SenseVoice (settings/editor_translator.cc,
// editor_voice_panel.cc): when the pages' controllers make one and what they do with its result,
// against answers the test gives; and the two clients against stand-ins for llama-server and
// zhiyi-asr-worker (Tests/interop/, built by build_settings.sh). No model, no microphone.

import Darwin
import Foundation

/// The trials the controllers are given: what they were asked, and the answers, held back while
/// `held`.
private final class ScriptedTrials: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    private var translator = TranslatorTrial(works: true)
    private var milliseconds = 1.0
    private var holding = false

    var translatorCalls: [[String]] { lock.withLock { calls.filter { $0[0] == "translator" } } }
    var speechCalls: [[String]] { lock.withLock { calls.filter { $0[0] == "speech" } } }
    func answer(_ value: TranslatorTrial) { lock.withLock { translator = value } }
    func answer(milliseconds value: Double) { lock.withLock { milliseconds = value } }
    func hold(_ value: Bool) { lock.withLock { holding = value } }

    private func wait() async {
        while lock.withLock({ holding }) { try? await Task.sleep(nanoseconds: 1_000_000) }
    }

    var trials: ModelTrials {
        var trials = ModelTrials()
        trials.translator = { [self] model, prompt, device in
            lock.withLock { calls.append(["translator", model.lastPathComponent, prompt, device]) }
            await wait()
            return lock.withLock { translator }
        }
        trials.speech = { [self] model, tokens in
            lock.withLock { calls.append(["speech", model.lastPathComponent, tokens.lastPathComponent]) }
            await wait()
            return lock.withLock { milliseconds }
        }
        return trials
    }
}

/// The two pages' controllers in the app's order, over a data folder and a release of their own.
@MainActor
private final class TrialBench {
    let fixture: Fixture
    let release = TestRelease()
    let data = PackFolder()
    let scripted = ScriptedTrials()
    let packs: PackController
    let learning: LearningController
    let voice: VoiceController
    var model: ConfigModel { fixture.model }

    private init(fixture: Fixture, trials: Bool) {
        self.fixture = fixture
        packs = PackController(folder: data, application: PackApplication(), appVersion: "1.7.4", trust: release.trust)
        packs.downloader.retryDelay = .milliseconds(1)
        packs.downloader.idleTimeout = 5
        learning = LearningController(model: fixture.model, packs: packs, hasTranslator: true,
                                      trials: trials ? scripted.trials : .none)
        voice = VoiceController(model: fixture.model, packs: packs, available: true,
                                trials: trials ? scripted.trials : .none)
    }

    deinit { release.server.stop() }

    static func make(translator: Bool = true, trials: Bool = true, voiceModel: String = "sensevoice") async -> TrialBench {
        let document = ConfigSchema.defaultDocument().setting(["voice", "model"], to: .string(voiceModel))
        let bench = TrialBench(fixture: await Fixture.make(initial: document), trials: trials)
        if translator {
            let folder = bench.data.current.appendingPathComponent("translator", isDirectory: true)
            writeData(Data("model".utf8), to: folder.appendingPathComponent("v5/m.gguf"))
            writeData(Data(#"{"version":5,"dir":"v5","model":"m.gguf","prompt":"zhiyi-mt-1"}"#.utf8),
                      to: folder.appendingPathComponent("translator.json"))
        }
        await bench.packs.load()
        return bench
    }

    func publishVoice(_ kind: VoiceModelKind) {
        let files = voiceFiles(kind, size: 100)
        release.publish(voiceManifest(version: 2, files: files.map { packFile($0.0, $0.1) }), at: "voice/" + kind.manifestName)
        for (name, bytes) in files { release.server.put("voice/" + name, bytes) }
    }

    func on() -> Bool { model.bool("learning.translator") }
    func turnOn() { TestKit.expectEqual(model.request("learning.translator", .bool(true)), .done) }
    func tried() async { await learning.trial?.value }
}

private func key(_ text: LocalText?) -> String { text?.key ?? "(none)" }

@MainActor
func registerTrialTests() {
    func source(_ path: String) -> String { readText(TestKit.repositoryRoot + "/" + path) }

    TestKit.test("trial: turning the translator on, or choosing another device, tries it as Windows does") {
        let bench = await TrialBench.make()
        bench.scripted.hold(true)
        bench.scripted.answer(TranslatorTrial(works: true, deviceMs: 40, cpuMs: 90))
        bench.turnOn()
        // While it is tried the card says so, and its controls wait (show_translator_state).
        TestKit.expect(bench.learning.testing)
        TestKit.expectEqual(key(bench.learning.translatorStatus), "learning.translator_testing")
        TestKit.expectEqual(key(bench.learning.translatorHint), "learning.translator_hint")
        TestKit.expect(!bench.model.translatorCheck())
        TestKit.expect(!bench.model.isEnabled("learning.translator_device"))
        TestKit.expect(!bench.learning.canPressTranslator && !bench.learning.canImport
                       && !bench.learning.canRemoveTranslator)
        bench.scripted.hold(false)
        await bench.tried()
        TestKit.expectEqual(bench.scripted.translatorCalls, [["translator", "m.gguf", "zhiyi-mt-1", "metal"]])
        TestKit.expect(!bench.learning.testing && bench.on())
        TestKit.expect(bench.model.isEnabled("learning.translator_device") && bench.learning.canRemoveTranslator)
        TestKit.expectEqual(bench.learning.translatorHint,
                            .key("learning.translator_speed", args: ["40", "90"]))
        TestKit.expect(bench.packs.notice == nil)

        // The CPU is not timed against itself: the card says what it usually says.
        bench.scripted.answer(TranslatorTrial(works: true))
        TestKit.expectEqual(bench.model.request("learning.translator_device", .string("cpu")), .done)
        await bench.tried()
        TestKit.expectEqual(bench.scripted.translatorCalls.last?.last, "cpu")
        TestKit.expectEqual(key(bench.learning.translatorHint), "learning.translator_hint")

        bench.scripted.answer(TranslatorTrial(works: true, deviceMs: 90, cpuMs: 40))
        _ = bench.model.request("learning.translator_device", .string("metal"))
        await bench.tried()
        TestKit.expectEqual(bench.learning.translatorHint, .key("learning.translator_slower", args: ["90", "40"]))
        TestKit.expectEqual(bench.scripted.translatorCalls.count, 3)
    }

    TestKit.test("trial: a translator that does not translate is turned off and the page says so") {
        let bench = await TrialBench.make()
        bench.scripted.answer(TranslatorTrial(works: false))
        bench.turnOn()
        await bench.tried()
        TestKit.expect(!bench.on())
        TestKit.expectEqual(bench.packs.notice?.text, .key("learning.translator_card_failed"))
        await bench.fixture.settle()
        TestKit.expectEqual(await bench.fixture.backend.config.value(at: ["learning", "translator"]), .bool(false))
    }

    TestKit.test("trial: only the user's own switch and device choice try the translator") {
        let bench = await TrialBench.make()
        // The device while the model is off; a change made elsewhere; one the program makes.
        _ = bench.model.set("learning.translator_device", .string("cpu"))
        bench.model.receive(external: ConfigSchema.defaultDocument()
            .setting(["learning", "translator"], to: .bool(true))
            .setting(["learning", "translator_device"], to: .string("metal")))
        TestKit.expect(bench.on())
        bench.model.set("learning.translator", .bool(false))
        // Off, and what is chosen already.
        _ = bench.model.request("learning.translator", .bool(false))
        _ = bench.model.request("learning.translator_device", .string("metal"))
        TestKit.expect(!bench.learning.testing)
        TestKit.expect(bench.scripted.translatorCalls.isEmpty, "\(bench.scripted.translatorCalls)")

        // Without a model, and without the program, nothing is tried and nothing is turned off.
        let empty = await TrialBench.make(translator: false)
        empty.turnOn()
        let bare = await TrialBench.make(trials: false)
        bare.turnOn()
        TestKit.expect(!empty.learning.testing && !bare.learning.testing && bare.on())
        TestKit.expect(empty.scripted.translatorCalls.isEmpty && bare.scripted.translatorCalls.isEmpty)
    }

    // Windows 1.8.2 (R5): a download does not turn the translator on, so nothing is tried then; an
    // update of the model in use is tried on its device.
    TestKit.test("trial: a downloaded translation model is not turned on; an update of the one in use is tried") {
        let bench = await TrialBench.make(translator: false)
        @MainActor func publish(_ version: Int) {
            let model = testBytes(2000, seed: UInt64(version))
            bench.release.publish(translatorManifest(version: version, model: packFile("m\(version).gguf", model)),
                                  at: "translator/translator.json")
            bench.release.server.put("translator/m\(version).gguf", model)
        }
        publish(6)
        await bench.packs.press(.translator)?.value
        await bench.tried()
        TestKit.expect(!bench.on() && bench.scripted.translatorCalls.isEmpty)
        bench.turnOn()
        await bench.tried()
        TestKit.expectEqual(bench.scripted.translatorCalls, [["translator", "m6.gguf", "zhiyi-mt-1", "metal"]])
        publish(7)
        await bench.packs.press(.translator)?.value
        await bench.packs.press(.translator)?.value
        await bench.tried()
        TestKit.expectEqual(bench.scripted.translatorCalls.last, ["translator", "m7.gguf", "zhiyi-mt-1", "metal"])
        TestKit.expect(bench.on())
    }

    TestKit.test("trial: a downloaded SenseVoice model is tried once; Qwen3-ASR is not") {
        let bench = await TrialBench.make()
        bench.publishVoice(.senseVoice)
        bench.scripted.hold(true)
        bench.scripted.answer(milliseconds: 123.5)
        await bench.packs.press(.voice(.senseVoice))?.value
        TestKit.expect(bench.voice.testing)
        TestKit.expectEqual(key(bench.voice.trialLine), "voice.device_testing")
        // The model's controls wait; voice input can still be turned off (as during a download).
        TestKit.expect(!bench.voice.canPress(.senseVoice) && !bench.voice.canRemove(.senseVoice) && !bench.voice.canImport)
        TestKit.expect(bench.model.isEnabled("voice.enable"))
        bench.scripted.hold(false)
        await bench.voice.trial?.value
        TestKit.expectEqual(bench.scripted.speechCalls, [["speech", "model.int8.onnx", "tokens.txt"]])
        TestKit.expectEqual(bench.voice.trialLine, .key("voice.device_cpu_result", args: ["", "124"]))
        TestKit.expect(!bench.voice.trialFailed && !bench.voice.testing)
        TestKit.expect(bench.model.isEnabled("voice.language") && bench.voice.canRemove(.senseVoice))
        TestKit.expect(!bench.model.bool("voice.enable"), "a download does not turn voice input on (R5)")
        // The other model says nothing of it.
        _ = bench.model.request("voice.model", .string("qwen3-asr"))
        TestKit.expect(bench.voice.trialLine == nil)
        _ = bench.model.request("voice.model", .string("sensevoice"))
        TestKit.expectEqual(key(bench.voice.trialLine), "voice.device_cpu_result")
        bench.packs.askRemove(.voice(.senseVoice))
        await bench.packs.answer(true)?.value
        TestKit.expect(bench.voice.trialLine == nil)

        let qwen = await TrialBench.make(voiceModel: "qwen3-asr")
        qwen.publishVoice(.qwen)
        await qwen.packs.press(.voice(.qwen))?.value
        TestKit.expect(qwen.packs.voices[.qwen]?.installed != nil)
        TestKit.expect(!qwen.voice.testing && qwen.scripted.speechCalls.isEmpty && qwen.voice.trialLine == nil)
    }

    TestKit.test("trial: a voice model that does not run is said so, and voice input stays as it is") {
        let bench = await TrialBench.make()
        bench.publishVoice(.senseVoice)
        bench.scripted.answer(milliseconds: 0)
        await bench.packs.press(.voice(.senseVoice))?.value
        await bench.voice.trial?.value
        TestKit.expectEqual(key(bench.voice.trialLine), "voice.model_failed")
        TestKit.expect(bench.voice.trialFailed && !bench.model.bool("voice.enable"))
        // Choosing a model again says the usual things (show_voice_device).
        _ = bench.model.request("voice.model", .string("qwen3-asr"))
        _ = bench.model.request("voice.model", .string("sensevoice"))
        TestKit.expect(bench.voice.trialLine == nil && !bench.voice.trialFailed)
    }

    TestKit.test("trial: the app tries with the programs of the input method around it, and the pages show it") {
        let none = ModelTrials.programs(of: PackApplication())
        TestKit.expect(none.translator == nil && none.speech == nil)
        TestKit.expect(source("mac/settings/Sources/App/SettingsApp.swift").contains("trials: ModelTrials.programs(of: application)"))
        let learning = source("mac/settings/Sources/App/LearningViews.swift")
        TestKit.expect(learning.contains("learning.translatorStatus.resolve") && learning.contains("learning.translatorHint.resolve"))
        TestKit.expect(source("mac/settings/Sources/App/VoiceViews.swift").contains("voice.trialLine"))
        // Nothing of the trials records.
        for name in ["ModelTrials", "SpeechTrial", "TranslatorTrial"] {
            let text = source("mac/settings/Sources/Core/\(name).swift")
            TestKit.expect(!text.isEmpty)
            for word in ["AVFoundation", "AVFAudio", "AVCapture", "AVAudio", "AudioQueue", "CoreAudio", "AudioUnit"] {
                TestKit.expect(!text.contains(word), "\(name) mentions \(word)")
            }
        }
    }

    TestKit.test("trial: the words and the cleaning of the answers are the Windows program's and the engine's") {
        let windows = source("settings/editor_translator.cc")
        let rows = allMatches(#"\{("[^\n{}]*", "[^\n{}]*")\},"#, in: windows).map { row in
            allMatches(#""([^"]+)""#, in: row[1]).map { $0[1] }
        }.filter { $0.count == 7 }
        TestKit.expectEqual(rows, TranslatorTrial.pages)
        TestKit.expect(source("engine/src/voice_recognizer.cc").contains("seed = seed * 1664525u + 1013904223u;"))
        TestKit.expectEqual(TranslatorTrial.clean("\n  \"Hello\" \r\nmore", source: "你好"), "Hello")
        TestKit.expectEqual(TranslatorTrial.clean("“hi”", source: "你好"), "hi")
        TestKit.expectEqual(TranslatorTrial.clean("「a\tb」", source: "x"), "a b")
        TestKit.expectEqual(TranslatorTrial.clean("HELLO", source: "hello"), "")
        TestKit.expectEqual(TranslatorTrial.clean(" \n ", source: "x"), "")
        TestKit.expectEqual(TranslatorTrial.clean(String(repeating: "é", count: 100), source: "x"),
                            String(repeating: "é", count: 60))
        TestKit.expectEqual(TranslatorTrial.clean("a" + String(repeating: "é", count: 100), source: "x"),
                            "a" + String(repeating: "é", count: 59))
    }
}

/// The lines a stand-in logged for the model file `model`.
private func logged(_ model: URL) -> [String] {
    readText(model.path + ".log").split(separator: "\n").map(String.init)
}

private func modelFile(_ mode: String) -> URL {
    let url = makeTemporaryDirectory("trial").appendingPathComponent("model.bin")
    writeData(Data(mode.utf8), to: url)
    return url
}

private func isGone(_ pid: String?) -> Bool {
    guard let pid = pid.flatMap({ pid_t($0) }) else { return false }
    return kill(pid, 0) != 0 && errno == ESRCH
}

/// The clients themselves, against the stand-ins.
@MainActor
func registerTrialProgramTests(llama: String, worker: String) {
    let server = URL(fileURLWithPath: llama)
    let recognizer = URL(fileURLWithPath: worker)
    @Sendable func translate(_ model: URL, _ device: String, prompt: String = "zhiyi-mt-1",
                             limits: TranslatorTrial.Limits = .init(start: 10, warmup: 10, page: 10)) async -> TranslatorTrial {
        await trialThread { TranslatorTrial.run(server: server, model: model, prompt: prompt, device: device, limits: limits) }
    }
    func ended(_ log: [String]) -> Bool {
        let pids = log.filter { $0.hasPrefix("environment ") }.map { $0.components(separatedBy: "pid=").last }
        return !pids.isEmpty && pids.allSatisfy(isGone)
    }

    TestKit.test("trial program: llama-server is started and asked as the input method does it, then ended") {
        let model = modelFile("slowmetal")
        let result = await translate(model, "metal")
        TestKit.expect(result.works)
        TestKit.expect(result.deviceMs >= 300 && result.cpuMs >= 1 && result.deviceMs > result.cpuMs, "\(result)")
        let log = logged(model)
        let starts = log.filter { $0.hasPrefix("start ") }
        TestKit.expectEqual(starts.count, 2)
        let threads = max(1, min(4, ProcessInfo.processInfo.processorCount / 2))
        for (start, device) in zip(starts, ["MTL0 -ngl 99", "none -ngl 0 -t \(threads)"]) {
            let pattern = "^start -m \(NSRegularExpression.escapedPattern(for: model.path)) --device \(device) -np 10 -c 5120 "
                + "--cache-ram 0 --host 127\\.0\\.0\\.1 --port [0-9]+ --no-webui --offline --log-disable$"
            TestKit.expect(firstMatch(pattern, in: start) != nil, start)
        }
        TestKit.expectEqual(log.filter { $0.hasPrefix("environment key=yes parent=yes") }.count, 2)
        TestKit.expect(!log.contains { $0.contains(" refused ") }, "every request carries the key")
        let requests = log.filter { $0.contains("POST /completion ") }
        // Metal: warm-up 1+3+5+10, the word, three pages of 7. CPU: warm-up 1, the first page as one
        // request, two pages of 7.
        TestKit.expectEqual(requests.count, (19 + 1 + 21) + (1 + 1 + 14))
        TestKit.expectEqual(requests.filter { $0.contains(#""shared_prefix":true"#) }.count, 1)
        TestKit.expect(requests.first?.contains(
            #"Translate the input method candidate into English. Use the context only to pick the meaning. Output only the translation.<|im_end|>\n<|im_start|>user\nChinese: 你好<|im_end|>\n<|im_start|>assistant\n"#) == true,
                       requests.first ?? "")
        TestKit.expect(ended(log), "the servers are gone")
    }

    TestKit.test("trial program: the CPU alone is tried and not timed; a record without a prompt is asked in chat") {
        let model = modelFile("chunked")
        let result = await translate(model, "cpu", prompt: "")
        TestKit.expectEqual(result, TranslatorTrial(works: true))
        let log = logged(model)
        TestKit.expectEqual(log.filter { $0.hasPrefix("start ") }.count, 1)
        TestKit.expectEqual(log.filter { $0.contains("POST /v1/chat/completions ") }.count, 2)  // warm-up and the word
        TestKit.expect(log.contains { $0.contains(#"将以下文本翻译为英语，注意只需要输出翻译后的结果，不要额外解释：\n\n你好"#) })
        TestKit.expect(ended(log))
    }

    TestKit.test("trial program: a server that cannot run the model fails the trial and is not left behind") {
        for (mode, device) in [("exit", "cpu"), ("nometal", "metal"), ("empty", "metal"), ("mute", "cpu")] {
            let model = modelFile(mode)
            let result = await translate(model, device)
            TestKit.expectEqual(result, TranslatorTrial(), mode)
            TestKit.expect(ended(logged(model)), mode)
        }
        let unready = modelFile("unready")
        let began = Date()
        let result = await translate(unready, "cpu", limits: .init(start: 0.5, warmup: 1, page: 1))
        TestKit.expect(!result.works && Date().timeIntervalSince(began) < 5)
        TestKit.expect(ended(logged(unready)))
        let unknown = modelFile("")
        TestKit.expect(!(await translate(unknown, "vulkan:0")).works)
        TestKit.expect(logged(unknown).isEmpty, "nothing is started for a device this Mac does not have")
        let missing = await trialThread {
            TranslatorTrial.run(server: URL(fileURLWithPath: "/private/var/empty/llama-server"), model: unknown,
                                prompt: "", device: "cpu")
        }
        TestKit.expect(!missing.works)
    }

    TestKit.test("trial program: nothing, the key least of all, goes to a listener that is not the server it started") {
        let model = modelFile("elsewhere")
        // The other listener would answer as llama-server does: only who it is can fail the trial.
        let result = await translate(model, "cpu")
        TestKit.expectEqual(result, TranslatorTrial())
        let pid = logged(model).first { $0.hasPrefix("other pid=") }?.components(separatedBy: "=").last
        TestKit.expect(await eventually { isGone(pid) }, "the other listener ends with the stand-in")
        let log = logged(model)
        TestKit.expect(log.contains("other accepted"), "the trial did connect to it: \(log)")
        TestKit.expect(!log.contains { $0.hasPrefix("other heard ") || $0.hasPrefix("request ") }, "\(log)")
        TestKit.expect(ended(log))
    }

    TestKit.test("trial program: the voice model recognizes Windows' sound four times in the worker, on the CPU") {
        let model = modelFile("ok")
        let tokens = model.deletingLastPathComponent().appendingPathComponent("tokens.txt")
        let ms = await trialThread { SpeechTrial.run(worker: recognizer, model: model, tokens: tokens) }
        TestKit.expect(ms >= 0.1 && ms < 5000, "\(ms)")
        let log = logged(model)
        let load = log.first?.split(separator: " ").map(String.init) ?? []
        let threads = max(1, min(4, ProcessInfo.processInfo.processorCount / 2))
        TestKit.expectEqual(Array(load.prefix(4)), ["load", "0", String(threads), "-1"])
        TestKit.expectEqual(Array(load.dropFirst(5)), [model.path, tokens.path])
        TestKit.expectEqual(Array(log.dropFirst()), [48000, 67200, 73600, 80000].map { "transcribe 0 1 \($0) same" })
        TestKit.expect(isGone(load.count > 4 ? load[4] : nil), "the worker is gone")
    }

    TestKit.test("trial program: a worker that cannot load or recognize, or does not answer, gives no time") {
        for (mode, calls) in [("load-fail", 0), ("transcribe-fail", 1), ("hang", 0)] {
            let model = modelFile(mode)
            let began = Date()
            let ms = await trialThread {
                SpeechTrial.run(worker: recognizer, model: model, tokens: model,
                                limits: .init(load: mode == "hang" ? 0.5 : 20, request: 20))
            }
            TestKit.expectEqual(ms, 0, mode)
            let log = logged(model)
            TestKit.expectEqual(log.filter { $0.hasPrefix("transcribe ") }.count, calls, mode)
            let load = log.first?.split(separator: " ").map(String.init) ?? []
            TestKit.expect(isGone(load.count > 4 ? load[4] : nil), mode)
            TestKit.expect(Date().timeIntervalSince(began) < 10, mode)
        }
        let model = modelFile("ok")
        let missing = await trialThread {
            SpeechTrial.run(worker: URL(fileURLWithPath: "/private/var/empty/zhiyi-asr-worker"), model: model, tokens: model)
        }
        TestKit.expectEqual(missing, 0)
    }

    TestKit.test("trial program: the app's trials run the programs of the input method around it") {
        let runtime = modelFile("")
        let trials = ModelTrials.programs(of: PackApplication(translatorServer: server, voiceWorker: recognizer,
                                                              onnxRuntime: runtime))
        let model = modelFile("")
        TestKit.expectEqual(await trials.translator?(model, "zhiyi-mt-1", "cpu"), TranslatorTrial(works: true))
        let speech = modelFile("ok")
        TestKit.expect((await trials.speech?(speech, speech) ?? 0) > 0)
    }
}
