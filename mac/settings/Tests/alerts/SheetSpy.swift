// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Alerts without a screen, for alert-tests (main.swift). SwiftUI presents a `.alert` by asking its
// window to begin a sheet holding a real NSAlert panel, also when the window was never shown.
// `SheetWindow` takes that request itself (AppKit's beginSheet is never called, so nothing is
// ordered), keeps the sheet as the attached one (a second one waits its turn, as in AppKit), and
// ends it when the alert's button calls endSheet. `installGuard` makes sure that nothing in this
// process can be ordered on screen, made key or run modally.

import AppKit
import ObjectiveC

/// Calls that would have put something on screen (must stay empty).
nonisolated(unsafe) var screenAttempts: [String] = []
nonisolated(unsafe) private var parentKey: UInt8 = 0

/// The window a sheet belongs to. Weak: SwiftUI may ask a sheet for it while a hosting view is
/// released, after the window itself has gone.
private final class SheetParent {
    weak var window: NSWindow?
    init(_ window: NSWindow) { self.window = window }
}

private func replace(_ type: AnyClass, _ selector: String, _ block: Any) {
    guard let method = class_getInstanceMethod(type, NSSelectorFromString(selector)) else {
        FileHandle.standardError.write(Data("alert-tests: no method \(selector)\n".utf8))
        exit(2)
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
}

@MainActor
func installGuard() {
    let order: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, _ in
        if place != 0 { screenAttempts.append("orderWindow \(type(of: window))") }
    }
    replace(NSWindow.self, "orderWindow:relativeTo:", order)
    for name in ["orderFront:", "orderBack:", "makeKeyAndOrderFront:"] {
        let block: @convention(block) (NSWindow, AnyObject?) -> Void = { _, _ in screenAttempts.append(name) }
        replace(NSWindow.self, name, block)
    }
    for name in ["orderFrontRegardless", "makeKeyWindow", "makeMainWindow"] {
        let block: @convention(block) (NSWindow) -> Void = { _ in screenAttempts.append(name) }
        replace(NSWindow.self, name, block)
    }
    let alertModal: @convention(block) (AnyObject) -> Int = { _ in screenAttempts.append("NSAlert runModal"); return 0 }
    replace(NSAlert.self, "runModal", alertModal)
    let appModal: @convention(block) (AnyObject, NSWindow) -> Int = { _, _ in screenAttempts.append("runModalForWindow"); return 0 }
    replace(NSApplication.self, "runModalForWindow:", appModal)
    // What NSAlert's buttons ask to find the window whose sheet they are.
    let sheetParent: @convention(block) (NSWindow) -> NSWindow? = { (objc_getAssociatedObject($0, &parentKey) as? SheetParent)?.window }
    replace(NSWindow.self, "sheetParent", sheetParent)
    let isSheet: @convention(block) (NSWindow) -> Bool = { objc_getAssociatedObject($0, &parentKey) != nil }
    replace(NSWindow.self, "isSheet", isSheet)
}

/// How a sheet goes away after its button was clicked. AppKit's own timing is not known here, so
/// the tests run every transition under each of these.
struct Dismissal: Sendable {
    let name: String
    /// From endSheet to the completion handler (less than 0: inside endSheet).
    let delay: Double
    /// From the completion handler until the sheet is no longer attached (0: gone before it).
    let linger: Double

    static let all = [Dismissal(name: "at once", delay: -1, linger: 0),
                      Dismissal(name: "closed, then answered", delay: 0.25, linger: 0),
                      Dismissal(name: "answered, then closed", delay: 0, linger: 0.25)]
}

final class SheetWindow: NSWindow {
    typealias Handler = (NSApplication.ModalResponse) -> Void
    var dismissal = Dismissal.all[0]
    /// The texts of every sheet asked for, in order.
    private(set) var asked: [[String]] = []
    private var current: (sheet: NSWindow, handler: Handler?)?
    private var waiting: [(sheet: NSWindow, handler: Handler?)] = []

    override var attachedSheet: NSWindow? { current?.sheet }
    /// SwiftUI presents a `.sheet` (not an alert) only in a window that says it is visible. This
    /// only says so: nothing is ordered on screen (installGuard).
    var claimsVisible = false
    override var isVisible: Bool { claimsVisible || super.isVisible }
    override var occlusionState: NSWindow.OcclusionState { claimsVisible ? .visible : super.occlusionState }
    override var sheets: [NSWindow] { current.map { [$0.sheet] } ?? [] }

    override func beginSheet(_ sheet: NSWindow, completionHandler handler: Handler? = nil) { begin(sheet, handler) }
    override func beginCriticalSheet(_ sheet: NSWindow, completionHandler handler: Handler? = nil) { begin(sheet, handler) }

    private func begin(_ sheet: NSWindow, _ handler: Handler?) {
        asked.append(sheetTexts(sheet.contentView))
        objc_setAssociatedObject(sheet, &parentKey, SheetParent(self), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        if current != nil { waiting.append((sheet, handler)) } else { current = (sheet, handler) }
    }

    override func endSheet(_ sheet: NSWindow) { endSheet(sheet, returnCode: .stop) }

    override func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        if let index = waiting.firstIndex(where: { $0.sheet === sheet }) {
            waiting.remove(at: index).handler?(returnCode)
            return
        }
        guard let ending = current, ending.sheet === sheet else { return }
        current = (sheet, nil)  // a second endSheet answers nothing
        let gone: @MainActor () -> Void = { [self] in
            current = waiting.isEmpty ? nil : waiting.removeFirst()
            NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: self)
        }
        let linger = dismissal.linger
        let answered: @MainActor () -> Void = {
            if linger > 0 {
                ending.handler?(returnCode)
                DispatchQueue.main.asyncAfter(deadline: .now() + linger) { MainActor.assumeIsolated { gone() } }
            } else {
                gone()
                ending.handler?(returnCode)
            }
        }
        if dismissal.delay < 0 {
            answered()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + dismissal.delay) { MainActor.assumeIsolated { answered() } }
        }
    }
}

/// The texts of a sheet, the title first.
@MainActor
func sheetTexts(_ view: NSView?) -> [String] {
    guard let view else { return [] }
    var out: [String] = []
    if let field = view as? NSTextField, !field.stringValue.isEmpty { out.append(field.stringValue) }
    for sub in view.subviews { out += sheetTexts(sub) }
    return out
}

@MainActor
func buttons(in view: NSView?) -> [NSButton] {
    guard let view else { return [] }
    return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
}
