// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Issue #128 (style.language_notice): after the user switches the input language, the language switched
// to stands for a moment by the text caret. How it looks (ui/src/popups/language_notice.cc); when it
// shows is InputAdapter's, the panel is App/PanelStatusIndicator.swift. No AppKit.

import CoreGraphics
import Foundation

struct LanguageNoticeLook: Equatable {
    var text: String
    var background: RGBColor
    var color: RGBColor

    static let textSize: CGFloat = 12
    static let size = CGSize(width: 20, height: 18)
    static let cornerRadius: CGFloat = 4
    /// A taller rectangle is a whole view, not a caret.
    static let tallestCaret: CGFloat = 256

    /// 中 / 英 / 繁 / 混, whatever the interface language; 混 for 混输 in each of its scripts.
    static func text(_ language: Language) -> String {
        switch language {
        case .english: return "英"
        case .traditional: return "繁"
        case .mixedTyping: return "混"
        default: return "中"
        }
    }

    /// Light: deep on pale; dark: a light text on the deep colour. With "Increase contrast" the panel
    /// takes the system's highlight colours instead.
    init(_ language: Language, dark: Bool) {
        let pale, deep, darkText: Int  // 0xRRGGBB
        switch language {
        case .english: (pale, deep, darkText) = (0xEAF3DE, 0x27500A, 0xC0DD97)
        case .traditional: (pale, deep, darkText) = (0xFAEEDA, 0x633806, 0xFAC775)
        case .mixedTyping: (pale, deep, darkText) = (0xEEEDFE, 0x3C3489, 0xCECBF6)
        default: (pale, deep, darkText) = (0xE6F1FB, 0x0C447C, 0xB5D4F4)
        }
        func color(_ rgb: Int) -> RGBColor {
            RGBColor(red: UInt8(rgb >> 16 & 0xFF), green: UInt8(rgb >> 8 & 0xFF), blue: UInt8(rgb & 0xFF))
        }
        text = Self.text(language)
        background = color(dark ? deep : pale)
        self.color = color(dark ? darkText : deep)
    }

    /// Whether the candidate window's background is a dark one (is_dark, render_context.h).
    static func isDark(_ background: RGBColor) -> Bool {
        Int(background.red) * 299 + Int(background.green) * 587 + Int(background.blue) * 114 < 128_000
    }

    /// Whether the notice goes by this rectangle: a caret's, on one of the screens.
    static func takes(caret: CGRect, screens: [CGRect]) -> Bool {
        caret.height > 0 && caret.height <= tallestCaret
            && screens.contains { $0.intersects(caret.insetBy(dx: -0.5, dy: 0)) }
    }
}
