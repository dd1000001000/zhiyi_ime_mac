// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The skin list of the Skins page, its buttons and status line, and its questions. What they show
// and do is Core/SkinLogic.swift (SkinController). As in BackupViews.swift every question is an
// `.alert(` whose `isPresented:` follows the controller and whose buttons each move it on.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SkinList: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var skins: SkinController

    var body: some View {
        let rows = skins.rows(text.strings)
        let chosen = skins.chosen
        let row = rows.first { $0.id == chosen }
        if let problem = skins.problem {
            Text(problem.resolve(text.strings))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if !skins.loaded && skins.problem == nil { ProgressView().controlSize(.small) }
        // Not a key of its own: skin and theme_follow_system together (SkinController.setFollowing).
        Toggle(isOn: Binding(get: { skins.following }, set: { on in Task { await skins.setFollowing(on) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text.tr("skin.follow"))
                HintText(text.tr("skin.follow_hint"))
            }
        }
        .disabled(!skins.loaded || skins.working)
        .searchAnchor("skin-follow")
        if !rows.isEmpty {
            VStack(spacing: 2) {
                ForEach(rows) { SkinRowView(row: $0, chosen: $0.id == chosen) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(text.tr("skin.list_label"))
        }
        HStack {
            // While following, the row is chosen for a mode instead (skin.js).
            if skins.following {
                Button(text.tr("skin.use_light")) { Task { await skins.use(chosen, dark: false) } }
                    .disabled(!(row?.canLight ?? false) || (row?.forLight ?? false) || skins.working)
                Button(text.tr("skin.use_dark")) { Task { await skins.use(chosen, dark: true) } }
                    .disabled(!(row?.canDark ?? false) || (row?.forDark ?? false) || skins.working)
            } else {
                Button(text.tr("skin.use")) { Task { await skins.use(chosen) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(!(row?.canUse ?? false) || (row?.inUse ?? false) || skins.working)
            }
            Button(text.tr("skin.import")) { chooseSkinToImport() }
                .disabled(skins.tool == nil || skins.working)
            Button(text.tr("skin.rename")) { skins.startRename(chosen, strings: text.strings) }
                .disabled(!(row?.canRename ?? false) || skins.working)
            Button(text.tr("skin.delete")) { skins.askDelete(chosen, strings: text.strings) }
                .disabled(!(row?.canDelete ?? false) || skins.working)
            Spacer()
        }
        HStack {
            Button(text.tr("skin.refresh")) { Task { await skins.load() } }
                .disabled(skins.tool == nil)
            Button(text.tr("skin.open_folder")) { Task { await skins.openSkinsFolder() } }
                .disabled(skins.tool == nil)
            if skins.working { ProgressView().controlSize(.small) }
            Spacer()
        }
        if skins.loaded {
            Text(skins.statusLine(text.strings))
                .font(.callout)
                .foregroundStyle(row?.isError == true ? Color.red : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func chooseSkinToImport() {
        let panel = NSOpenPanel()
        panel.message = text.tr("skin.import")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await skins.importSkin(url) }
    }
}

/// A skin: its small picture, its name and tags, and what it says about itself. A click picks it
/// for the buttons below, a double click uses it (not while following the appearance: which mode
/// would it be for).
struct SkinRowView: View {
    let row: SkinRow
    let chosen: Bool
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var skins: SkinController

    var body: some View {
        Button {
            skins.select(row.id)
        } label: {
            HStack(spacing: 10) {
                SkinSwatch(colors: row.look)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(row.name).lineLimit(1).truncationMode(.tail)
                        ForEach(Array(row.tags.enumerated()), id: \.offset) { SkinTag(tag: $0.element) }
                    }
                    if !row.detail.isEmpty {
                        Text(row.detail)
                            .font(.callout)
                            .foregroundStyle(row.isError ? Color.red : Color.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .background(chosen ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard !skins.following else { return }
            Task { await skins.use(row.id) }
        })
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Two candidates in the skin's colors, the first highlighted.
struct SkinSwatch: View {
    let colors: SkinColors?
    @EnvironmentObject var text: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            line("1 " + text.tr("skin.preview_first"), color: color(colors?.highlightText, .white))
                .background(color(colors?.highlightBackground, .accentColor), in: RoundedRectangle(cornerRadius: 3))
            line("2 " + text.tr("skin.preview_second"), color: color(colors?.text, .primary))
        }
        .padding(4)
        .frame(width: 76)
        .background(color(colors?.background, Color(nsColor: .textBackgroundColor)), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(color(colors?.border, Color(nsColor: .separatorColor))))
        .accessibilityHidden(true)
    }

    private func line(_ string: String, color: Color) -> some View {
        Text(string)
            .font(.system(size: 11))
            .lineLimit(1)
            .foregroundStyle(color)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "#RRGGBB" or "#RRGGBBAA".
    private func color(_ hex: String?, _ fallback: Color) -> Color {
        guard let hex, hex.hasPrefix("#"), hex.count == 7 || hex.count == 9, let value = UInt64(hex.dropFirst(), radix: 16) else {
            return fallback
        }
        let rgba = hex.count == 7 ? value << 8 | 0xff : value
        return Color(.sRGB, red: Double(rgba >> 24 & 0xff) / 255, green: Double(rgba >> 16 & 0xff) / 255,
                     blue: Double(rgba >> 8 & 0xff) / 255, opacity: Double(rgba & 0xff) / 255)
    }
}

struct SkinTag: View {
    let tag: SkinRow.Tag

    var body: some View {
        Text(tag.text)
            .font(.caption)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(tag.kind == .use ? Color.accentColor : tag.kind == .error ? Color.red : Color.secondary)
            .overlay(Capsule(style: .circular).strokeBorder(tag.kind == .use ? Color.accentColor : tag.kind == .error ? Color.red : Color.secondary.opacity(0.6)))
    }
}

/// "Rename skin": the new name, at most 40 characters.
struct SkinRenameSheet: View {
    @ObservedObject var skins: SkinController
    @ObservedObject var text: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text.tr("skin.rename_title")).font(.title3.bold())
            Text(text.tr("skin.rename_prompt"))
            TextField("", text: name)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(text.tr("skin.rename_prompt"))
                .onSubmit { save() }
            HStack {
                Spacer()
                Button(text.tr("button.cancel"), role: .cancel) { skins.renaming = nil }
                    .keyboardShortcut(.cancelAction)
                Button(text.tr("button.ok")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var name: Binding<String> {
        Binding(get: { MainActor.assumeIsolated { skins.renaming?.name ?? "" } },
                set: { value in
                    MainActor.assumeIsolated { skins.renaming?.name = String(value.prefix(SkinRules.mostNameCharacters)) }
                })
    }

    private func save() {
        guard let asked = skins.renaming else { return }
        Task { await skins.rename(asked.id, to: asked.name) }
    }
}

/// Replace or keep both, delete, and what did not work.
struct SkinDialogs: ViewModifier {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var skins: SkinController

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: renaming) { SkinRenameSheet(skins: skins, text: text) }
            .alert(question.title, isPresented: asksExists, actions: {
                Button(text.tr("web.replace"), role: .destructive) { skins.answerExists("--replace") }
                Button(text.tr("web.keep_both")) { skins.answerExists("--rename") }
                Button(text.tr("button.cancel"), role: .cancel) { skins.answerExists(nil) }
            }, message: { Text(question.message) })
            .alert(question.title, isPresented: asksDelete, actions: {
                Button(text.tr("skin.delete"), role: .destructive) { skins.answerDelete(true) }
                Button(text.tr("button.cancel"), role: .cancel) { skins.answerDelete(false) }
            }, message: { Text(question.message) })
            .alert(failure.title, isPresented: failed, actions: {
                Button(text.tr("button.ok"), role: .cancel) { skins.failure = nil }
            }, message: { Text(failure.message) })
    }

    private var question: PromptText { PromptText(skins.question?.text.resolve(text.strings) ?? "") }
    private var failure: PromptText { PromptText(skins.failure?.resolve(text.strings) ?? "") }

    private var renaming: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { skins.renaming != nil } },
                set: { shown in MainActor.assumeIsolated { if !shown { skins.renaming = nil } } })
    }

    private var asksExists: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { skins.question?.kind == .exists } }, set: { _ in })
    }

    private var asksDelete: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated {
            if case .delete? = skins.question?.kind { return true }
            return false
        } }, set: { _ in })
    }

    private var failed: Binding<Bool> {
        Binding(get: { MainActor.assumeIsolated { skins.failure != nil } }, set: { _ in })
    }
}
