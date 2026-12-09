// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Draws a VoiceOverlayView into a bitmap without a window (as mac/candidate/Snapshot): the view's
// `draw(_:)` with a Core Graphics context made here, a transparent margin around the bar.

import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private let snapshotColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
private let snapshotBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

/// RGBA, premultiplied, sRGB, 8 bits, rows from the top. `scale` pixels make one point.
struct SnapshotImage {
    static let margin = 8
    var width: Int
    var height: Int
    var scale: Int
    var pixels: [UInt8]

    /// The pixel at a point of the bar (its top left corner is 0, 0; y down).
    func at(_ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int, a: Int) {
        let px = Int(((x + CGFloat(Self.margin)) * CGFloat(scale)).rounded(.down))
        let py = Int(((y + CGFloat(Self.margin)) * CGFloat(scale)).rounded(.down))
        guard px >= 0, py >= 0, px < width, py < height else { return (0, 0, 0, 0) }
        let i = (py * width + px) * 4
        return (Int(pixels[i]), Int(pixels[i + 1]), Int(pixels[i + 2]), Int(pixels[i + 3]))
    }

    /// Whether the pixel at a point is `bgr` painted opaque (or over such), within `tolerance`.
    func isColor(_ x: CGFloat, _ y: CGFloat, _ bgr: UInt32, tolerance: Int = 6) -> Bool {
        let p = at(x, y)
        guard p.a >= 245 else { return false }
        let wanted = [Int(bgr & 0xff), Int((bgr >> 8) & 0xff), Int((bgr >> 16) & 0xff)]
        return zip([p.r, p.g, p.b], wanted).allSatisfy { abs($0 * 255 / p.a - $1) <= tolerance }
    }

    /// The pixels of a rectangle of the bar that are not `back`.
    func inkCount(_ rect: CGRect, back: UInt32) -> Int {
        var count = 0
        let step = 1 / CGFloat(scale)
        for y in stride(from: rect.minY + step / 2, to: rect.maxY, by: step) {
            for x in stride(from: rect.minX + step / 2, to: rect.maxX, by: step)
            where !isColor(x, y, back, tolerance: 10) {
                count += 1
            }
        }
        return count
    }

    /// SHA-256 of the size and all pixels, in hex.
    var sha256: String {
        var hasher = SHA256()
        hasher.update(data: Data("\(width)x\(height)".utf8))
        hasher.update(data: pixels)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func pngData() -> Data? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: snapshotColorSpace, bitmapInfo: snapshotBitmapInfo,
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

@MainActor
enum SnapshotRenderer {
    static func render(_ view: VoiceOverlayView, scale: Int = 2) -> SnapshotImage {
        let margin = SnapshotImage.margin
        let size = CGSize(width: view.barWidth, height: VoiceOverlayMetrics.barHeight)
        view.frame = CGRect(origin: .zero, size: size)
        let width = (Int(size.width.rounded(.up)) + margin * 2) * scale
        let height = (Int(size.height) + margin * 2) * scale
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: snapshotColorSpace, bitmapInfo: snapshotBitmapInfo.rawValue)!
        // Font settings fixed, so that the result does not follow the user's smoothing preference.
        context.setAllowsFontSmoothing(true)
        context.setShouldSmoothFonts(false)
        context.setShouldSubpixelPositionFonts(true)
        context.setShouldSubpixelQuantizeFonts(true)
        // y down, origin top left, in points.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        context.translateBy(x: CGFloat(margin), y: CGFloat(margin))

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let source = context.data!.assumingMemoryBound(to: UInt8.self)
        pixels.withUnsafeMutableBufferPointer { out in
            for y in 0..<height {
                (out.baseAddress! + y * width * 4).update(from: source + y * context.bytesPerRow, count: width * 4)
            }
        }
        return SnapshotImage(width: width, height: height, scale: scale, pixels: pixels)
    }
}
