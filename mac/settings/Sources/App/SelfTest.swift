// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// `ZhiyiSettings --selftest`: a smoke run of the App layer. It builds the window's view hierarchy
// in an NSWindow that is never shown, selects every page in both interface languages (switched
// through the ui.language setting), draws the detail pane (the page, without the sidebar) into a
// bitmap and checks it, then quits through `AppDelegate.applicationShouldTerminate` with an edit
// pending and checks that the edit reached the backend before the quit was allowed. It exits 0
// when all went well (non-zero with the first problem on stderr). Used by build_settings.sh; it
// needs a window server connection (a logged-in session). It writes no file of its own (the phrases
// page makes its empty folder $TMPDIR/zhiyi-fake-data, PhraseFile.swift), unless
// `--png-dir <folder>` is given: then the bitmap of every page is also written there as
// <language>-<page>.png. Only the detail pane is written: drawn this way (cacheDisplay of a window
// that is never shown) the sidebar's glass and its selected row come out as a black box, so a
// picture of the sidebar would show nothing true. The sidebar is not checked beyond containing
// the list of pages.
//
// It also checks how the app launched without options finds the input method: the socket of the
// channel named by the bundle's Info.plist key ZhiyiControlChannel (no connection is made).
//
// What the bitmap check can see: a detail pane that drew nothing (an empty page: fewer than eight
// colours or less than 1% of its pixels differ from its background) and two pages that drew the
// same pixels (a page shown for another). It cannot see a wrong control or a wrong text.

import AppKit
import SwiftUI

