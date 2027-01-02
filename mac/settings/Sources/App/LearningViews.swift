// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Learning page that are not one configuration value: the two candidate language
// menus, the preview, the language packs, the built-in translator's rows, and the questions and
// notices of the downloads. What they show and do is Core/PackLogic.swift and
// Core/LearningLogic.swift. The voice models use the downloads' parts too (VoiceViews.swift).

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: The language menus

/// A row with a menu of the target languages of `source`.
struct LanguagePicker: View {
    let title: String
    let source: String
    let selection: Binding<String>
    /// Observed so the menu follows a change of the setting that came from elsewhere.
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        LabeledContent(title) {
            LanguagePopUp(items: items, selection: selection, name: title, source: source)
                .fixedSize()
        }
    }

    private var items: [LanguagePopUp.Item] {
        LearningMenus.languages(source: source, selected: selection.wrappedValue,
                                installed: packs.installedTargets(of: source), ready: packs.ready,
                                byPlugin: learning.pluginTargets(of: source), byTranslator: learning.translatorHasAll,
                                translationOff: !learning.translationOn)
            .map { LanguagePopUp.Item(code: $0.code, title: $0.title.resolve(text.strings), enabled: $0.enabled) }
    }
}

/// A pop-up button whose entries can be greyed out one by one (a SwiftUI Picker's cannot).
struct LanguagePopUp: NSViewRepresentable {
    struct Item: Equatable {
        var code: String
        var title: String
        var enabled: Bool
    }

    let items: [Item]
    let selection: Binding<String>
    let name: String
    let source: String

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<String>
        var items: [Item] = []
        init(_ selection: Binding<String>) { self.selection = selection }

        @objc func chosen(_ sender: NSPopUpButton) {
            guard let code = sender.selectedItem?.representedObject as? String, code != selection.wrappedValue else { return }
            selection.wrappedValue = code
        }
    }

    static func identifier(_ source: String) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("zhiyi-target-" + source)
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.autoenablesItems = false
        button.identifier = Self.identifier(source)
        button.target = context.coordinator
        button.action = #selector(Coordinator.chosen(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = selection
        if context.coordinator.items != items {
            context.coordinator.items = items
            let menu = NSMenu()
            menu.autoenablesItems = false
            for item in items {
                // Not addItem(withTitle:), which takes away an entry of the same title.
                let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                entry.representedObject = item.code
                entry.isEnabled = item.enabled
                menu.addItem(entry)
            }
            button.menu = menu
        }
        button.select(button.itemArray.first { $0.representedObject as? String == selection.wrappedValue })
        button.setAccessibilityLabel(name)
    }
}

/// What the chosen languages need to say.
struct LearningNotes: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        if let hint = learning.targetHint { warning(hint.resolve(text.strings)) }
        ForEach(learning.missingPacks, id: \.self) { target in
            warning(text.format("mac.learning.pack_missing", [text.tr("lang." + target)]))
        }
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: The preview

