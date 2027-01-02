// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// zhiyi-livekeys: types a key script into an application with real key events, posted
// by virtual key code at the HID level, so the installed input method gets exactly what a keyboard
// would send: the main keyboard's / is key 44, the keypad's is key 75 with the numericPad flag.
// For trying the installed input method by hand or from an agent without a screen-control tool
// guessing which key a character means. `--headless-typing` of the app (HeadlessTyping.swift) is
// the same without a window server; this is the live counterpart.
//
//   zhiyi-livekeys (--app BUNDLE_ID | --front) [--delay MS] [--wait MS] [--read] [--shot FILE] KEYS...
//   zhiyi-livekeys --dry-run KEYS...
//   zhiyi-livekeys (--app BUNDLE_ID | --front) --read [--shot FILE]     no keys: only read back
//   ... | zhiyi-livekeys [options]        the keys from standard input, one script per line
//
// The events go to the application in front. A live run needs --app (that application is brought
// to the front first) or --front (whatever is in front now), so the keys never land by accident in
// the terminal that started the tool, where typed text and {enter} would run as a shell command.
// Even with them, the tool refuses (exit 4) when the front application is one of the processes it
// runs under (the terminal, or the agent's host app), or a terminal, an editor with a built-in
// terminal or the Claude app (the list terminalLikeApps below), whichever started the tool.
//
// KEYS has the syntax of HeadlessTyping.swift's key scripts. Printable ASCII is typed as on a US
// keyboard (capitals and shifted symbols hold Shift); everything else is in braces:
//   {space} {enter} {bs} {esc} {tab} {del} {left} {right} {up} {down} {home} {end} {pgup} {pgdn}
//   {shift} {rshift} {ctrl} {rctrl} {alt} {ralt} {cmd} {rcmd}   a modifier pressed and released alone
//   {kp0}..{kp9} {kpenter} {kp.} {kp+} {kp-} {kp*} {kp/} {kp=} {kpclear}   keypad keys (numericPad flag)
//   {f1}..{f12} {help} {eisu} {kana}
//   {NAME*N}                one press of a key, then N-1 autorepeat key downs, then one key up
//                           (keys only: *N on a modifier, {hold:...} or {idle:...} is an error)
//   {ctrl+space} {shift+space} {ctrl+;} {alt+a} {cmd+rshift+x}   a key with modifiers held
//   {option+left} {roption+right}   Option by its Mac name: option is alt, roption is ralt
//   {hold:K} {release:K}    a modifier (shift, rctrl ...) down, and later up; every hold must be
//                           released by the end of the input, a held modifier may not be held
//                           again or be part of a combination, and only a held one can be released
//                           (else exit 2)
//   {idle:MS}               a pause of MS milliseconds (at most 120000)
//   {{                      the key {
// The steps of the headless runner that are no key ({menu:...}, {select:N}, {caps}, {wait:...},
// {blur}, {commit} ...) are refused: choose the menu item or click the candidate by hand.
// In standard input, empty lines and lines starting with # are skipped. The scripts of several
// arguments or lines are typed one after the other with nothing between them, as one script: unlike
// the headless runner, a line is not a fresh case. End a line with {esc} or {enter} to start over.
//
// Options:
//   --app BUNDLE_ID  activates that running application first (through `open -b` when it does not
//                    come forward by itself) and fails (exit 4) unless it is in front within 3 seconds
//   --front          types into the application in front as it is (bring it there first)
//   --hid            posts to the system's HID event tap instead of to the application's process
//                    (needs control of the whole Mac; the default works with control of that app)
//   --delay MS       the pause after every event (default 30), so the input method keeps up
//   --wait MS        the pause after the last key, before --read and --shot (default 500)
//   --read           (keys may be left out with --read or --shot) prints one JSON line about the focused element of the front application, read
//                    through Accessibility: app, role, value_length, value_tail (the last 80
//                    characters of AXValue), selected ({location, length} of AXSelectedTextRange)
//                    and marked (AXMarkedTextRange, only where the element has it)
//   --shot FILE      a PNG of about 700x260 points around the caret (AXBoundsForRange of the
//                    selection; else the focused window's corner), so the candidate window is in it.
//                    screencapture needs the Screen Recording permission of the calling program.
//   --dry-run        prints the events, one per line, and posts nothing (needs no permission):
//                    keyDown key=44 flags=0x00000100 []
//                    flagsChanged key=56 flags=0x00020102 [shift lshift]
//                    idle 50ms
//
// A modifier or key the tool has pressed is released again if it stops early: on Ctrl-C (SIGINT),
// SIGTERM, SIGHUP or an error while posting. Only SIGKILL can leave one down; press and release it
// by hand.
//
// Posting events, --read and --shot need the Accessibility permission of the program this runs in
// (the terminal or the agent's host app, as macOS counts it). Without it the tool says so and exits
// 3; it never asks for it and never opens System Settings.
// Exit status: 0 done, 1 --read or --shot failed, 2 usage or key script error, 3 no Accessibility
// permission, 4 the application is not running or not in front, or is the terminal or host app
// the tool runs in, or a terminal-like app; 129, 130, 143 stopped by SIGHUP, SIGINT, SIGTERM (modifiers released).
//
// The key tables are copies of HeadlessTyping.swift's (ASCII to kVK code by position on a US
// keyboard, the named keys, the keypad codes, the modifier keys) and the flag bits are those of
// ModifierFlags in mac/ime/Adapter/KeyMap.swift: this tool cannot link the app. Keep them the same.
// Unlike the headless runner, arrows carry numericPad and function and the F keys, Home, End,
// Page Up/Down, forward delete and Help carry function, as a real keyboard sends them (the adapter
// drops those bits).

