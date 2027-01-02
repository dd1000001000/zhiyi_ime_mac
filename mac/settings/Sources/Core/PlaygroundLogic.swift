// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page's MCP card (settings/web/playground/mcp.js; on the Playground page until 1.9.6): how an AI app
// connects to zhiyi-mcp, and the changes AI made, which the input method keeps (kMcpRequest
// "history", ControlRequests.swift; the page sends nothing else over it). The switches are ordinary
// settings (SchemaPlayground.swift). The views: App/AdvancedPage.swift and PlaygroundViews.swift.

import Foundation

/// One setting of a change, in the words of the interface language (the input method writes them).
struct McpChangeItem: Equatable, Sendable {
    /// The id of the page the setting is on.
    var page: String
    var name: String
    var title: String
    var oldText: String
    var newText: String
}

/// What one call of an AI app changed.
struct McpChange: Equatable, Sendable {
    /// Local time, "2026-12-22 14:02:31".
    var time: String
    /// The app's name as it gave it; may be empty.
    var client: String
    var method: String
    var items: [McpChangeItem]
}

struct McpConnection: Equatable, Sendable {
    var time: String
    var client: String
}

/// The answer to "history": newest first.
struct McpHistory: Equatable, Sendable {
    var changes: [McpChange]
    /// How many older ones there are.
    var more: Int
    var lastConnection: McpConnection?
}

/// What an AI app is given to connect with.
enum McpProgram {
    /// zhiyi-mcp in the input method at `app` (mac/package/build_app.sh).
    static func path(inInputMethodAt app: URL) -> String {
        app.appendingPathComponent("Contents/Helpers/zhiyi-mcp").path
    }

    /// Shown with the fake backend.
    static let samplePath = "/Library/Input Methods/Zhiyi.app/Contents/Helpers/zhiyi-mcp"

    /// The block an AI app's JSON file takes (web_api_playground.cc connection_json).
    static func json(_ path: String) -> String {
        """
        {
          "mcpServers": {
            "zhiyi": {
              "type": "stdio",
              "command": \(JSONValue.string(path).serialized()),
              "args": []
            }
          }
        }
        """
    }
}

/// The changes in words (mcp.js).
struct McpText {
    let strings: UIStrings
    var today: Int = ProfileDays.today()

    /// A title without the colon some labels end with.
    static func clean(_ title: String) -> String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix(":") || text.hasSuffix("：") { text.removeLast() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    func pageName(_ id: String) -> String {
        guard let page = SettingsPage(rawValue: id) else { return id }
        return strings(PageRegistry.info(for: page).titleKey)
    }

    /// "Skin › Layout: Horizontal → Vertical".
    func line(_ item: McpChangeItem) -> String {
        strings.format("playground.mcp.change", [pageName(item.page), Self.clean(item.title), item.oldText, item.newText])
    }

    /// "claude-ai · today 14:02".
    func under(_ change: McpChange) -> String {
        (change.client.isEmpty ? "" : change.client + " · ") + when(change.time)
    }

    func connection(_ last: McpConnection) -> String {
        last.client.isEmpty ? strings.format("playground.mcp.last_connection_unnamed", [when(last.time)])
            : strings.format("playground.mcp.last_connection", [last.client, when(last.time)])
    }

    /// "2026-12-22 14:02:31" as "today 14:02", "yesterday 14:02", "Dec 20 14:02", with the year when it
    /// is another one; anything else as it is.
    func when(_ time: String) -> String {
        let parts = time.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 2, let day = ProfileDays.parse(String(parts[0])),
              parts[1].range(of: #"^[0-9]{2}:[0-9]{2}"#, options: .regularExpression) != nil else { return time }
        let clock = String(parts[1].prefix(5))
        switch today - day {
        case 0: return strings.format("playground.mcp.today", [clock])
        case 1: return strings.format("playground.mcp.yesterday", [clock])
        default:
            let sameYear = ProfileDays.date(day).year == ProfileDays.date(today).year
            return date(day, sameYear ? "MMMd" : "yMMMd") + " " + clock
        }
    }

    private func date(_ day: Int, _ template: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: ProfileDays.utcDate(day))
    }
}

@MainActor
final class PlaygroundController: ObservableObject {
    enum Tab: String, CaseIterable, Sendable {
        case methods, changes

        var titleKey: String { "playground.mcp.tab_" + rawValue }
    }

    @Published var tab = Tab.methods
    /// Nil until it was read, and when it cannot be.
    @Published private(set) var history: McpHistory?
    /// The input method did not answer.
    @Published private(set) var unread = false

    /// The path of zhiyi-mcp; nil when this program is not inside an input method.
    let program: String?
    private let requester: any ControlRequester
    private let model: ConfigModel
    /// The last request: an older one's answer is dropped.
    private var asked = 0

    init(requester: any ControlRequester, model: ConfigModel, program: String?) {
        self.requester = requester
        self.model = model
        self.program = program
    }

    // MARK: Numbers of the configuration

    private func number(_ key: ConfigKey, _ fallback: Int) -> Int {
        min(max(model.value(key).intValue ?? fallback, 1), 100)
    }

    /// How many changes are shown first.
    var shown: Int { number(McpKeys.historyShown, 5) }
    /// How many "more" adds.
    var step: Int { number(McpKeys.changesPerReply, 20) }

    // MARK: The changes

    /// The answer to the newest request; nil when another was sent meanwhile.
    private func ask(skip: Int, limit: Int) async -> Result<McpHistory, Error>? {
        asked += 1
        let mine = asked
        let answer: Result<McpHistory, Error>
        do {
            answer = .success(try await requester.mcpHistory(skip: skip, limit: limit))
        } catch {
            answer = .failure(error)
        }
        // The page went away, or it asks again: this is not the input method's answer.
        if Task.isCancelled { return nil }
        return mine == asked ? answer : nil
    }

    private func unavailable() {
        history = nil
        unread = true
    }

    /// The newest changes: when the page is shown, the app comes to the front or the settings change.
    /// With nothing new the list stays as it is, also when more of it is shown.
    func load() async {
        guard let answer = await ask(skip: 0, limit: shown) else { return }
        guard case .success(let read) = answer else { return unavailable() }
        unread = false
        if var kept = history, read.more + read.changes.count == kept.more + kept.changes.count,
           read.changes.first == kept.changes.first {
            kept.lastConnection = read.lastConnection
            if kept != history { history = kept }
        } else {
            history = read
        }
    }

    /// How many the "more" button says it shows; nil without the button.
    var moreCount: Int? { history.flatMap { $0.more > 0 ? min($0.more, step) : nil } }
    /// Whether "fewer" is there: everything is shown, and more than at first.
    var canShowLess: Bool { history.map { $0.more == 0 && $0.changes.count > shown } ?? false }

    func more() async {
        guard let before = history, before.more > 0,
              let answer = await ask(skip: before.changes.count, limit: step) else { return }
        guard case .success(let read) = answer else { return unavailable() }
        history = McpHistory(changes: before.changes + read.changes, more: read.more, lastConnection: read.lastConnection)
    }

    func less() {
        guard var kept = history, kept.changes.count > shown else { return }
        kept.more += kept.changes.count - shown
        kept.changes = Array(kept.changes.prefix(shown))
        history = kept
    }

    // MARK: Search

    /// A search result for a row of one of the two tabs shows that tab.
    func reveal(_ anchor: String) {
        if anchor == "mcp-methods" { tab = .methods }
        if anchor == "mcp-changes" { tab = .changes }
    }
}
