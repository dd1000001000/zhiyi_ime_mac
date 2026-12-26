// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Playground page (settings/web/pages/playground.js, playground/mcp.js of Windows 1.9.3): an AI
// app may see and change settings through zhiyi-mcp. The switch, what is sent to the AI's provider
// (always shown), how to connect, one switch per method, and the changes AI made. The parts are
// PlaygroundViews.swift; the rules Core/PlaygroundLogic.swift and Core/SchemaPlayground.swift.
// Under it the card of 高级模型 (AdvancedViews.swift), which opens sub-pages.

import SwiftUI

struct PlaygroundPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var playground: PlaygroundController
    @EnvironmentObject var advanced: AdvancedController
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr(advanced.place?.titleKey ?? "nav.playground")) {
            if let place = advanced.place { AdvancedPlaceView(place: place) } else { cards }
        }
        .onExitCommand { if advanced.place != nil { advanced.back() } }
        .modifier(AdvancedAlerts())
        .modifier(MemoryDialogs())
        // A search result: the sub-page or the tab its row is in opens before the page scrolls to it.
        .onChange(of: router.target, initial: true) { _, target in
            if let target {
                playground.reveal(target.anchor)
                advanced.reveal(target.anchor)
            }
        }
        // The changes are read when the page is shown, when the settings change (an AI app may have
        // changed them) and when the app comes to the front.
        .task(id: model.document) { await playground.load() }
        .task { await advanced.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await playground.load()
                await advanced.refresh()
            }
        }
    }

    @ViewBuilder private var cards: some View {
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
        AdvancedModelCard()
    }
}
