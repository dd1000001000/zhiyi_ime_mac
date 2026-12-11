// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The pieces the pages are made of.

import AppKit
import SwiftUI

/// A page: a grouped form under the title of the page.
struct PageScaffold<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.searchTarget) private var target

    var body: some View {
        ScrollViewReader { proxy in
            Form { content() }
                .formStyle(.grouped)
                .glassPage()
                .navigationTitle(title)
                // The row a search result named (SearchViews.swift), once the page has its rows.
                .task(id: target) {
                    guard let target else { return }
                    try? await Task.sleep(for: .milliseconds(150))
                    if Task.isCancelled { return }
                    proxy.scrollTo(target.anchor, anchor: .center)
                }
        }
    }
}

/// A toggle with an explanation under it.
struct HintedToggle: View {
    let title: String
    var hint: String?
    @Binding var isOn: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(title, isOn: $isOn)
            if let hint {
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct HintText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Every link to a web page: clicked it opens, and its context menu copies the address
/// (settings/editor_about_panel.cc AboutLinkProc).
struct WebLink: View {
    let title: String
    let url: URL
    init(_ title: String, destination url: URL) {
        self.title = title
        self.url = url
    }

    @EnvironmentObject var text: Localizer
    @State private var copyFailed = false

    var body: some View {
        Link(title, destination: url)
            .contextMenu {
                Button(text.tr("about.copy_link")) { copyFailed = !Self.copy(url, to: .general) }
            }
            .alert(text.tr("about.copy_failed"), isPresented: $copyFailed) {
                Button(text.tr("button.ok"), role: .cancel) {}
            }
    }

    /// The address on the pasteboard as text; false when it does not take it.
    static func copy(_ url: URL, to pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(url.absoluteString, forType: .string)
    }
}

/// What a page that is not connected to the input method yet says.
struct PendingNote: View {
    @EnvironmentObject var text: Localizer
    var body: some View {
        Label(text.tr("mac.pending"), systemImage: "hourglass").foregroundStyle(.secondary)
    }
}
