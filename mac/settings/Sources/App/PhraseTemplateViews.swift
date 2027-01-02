// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The template part of the phrase dialog (settings/web/pages/phrases.js templateFields, templateEditor;
// Windows 1.9.6): the preview day, the day the template is about or its shared definitions, and its
// outputs, each with what it types or what is wrong with it. What it does is Core/PhraseTemplates.swift
// and PhraseDraft (Core/PhrasesLogic.swift); PhraseEditorSheet (PhraseViews.swift) holds it.

import SwiftUI

struct PhraseTemplateFields: View {
    @ObservedObject var phrases: PhrasesController
    @ObservedObject var text: Localizer

    var body: some View {
        if let draft = phrases.editor, let template = draft.template {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    DatePicker(text.tr("phrases.reference_day"), selection: reference, in: PhraseTime.dates, displayedComponents: .date)
                        .fixedSize()
                    Button(text.tr("phrases.back_today")) { phrases.editor?.template?.reference = PhraseTime() }
                }
                if draft.mode == .date { calendar(template) } else { definitions(template) }
                if let problem = template.problem {
                    Text(problem.resolve(text.strings)).foregroundStyle(.red)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(template.outputs.enumerated()), id: \.element.id) { index, output in
                    outputRow(index, output, of: template, date: draft.mode == .date)
                }
                HStack {
                    Button(text.tr("phrases.add_output")) { phrases.editor?.addOutput(text.strings) }
                        .disabled(!template.canAddOutput)
                    if draft.mode == .date {
                        Button(text.tr("phrases.edit_script")) { phrases.editor?.choose(.expression, text.strings) }
                    }
                }
                if draft.mode == .expression && !template.fitsDate { HintText(text.tr("phrases.keep_source")) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(phrases.busy)
        }
    }

    // MARK: The day

