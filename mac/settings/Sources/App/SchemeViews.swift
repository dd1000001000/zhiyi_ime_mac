// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// "Import…" and "Manage…" under the scheme pickers of the pinyin panels (Languages & input), the "Manage schemes" sheet
// and the questions. What they show and do is Core/SchemeLogic.swift (SchemeController). As in
// BackupViews.swift every question is an `.alert(` whose `isPresented:` follows the controller and
// whose buttons each move it on.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The two buttons under a scheme picker.
struct SchemeButtons: View {
    let kind: SchemeKind
    /// The method's scheme path (methods.<l>.<m>.*_scheme) an import from its panel is chosen for;
    /// nil: the old key.
    var path: String? = nil
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var manager: SchemeController

    var body: some View {
        HStack {
            Spacer()
            if manager.working && !manager.managing { ProgressView().controlSize(.small) }
            Button(text.tr("scheme.import")) { chooseSchemeToImport() }
                .disabled(manager.tool == nil || manager.working)
            Button(text.tr("input.scheme_all")) { manager.open(kind) }
                .disabled(manager.tool == nil)
        }
    }

    private func chooseSchemeToImport() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        // An aux scheme also takes a plain table (Windows 1.9.1, issue #91; web_api_lists.cc
        // schemes.import): its types, or any file; a shuangpin scheme only a pack.
        var types: AuxTableTypes?
        if kind == .aux {
            panel.message = text.tr("scheme.pick_aux")
            types = AuxTableTypes(panel: panel, typesTitle: text.tr("scheme.aux_file_type"), anyTitle: text.tr("wordlists.filter_any"))
        } else {
            panel.message = text.tr("scheme.import")
            panel.allowedContentTypes = [.zip]
        }
        let answer = panel.runModal()
        withExtendedLifetime(types) {}
        guard answer == .OK, let url = panel.url else { return }
        manager.importPath = path
        Task { await manager.importPack(url) }
    }
}

/// The file panel's choice of types for an aux scheme: packs and tables (*.zip, *.txt, *.tsv,
/// *.csv, *.yaml), or all files (the two filters of the Windows dialog).
@MainActor
final class AuxTableTypes: NSObject {
    static let extensions = ["zip", "txt", "tsv", "csv", "yaml"]
    static var tableTypes: [UTType] { extensions.compactMap { UTType(filenameExtension: $0) } }

    private weak var panel: NSOpenPanel?

    init(panel: NSOpenPanel, typesTitle: String, anyTitle: String) {
        self.panel = panel
        super.init()
        let menu = NSPopUpButton(frame: .zero, pullsDown: false)
        menu.addItems(withTitles: [typesTitle, anyTitle])
        menu.target = self
        menu.action = #selector(picked(_:))
        menu.sizeToFit()
        let box = NSView(frame: NSRect(x: 0, y: 0, width: menu.frame.width + 40, height: menu.frame.height + 16))
        menu.setFrameOrigin(NSPoint(x: 20, y: 8))
        box.addSubview(menu)
        panel.accessoryView = box
        panel.isAccessoryViewDisclosed = true
        panel.allowedContentTypes = Self.tableTypes
    }

    @objc private func picked(_ sender: NSPopUpButton) {
        panel?.allowedContentTypes = sender.indexOfSelectedItem == 0 ? Self.tableTypes : []
    }
}

/// The list of one kind of scheme, what the chosen one says about itself, and what can be done
/// with it.
struct SchemeManagerSheet: View {
    @ObservedObject var manager: SchemeController
    @ObservedObject var text: Localizer

    var body: some View {
        let rows = manager.rows(text.strings)
        let entry = manager.chosen
        let details = manager.details(text.strings)
        VStack(alignment: .leading, spacing: 10) {
            Text(text.tr("scheme.manager_title")).font(.title3.bold())
            Picker("", selection: tab) {
                Text(text.tr("scheme.tab_shuangpin")).tag(SchemeKind.shuangpin)
                Text(text.tr("scheme.tab_aux")).tag(SchemeKind.aux)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(rows) { SchemeRowView(row: $0, chosen: $0.id == entry?.ref, manager: manager, text: text) }
                    }
                    .padding(4)
                }
                // The chosen one is in view when the rows arrive and when the tab changes.
                .onChange(of: rows.map(\.id), initial: true) { _, _ in
                    if let ref = manager.chosen?.ref { proxy.scrollTo(ref) }
                }
            }
            .frame(height: 250)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(text.tr("scheme.manager_title"))
            ScrollView {
                Text(details.text)
                    .font(details.table ? .system(.callout, design: .monospaced) : .callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
            }
            .frame(height: 140)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            HStack {
                Button(text.tr("scheme.export")) { chooseExportFile() }
                    .disabled(!(entry?.canExport ?? false) || manager.working)
                Button(text.tr("scheme.delete")) { manager.askDelete() }
                    .disabled(!(entry?.canDelete ?? false) || manager.working)
                Button(text.tr("scheme.recheck")) { Task { await manager.recheck() } }
                    .disabled(entry?.builtin ?? true || manager.working)
                Button(text.tr(manager.tab == .shuangpin ? "scheme.view_keys" : "scheme.view_table")) {
                    Task { await manager.view() }
                }
                .disabled(entry == nil || manager.working)
                Button(text.tr("scheme.open_folder")) { manager.openChosenFolder() }
                    .disabled(entry?.folder.isEmpty ?? true)
                if manager.working { ProgressView().controlSize(.small) }
                Spacer()
                Button(text.tr("scheme.close")) { manager.managing = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .modifier(SchemeAlerts(manager: manager, text: text, inSheet: true))
    }

    private var tab: Binding<SchemeKind> {
        Binding(get: { MainActor.assumeIsolated { manager.tab } },
                set: { kind in MainActor.assumeIsolated { manager.show(tab: kind) } })
    }

    private func chooseExportFile() {
        guard let ref = manager.chosen?.ref else { return }
        let panel = NSSavePanel()
        panel.title = text.tr("scheme.export_title")
        panel.nameFieldStringValue = manager.exportName
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await manager.export(ref, to: url) }
    }
}

/// A scheme: its name and where it is from, its state, and its version, author and license. A click
/// picks it for the buttons below.
struct SchemeRowView: View {
    let row: SchemeRow
    let chosen: Bool
    @ObservedObject var manager: SchemeController
    @ObservedObject var text: Localizer