import AppKit
import ApplicationServices
import Foundation

// MARK: - Key tables (copied from mac/ime/App/HeadlessTyping.swift)

/// kVK codes by position on a US keyboard.
let unshifted: [Character: UInt16] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21,
    "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31,
    "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
    ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
]
let shiftedSymbols: [Character: Character] = [
    "~": "`", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8",
    "(": "9", ")": "0", "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'",
    "<": ",", ">": ".", "?": "/",
]
let namedKeys: [String: UInt16] = [
    "space": 49, "enter": 36, "bs": 51, "esc": 53, "tab": 48, "del": 117, "left": 123, "right": 124,
    "down": 125, "up": 126, "home": 115, "end": 119, "pgup": 116, "pgdn": 121,
    "kp0": 82, "kp1": 83, "kp2": 84, "kp3": 85, "kp4": 86, "kp5": 87, "kp6": 88, "kp7": 89, "kp8": 91,
    "kp9": 92, "kpenter": 76, "kp.": 65, "kp+": 69, "kp-": 78, "kp*": 67, "kp/": 75, "kp=": 81,
    "kpclear": 71,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101,
    "f10": 109, "f11": 103, "f12": 111,
    "help": 114, "eisu": 102, "kana": 104,
]
let keypadCodes: Set<UInt16> = [82, 83, 84, 85, 86, 87, 88, 89, 91, 92, 76, 65, 69, 78, 67, 75, 81, 71]
let arrowCodes: Set<UInt16> = [123, 124, 125, 126]
/// Keys a real keyboard sends with the function (secondary Fn) flag: arrows, F keys, the
/// navigation block and Help.
let functionCodes: Set<UInt16> = [123, 124, 125, 126, 115, 119, 116, 121, 117, 114,
                                  122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
let modifierKeyCodes: [String: UInt16] = [
    "shift": 56, "rshift": 60, "ctrl": 59, "rctrl": 62, "alt": 58, "ralt": 61, "cmd": 55, "rcmd": 54,
    "option": 58, "roption": 61,
]

// MARK: - Flags (the bits of ModifierFlags in mac/ime/Adapter/KeyMap.swift, the same as CGEventFlags)

let flagNames: [(UInt64, String)] = [
    (1 << 16, "capsLock"), (1 << 17, "shift"), (1 << 18, "control"), (1 << 19, "option"),
    (1 << 20, "command"), (1 << 21, "numericPad"), (1 << 22, "help"), (1 << 23, "function"),
    (0x0001, "lctrl"), (0x0002, "lshift"), (0x0004, "rshift"), (0x0008, "lcmd"), (0x0010, "rcmd"),
    (0x0020, "lalt"), (0x0040, "ralt"), (0x2000, "rctrl"),
]
let numericPadFlag: UInt64 = 1 << 21
let functionFlag: UInt64 = 1 << 23
/// NX_NONCOALSESCEDMASK: every event of a real keyboard has it; not a modifier.
let nonCoalescedFlag: UInt64 = 0x100

/// The flags of a modifier key held (family bit and the device-dependent bit of the physical key).
func heldFlags(forModifier keyCode: UInt16) -> UInt64 {
    switch keyCode {
    case 56: return 1 << 17 | 0x0002
    case 60: return 1 << 17 | 0x0004
    case 59: return 1 << 18 | 0x0001
    case 62: return 1 << 18 | 0x2000
    case 58: return 1 << 19 | 0x0020
    case 61: return 1 << 19 | 0x0040
    case 55: return 1 << 20 | 0x0008
    case 54: return 1 << 20 | 0x0010
    default: return 0
    }
}

// MARK: - Key scripts

enum Step {
    case key(keyCode: UInt16, modifiers: [UInt16], repeats: Int)
    case modifierTap(UInt16)
    case modifier(UInt16, down: Bool)
    case idle(milliseconds: Int)
}

struct ScriptError: Error { let message: String }

/// The steps of a script, as HeadlessTyping.swift's parseScript reads it; the steps that are no
/// key are an error here.
func parseScript(_ line: String) throws -> [Step] {
    var steps: [Step] = []
    let characters = Array(line)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if character == "{" {
            if index + 1 < characters.count, characters[index + 1] == "{" {
                steps.append(.key(keyCode: 33, modifiers: [56], repeats: 0))
                index += 2
                continue
            }
            guard let close = characters[index...].firstIndex(of: "}") else {
                throw ScriptError(message: "a { without } in: \(line)")
            }
            let written = String(characters[(index + 1)..<close])
            var name = written.lowercased()
            index = close + 1
            var repeats = 0
            var counted = false
            if let star = name.lastIndex(of: "*"), star != name.startIndex,
               let count = Int(name[name.index(after: star)...]), count >= 1 {
                repeats = count - 1
                counted = true
                name = String(name[..<star])
            }
            let noCount = name.hasPrefix("hold:") || name.hasPrefix("release:") || name.hasPrefix("idle:")
                || modifierKeyCodes[name] != nil
            if counted, noCount {
                throw ScriptError(message: "*N is for keys only, not {\(written)}")
            }
            if name.hasPrefix("hold:"), let code = modifierKeyCodes[String(name.dropFirst(5))] {
                steps.append(.modifier(code, down: true))
            } else if name.hasPrefix("release:"), let code = modifierKeyCodes[String(name.dropFirst(8))] {
                steps.append(.modifier(code, down: false))
            } else if name.hasPrefix("idle:"), let time = Int(name.dropFirst(5)), (1...120_000).contains(time) {
                steps.append(.idle(milliseconds: time))
            } else if let modifier = modifierKeyCodes[name] {
                steps.append(.modifierTap(modifier))
            } else if let code = namedKeys[name] {
                steps.append(.key(keyCode: code, modifiers: [], repeats: repeats))
            } else if name.contains("+"), name.count > 1 {
                var parts = name.components(separatedBy: "+")
                let last = parts.removeLast()
                var modifiers: [UInt16] = []
                for part in parts {
                    guard let code = modifierKeyCodes[part] else {
                        throw ScriptError(message: "unknown modifier \"\(part)\" in {\(written)}")
                    }
                    guard !modifiers.contains(code) else {
                        throw ScriptError(message: "\"\(part)\" twice in {\(written)}")
                    }
                    modifiers.append(code)
                }
                let key: UInt16
                if let code = namedKeys[last] {
                    key = code
                } else if last.count == 1, let code = unshifted[Character(last)] {
                    key = code
                } else {
                    throw ScriptError(message: "unknown key \"\(last)\" in {\(written)}")
                }
                steps.append(.key(keyCode: key, modifiers: modifiers, repeats: repeats))
            } else {
                let known = ["menu:", "select:", "wait:", "voice:", "secure:", "lose:", "caret:"]
                if name == "caps" || name == "blur" || name == "focus" || name == "commit"
                    || name == "nomarked" || name == "mouse" || known.contains(where: { name.hasPrefix($0) }) {
                    throw ScriptError(message: "{\(written)} is a step of the headless runner, not a key: "
                        + "do it by hand (menu items, candidate clicks, Caps Lock)")
                }
                throw ScriptError(message: "unknown key {\(written)}")
            }
            continue
        }
        index += 1
        if let code = unshifted[character] {
            steps.append(.key(keyCode: code, modifiers: [], repeats: 0))
        } else if character == " " {
            steps.append(.key(keyCode: 49, modifiers: [], repeats: 0))
        } else if let base = shiftedSymbols[character], let code = unshifted[base] {
            steps.append(.key(keyCode: code, modifiers: [56], repeats: 0))
        } else if character.isASCII, character.isLetter, character.isUppercase,
                  let code = unshifted[Character(character.lowercased())] {
            steps.append(.key(keyCode: code, modifiers: [56], repeats: 0))
        } else {
            throw ScriptError(message: "\"\(character)\" is no key of a US keyboard (type Chinese "
                + "through the input method, not here)")
        }
    }
    return steps
}

