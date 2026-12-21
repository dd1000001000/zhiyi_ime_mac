// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The setup guide (Core/SetupGuide.swift): what the input sources' flags mean, when the window
// opens with the guide, that nothing but a click opens anything and nothing is ever enabled, the
// input method's name, and the guide's privacy switches (App/GuideViews.swift, read as text: the
// views are not built into the tests).

import Foundation

@MainActor
private final class Recorder {
    var state = InputSourceState.notEnabled
    var queries = 0
    var opened: [URL] = []
    var openSucceeds = true

    func controller(memory: any GuideMemory = InMemoryGuideMemory(), withQuery: Bool = true) -> GuideController {
        var query: (@MainActor () -> InputSourceState)?
        if withQuery {
            query = {
                self.queries += 1
                return self.state
            }
        }
        return GuideController(query: query, openPane: { url in
            self.opened.append(url)
            return self.openSucceeds
        }, memory: memory)
    }
}

@MainActor
func registerGuideTests() {
    func source(_ path: String) -> String { readText(TestKit.repositoryRoot + "/mac/settings/Sources/" + path) }

    TestKit.test("guide: the state of the input sources the system gives") {
        TestKit.expectEqual(InputSourceState.of([]), .notListed)
        TestKit.expectEqual(InputSourceState.of([(enabled: false, selected: false)]), .notEnabled)
        TestKit.expectEqual(InputSourceState.of([(enabled: true, selected: false)]), .enabled)
        TestKit.expectEqual(InputSourceState.of([(enabled: true, selected: true)]), .selected)
        TestKit.expectEqual(InputSourceState.of([(false, false), (true, false)]), .enabled, "any of several")
        TestKit.expectEqual(InputSourceState.of([(false, false), (true, true), (true, false)]), .selected)
        TestKit.expect(InputSourceState.enabled.isAdded && InputSourceState.selected.isAdded)
        TestKit.expect(!InputSourceState.notEnabled.isAdded && !InputSourceState.notListed.isAdded && !InputSourceState.unknown.isAdded)
        // With an input mode: the input method itself (holds the modes) and the mode (selectable).
        TestKit.expectEqual(InputSourceState.of(parts: []), .notListed)
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, false, false), (false, true, true, false)]), .notEnabled,
                            "never added, although a mode that is on by default reads enabled")
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, true, false), (false, true, false, false)]), .notEnabled,
                            "added without its mode: nothing to choose")
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, true, false)]), .notEnabled)
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, true, false), (false, true, true, false)]), .enabled)
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, true, false), (false, true, true, true)]), .selected)
        TestKit.expectEqual(InputSourceState.of(parts: [(false, true, true, false)]), .enabled, "an input method without modes")
        TestKit.expectEqual(InputSourceState.of(parts: [(true, false, true, false), (false, true, true, false),
                                                        (false, false, false, false)]), .enabled,
                            "a keyboard layout that is off does not count")
    }

    TestKit.test("guide: every state has its own text, with the input method's name, in both languages") {
        let states: [InputSourceState] = [.unknown, .notListed, .notEnabled, .enabled, .selected]
        for language in ["zh-CN", "en-US"] {
            let strings = UIStrings.load(language: language, from: URL(fileURLWithPath: TestKit.stagedStringsDirectory))
            let texts = states.map { strings.format($0.messageKey, ["NAME"]) }
            TestKit.expectEqual(Set(texts).count, states.count, "\(language): the states read differently")
            for (state, text) in zip(states, texts) {
                TestKit.expect(strings.resolution(of: state.messageKey).layer != nil, "\(state.messageKey) in \(language)")
                TestKit.expect(text.contains("NAME"), "\(language) \(state): no name in \(text)")
            }
            TestKit.expect(strings.format("mac.guide.add_plus", ["NAME"]).contains("NAME"))
        }
    }

    TestKit.test("guide: the state is read when asked, and nothing is opened without a click") {
        let recorder = Recorder()
        let guide = recorder.controller()
        TestKit.expectEqual(guide.state, .unknown)
        TestKit.expectEqual(recorder.queries, 0, "making the controller asks nothing")
        guide.refresh()
        TestKit.expectEqual(guide.state, .notEnabled)
        recorder.state = .selected
        guide.refresh()
        TestKit.expectEqual(guide.state, .selected)
        _ = guide.initialPage(arguments: ["app"])
        guide.finish()
        TestKit.expectEqual(recorder.opened, [], "refresh, the first page and Done open nothing")
        guide.openKeyboardSettings()
        TestKit.expectEqual(recorder.opened, [GuideController.keyboardPane])
        TestKit.expectEqual(GuideController.keyboardPane.absoluteString,
                            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        TestKit.expect(!guide.paneFailed)
        recorder.openSucceeds = false
        guide.openKeyboardSettings()
        TestKit.expect(guide.paneFailed)
        recorder.openSucceeds = true
        guide.openKeyboardSettings()
        TestKit.expect(!guide.paneFailed, "a later click that works takes the note away")
    }

    TestKit.test("guide: the window opens with it on the first run, until Done; the arguments decide first") {
        let recorder = Recorder()
        let memory = InMemoryGuideMemory()
        let guide = recorder.controller(memory: memory)
        TestKit.expect(guide.isFirstRun)
        TestKit.expectEqual(guide.initialPage(arguments: ["app"]), .guide)
        TestKit.expectEqual(guide.initialPage(arguments: ["app", "--page", "keys"]), .keys)
        TestKit.expectEqual(guide.initialPage(arguments: ["app", "--page", "bogus"]), .input)
        TestKit.expectEqual(guide.initialPage(arguments: ["app"]), .guide, "looking does not finish it")
        guide.finish()
        TestKit.expect(memory.finished && !guide.isFirstRun)
        TestKit.expectEqual(guide.initialPage(arguments: ["app"]), .input)
        TestKit.expectEqual(guide.initialPage(arguments: ["app", "--guide"]), .guide, "the installer's start")
        TestKit.expectEqual(guide.initialPage(arguments: ["app", "--page", "keys", "--guide"]), .guide)
        // Not inside an input method (a build directory, the fake backend): never by itself.
        let outside = recorder.controller(memory: InMemoryGuideMemory(), withQuery: false)
        TestKit.expect(!outside.isFirstRun)
        TestKit.expectEqual(outside.initialPage(arguments: ["app"]), .input)
        TestKit.expectEqual(outside.initialPage(arguments: ["app", "--guide"]), .guide)
        outside.refresh()
        TestKit.expectEqual(outside.state, .unknown)
    }

    TestKit.test("guide: Done is remembered in the program's defaults") {
        // A suite named by a path is kept in that file: nothing goes into the user's preferences.
        let suite = makeTemporaryDirectory("defaults").appendingPathComponent("guide").path
        guard let defaults = UserDefaults(suiteName: suite) else {
            TestKit.fail("no defaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        TestKit.expect(!DefaultsGuideMemory(defaults: defaults).finished)
        DefaultsGuideMemory(defaults: defaults).finished = true
        TestKit.expect(DefaultsGuideMemory(defaults: defaults).finished)
        TestKit.expect(defaults.bool(forKey: "guide.finished"))
    }

    TestKit.test("guide: the input method's name is the bundle's, in the interface language") {
        let bundle = makeTemporaryDirectory("name").appendingPathComponent("X.app", isDirectory: true)
        let resources = bundle.appendingPathComponent("Contents/Resources", isDirectory: true)
        for folder in ["en.lproj", "zh-Hans.lproj"] {
            try! FileManager.default.createDirectory(at: resources.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        // As build_app.sh writes them.
        writeFile("CFBundleName = \"Zhiyi (Dev)\";\nCFBundleDisplayName = \"Zhiyi (Dev)\";\n",
                  to: resources.appendingPathComponent("en.lproj/InfoPlist.strings"))
        writeFile("CFBundleName = \"知意(开发)\";\nCFBundleDisplayName = \"知意(开发)\";\n",
                  to: resources.appendingPathComponent("zh-Hans.lproj/InfoPlist.strings"))
        TestKit.expectEqual(InputMethodNames.displayName(bundle: bundle, language: "en-US"), "Zhiyi (Dev)")
        TestKit.expectEqual(InputMethodNames.displayName(bundle: bundle, language: "zh-CN"), "知意(开发)")
        TestKit.expectEqual(InputMethodNames.displayName(bundle: bundle, language: "zh-TW"), "知意(开发)", "no zh-Hant.lproj: Simplified")
        try! FileManager.default.createDirectory(at: resources.appendingPathComponent("zh-Hant.lproj"), withIntermediateDirectories: true)
        writeFile("CFBundleName = \"知意(開發)\";\nCFBundleDisplayName = \"知意(開發)\";\n",
                  to: resources.appendingPathComponent("zh-Hant.lproj/InfoPlist.strings"))
        TestKit.expectEqual(InputMethodNames.displayName(bundle: bundle, language: "zh-TW"), "知意(開發)")
        TestKit.expectEqual(InputMethodNames.displayName(bundle: bundle, language: "zh-CN"), "知意(开发)")
        let empty = makeTemporaryDirectory("noname")
        TestKit.expectEqual(InputMethodNames.displayName(bundle: empty, language: "en-US"), nil)
        let guide = GuideController(name: { InputMethodNames.displayName(bundle: empty, language: $0) })
        TestKit.expectEqual(guide.inputMethodName(language: "en-US", fallback: "Zhiyi IME"), "Zhiyi IME")
    }

    TestKit.test("guide: the sources only read the input sources: nothing enables, selects or registers one") {
        var all = ""
        for folder in ["Core", "App"] {
            let directory = TestKit.repositoryRoot + "/mac/settings/Sources/" + folder
            for file in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] where file.hasSuffix(".swift") {
                all += readText(directory + "/" + file).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
            }
        }
        TestKit.expect(all.contains("TISCreateInputSourceList"), "the scan sees the query")
        for call in ["TISEnableInputSource", "TISDisableInputSource", "TISSelectInputSource", "TISDeselectInputSource",
                     "TISRegisterInputSource", "TISSetInputMethodKeyboardLayoutOverride", "AXIsProcessTrusted"] {
            TestKit.expect(!all.contains(call), "\(call) is in the sources")
        }
        // The Keyboard pane is named in one place and opened through the closure only.
        let views = source("App/GuideViews.swift")
        TestKit.expectEqual(SourceReader(views).calls("openKeyboardSettings", prefix: "guide.").count, 1)
        let button = firstMatch(#"Button\(text\.tr\("mac\.guide\.open_keyboard"\)\) \{ guide\.openKeyboardSettings\(\) \}"#, in: views)
        TestKit.expect(button != nil, "the pane is opened by its button")
        TestKit.expect(!views.contains("NSWorkspace") && !views.contains("x-apple.systempreferences"))
    }

    TestKit.test("guide: the privacy switches are the Privacy page's, and the input log asks first") {
        let views = source("App/GuideViews.swift")
        let controls = scanControls(views)
        // Windows 1.9.0 asks about the Profile page's statistics with them.
        TestKit.expectEqual(Dictionary(controls.map { ($0.title, $0.key ?? "?") }, uniquingKeysWith: { a, _ in a }),
                            ["privacy.experience": "privacy.experience_program", "privacy.collect_input": "privacy.collect_input",
                             "profile.enabled": "profile.enabled"])
        TestKit.expectEqual(controls.count, 3)
        let dialogs = scanDialogs(views)
        TestKit.expectEqual(dialogs.map(\.title), ["privacy.input_confirm"])
        let turnOn = #"model.set("privacy.collect_input", .bool(true))"#
        TestKit.expect(dialogs.first?.content.contains(turnOn) == true)
        TestKit.expectEqual(views.components(separatedBy: "model.set(").count - 1, 1, "only the dialog writes a key itself")
        let toggle = controls.first { $0.key == "privacy.collect_input" }
        TestKit.expect(toggle?.bindingText.contains("confirm: { confirmCollect = true }") == true)
        TestKit.expect(views.contains("if model.loadState == .ready {"), "no switch before the input method answered")
    }

    TestKit.test("guide: the window shows it and the About page while the input method does not answer") {
        let root = source("App/RootView.swift")
        TestKit.expect(root.contains("case .failed where router.selection == .guide: pageView(.guide)"))
        TestKit.expect(root.contains("case .failed where router.selection == .about: pageView(.about)"))
        TestKit.expect(root.contains(".environmentObject(files.guide)"))
        // Before the "not running" pane in the switch, or it would never be reached.
        let guide = root.range(of: "router.selection == .guide")
        let notRunning = root.range(of: "case .failed(.serverUnavailable)")
        TestKit.expect(guide != nil && notRunning != nil && guide!.lowerBound < notRunning!.lowerBound)
        let app = source("App/SettingsApp.swift")
        TestKit.expect(app.contains("router = Router(initial: guide.initialPage(arguments: arguments))"))
        TestKit.expect(app.contains("if let host { query = {"), "asked only with an input method around the program")
        TestKit.expect(app.contains("openPane: { NSWorkspace.shared.open($0) }"))
    }
}
