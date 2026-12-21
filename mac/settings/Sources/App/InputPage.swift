// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The Languages & input page (Windows 1.9.0, issue #62; settings/web/pages/input.js): the switch
// card and the list of languages with their methods; a language's or a method's name opens its own
// sub-page under a breadcrumb, and ‹, Esc or ⌘[ go back to the list. A search result for one of a
// panel's rows opens the panel it is in (InputController.reveal). The parts are InputPanels.swift;
// the rules Core/InputRules.swift and Core/InputLogic.swift.

import SwiftUI

struct InputPage: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var input: InputController
    @EnvironmentObject var schemes: SchemeCatalog
    @EnvironmentObject var manager: SchemeController
    @EnvironmentObject var router: Router

    var body: some View {
        let state = input.state
        let title = input.open.map { panel in
            panel.method.map { _ in
                text.strings.format("input.panel_title", [text.tr(InputNames.language(panel.language)),
                                                          InputNames.method(panel.language, panel.method ?? "", state: state, strings: text.strings)])
            } ?? text.strings.format("input.panel_lang_title", [text.tr(InputNames.language(panel.language))])
        } ?? text.tr("nav.input")
        PageScaffold(title: title) {
            if let panel = input.open {
                Section { InputCrumbs(panel: panel) }
                InputPanelView(panel: panel)
            } else {
                InputSwitchCard()
                InputLanguageList()
            }
        }
        .onExitCommand { if input.open != nil { input.show(nil) } }
        .modifier(SchemeDialogs())
        .modifier(PunctuationDialogs())
        .modifier(TableImportDialogs())
        // A search result: the panel its row is in opens before the page scrolls to it.
        .onChange(of: router.target, initial: true) { _, target in
            if let target { input.reveal(target.anchor) }
        }
        // A table deleted or Traditional's files gone: an open sub-page that is no more goes back.
        .onChange(of: model.document) { _, _ in input.dropGonePanel() }
        .task { await input.load() }
        .task { await schemes.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                await input.load()
                await schemes.load()
                // A scheme imported again under its name meanwhile.
                schemes.forgetKeyboard()
            }
        }
    }
}