// MARK: - Events

enum EventKind: String { case keyDown, keyUp, flagsChanged }

enum Event {
    case key(EventKind, code: UInt16, flags: UInt64, isRepeat: Bool)
    case idle(milliseconds: Int)
}

/// The events of the steps: modifiers of a combination are pressed before the key and released
/// after it, in reverse order, each as a flagsChanged event, as a keyboard sends them.
/// `stillDown` is the modifiers a {hold:K} left down at the end. A hold of a modifier already down,
/// a release of one not down and a combination with a held modifier are errors: they would post a
/// second down, a stray up, or release the held key in the middle.
func events(of steps: [Step]) throws -> (list: [Event], stillDown: Set<UInt16>) {
    var out: [Event] = []
    var down: Set<UInt16> = []
    // The family bit (shift ...) stays while the other key of the pair is still down.
    var held: UInt64 { down.reduce(0) { $0 | heldFlags(forModifier: $1) } }
    func change(_ code: UInt16, down isDown: Bool) {
        if isDown { down.insert(code) } else { down.remove(code) }
        out.append(.key(.flagsChanged, code: code, flags: held | nonCoalescedFlag, isRepeat: false))
    }
    func name(_ code: UInt16) -> String { modifierKeyCodes.first { $0.value == code }?.key ?? "\(code)" }
    for step in steps {
        switch step {
        case .idle(let milliseconds):
            out.append(.idle(milliseconds: milliseconds))
        case .modifierTap(let code):
            if down.contains(code) { throw ScriptError(message: "{\(name(code))} while {hold:\(name(code))}") }
            change(code, down: true)
            change(code, down: false)
        case .modifier(let code, let isDown):
            if isDown, down.contains(code) {
                throw ScriptError(message: "{hold:\(name(code))} while it is already held")
            }
            if !isDown, !down.contains(code) {
                throw ScriptError(message: "{release:\(name(code))} without a {hold:\(name(code))} before it")
            }
            change(code, down: isDown)
        case .key(let code, let modifiers, let repeats):
            if let both = modifiers.first(where: { down.contains($0) }) {
                throw ScriptError(message: "a combination with \(name(both)) while {hold:\(name(both))}: "
                    + "write the key alone, the held modifier applies")
            }
            for modifier in modifiers { change(modifier, down: true) }
            var flags = held | nonCoalescedFlag
            if keypadCodes.contains(code) || arrowCodes.contains(code) { flags |= numericPadFlag }
            if functionCodes.contains(code) { flags |= functionFlag }
            out.append(.key(.keyDown, code: code, flags: flags, isRepeat: false))
            for _ in 0..<repeats { out.append(.key(.keyDown, code: code, flags: flags, isRepeat: true)) }
            out.append(.key(.keyUp, code: code, flags: flags, isRepeat: false))
            for modifier in modifiers.reversed() { change(modifier, down: false) }
        }
    }
    return (out, down)
}

