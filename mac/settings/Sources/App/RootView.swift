// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The window: the sidebar of pages, the page, and the banner that says a save failed.

import AppKit
import SwiftUI

struct SettingsRootView: View {
    @ObservedObject var model: ConfigModel
    @ObservedObject var router: Router
    @ObservedObject var text: Localizer
    /// Backup, word lists and phrases (their controllers outlive the pages).
    let files: UserFiles
    /// Offered on the "not running" pane; nil when this program is not inside an input method.
    var inputMethod: InputMethodStarter? = nil

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(search: files.search, router: router, text: text, hiddenRows: hiddenRows)
                .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            GlassPane {
                VStack(spacing: 0) {
                    if let failure = model.failure { FailureBanner(failure: failure) }
                    switch model.loadState {
                    case .ready: pageView(router.selection)
                    // Updating needs nothing from the input method, and may be what repairs it.
                    case .failed where router.selection == .update: pageView(.update)
                    // Nor do the setup guide (it says how to get the input method running) and the
                    // About page (the diagnostics are for when something does not work).
                    case .failed where router.selection == .guide: pageView(.guide)
                    case .failed where router.selection == .about: pageView(.about)
                    case .failed(.serverUnavailable): NotRunningView(starter: inputMethod)
                    case .failed(let error): LoadFailedView(error: error)
                    case .notLoaded, .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        // What Traditional data the input method has, at the start: the setup guide, About and the
        // search need it before the Languages & input page is opened.
        .task { await files.input.loadAvailability() }
        .environment(\.searchTarget, router.target)
        // Light or dark as General > Settings window theme says, also for its questions and panels.
        .onChange(of: model.windowLook, initial: true) { _, look in
            switch look {
            case .system: NSApplication.shared.appearance = nil
            case .light: NSApplication.shared.appearance = NSAppearance(named: .aqua)
            case .dark: NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
            }
        }
        // The reminder of a new version, over whichever page is shown.
        .modifier(UpdatePromptAlert())
        .environmentObject(files.updates)
        .environmentObject(model)
        .environmentObject(text)
        .environmentObject(files.backup)
        .environmentObject(files.wordLists)
        .environmentObject(files.phrases)
        .environmentObject(files.punctuation)
        .environmentObject(files.schemes)
        .environmentObject(files.schemeManager)
        .environmentObject(files.packs)
        .environmentObject(files.learning)
        .environmentObject(files.voice)
        .environmentObject(files.ownVoice)
        .environmentObject(files.models)
        .environmentObject(files.skins)
        .environmentObject(files.guide)
        .environmentObject(files.diagnostics)
        .environmentObject(files.input)
        .environmentObject(files.tables)
        .environmentObject(files.profile)
        .environmentObject(files.playground)
        .environmentObject(files.advanced)
        .environmentObject(files.memory)
        .environmentObject(router)
        .frame(minWidth: 720, minHeight: 480)
        .glassWindow()
        .navigationTitle(text.tr("window.title"))
    }

    /// The rows a search result may name that are not on their page as things are: the rows of
    /// Traditional's methods and About's data sources while their data is not installed (search.js
    /// leaves them out).
    private func hiddenRows() -> Set<String> {
        var hidden = InputPlaces.hiddenAnchors(files.input.availability)
        // About's data sources card is shown with Traditional's data only (about.js).
        if !files.input.availability.hantReady { hidden.formUnion(["about-data", "uni-mixed-hant"]) }
        // 混输's key has its row while 混输 is switched on.
        if !files.input.mixedTicked { hidden.insert("uni-mixed-key") }
        return hidden
    }

    @ViewBuilder
    func pageView(_ page: SettingsPage) -> some View {
        switch page {
        case .input: InputPage()
        case .general: GeneralPage()
        case .skin: SkinPage()
        case .keys: KeysPage()
        case .dictionary: DictionaryPage()
        case .wordlists: WordListsPage()
        case .phrases: PhrasesPage()
        case .voice: VoicePage()
        case .learning: LearningPage()
        case .models: ModelsPage()
        case .advanced: AdvancedPage()
        case .playground: PlaygroundPage()
        case .profile: ProfilePage()
        case .privacy: PrivacyPage()
        case .about: AboutPage()
        case .update: UpdatePage()
        case .guide: GuidePage()
        }
    }
}

struct FailureBanner: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    let failure: ConfigModel.Failure

    var body: some View {
        HStack(alignment: .top) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(ErrorMessages.text(for: failure.error, strings: text.strings))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(text.tr("button.ok")) { model.dismissFailure() }
        }
        .padding(10)
        .background(.yellow.opacity(0.15))
    }
}

struct LoadFailedView: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    let error: SettingsError

    var body: some View {
        VStack(spacing: 12) {
            Text(text.tr("error.load") + ErrorMessages.text(for: error, strings: text.strings))
                .multilineTextAlignment(.center)
            Button(text.tr("mac.retry")) { Task { await model.load() } }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Nothing answers on the control socket: the input method is not running. The window shows this
/// (never made-up settings) and loads by itself when the input method starts and sends its
/// configuration (`ConfigModel.receive`). "Try again" loads again: the backend makes a connection
/// attempt at once (it ends the pause before its next attempt; SocketBackend.loadConfig). Inside
/// an input method's bundle it also offers to start that input method (InputMethodStarter).
struct NotRunningView: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    var starter: InputMethodStarter? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "keyboard").font(.system(size: 40)).foregroundStyle(.secondary)
            Text(text.tr("mac.not_running.title")).font(.title2)
            Text(text.tr("mac.not_running.detail"))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            if let starter { StartInputMethodButton(starter: starter) }
            Button(text.tr("mac.retry")) { Task { await model.load() } }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A light material of its own: without a backdrop under it the symbol and the button of this
        // pane do not draw into the self-test's bitmap (a window that is never shown), and it keeps
        // the pane glassy.
        .background(.ultraThinMaterial)
    }
}

/// The button and what came of it. It does not load the window itself: that would take this pane
/// away while it waits; the first configuration the started input method sends is the load.
struct StartInputMethodButton: View {
    @EnvironmentObject var text: Localizer
    @ObservedObject var starter: InputMethodStarter

    var body: some View {
        VStack(spacing: 8) {
            Button(text.tr("mac.not_running.start")) { Task { await starter.start() } }
                .disabled(!starter.canStart)
            if let message = starter.message {
                Text(text.format(message.key, message.args))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
    }
}
