// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Advanced page: U mode and V mode (Windows 1.9.0: the aux-code options are each pinyin method's
// and the punctuation is Simplified Chinese's, on the Languages & input page), and the MCP card
// (settings/web/playground/mcp.js, on this page since Windows 1.9.6): an AI app may see and change
// settings through zhiyi-mcp. The switch, what is sent to the AI's provider (always shown), how to
// connect, one switch per method, and the changes AI made. The parts are PlaygroundViews.swift; the
// rules Core/PlaygroundLogic.swift and Core/SchemaPlayground.swift.

import SwiftUI

struct AdvancedPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var playground: PlaygroundController
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr("nav.advanced")) {
            Section(text.tr("advanced.card")) {
                HintedToggle(title: text.tr("advanced.u_mode"), hint: text.tr("advanced.u_mode_hint"),
                             isOn: model.boolBinding("advanced.u_mode"))
                    .searchAnchor("u-mode")
                HintedToggle(title: text.tr("advanced.v_mode"), hint: text.tr("advanced.v_mode_hint"),
                             isOn: model.boolBinding("advanced.v_mode"))
                    .searchAnchor("v-mode")
            }
            Section {
                HintedToggle(title: text.tr("playground.mcp.title"), hint: text.tr("playground.mcp.desc"),
                             isOn: model.boolBinding("playground.mcp.enable"))
                    .searchAnchor("mcp-enable")
                HintText(text.tr("playground.mcp.sent"))
            }
            Section {
                McpServerRow().searchAnchor("mcp-server")
            }
            Section {
                McpTabs()
                if playground.tab == .methods {
                    McpMethodRows().searchAnchor("mcp-methods")
                } else {
                    McpChangeRows().searchAnchor("mcp-changes")
                }
            }
        }
        // A search result: the tab its row is in opens before the page scrolls to it.
        .onChange(of: router.target, initial: true) { _, target in
            if let target { playground.reveal(target.anchor) }
        }
        // The changes are read when the page is shown, when the settings change (an AI app may have
        // changed them) and when the app comes to the front.
        .task(id: model.document) { await playground.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await playground.load() }
        }
    }
}