func describe(_ event: Event) -> String {
    switch event {
    case .idle(let milliseconds):
        return "idle \(milliseconds)ms"
    case .key(let kind, let code, let flags, let isRepeat):
        let names = flagNames.filter { flags & $0.0 != 0 }.map(\.1).joined(separator: " ")
        return "\(kind.rawValue) key=\(code) flags=\(String(format: "0x%08llx", flags)) [\(names)]"
            + (isRepeat ? " repeat" : "")
    }
}

func sleep(milliseconds: Int) {
    if milliseconds > 0 { usleep(useconds_t(milliseconds) * 1000) }
}

/// The modifier keys post() has pressed and not released yet, in the order pressed. Global so that
/// the signal handler and fail() can release them.
var pressedModifiers: [UInt16] = []
/// The key (not a modifier) post() has sent a key down for and no key up yet, with its flags.
var pressedKey: (code: UInt16, flags: UInt64)?
var eventSource: CGEventSource?
/// The process the events go to. Set for a live run: events are posted to that process, which the
/// "control only these apps" permission of newer macOS allows, where posting to the HID tap (--hid)
/// needs control of the whole Mac.
var targetPid: pid_t?
var useHidTap = false

func send(_ cg: CGEvent) {
    if !useHidTap, let pid = targetPid { cg.postToPid(pid) } else { cg.post(tap: .cghidEventTap) }
}