    var body: some View {
        Button {
            manager.select(row.id)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name).lineLimit(1).truncationMode(.tail)
                    if row.inUse { SkinTag(tag: .init(text: text.tr("skin.tag_in_use"), kind: .use)) }
                    SkinTag(tag: .init(text: row.source, kind: .plain))
                    Spacer(minLength: 8)
                    Text(row.state)
                        .font(.callout)
                        .lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(color)
                }
                if !row.facts.isEmpty {
                    Text(row.facts).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chosen ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var color: Color {
        switch row.tone {
        case .plain: .secondary
        case .warning: .orange
        case .error: .red
        }
    }
}

/// The manager's sheet, and the questions of the page it is on.
struct SchemeDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var manager: SchemeController

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: managing) { SchemeManagerSheet(manager: manager, text: text) }
            .modifier(SchemeAlerts(manager: manager, text: text, inSheet: false))
    }

    private var managing: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { manager.managing } },
                set: { shown in MainActor.assumeIsolated { if !shown { manager.managing = false } } })
    }
}

/// Replace or keep both, which scheme of a table, delete, and what an action had to say. A question is shown by the page, or
/// by the manager's sheet while that is up (the page could not show one over it).
struct SchemeAlerts: ViewModifier {
    @ObservedObject var manager: SchemeController
    @ObservedObject var text: Localizer
    let inSheet: Bool

    func body(content: Content) -> some View {
        content
            .alert(question.title, isPresented: asksExists, actions: {
                Button(text.tr("web.replace"), role: .destructive) { manager.answerExists("--replace") }
                Button(text.tr("web.keep_both")) { manager.answerExists("--rename") }
                Button(text.tr("button.cancel"), role: .cancel) { manager.answerExists(nil) }
            }, message: { Text(question.message) })
            .alert(question.title, isPresented: asksColumn, actions: {
                // A table of several aux schemes: a button each (schemes.js ask "column").
                ForEach(Array(columns.enumerated()), id: \.offset) { index, name in
                    Button(name) { manager.answerColumn(index) }
                }
                Button(text.tr("button.cancel"), role: .cancel) { manager.answerColumn(nil) }
            }, message: { Text(question.message) })
            .alert(question.title, isPresented: asksDelete, actions: {
                Button(text.tr("scheme.delete"), role: .destructive) { manager.answerDelete(true) }
                Button(text.tr("button.cancel"), role: .cancel) { manager.answerDelete(false) }
            }, message: { Text(question.message) })
            .alert(said.title, isPresented: says, actions: {
                Button(text.tr("button.ok"), role: .cancel) { manager.message = nil }
            }, message: { Text(said.message) })
    }

    private var question: PromptText { PromptText(manager.question?.text.resolve(text.strings) ?? "") }

    /// The first line as the title, the lines under it as the message.
    private var said: (title: String, message: String) {
        let whole = manager.message?.resolve(text.strings) ?? ""
        guard let split = whole.firstIndex(of: "\n") else { return (whole, "") }
        return (String(whole[..<split]), String(whole[whole.index(after: split)...]))
    }

    private var shown: Bool { manager.managing == inSheet }

    private var asksExists: Binding<Bool> {
        let shown = shown
        return Binding(get: { MainActor.assumeIsolated { shown && manager.question?.kind == .exists } }, set: { _ in })
    }

    private var columns: [String] {
        if case let .column(names)? = manager.question?.kind { return names }
        return []
    }

    private var asksColumn: Binding<Bool> {
        let shown = shown
        return Binding(get: { MainActor.assumeIsolated {
            if shown, case .column? = manager.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

    private var asksDelete: Binding<Bool> {
        let shown = shown
        return Binding(get: { MainActor.assumeIsolated {
            if shown, case .delete? = manager.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

    private var says: Binding<Bool> {
        let shown = shown
        return Binding(get: { MainActor.assumeIsolated { shown && manager.message != nil } }, set: { _ in })
    }
}
