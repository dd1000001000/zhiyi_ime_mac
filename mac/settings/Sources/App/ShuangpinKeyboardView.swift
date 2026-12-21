// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The shuangpin keyboard under the General page's scheme (Windows 1.8.2, general.js keyboardHtml
// and general.css .sp-kbd): a MacBook's main block, the keys the scheme uses in blue with what they
// type, initials first, and the zero-initial key marked. The legends are Core/SchemeKeyboard.swift's.

import SwiftUI

struct ShuangpinKeyboardView: View {
    let keyboard: SchemeKeyboard
    /// The drawing's name for VoiceOver (the Zhuyin panel's keyboard gives its own).
    var labelKey = "general.shuangpin_keyboard"
    @EnvironmentObject var text: Localizer
    @Environment(\.colorScheme) private var colorScheme

    private static let gap: CGFloat = 3
    private static let keyHeight: CGFloat = 40
    /// Each row is this many keys wide (SchemeKeyboard.rows).
    private static let rowKeys: CGFloat = 14.5

    var body: some View {
        GeometryReader { geometry in
            let widest = SchemeKeyboard.rows.map { CGFloat($0.count - 1) * Self.gap }.max() ?? 0
            let unit = max(18, (geometry.size.width - widest) / Self.rowKeys)
            VStack(alignment: .leading, spacing: Self.gap) {
                ForEach(SchemeKeyboard.rows.indices, id: \.self) { row in
                    HStack(spacing: Self.gap) {
                        ForEach(SchemeKeyboard.rows[row].indices, id: \.self) { index in
                            key(SchemeKeyboard.rows[row][index], unit: unit)
                        }
                    }
                }
            }
        }
        .frame(height: Self.keyHeight * 5 + Self.gap * 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text.tr(labelKey))
    }

    @ViewBuilder private func key(_ key: SchemeKeyboard.Key, unit: CGFloat) -> some View {
        switch key {
        case let .other(legend, width):
            cap(width: unit * width + Self.gap * (width - 1), used: false) {
                Text(legend).font(.system(size: 9)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(4)
            }
            .accessibilityHidden(true)
        case let .character(character):
            let legend = keyboard.keys[character]
            let zero = keyboard.zeroKey == character
            let used = legend != nil || zero
            cap(width: unit, used: used) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(character.uppercased()).font(.system(size: 11, weight: .medium))
                    Spacer(minLength: 0)
                    // A line of initials (bold), one of finals, the zero-initial mark.
                    if let legend, !legend.initials.isEmpty {
                        Text(legend.initials.joined(separator: " ")).font(.system(size: 8, weight: .bold))
                    }
                    if let legend, !legend.finals.isEmpty {
                        Text(legend.finals.joined(separator: " ")).font(.system(size: 8))
                    }
                    if let legend, !legend.tones.isEmpty {
                        Text(legend.tones.joined(separator: " ")).font(.system(size: 9, weight: .bold))
                    }
                    if zero { Text(text.tr("general.shuangpin_zero_key")).font(.system(size: 8)) }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(3)
                .foregroundStyle(used ? usedText : Color.primary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func cap<Content: View>(width: CGFloat, used: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: width, height: Self.keyHeight)
            .background(RoundedRectangle(cornerRadius: 5).fill(used ? usedFill : Color.secondary.opacity(0.12)))
    }

    // general.css: light #bcd3f5 with #0b3a80, dark #4d6fa6 with white.
    private var usedFill: Color {
        colorScheme == .dark ? Color(red: 0x4d / 255, green: 0x6f / 255, blue: 0xa6 / 255)
            : Color(red: 0xbc / 255, green: 0xd3 / 255, blue: 0xf5 / 255)
    }

    private var usedText: Color {
        colorScheme == .dark ? .white : Color(red: 0x0b / 255, green: 0x3a / 255, blue: 0x80 / 255)
    }
}