/// Posts a flagsChanged release for every modifier still down, last pressed first. Called on a
/// normal end, from fail() and from the signal handler.
func releasePressedModifiers() {
    if let key = pressedKey, let cg = CGEvent(keyboardEventSource: eventSource, virtualKey: key.code, keyDown: false) {
        pressedKey = nil
        cg.flags = CGEventFlags(rawValue: key.flags)
        send(cg)
        FileHandle.standardError.write(Data("zhiyi-livekeys: released key \(key.code)\n".utf8))
    }
    while let code = pressedModifiers.popLast() {
        let rest = pressedModifiers.reduce(UInt64(0)) { $0 | heldFlags(forModifier: $1) }
        guard let cg = CGEvent(keyboardEventSource: eventSource, virtualKey: code, keyDown: false) else { continue }
        cg.type = .flagsChanged
        cg.flags = CGEventFlags(rawValue: rest | nonCoalescedFlag)
        send(cg)
        FileHandle.standardError.write(Data("zhiyi-livekeys: released modifier key \(code)\n".utf8))
    }
}

func post(_ list: [Event], delay: Int) {
    eventSource = CGEventSource(stateID: .hidSystemState)
    let source = eventSource
    for event in list {
        switch event {
        case .idle(let milliseconds):
            sleep(milliseconds: milliseconds)
        case .key(let kind, let code, let flags, let isRepeat):
            guard let cg = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: kind != .keyUp) else {
                fail("could not make the event \(describe(event))", status: 1)
            }
            if kind == .flagsChanged { cg.type = .flagsChanged }
            cg.flags = CGEventFlags(rawValue: flags)
            if isRepeat { cg.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            if kind == .flagsChanged {
                // Recorded before posting, so a signal between the two still releases the key.
                let own = heldFlags(forModifier: code)
                pressedModifiers.removeAll { $0 == code }
                if flags & own == own { pressedModifiers.append(code) }
            } else {
                pressedKey = kind == .keyDown ? (code, flags) : nil
            }
            send(cg)
            sleep(milliseconds: delay)
        }
    }
}

