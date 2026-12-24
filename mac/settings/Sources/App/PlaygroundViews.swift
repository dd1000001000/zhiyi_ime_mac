// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The parts of the Playground page's MCP card (settings/web/playground/mcp.js): how to connect, the
// two tabs, a switch per method, and the changes AI made (read only).

import AppKit
import SwiftUI

/// "MCP server": the command, the last connection, and the buttons that copy it.
struct McpServerRow: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var playground: PlaygroundController
    /// What the last click on a button did, for a moment.
    @State private var notice: Notice?

    private struct Notice: Equatable {
        var copied: Bool
        var serial: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text.tr("playground.mcp.server"))
            HintText(text.tr("playground.mcp.server_desc"))
            if let program = playground.program {
                Text(program)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            }
            if let last = playground.history?.lastConnection {
                HintText(McpText(strings: text.strings).connection(last))
            }
            HStack {
                Button(text.tr("playground.mcp.copy_command")) { copy { $0 } }
                Button(text.tr("playground.mcp.copy_json")) { copy(McpProgram.json) }
                if let notice {
                    Text(text.tr(notice.copied ? "playground.mcp.copied" : "playground.mcp.copy_failed"))
                        .font(.callout)
                        .foregroundStyle(notice.copied ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
            }
            .disabled(playground.program == nil)
        }
        .task(id: notice) {
            guard notice != nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { notice = nil }
        }
    }

    private func copy(_ form: (String) -> String) {
        guard let program = playground.program else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let copied = pasteboard.setString(form(program), forType: .string)
        notice = Notice(copied: copied, serial: (notice?.serial ?? 0) + 1)
    }
}

struct McpTabs: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var playground: PlaygroundController

    var body: some View {
        Picker("", selection: $playground.tab) {
            ForEach(PlaygroundController.Tab.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .frame(maxWidth: .infinity)
    }
}

/// The methods, those that read and those that change something. One row of the form, so that the
/// search has one place to show.
struct McpMethodRows: View {
    @EnvironmentObject var text: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach([false, true], id: \.self) { write in
                Text(text.tr(write ? "playground.mcp.write" : "playground.mcp.read"))
                    .font(.headline)
                    .padding(.top, write ? 8 : 0)
                ForEach(ConfigSchema.mcpMethods.filter { $0.write == write }, id: \.name) { method in
                    McpMethodRow(method: method)
                    Divider()
                }
            }
            HintText(text.tr("playground.mcp.reconnect"))
        }
    }
}

struct McpMethodRow: View {
    @EnvironmentObject var model: ConfigModel
    @EnvironmentObject var text: Localizer
    let method: McpMethod

    var body: some View {
        let key = method.key.description
        Toggle(isOn: model.boolBinding(key)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(text.tr(method.titleKey))
                    Text(method.name).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                HintText(text.tr(method.descKey))
            }
        }
        .disabled(!model.isEnabled(key))
    }
}

/// The changes AI made, newest first.
struct McpChangeRows: View {
    @EnvironmentObject var text: Localizer
    @EnvironmentObject var playground: PlaygroundController

    var body: some View {
        let words = McpText(strings: text.strings)
        VStack(alignment: .leading, spacing: 10) {
            if playground.unread {
                HintText(text.tr("playground.mcp.changes_unavailable"))
            } else if let history = playground.history {
                if history.changes.isEmpty { HintText(text.tr("playground.mcp.no_changes")) }
                ForEach(Array(history.changes.enumerated()), id: \.offset) { index, change in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(change.items.enumerated()), id: \.offset) { _, item in
                            Text(words.line(item)).fixedSize(horizontal: false, vertical: true)
                        }
                        HintText(words.under(change))
                    }
                    .textSelection(.enabled)
                }
                if let count = playground.moreCount {
                    Button(text.strings.format("playground.mcp.more", [String(count)])) { Task { await playground.more() } }
                } else if playground.canShowLess {
                    Button(text.tr("playground.mcp.less")) { playground.less() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