@MainActor
enum SelfTest {
    static func start(arguments: [String]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            let problem = await run(arguments: arguments)
            if let problem {
                FileHandle.standardError.write(Data("selftest FAILED: \(problem)\n".utf8))
                exit(1)
            }
            print("selftest ok: \(PageRegistry.sidebar.count) pages, the shuangpin panel, the Playground's changes, the not-running pane (and the guide and About without the input method), the Info.plist channel, quit saved the pending edit")
            exit(0)
        }
        RunLoop.main.run()
    }

    private static func run(arguments: [String]) async -> String? {
        let delegate = AppDelegate(arguments: arguments)
        let context = delegate.context
        guard !context.localizer.languages.isEmpty else {
            return "no strings files in \(context.localizer.directory.path)"
        }
        await context.model.load()
        guard context.model.loadState == .ready else { return "the fake backend did not load" }

        let hosting = NSHostingView(rootView: SettingsRootView(model: context.model, router: context.router,
                                                              text: context.localizer, files: context.files))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 620)

        for language in ["zh-CN", "en-US", "zh-TW"] {
            // The window follows the setting by itself (Localizer.follow, wired by AppContext).
            context.model.set("ui.language", .string(language))
            guard context.localizer.strings.language == language else {
                return "language \(language) was not followed from ui.language"
            }
            var drawn: [Data: SettingsPage] = [:]
            for info in PageRegistry.sidebar {
                guard context.router.select(info.page) else { return "cannot select \(info.page)" }
                // SwiftUI applies the selection on a later turn: draw until the page is not blank and
                // differs from every page drawn before (a busy machine may need several turns), at
                // most 3 s; then a blank or repeated page fails.
                var pane: NSBitmapImageRep?
                var pixels = Data()
                let deadline = Date().addingTimeInterval(3)
                repeat {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    hosting.layoutSubtreeIfNeeded()
                    guard let (detail, visible) = detailPane(in: hosting) else {
                        return "\(info.page): the detail pane of the split view was not found"
                    }
                    pane = draw(detail, in: visible)
                    pixels = pane.flatMap { $0.bitmapData.map { Data(bytes: $0, count: pane!.bytesPerRow * pane!.pixelsHigh) } } ?? Data()
                } while (drawn[pixels] != nil || pane.flatMap(checkNotBlank) != nil) && Date() < deadline
                guard let pane else { return "no bitmap for \(info.page)" }
                if let problem = checkNotBlank(pane) { return "\(info.page) (\(language)): \(problem)" }
                if let other = drawn[pixels] { return "\(info.page) (\(language)) drew the same pixels as \(other)" }
                drawn[pixels] = info.page
                if let flag = arguments.firstIndex(of: "--png-dir"), flag + 1 < arguments.count,
                   let png = pane.representation(using: .png, properties: [:]) {
                    let url = URL(fileURLWithPath: arguments[flag + 1]).appendingPathComponent("\(language)-\(info.page.rawValue).png")
                    try? png.write(to: url)
                }
            }
        }
        // A shuangpin method's panel of the Languages & input page draws its keyboard too (Windows
        // 1.8.2, moved by 1.9.0): it differs from the full pinyin panel drawn before.
        if let problem = await checkShuangpin(context, hosting) { return problem }
        if let problem = await checkPlayground(context, hosting, arguments: arguments) { return problem }
        if let problem = await checkNotRunning(arguments: arguments) { return problem }
        if let problem = checkChannelWiring() { return problem }
        return await checkQuit(delegate)
    }

    /// Simplified Chinese's full pinyin panel, then its shuangpin panel: both not blank, and
    /// different (the scheme and its keyboard are there).
    private static func checkShuangpin(_ context: AppContext, _ hosting: NSView) async -> String? {
        guard context.router.select(.input) else { return "cannot select the Languages & input page" }
        let input = context.files.input
        defer { input.show(nil) }
        func drawn() async -> Data? {
            try? await Task.sleep(nanoseconds: 300_000_000)
            hosting.layoutSubtreeIfNeeded()
            guard let (detail, visible) = detailPane(in: hosting), let pane = draw(detail, in: visible),
                  checkNotBlank(pane) == nil, let bytes = pane.bitmapData else { return nil }
            return Data(bytes: bytes, count: pane.bytesPerRow * pane.pixelsHigh)
        }
        guard input.show(InputPanel(language: .hans, method: "full")) else { return "input: no full pinyin panel" }
        guard let plain = await drawn() else { return "input, full pinyin: not drawn" }
        guard input.show(InputPanel(language: .hans, method: "shuangpin")) else { return "input: no shuangpin panel" }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let shuangpin = await drawn(), shuangpin != plain { return nil }
        }
        return "input, shuangpin: not drawn, or drawn as the full pinyin panel"
    }

    /// The Advanced page's list of changes made by AI: read from the input method, drawn, and
    /// not as the methods' switches are.
    private static func checkPlayground(_ context: AppContext, _ hosting: NSView, arguments: [String]) async -> String? {
        let playground = context.files.playground
        defer { playground.tab = .methods }
        func pixels(_ bitmap: NSBitmapImageRep) -> Data {
            bitmap.bitmapData.map { Data(bytes: $0, count: bitmap.bytesPerRow * bitmap.pixelsHigh) } ?? Data()
        }
        var methods: Data?
        for tab in PlaygroundController.Tab.allCases {
            playground.tab = tab
            guard context.router.select(.advanced) else { return "cannot select the Advanced page" }
            var pane: NSBitmapImageRep?
            let deadline = Date().addingTimeInterval(3)
            repeat {
                try? await Task.sleep(nanoseconds: 300_000_000)
                hosting.layoutSubtreeIfNeeded()
                pane = detailPane(in: hosting).flatMap { draw($0.0, in: $0.1) }
            } while (pane.flatMap(checkNotBlank) != nil || pane.map(pixels) == methods || playground.history == nil) && Date() < deadline
            guard let pane, checkNotBlank(pane) == nil else { return "advanced, \(tab): not drawn" }
            guard playground.history?.changes.isEmpty == false else { return "advanced: the changes were not read" }
            if pixels(pane) == methods { return "advanced: the changes are drawn as the methods are" }
            methods = pixels(pane)
            if let flag = arguments.firstIndex(of: "--png-dir"), flag + 1 < arguments.count,
               let png = pane.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: arguments[flag + 1]).appendingPathComponent("advanced-\(tab).png"))
            }
        }
        guard context.router.select(.playground) else { return "cannot select the Playground page" }
        return await checkAdvanced(context, hosting, arguments: arguments)
    }

    /// The sub-pages of 高级模型 (AdvancedViews.swift, MemoryViews.swift): each drawn, and each its own.
    private static func checkAdvanced(_ context: AppContext, _ hosting: NSView, arguments: [String]) async -> String? {
        let advanced = context.files.advanced
        defer { advanced.show(nil) }
        var before: Data?
        for place in AdvancedPlace.allCases {
            advanced.show(place)
            var bitmap: NSBitmapImageRep?
            var bytes: Data?
            let deadline = Date().addingTimeInterval(3)
            repeat {
                try? await Task.sleep(nanoseconds: 300_000_000)
                hosting.layoutSubtreeIfNeeded()
                bitmap = detailPane(in: hosting).flatMap { draw($0.0, in: $0.1) }
                bytes = bitmap.flatMap { pane in pane.bitmapData.map { Data(bytes: $0, count: pane.bytesPerRow * pane.pixelsHigh) } }
            } while (bitmap.flatMap(checkNotBlank) != nil || bytes == before || (place == .memory && context.files.memory.list == nil))
                && Date() < deadline
            guard let bitmap, checkNotBlank(bitmap) == nil else { return "advanced model, \(place): not drawn" }
            if bytes == before { return "advanced model, \(place): drawn as the page before" }
            if place == .memory && context.files.memory.list == nil { return "advanced model: the notes were not read" }
            before = bytes
            if let flag = arguments.firstIndex(of: "--png-dir"), flag + 1 < arguments.count,
               let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: arguments[flag + 1]).appendingPathComponent("advanced-\(place).png"))
            }
        }
        return nil
    }

    /// The app as the user launches it (no option at all) must use the control socket of the
    /// channel its Info.plist names: the one path by which the shipped app finds the input method.
    /// Nothing connects (the backend is never started).
    private static func checkChannelWiring() -> String? {
        let key = ControlChannelConfig.infoKey
        guard let channel = Bundle.main.infoDictionary?[key] as? String else {
            return "the bundle's Info.plist has no \(key)"
        }
        guard let expected = ControlSocketPath.path(channel: channel) else {
            return "the Info.plist channel \(channel.debugDescription) gives no socket path"
        }
        let context = AppContext(arguments: [])
        guard context.fake == nil, let socket = context.backend as? SocketBackend else {
            return "launched without options the app does not use the control socket"
        }
        defer { socket.stop() }
        guard let path = socket.socketPath else {
            return "launched without options the app has no socket path (the window would say EINVAL)"
        }
        guard path == expected else { return "launched without options the app uses \(path), not \(expected)" }
        return nil
    }

    /// Without the fake backend and with nobody on the socket, the window must say that the input
    /// method is not running (and draw it), not show settings.
    private static func checkNotRunning(arguments: [String]) async -> String? {
        // A folder that does not exist and that nobody can make (/var/empty is root's, read-only):
        // the connection fails with ENOENT, as when the input method is not running.
        var socketArguments = arguments.filter { $0 != "--selftest" }
        socketArguments += ["--control-socket", "/private/var/empty/zhiyi-selftest/zhiyi-none.sock"]
        let context = AppContext(arguments: socketArguments)
        guard context.fake == nil, let socket = context.backend as? SocketBackend else {
            return "without --selftest the app does not use the control socket"
        }
        defer { socket.stop() }
        await context.model.load()
        guard context.model.loadState == .failed(.serverUnavailable) else {
            return "with nobody on the socket the window is \(context.model.loadState), not 'not running'"
        }
        guard !context.model.set("theme", .string("moon_dark")) else { return "a window that is not loaded took an edit" }
        let hosting = NSHostingView(rootView: SettingsRootView(model: context.model, router: context.router,
                                                              text: context.localizer, files: context.files))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 620)
        var problem: String? = "not drawn"
        var pane: NSBitmapImageRep?
        let deadline = Date().addingTimeInterval(3)
        repeat {
            try? await Task.sleep(nanoseconds: 30_000_000)
            hosting.layoutSubtreeIfNeeded()
            guard let (detail, visible) = detailPane(in: hosting) else { return "not running: no detail pane" }
            pane = draw(detail, in: visible)
            problem = pane.map(checkNotBlank) ?? "no bitmap"
        } while problem != nil && Date() < deadline
        if let flag = arguments.firstIndex(of: "--png-dir"), flag + 1 < arguments.count,
           let png = pane?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: arguments[flag + 1]).appendingPathComponent("not-running.png"))
        }
        if let problem { return "the 'not running' pane: \(problem)" }
        return await checkWithoutInputMethod(context: context, hosting: hosting, notRunning: pane, arguments: arguments)
    }

    /// The setup guide and the About page (with "Export Diagnostics") are shown also while the input
    /// method does not run: each must draw something else than the "not running" pane.
    private static func checkWithoutInputMethod(context: AppContext, hosting: NSView, notRunning: NSBitmapImageRep?,
                                                arguments: [String]) async -> String? {
        func pixels(_ bitmap: NSBitmapImageRep?) -> Data {
            guard let bitmap, let data = bitmap.bitmapData else { return Data() }
            return Data(bytes: data, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
        }
        var drawn = [pixels(notRunning)]
        for page in [SettingsPage.guide, .about] {
            guard context.router.select(page) else { return "cannot select \(page) while not running" }
            var pane: NSBitmapImageRep?
            let deadline = Date().addingTimeInterval(3)
            repeat {
                try? await Task.sleep(nanoseconds: 30_000_000)
                hosting.layoutSubtreeIfNeeded()
                guard let (detail, visible) = detailPane(in: hosting) else { return "\(page) while not running: no detail pane" }
                pane = draw(detail, in: visible)
            } while (drawn.contains(pixels(pane)) || pane.flatMap(checkNotBlank) != nil) && Date() < deadline
            guard let pane else { return "no bitmap for \(page) while not running" }
            if let problem = checkNotBlank(pane) { return "\(page) while not running: \(problem)" }
            if drawn.contains(pixels(pane)) { return "\(page) while not running drew the 'not running' pane or the page before" }
            drawn.append(pixels(pane))
            if let flag = arguments.firstIndex(of: "--png-dir"), flag + 1 < arguments.count,
               let png = pane.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: arguments[flag + 1]).appendingPathComponent("not-running-\(page.rawValue).png"))
            }
        }
        return nil
    }

    /// Quitting with an edit that the debounce has not sent yet must save it first.
    private static func checkQuit(_ delegate: AppDelegate) async -> String? {
        let model = delegate.context.model
        var replied = false
        delegate.replyToTerminate = { _ in replied = true }
        await model.flush()
        guard delegate.applicationShouldTerminate(NSApplication.shared) == .terminateNow, !replied else {
            return "quitting with nothing to save did not quit at once"
        }
        let theme = model.string("theme") == "moon_dark" ? "moon_light" : "moon_dark"
        guard model.set("theme", .string(theme)), model.hasUnsavedChanges else { return "the quit edit was refused" }
        guard delegate.applicationShouldTerminate(NSApplication.shared) == .terminateLater else {
            return "quitting with an unsaved edit did not wait for the save"
        }
        let deadline = Date().addingTimeInterval(10)
        while !replied && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        guard replied else { return "the quit was never allowed after the save" }
        guard let fake = delegate.context.fake else { return "the selftest does not run on the fake backend" }
        guard await fake.config.value(at: ["theme"]) == .string(theme),
              !model.hasUnsavedChanges, !model.isSaving else {
            return "the quit was allowed before the edit was saved"
        }
        return nil
    }

    /// The page: the last pane of the split view SwiftUI makes for NavigationSplitView (the first
    /// one, the sidebar, holds the list of pages), and the part of it the sidebar does not cover.
    /// The pane is drawn on its own, so nothing of the sidebar is in its bitmap: on recent macOS the
    /// sidebar floats over the detail pane, which spans the whole window under it.
    static func detailPane(in root: NSView) -> (NSView, NSRect)? {
        func contains<T: NSView>(_ view: NSView, _ kind: T.Type) -> Bool {
            view is T || view.subviews.contains { contains($0, kind) }
        }
        var queue: [NSView] = [root]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let split = view as? NSSplitView, split.isVertical, split.arrangedSubviews.count == 2 {
                let sidebar = split.arrangedSubviews[0], detail = split.arrangedSubviews[1]
                guard contains(sidebar, NSTableView.self) else { return nil }
                var visible = detail.bounds
                let covered = sidebar.convert(sidebar.bounds, to: detail).intersection(detail.bounds)
                if !covered.isEmpty, covered.minX <= visible.minX + 1 {
                    visible.size.width -= covered.maxX - visible.minX
                    visible.origin.x = covered.maxX
                }
                return visible.width >= 100 && visible.height >= 100 ? (detail, visible.integral) : nil
            }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    private static func draw(_ view: NSView, in rect: NSRect) -> NSBitmapImageRep? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return nil }
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap
    }

    /// The page must have drawn something: several colours, and more than 1% of the pixels other
    /// than the most common one (the background).
    static func checkNotBlank(_ bitmap: NSBitmapImageRep) -> String? {
        guard let data = bitmap.bitmapData, bitmap.samplesPerPixel >= 3, bitmap.bitsPerSample == 8 else {
            return "no 8-bit pixel data"
        }
        let step = bitmap.bitsPerPixel / 8
        var counts: [UInt32: Int] = [:]
        var total = 0
        for y in 0..<bitmap.pixelsHigh {
            let row = data + y * bitmap.bytesPerRow
            var x = 0
            while x < bitmap.pixelsWide {
                let p = row + x * step
                counts[UInt32(p[0]) << 16 | UInt32(p[1]) << 8 | UInt32(p[2]), default: 0] += 1
                total += 1
                x += 1
            }
        }
        let background = counts.values.max() ?? 0
        let other = total - background
        if counts.count < 8 { return "blank (\(counts.count) colours)" }
        if other * 100 < total { return "blank (\(other) of \(total) pixels differ from the background)" }
        return nil
    }
}