// MARK: - Accessibility read back

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func range(_ value: CFTypeRef?) -> CFRange? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue  // swiftlint:disable:this force_cast
    var result = CFRange()
    guard AXValueGetType(axValue) == .cfRange, AXValueGetValue(axValue, .cfRange, &result) else { return nil }
    return result
}

func rect(_ value: CFTypeRef?) -> CGRect? {
    guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    let axValue = value as! AXValue  // swiftlint:disable:this force_cast
    var result = CGRect.zero
    guard AXValueGetType(axValue) == .cgRect, AXValueGetValue(axValue, .cgRect, &result) else { return nil }
    return result
}

func frontApplication() -> NSRunningApplication? {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))  // lets NSWorkspace see a change
    return NSWorkspace.shared.frontmostApplication
}

func focusedElement() -> AXUIElement? {
    guard let app = frontApplication() else { return nil }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    guard let focused = attribute(element, kAXFocusedUIElementAttribute) else { return nil }
    return (focused as! AXUIElement)  // swiftlint:disable:this force_cast
}

func readBack() -> Bool {
    var report: [String: Any] = ["app": frontApplication()?.bundleIdentifier ?? ""]
    guard let element = focusedElement() else {
        report["error"] = "the front application has no focused element Accessibility can read"
        printJSON(report)
        return false
    }
    report["role"] = attribute(element, kAXRoleAttribute) as? String ?? ""
    let value = attribute(element, kAXValueAttribute) as? String ?? ""
    report["value_length"] = (value as NSString).length
    report["value_tail"] = String(value.suffix(80))
    if let selected = range(attribute(element, kAXSelectedTextRangeAttribute)) {
        report["selected"] = ["location": selected.location, "length": selected.length]
    }
    if let marked = range(attribute(element, "AXMarkedTextRange")) {
        report["marked"] = ["location": marked.location, "length": marked.length]
    }
    printJSON(report)
    return true
}

func printJSON(_ object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    print(String(decoding: data, as: UTF8.self))
}

/// Where the caret is, in screen points from the top left of the main display (as screencapture -R
/// takes them): the bounds of the selection, of the character before an empty one, else nil.
func caretRect(_ element: AXUIElement) -> CGRect? {
    guard let selected = range(attribute(element, kAXSelectedTextRangeAttribute)) else { return nil }
    var tries = [selected]
    if selected.length == 0, selected.location > 0 { tries.append(CFRange(location: selected.location - 1, length: 1)) }
    for var candidate in tries {
        guard let parameter = AXValueCreate(.cfRange, &candidate) else { continue }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                         parameter, &value) == .success,
              let bounds = rect(value), bounds.height > 0 else { continue }
        return bounds
    }
    return nil
}

func windowCorner(_ element: AXUIElement) -> CGPoint? {
    guard let window = attribute(element, kAXWindowAttribute) else { return nil }
    let windowElement = window as! AXUIElement  // swiftlint:disable:this force_cast
    guard let position = attribute(windowElement, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point) else { return nil }  // swiftlint:disable:this force_cast
    return point
}

