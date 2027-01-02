// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Playground page (settings/web/pages/playground.js): the card of 高级模型 (AdvancedViews.swift), which
// opens sub-pages. The MCP card is on the Advanced page since Windows 1.9.6.

import SwiftUI

struct PlaygroundPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var advanced: AdvancedController
    @EnvironmentObject var models: ModelsController
    @EnvironmentObject var router: Router

    var body: some View {
        PageScaffold(title: text.tr(advanced.place?.titleKey ?? "nav.playground")) {
            if let place = advanced.place { AdvancedPlaceView(place: place) } else { AdvancedModelCard() }
        }
        .onExitCommand { if advanced.place != nil { advanced.back() } }
        .modifier(AdvancedAlerts())
        .modifier(MemoryDialogs())
        .modifier(ModelsDialogs())  // a plugin chosen for a function that could not be confirmed
        // A search result: the sub-page its row is in opens before the page scrolls to it.
        .onChange(of: router.target, initial: true) { _, target in
            if let target { advanced.reveal(target.anchor) }
        }
        .task {
            await advanced.refresh()
            await models.refresh()  // the plugins its functions can use, and how they do
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await advanced.refresh()
                await models.refresh()
            }
        }
    }

}
