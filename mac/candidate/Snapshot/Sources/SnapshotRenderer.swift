// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Draws a CandidatePanelView into a bitmap without a window: no NSWindow, no NSPanel, no
// orderFront, nothing on the screen. The view's `draw(_:)` is called with a Core Graphics bitmap
// context made here, so the pixels are those of the product's drawing code and the result does
// not depend on what is on the display.
//
// The canvas is the window plus a transparent margin: the product clips its drawing to the window
// outline, and anything that would escape shows up in the margin.

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

let snapshotColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let snapshotBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

/// RGBA, premultiplied, sRGB, 8 bits, rows from the top. `scale` pixels make one point.
struct SnapshotImage {
    var width: Int
    var height: Int
    var scale: Int
    var pixels: [UInt8]

    func pixel(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
        guard x >= 0, y >= 0, x < width, y < height else { return (0, 0, 0, 0) }
        let i = (y * width + x) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]), Int(pixels[i + 3]))
    }

    /// SHA-256 of the size and all pixels, in hex.
    var sha256: String {
        var hasher = SHA256()
        var header = [UInt8](), value = UInt32(width)
        for _ in 0..<4 { header.append(UInt8(value & 255)); value >>= 8 }
        value = UInt32(height)
        for _ in 0..<4 { header.append(UInt8(value & 255)); value >>= 8 }
        hasher.update(data: header)
        hasher.update(data: pixels)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func pngData() -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: width * 4, space: snapshotColorSpace,
                  bitmapInfo: snapshotBitmapInfo, provider: provider, decode: nil,
                  shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

@MainActor
enum SnapshotRenderer {
    /// Transparent points around the window.
    nonisolated static let margin = 8

    /// A bitmap context of `width` x `height` points with its origin at the top left, y down, drawn
    /// with the font settings fixed (grayscale smoothing, sub-pixel positioning) so that the result
    /// does not follow the user's font smoothing preference.
    static func makeContext(width: Int, height: Int, scale: Int) -> CGContext {
        let context = CGContext(data: nil, width: width * scale, height: height * scale,
                                bitsPerComponent: 8, bytesPerRow: 0, space: snapshotColorSpace,
                                bitmapInfo: snapshotBitmapInfo.rawValue)!
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(false)
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(true)
        context.setShouldSubpixelQuantizeFonts(true)
        context.interpolationQuality = .high
        context.clear(CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
        // y down, origin top left, in points.
        context.translateBy(x: 0, y: CGFloat(height * scale))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        return context
    }

    static func image(of context: CGContext, width: Int, height: Int, scale: Int) -> SnapshotImage {
        let pixelWidth = width * scale, pixelHeight = height * scale
        var pixels = [UInt8](repeating: 0, count: pixelWidth * pixelHeight * 4)
        let source = context.data!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = context.bytesPerRow
        pixels.withUnsafeMutableBufferPointer { out in
            for y in 0..<pixelHeight {
                (out.baseAddress! + y * pixelWidth * 4).update(from: source + y * rowBytes, count: pixelWidth * 4)
            }
        }
        return SnapshotImage(width: pixelWidth, height: pixelHeight, scale: scale, pixels: pixels)
    }

    /// Draws `layout` the way the panel does and returns the canvas. The window is at
    /// (`margin`, `margin`) points. `view`: one that has a state of its own (the star's
    /// animation); a new one draws everything at rest.
    ///
    /// With a `backdrop` the view draws on the glass path: the stand-in of the material is painted
    /// first, clipped to the window outline, and the view's own drawing (a layer of its own, as in the
    /// window, where the material is another view behind it) is laid over it. `redraws` draws the
    /// view that many more times into the same layer: what the window does when a part is drawn again.
    static func render(layout: CandidateWindowLayout, theme: Theme, style: CandidateStyle,
                       scale: Int = 2, view: CandidatePanelView = CandidatePanelView(frame: .zero),
                       backdrop: SceneBackdrop? = nil, redraws: Int = 0,
                       skin: SkinLook? = nil, pictures: SkinPictures? = nil) -> SnapshotImage {
        view.surface = backdrop == nil ? .opaque : .glass
        view.apply(layout: layout, theme: theme, style: style, skin: skin, pictures: pictures)
        let width = Int(layout.size.width.rounded(.up)) + margin * 2
        let height = Int(layout.size.height.rounded(.up)) + margin * 2
        let context = makeContext(width: width, height: height, scale: scale)
        context.translateBy(x: CGFloat(margin), y: CGFloat(margin))

        let drawing = backdrop == nil ? context : makeContext(width: width, height: height, scale: scale)
        if backdrop != nil { drawing.translateBy(x: CGFloat(margin), y: CGFloat(margin)) }
        let graphics = NSGraphicsContext(cgContext: drawing, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for _ in 0...redraws { view.draw(view.bounds) }
        NSGraphicsContext.restoreGraphicsState()

        if let backdrop {
            let radius = theme.skinned ? layout.config.roundCornerEx
                : PanelGlass.windowRadius(.glass, configured: layout.config.roundCornerEx)
            let material = makeContext(width: width, height: height, scale: scale)
            material.translateBy(x: CGFloat(margin), y: CGFloat(margin))
            material.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: layout.size), cornerWidth: radius,
                                    cornerHeight: radius, transform: nil))
            material.clip()
            backdrop.paint(material, size: layout.size, appearance: theme.appearance)
            // The view's layer over the material, pixel for pixel.
            if let layer = drawing.makeImage() {
                material.resetClip()
                material.concatenate(material.ctm.inverted())
                material.draw(layer, in: CGRect(x: 0, y: 0, width: width * scale, height: height * scale))
            }
            return image(of: material, width: width, height: height, scale: scale)
        }
        return image(of: context, width: width, height: height, scale: scale)
    }

    /// The ink of `text` drawn the way the view draws a line of text (`NSAttributedString.draw(at:)`
    /// in a flipped context, no clip): the rectangle, in points relative to the drawing origin
    /// (y down), that the glyphs cover, or nil for no ink.
    static func inkBounds(of text: String, font: NSFont, scale: Int = 4) -> CGRect? {
        let key = "\(font.fontName)|\(font.pointSize)|\(scale)|\(text)"
        if let known = inkCache[key] { return known.rect }
        let result = measureInk(of: text, font: font, scale: scale)
        inkCache[key] = InkResult(rect: result)
        return result
    }

    private struct InkResult { var rect: CGRect? }
    private static var inkCache: [String: InkResult] = [:]

    private static func measureInk(of text: String, font: NSFont, scale: Int) -> CGRect? {
        let pad = 40
        let width = Int(ceil(font.pointSize * CGFloat(max(1, text.count)) * 2)) + pad * 2
        let height = Int(ceil(font.pointSize * 4)) + pad * 2
        let context = makeContext(width: width, height: height, scale: scale)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let graphics = NSGraphicsContext(cgContext: context, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
            .draw(at: NSPoint(x: pad, y: pad * 2))
        NSGraphicsContext.restoreGraphicsState()
        let rendered = image(of: context, width: width, height: height, scale: scale)
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<rendered.height {
            for x in 0..<rendered.width {
                let p = rendered.pixel(x, y)
                if p.r < 250 || p.g < 250 || p.b < 250 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        if maxX < 0 { return nil }
        let s = CGFloat(scale)
        return CGRect(x: CGFloat(minX) / s - CGFloat(pad), y: CGFloat(minY) / s - CGFloat(pad * 2),
                      width: CGFloat(maxX + 1 - minX) / s, height: CGFloat(maxY + 1 - minY) / s)
    }
}