func shoot(_ file: String) -> Bool {
    guard let element = focusedElement() else {
        FileHandle.standardError.write(Data("zhiyi-livekeys: no focused element for --shot\n".utf8))
        return false
    }
    let origin: CGPoint
    if let caret = caretRect(element) {
        origin = CGPoint(x: caret.minX - 100, y: caret.minY - 60)
    } else if let corner = windowCorner(element) {
        FileHandle.standardError.write(Data("zhiyi-livekeys: caret not found, the window's corner is shot\n".utf8))
        origin = corner
    } else {
        FileHandle.standardError.write(Data("zhiyi-livekeys: neither the caret nor the window was found\n".utf8))
        return false
    }
    let region = "\(Int(max(0, origin.x))),\(Int(max(0, origin.y))),700,260"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    process.arguments = ["-x", "-R", region, file]
    do { try process.run() } catch {
        FileHandle.standardError.write(Data("zhiyi-livekeys: screencapture: \(error)\n".utf8))
        return false
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: file) else {
        FileHandle.standardError.write(Data(("zhiyi-livekeys: screencapture failed (the calling program needs "
            + "Screen Recording in System Settings > Privacy & Security)\n").utf8))
        return false
    }
    FileHandle.standardError.write(Data("zhiyi-livekeys: shot \(file) (region \(region))\n".utf8))
    return true
}

/// Whether pid is this process's parent, grandparent ... (the terminal or the agent's host app
/// that started the tool).
func isAncestor(_ pid: pid_t) -> Bool {
    var current = getppid()
    for _ in 0..<64 where current > 1 {
        if current == pid { return true }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, current]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        current = info.kp_eproc.e_ppid
    }
    return false
}

/// Applications the keys must never go to: terminals, editors with a built-in terminal and the
/// Claude app, where typed text and {enter} run as a command or go out as a message. Checked
/// besides isAncestor(), for a tool started by a helper outside the app's process tree.
let terminalLikeApps: Set<String> = [
    "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
    "org.alacritty", "io.alacritty", "com.mitchellh.ghostty", "co.zeit.hyper", "com.github.wez.wezterm",
    "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92",
    "com.exafunction.windsurf", "dev.zed.Zed", "com.anthropic.claudefordesktop",
]

func isTerminalLike(_ bundleID: String?) -> Bool {
    guard let id = bundleID else { return false }
    return terminalLikeApps.contains(id) || id.hasPrefix("com.jetbrains.") || id.hasPrefix("com.google.android.studio")
}

// MARK: - Main

func fail(_ message: String, status: Int32) -> Never {
    releasePressedModifiers()
    FileHandle.standardError.write(Data("zhiyi-livekeys: \(message)\n".utf8))
    exit(status)
}

let usage = "usage: zhiyi-livekeys (--app BUNDLE_ID | --front | --dry-run) [--hid] [--delay MS] [--wait MS] [--read] "
    + "[--shot FILE] KEYS... (or the keys on standard input; see the header of mac/tools/livekeys/main.swift)"

var appID: String?
var delay = 30
var wait = 500
var read = false
var shotFile: String?
var dryRun = false
var front = false
var scripts: [String] = []

var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    func value() -> String {
        guard !arguments.isEmpty else { fail("\(argument) needs a value\n\(usage)", status: 2) }
        return arguments.removeFirst()
    }
    func milliseconds() -> Int {
        let text = value()
        guard let number = Int(text), (0...120_000).contains(number) else {
            fail("\(argument) takes milliseconds from 0 to 120000, not \(text)", status: 2)
        }
        return number
    }
    switch argument {
    case "--app": appID = value()
    case "--delay": delay = milliseconds()
    case "--wait": wait = milliseconds()
    case "--read": read = true
    case "--shot": shotFile = value()
    case "--dry-run": dryRun = true
    case "--front": front = true
    case "--hid": useHidTap = true
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--":
        scripts += arguments
        arguments = []
    default:
        if argument.hasPrefix("--") { fail("unknown option \(argument)\n\(usage)", status: 2) }
        scripts.append(argument)
    }
}
if scripts.isEmpty, isatty(STDIN_FILENO) == 0 {
    let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    scripts = input.components(separatedBy: "\n")
        .map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}