    @ViewBuilder private func calendar(_ template: TemplateDraft) -> some View {
        Picker(text.tr("phrases.date_template"), selection: bind(\.day.kind, .week)) {
            ForEach(TemplateDay.Kind.allCases, id: \.self) { Text(text.tr($0.titleKey)).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        switch template.day.kind {
        case .week:
            Picker(text.tr("phrases.weekday"), selection: bind(\.day.week, 1)) {
                Text(text.tr("phrases.last_week")).tag(-1)
                Text(text.tr("phrases.this_week")).tag(0)
                Text(text.tr("phrases.next_week")).tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            HStack(spacing: 6) {
                ForEach(Array(text.tr("phrases.week_days").components(separatedBy: "|").enumerated()), id: \.offset) { index, name in
                    let day = template.date(ofWeekday: index + 1)
                    choice(name, "\(day.month)/\(day.day)", isOn: template.day.weekday == index + 1) {
                        phrases.editor?.template?.day.weekday = index + 1
                    }
                }
            }
        case .days:
            HStack(spacing: 6) {
                ForEach(Array(text.tr("phrases.day_names").components(separatedBy: "|").enumerated()), id: \.offset) { index, name in
                    choice(name, nil, isOn: template.day.offsetDays == index - 2) {
                        phrases.editor?.template?.day.offset = String(index - 2)
                    }
                }
            }
            HStack {
                Text(text.tr("phrases.offset"))
                TextField("", text: bind(\.day.offset, ""))
                    .textFieldStyle(.roundedBorder).frame(width: 90)
                    .accessibilityLabel(text.tr("phrases.offset"))
            }
        }
    }

    private func choice(_ name: String, _ below: String?, isOn: Bool, _ choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            VStack(spacing: 1) {
                Text(name).lineLimit(1).fixedSize()
                if let below { Text(below).font(.caption2.monospacedDigit()).opacity(0.75) }
            }
            .frame(minWidth: 40)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private func definitions(_ template: TemplateDraft) -> some View {
        Text(text.tr("phrases.definitions"))
        script(template.text, label: text.tr("phrases.definitions")) { phrases.editor?.template?.text = $0 }
        HintText(text.tr("phrases.definition_hint"))
    }

    /// Not a TextEditor: that one makes typographic quotes.
    private func script(_ value: String, label: String, _ changed: @escaping @MainActor (String) -> Void) -> some View {
        PlainTextBox(text: value, editable: !phrases.busy, label: label, isCode: true, takesFocus: false, changed: changed)
            .frame(height: 48)
            .border(.separator)
    }

    // MARK: The outputs

    @ViewBuilder private func outputRow(_ index: Int, _ output: TemplateDraft.Output, of template: TemplateDraft, date: Bool) -> some View {
        let number = String(index + 1), name = text.strings.format("phrases.output", [number])
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                Spacer()
                Button("↑") { phrases.editor?.template?.moveOutput(index, by: -1) }
                    .disabled(index == 0)
                    .accessibilityLabel(text.strings.format("phrases.up_output", [number]))
                Button("↓") { phrases.editor?.template?.moveOutput(index, by: 1) }
                    .disabled(index == template.outputs.count - 1)
                    .accessibilityLabel(text.strings.format("phrases.down_output", [number]))
                Button(text.tr("phrases.remove")) { phrases.editor?.template?.removeOutput(index) }
                    .disabled(template.outputs.count == 1)
                    .accessibilityLabel(text.strings.format("phrases.remove_output", [number]))
            }
            .controlSize(.small)
            if date, let parts = TemplateSource.parts(of: output.source) {
                HStack {
                    formatPicker(output.id, parts)
                    TextField("", text: Binding(get: { parts.format }, set: { new in
                        MainActor.assumeIsolated { setFormat(new, of: output.id) }
                    }))
                    .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    .accessibilityLabel(name)
                }
            } else {
                script(output.source, label: name) { new in setSource(new, of: output.id) }
            }
            if !output.result.isEmpty {
                Text(output.result)
                    .font(.callout).foregroundStyle(output.isWrong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .lineLimit(6).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.updatesFrequently)
            }
        }
    }

    private func formatPicker(_ id: Int, _ parts: TemplateSource.Parts) -> some View {
        let formats = TemplateSource.formats(text.strings)
        let known = formats.contains { $0.format == parts.format }
        return Picker(text.tr("phrases.format"), selection: Binding(get: { known ? parts.format : "" }, set: { new in
            MainActor.assumeIsolated { if !new.isEmpty { setFormat(new, of: id) } }  // "custom": it is typed
        })) {
            ForEach(formats, id: \.format) { Text($0.name).tag($0.format) }
            Text(text.tr("phrases.custom_format")).tag("")
        }
        .labelsHidden().fixedSize()
    }

    private func setSource(_ new: String, of id: Int) {
        guard let index = phrases.editor?.template?.outputs.firstIndex(where: { $0.id == id }) else { return }
        phrases.editor?.template?.outputs[index].source = new
    }

    private func setFormat(_ new: String, of id: Int) {
        guard let source = phrases.editor?.template?.outputs.first(where: { $0.id == id })?.source,
              var parts = TemplateSource.parts(of: source) else { return }
        parts.format = new.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        setSource(TemplateSource.output(parts), of: id)
    }

    private func bind<T: Sendable>(_ path: WritableKeyPath<TemplateDraft, T> & Sendable, _ missing: T) -> Binding<T> {
        Binding(get: { MainActor.assumeIsolated { phrases.editor?.template?[keyPath: path] ?? missing } },
                set: { new in MainActor.assumeIsolated { phrases.editor?.template?[keyPath: path] = new } })
    }

    private var reference: Binding<Date> {
        Binding(get: { MainActor.assumeIsolated { (phrases.editor?.template?.reference ?? PhraseTime()).date } },
                set: { new in MainActor.assumeIsolated { phrases.editor?.template?.reference = PhraseTime(new) } })
    }
}
