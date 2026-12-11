// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The sidebar with its search box (Command+F), the results, and what a page does for the row a
// result names: scrolls it into view and marks it for a moment. What matches: Core/SettingsSearch.swift.

import AppKit
import SwiftUI

/// The list of pages under the search box; while something is typed, the results instead.
struct SettingsSidebar: View {
    @ObservedObject var search: SearchController
    @ObservedObject var router: Router
    @ObservedObject var text: Localizer
    /// The rows that are not on their page now (asked when a result is chosen).
    let hiddenRows: @MainActor () -> Set<String>

    var body: some View {
        VStack(spacing: 0) {
            SearchBox(search: search, query: search.query, focusRequests: search.focusRequests,
                      placeholder: text.tr("web.search"), choose: choose)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            if search.searching {
                SearchResultsList(search: search, empty: text.tr("web.search_none"), choose: choose)
            } else {
                List(PageRegistry.sidebar, id: \.page, selection: selection) { info in
                    Label(text.tr(info.titleKey), systemImage: info.symbol).tag(info.page)
                }
            }
        }
        // Command+F, wherever the keyboard is in the window.
        .background {
            Button(text.tr("web.search")) { search.focus() }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .onChange(of: text.strings.language, initial: true) { _, _ in
            search.follow(text.strings, from: text.directory)
        }
    }

    private func choose(_ number: Int) {
        search.choose(number, router: router, hidden: hiddenRows())
    }

    private var selection: Binding<SettingsPage?> {
        Binding(get: { MainActor.assumeIsolated { router.selection } },
                set: { page in MainActor.assumeIsolated { if let page { router.select(page) } } })
    }
}

/// The system's search field: the arrows move in the results, Return opens one, Esc empties the
/// box. While an input method is composing in it, those keys are the input method's.
struct SearchBox: NSViewRepresentable {
    let search: SearchController
    let query: String
    let focusRequests: Int
    let placeholder: String
    let choose: @MainActor (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))  // also the field's clear button
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.focused = focusRequests
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.box = self
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        if field.stringValue != query { field.stringValue = query }
        if context.coordinator.focused != focusRequests {
            context.coordinator.focused = focusRequests
            // Not during the view update.
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var box: SearchBox
        var focused = 0

        init(_ box: SearchBox) { self.box = box }

        @objc func changed(_ field: NSSearchField) { box.search.query = field.stringValue }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { changed(field) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            if textView.hasMarkedText() { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)):
                box.search.move(-1)
            case #selector(NSResponder.moveDown(_:)):
                box.search.move(1)
            case #selector(NSResponder.insertNewline(_:)):
                box.choose(box.search.active)
            case #selector(NSResponder.cancelOperation(_:)):
                box.search.cancel()
                textView.string = ""
            default:
                return false
            }
            return true
        }
    }
}

struct SearchResultsList: View {
    @ObservedObject var search: SearchController
    let empty: String
    let choose: @MainActor (Int) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if search.results.isEmpty {
                        Text(empty)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                    ForEach(Array(search.results.enumerated()), id: \.element.id) { number, result in
                        Button { choose(number) } label: {
                            SearchResultRow(result: result, active: number == search.active)
                        }
                        .buttonStyle(.plain)
                        .id(result.id)
                        .accessibilityAddTraits(number == search.active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
            .onChange(of: search.active) { _, active in
                if search.results.indices.contains(active) { proxy.scrollTo(search.results[active].id) }
            }
        }
    }
}

/// "Page › Title" with what matched marked, and under it the other text that matched.
struct SearchResultRow: View {
    let result: SearchResult
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(heading)
                .fixedSize(horizontal: false, vertical: true)
            if let snippet = result.snippet {
                Text(under(snippet))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.accentColor.opacity(active ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var heading: AttributedString {
        var title = AttributedString()
        for (index, character) in result.title.enumerated() {
            var piece = AttributedString(String(character))
            if result.marked.contains(index) { Self.mark(&piece) }
            title += piece
        }
        if result.isPage { return title }
        var page = AttributedString(result.pageName + " › ")
        page.foregroundColor = .secondary
        return page + title
    }

    private func under(_ snippet: SearchResult.Snippet) -> AttributedString {
        var match = AttributedString(snippet.match)
        Self.mark(&match)
        return AttributedString(snippet.before) + match + AttributedString(snippet.after)
    }

    private static func mark(_ piece: inout AttributedString) {
        piece.foregroundColor = .accentColor
        piece.inlinePresentationIntent = .stronglyEmphasized
    }
}

// MARK: The row on the page

private struct SearchTargetKey: EnvironmentKey {
    static let defaultValue: SearchTarget? = nil
}

extension EnvironmentValues {
    /// The row a search result asked for (Router.target).
    var searchTarget: SearchTarget? {
        get { self[SearchTargetKey.self] }
        set { self[SearchTargetKey.self] = newValue }
    }
}

struct SearchAnchor: ViewModifier {
    let anchor: String
    @Environment(\.searchTarget) private var target
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(target?.anchor == anchor ? 0.2 : 0))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -4)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.4), value: target)
            .id(anchor)
    }
}

extension View {
    /// Names the row for the search (SettingsSearch.rows). On one view of a form, never on a
    /// section or a group of views.
    func searchAnchor(_ anchor: String) -> some View { modifier(SearchAnchor(anchor: anchor)) }
}