/// A candidate window with the translations of the chosen language, read from its pack, in the
/// layout chosen on the Skins page (learning.js renderPreview): vertical, the gloss on the right of
/// its candidate; horizontal, the candidates side by side, each gloss under its candidate from the
/// left edge of its number, wrapped and never cut (as the candidate window draws it).
struct GlossPreviewView: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        let preview = learning.preview()
        let horizontal = model.string("style.layout") == "horizontal"
        VStack(alignment: .leading, spacing: 2) {
            Text(text.tr("learning.preview") + "   " + preview.typed)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            if horizontal {
                PreviewFlow(spacing: 20, lineSpacing: 6, maxItemWidth: 182) {
                    ForEach(Array(preview.rows.enumerated()), id: \.offset) { index, row in
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(index + 1). \(row.text)").fixedSize()
                            if !row.gloss.isEmpty {
                                Text(GlossPreview.keptTogether(row.gloss))
                                    .font(.caption)
                                    .foregroundStyle(index == 0 ? Color.white : Color.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .foregroundStyle(index == 0 ? Color.white : Color.primary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(index == 0 ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
            } else {
                ForEach(Array(preview.rows.enumerated()), id: \.offset) { index, row in
                    HStack(spacing: 10) {
                        Text("\(index + 1). \(row.text)").fixedSize()
                        Text(row.gloss)
                            .font(.caption)
                            .foregroundStyle(index == 0 ? Color.white : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(index == 0 ? Color.white : Color.primary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(index == 0 ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(8)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
    }
}

/// Lays its views out side by side, top-aligned, going on to the next line when one does not fit
/// (the horizontal preview's flex-wrap).
struct PreviewFlow: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat
    /// A view wider than this on one line is given this width (a long gloss wraps, about ten
    /// lines of its height wide, as learning.css's max-width: 10lh).
    var maxItemWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = place(subviews, width: proposal.width ?? .infinity)
        let width = frames.map(\.maxX).max() ?? 0
        let height = frames.map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, place(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let size = ideal.width <= maxItemWidth ? ideal
                : subview.sizeThatFits(ProposedViewSize(width: maxItemWidth, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return frames
    }
}

// MARK: Language packs and the model

/// Why the data folder cannot be used (or what is wrong in it), and a way to ask again.
struct PackProblem: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController

    var body: some View {
        if let problem = packs.problem {
            Text(problem.resolve(text.strings))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !packs.ready {
            HStack {
                if packs.problem == nil { ProgressView().controlSize(.small) }
                Button(text.tr("mac.retry")) { Task { await packs.load() } }
            }
        }
    }
}

struct OfflinePackagesLink: View {
    @EnvironmentObject var text: Localizer

    var body: some View {
        if let url = URL(string: PackTrust.offlinePackagesPage) {
            WebLink(text.tr("offline.link"), destination: url)
        }
    }
}

/// "Import from file…": a .zip or a manifest, files only as on Windows (editor_offline.cc).
@MainActor
func chooseOfflinePackage(title: String, _ take: (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.message = title
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = [.zip, .json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    take(url)
}

@MainActor
func chooseOfflinePackage(_ place: PackImportPlace, for packs: PackController, title: String) {
    chooseOfflinePackage(title: title) { packs.importPackage($0, from: place) }
}

/// The two directions over one list of seven languages.
struct LanguagePackSection: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @State private var source = "zh"

    var body: some View {
        Section(text.tr("learning.card_packs")) {
            PackProblem()
            if packs.ready {
                Picker(text.tr("learning.card_packs"), selection: $source) {
                    Text(text.tr("learning.tab_chinese")).tag("zh")
                    Text(text.tr("learning.tab_english")).tag("en")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                ForEach(packs.rows.filter { $0.source == source }) { PackRowView(row: $0) }
            }
            HStack {
                OfflinePackagesLink()
                Spacer()
                LearningImportButton()
                Button(text.tr("learning.check_all")) { packs.checkAllPacks() }
                    .disabled(!packs.ready || !packs.canCheckAll)
            }
            .searchAnchor("packs")
        }
    }
}

struct PackRowView: View {
    let row: PackRow
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.languageName.resolve(text.strings))
                    Text(LearningMenus.nativeName(row.target)).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    ProgressLine(activity: row.activity)
                    status
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            ActionButton(button: row.button) { packs.press(.glossary(row.id)) }
                .disabled(!packs.canPress(row))
            if row.canRemove {
                Button(text.tr("learning.remove")) { packs.askRemove(.glossary(row.id)) }
            }
        }
    }

    private var status: Text {
        let detail = Text(row.detail.resolve(text.strings)).foregroundStyle(.secondary)
        guard let note = row.shownNote else { return detail }
        let colour: Color = row.noteIsGood ? .accentColor : .secondary
        return Text("\(detail)\(Text(" · " + note.resolve(text.strings)).foregroundStyle(colour))")
    }
}

/// The bar while something is fetched or unpacked.
struct ProgressLine: View {
    let activity: PackActivity

    var body: some View {
        switch activity {
        case let .downloading(done, total), let .importing(done, total):
            ProgressView(value: total > 0 ? min(1, Double(done) / Double(total)) : 0)
                .frame(width: 120)
        case .idle, .checking:
            EmptyView()
        }
    }
}

/// Download, Check, Update (the one that stands out) or Cancel.
struct ActionButton: View {
    let button: PackButton
    let action: () -> Void
    @EnvironmentObject var text: Localizer

    var body: some View {
        if case .update = button {
            Button(button.title.resolve(text.strings), action: action).buttonStyle(.borderedProminent)
        } else {
            Button(button.title.resolve(text.strings), action: action)
        }
    }
}

/// The Learning page's "Import from file…" (offline.import_auto): a language pack or the translation
/// model, whichever the package is.
struct LearningImportButton: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        Button(text.tr("offline.import")) {
            chooseOfflinePackage(.learning, for: packs, title: text.tr("offline.pick_title"))
        }
        .help(text.tr("offline.import_auto"))
        .disabled(!packs.ready || !learning.canImport)
    }
}

/// The built-in translator: what is installed, its buttons, its device, import, and what the card
/// says. The device follows the switch (a chosen plugin turns learning.translator off); the buttons
/// work whatever translates (translator_view).
struct TranslatorModelRows: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController
    @EnvironmentObject var learning: LearningController

    var body: some View {
        if learning.translatorNotUsed { HintText(text.tr("learning.translator_not_used")) }
        if packs.ready {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text.tr("models.row_translator")).fixedSize(horizontal: false, vertical: true)
                    Text(learning.translatorStatus.resolve(text.strings))
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ProgressLine(activity: packs.translator.activity)
                }
                Spacer()
                // Neither button while the model is tried (show_translator_state).
                if !learning.testing {
                    ActionButton(button: packs.translator.button) { packs.press(.translator) }
                        .disabled(!learning.canPressTranslator)
                }
                if packs.translator.canRemove && !learning.testing {
                    Button(text.tr("learning.remove")) { packs.askRemove(.translator) }
                        .disabled(!learning.canRemoveTranslator)
                }
            }
            .searchAnchor("translator-builtin")
        } else {
            PackProblem()
        }
        Picker(text.tr("learning.translator_device"), selection: model.choiceBinding("learning.translator_device")) {
            ForEach(LearningMenus.devices(selected: model.string("learning.translator_device")), id: \.value) {
                Text($0.title.resolve(text.strings)).tag($0.value)
            }
        }
        .searchAnchor("translator-device")
        .disabled(!model.isEnabled("learning.translator_device"))
        HStack {
            OfflinePackagesLink()
            Spacer()
            LearningImportButton()
        }
        .searchAnchor("translator-offline")
        HintText(learning.translatorHint.resolve(text.strings))
        if let note = learning.translatorNote { HintText(note.resolve(text.strings)) }
    }
}

// MARK: Questions and notices

/// The downloads' questions (two buttons) and notices (one). Each button moves the controller on
/// before it returns (README.md "Alerts"). Neither binding looks at the other alert: SwiftUI keeps
/// the one that is open and presents the other after it. Turning the open one's binding off instead
/// takes it away without a click, and then neither is presented (seen by alert-tests).
struct LearningAlerts: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var packs: PackController

    func body(content: Content) -> some View {
        content
            .alert(question.title, isPresented: asking, actions: {
                Button(yes, role: destructive ? .destructive : nil) { packs.answer(true) }
                Button(text.tr("button.cancel"), role: .cancel) { packs.answer(false) }
            }, message: { Text(question.message) })
            .alert(notice.title, isPresented: telling, actions: {
                Button(text.tr("button.ok"), role: .cancel) { packs.notice = nil }
            }, message: { Text(notice.message) })
    }

    private var destructive: Bool {
        if case .importOlder? = packs.question?.kind { return false }
        return true
    }

    private var yes: String { text.tr(destructive ? "learning.remove" : "mac.wordlists.import_button") }

    private var question: PromptText { PromptText(packs.question?.text.resolve(text.strings) ?? "") }
    private var notice: PromptText { PromptText(packs.notice?.text.resolve(text.strings) ?? "") }

    private var asking: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { packs.question != nil } }, set: { _ in })
    }

    private var telling: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { packs.notice != nil } }, set: { _ in })
    }
}
