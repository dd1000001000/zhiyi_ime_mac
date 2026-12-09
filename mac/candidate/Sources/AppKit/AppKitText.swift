// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Fonts and text measurement of the candidate window with AppKit and CoreText. The layout code
// (Sources/Layout) knows nothing of this; it only sees `TextMeasuring`.

import AppKit
import CoreText
import Foundation

/// The font families the font manager has right now, lower-cased. CoreText is asked, not NSFontManager
/// (which belongs to the main thread): the layout measures from wherever the engine callback runs.
enum InstalledFontFamilies {
    static func current() -> Set<String> {
        guard let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] else { return [] }
        return Set(names.map { $0.lowercased() })
    }
}

/// Finds the NSFont for a FontSpec. The configuration still carries the Windows default
/// "Microsoft YaHei UI" (and a user may have typed another Windows font): `FontNameMapper` turns the
/// name into an installed macOS family (PingFang SC, Songti SC, Menlo, Apple Color Emoji, or the
/// system font), which also gives the emoji and symbol fallback. The font is made from a font
/// descriptor with that *family*: `NSFont(name:)` takes a face name ("PingFangSC-Regular") and
/// finds nothing for a family name. A name that is neither a family nor a known Windows face but a
/// Mac face name ("PingFangSC-Semibold") is used as typed. Measurement and drawing use the same fonts.
final class CandidateFontCache: @unchecked Sendable {
    static let shared = CandidateFontCache()

    private let lock = NSLock()
    private var fonts: [FontSpec: NSFont] = [:]
    private var families: Set<String>?
    private let installedFamilies: @Sendable () -> Set<String>

    /// `installedFamilies` is what the machine has; tests give their own.
    init(installedFamilies: @escaping @Sendable () -> Set<String> = { InstalledFontFamilies.current() }) {
        self.installedFamilies = installedFamilies
    }

    /// Forgets the fonts and the list of installed families: call when fonts were installed or
    /// removed, or the configured font name changed to a name that was not looked up before.
    func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        fonts.removeAll()
        families = nil
    }

    /// What `name` is drawn with, for tests and for diagnostics.
    func resolution(for name: String) -> FontNameMapper.Resolution {
        lock.lock()
        defer { lock.unlock() }
        return resolveLocked(name)
    }

    func font(for spec: FontSpec) -> NSFont {
        lock.lock()
        defer { lock.unlock() }
        if let cached = fonts[spec] { return cached }
        let size = max(1, spec.size)
        let resolution = resolveLocked(spec.name)
        let font: NSFont
        if resolution.source == .fallback, let face = NSFont(name: spec.name, size: size) {
            font = face
        } else {
            font = Self.makeFont(resolution, size: size)
        }
        fonts[spec] = font
        return font
    }

    private func resolveLocked(_ name: String) -> FontNameMapper.Resolution {
        let installed: Set<String>
        if let known = families {
            installed = known
        } else {
            installed = installedFamilies()
            families = installed
        }
        return FontNameMapper.resolve(name) { installed.contains($0.lowercased()) }
    }

    static func makeFont(_ resolution: FontNameMapper.Resolution, size: CGFloat) -> NSFont {
        let weight: NSFont.Weight
        switch resolution.weight {
        case .light: weight = .light
        case .regular: weight = .regular
        case .semibold: weight = .semibold
        case .bold: weight = .bold
        }
        switch resolution.choice {
        case .systemUI:
            return NSFont.systemFont(ofSize: size, weight: weight)
        case .family(let family):
            var attributes: [NSFontDescriptor.AttributeName: Any] = [.family: family]
            if weight != .regular { attributes[.traits] = [NSFontDescriptor.TraitKey.weight: weight.rawValue] }
            return NSFont(descriptor: NSFontDescriptor(fontAttributes: attributes), size: size)
                ?? NSFont.systemFont(ofSize: size, weight: weight)
        }
    }
}

/// Measures with CoreText: the typographic width of a line (with font fallback for characters
/// the font lacks) and the line height without extra leading, which is what GDI's text metric
/// height was on Windows.
struct AppKitTextMeasurer: TextExtentMeasuring {
    var fonts: CandidateFontCache = .shared

    func width(of text: String, font spec: FontSpec) -> CGFloat {
        if text.isEmpty { return 0 }
        let font = fonts.font(for: spec)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attributed)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    func lineHeight(of spec: FontSpec) -> CGFloat {
        let font = fonts.font(for: spec)
        return font.ascender - font.descender
    }

    func drawnHeight(of text: String, font spec: FontSpec) -> CGFloat {
        let base = lineHeight(of: spec)
        if text.isEmpty { return base }
        let font = fonts.font(for: spec)
        let attributed = NSAttributedString(string: text, attributes: [.font: font])
        let ink = CTLineGetImageBounds(CTLineCreateWithAttributedString(attributed), nil)
        if ink.isNull || ink.isInfinite || ink.isEmpty { return base }
        // `NSAttributedString.draw(at:)` puts the baseline at the font's ascender rounded to a
        // whole number below the top; `ink` is measured upward from the baseline.
        let baseline = font.ascender.rounded()
        return max(base, baseline - ink.minY)
    }
}

extension RGBColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                blue: CGFloat(blue) / 255, alpha: CGFloat(alpha) / 255)
    }

    /// The colour drawn over `background`: this colour with its alpha mixed in, opaque.
    func composited(over background: RGBColor) -> RGBColor {
        let a = Int(alpha)
        func channel(_ top: UInt8, _ bottom: UInt8) -> UInt8 { UInt8((Int(top) * a + Int(bottom) * (255 - a) + 127) / 255) }
        return RGBColor(red: channel(red, background.red), green: channel(green, background.green),
                        blue: channel(blue, background.blue))
    }

    /// The colour in sRGB, or nil if it has no RGB representation.
    init?(_ color: NSColor) {
        guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
        self.init(red: byte(rgb.redComponent), green: byte(rgb.greenComponent),
                  blue: byte(rgb.blueComponent), alpha: byte(rgb.alphaComponent))
    }
}

extension HighContrastPalette {
    /// The system colours to draw with while "Increase contrast" is on; nil when it is off.
    /// `appearance` is the appearance of the window that draws.
    @MainActor
    static func current(appearance: NSAppearance) -> HighContrastPalette? {
        guard NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast else { return nil }
        return systemColors(appearance: appearance)
    }

    /// The palette of the system colours in `appearance`, whether or not "Increase contrast" is on:
    /// what `current` returns while it is.
    @MainActor
    static func systemColors(appearance: NSAppearance) -> HighContrastPalette? {
        var palette: HighContrastPalette?
        appearance.performAsCurrentDrawingAppearance {
            // Some system colours are translucent (the label colour is 85 % opaque): drawn as they are,
            // the text would not have the contrast of the colours it replaces, so they are mixed
            // with what is behind them.
            if let window = RGBColor(.windowBackgroundColor), let text = RGBColor(.labelColor),
               let highlight = RGBColor(.selectedContentBackgroundColor),
               let highlightText = RGBColor(.alternateSelectedControlTextColor) {
                let opaqueWindow = window.composited(over: RGBColor(red: 128, green: 128, blue: 128))
                palette = HighContrastPalette(
                    window: opaqueWindow, windowText: text.composited(over: opaqueWindow),
                    highlight: highlight.composited(over: opaqueWindow),
                    highlightText: highlightText.composited(over: highlight.composited(over: opaqueWindow)))
            }
        }
        return palette
    }
}