let readOnly = !scripts.contains(where: { !$0.isEmpty })
if readOnly, dryRun || (!read && shotFile == nil) { fail("no keys given\n\(usage)", status: 2) }

var steps: [Step] = []
for script in scripts {
    do { steps += try parseScript(script) } catch let error as ScriptError {
        fail(error.message, status: 2)
    }
}
let list: [Event]
let stillDown: Set<UInt16>
do { (list, stillDown) = try events(of: steps) } catch let error as ScriptError {
    fail(error.message, status: 2)
}
if !stillDown.isEmpty {
    let names = modifierKeyCodes.filter { stillDown.contains($0.value) }.map { "{hold:\($0.key)}" }.sorted()
    fail("\(names.joined(separator: " ")) without a {release:...} by the end of the keys: the modifier "
        + "would stay down after the tool exits", status: 2)
}

if dryRun {
    for event in list { print(describe(event)) }
    exit(0)
}

if appID != nil, front { fail("--app and --front together\n\(usage)", status: 2) }
if appID == nil, !front {
    fail("""
        a live run needs --app BUNDLE_ID (for example --app com.apple.TextEdit) or --front: without \
        them the keys would go to whatever is in front, usually the terminal that started this, \
        where they run as a shell command. Nothing was typed.
        """, status: 2)
}

if !readOnly, isTerminalLike(appID) {
    fail("\(appID ?? "") is a terminal, an editor with a terminal or the Claude app: the keys would run as a "
        + "command or go out as a message. Nothing was typed.", status: 4)
}

guard AXIsProcessTrusted() else {
    fail("""
        this program may not post key events or read other applications: the program it runs in \
        (the terminal, or the app hosting the agent, as macOS counts it) needs Accessibility in \
        System Settings > Privacy & Security > Accessibility. Nothing was typed.
        """, status: 3)
}

if let appID {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: appID).first else {
        fail("\(appID) is not running", status: 4)
    }
    app.activate()
    // A command-line process is not the active app, and macOS 14 and later may ignore its
    // activate(); LaunchServices brings the app forward for it.
    let deadline = Date(timeIntervalSinceNow: 3)
    var opened = false
    while frontApplication()?.bundleIdentifier != appID {
        if Date() > deadline { fail("\(appID) did not come to the front; nothing was typed", status: 4) }
        if !opened, Date() > deadline.addingTimeInterval(-2.4) {
            opened = true
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = ["-b", appID]
            try? open.run()
            open.waitUntilExit()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    }
    sleep(milliseconds: 200)  // the window takes the focus a little after the app is in front
}
guard let target = frontApplication() else { fail("no application is in front; nothing was typed", status: 4) }
if readOnly {
    // Nothing is typed: reading the terminal itself does no harm.
    var status: Int32 = 0
    if read, !readBack() { status = 1 }
    if let shotFile, !shoot(shotFile) { status = 1 }
    exit(status)
}
if isAncestor(target.processIdentifier) || isTerminalLike(target.bundleIdentifier) {
    fail("""
        the application in front (\(target.bundleIdentifier ?? "pid \(target.processIdentifier)")) is the \
        terminal or host app this tool runs in, or a terminal-like app, where the keys would run as a \
        command: use --app \
        with the application to type into. Nothing was typed.
        """, status: 4)
}
FileHandle.standardError.write(Data(
    "zhiyi-livekeys: typing \(list.count) events into \(target.bundleIdentifier ?? "?")\n".utf8))

targetPid = target.processIdentifier

for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
    signal(signalNumber) { received in
        // Not async-signal-safe, but the alternative is a modifier left down for the whole session.
        signal(received, SIG_IGN)
        releasePressedModifiers()
        _exit(128 + received)
    }
}
post(list, delay: delay)
releasePressedModifiers()  // a checked script leaves nothing down; kept as a safety net
sleep(milliseconds: wait)

var status: Int32 = 0
if read, !readBack() { status = 1 }
if let shotFile, !shoot(shotFile) { status = 1 }
exit(status)
