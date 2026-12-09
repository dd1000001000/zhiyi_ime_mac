// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Pixel questions about a SnapshotImage, asked in window points (origin top left of the window,
// not of the canvas).

import CoreGraphics
import Foundation

struct PixelColor: Equatable, CustomStringConvertible {
    var r: Int, g: Int, b: Int, a: Int
    var description: String { "rgba(\(r),\(g),\(b),\(a))" }
}

struct WindowPixels {
    let image: SnapshotImage
    let windowSize: CGSize

    var scale: Int { image.scale }

    /// The pixel column / row of a window point.
    func column(_ x: CGFloat) -> Int { Int(((CGFloat(SnapshotRenderer.margin) + x) * CGFloat(scale)).rounded(.down)) }
    func row(_ y: CGFloat) -> Int { Int(((CGFloat(SnapshotRenderer.margin) + y) * CGFloat(scale)).rounded(.down)) }

    func color(atX x: CGFloat, y: CGFloat) -> PixelColor {
        let p = image.pixel(column(x), row(y))
        return PixelColor(r: p.r, g: p.g, b: p.b, a: p.a)
    }

    /// The pixel range of a window rectangle (right and bottom exclusive).
    func pixelRange(_ rect: CGRect) -> (x: Range<Int>, y: Range<Int>) {
        let x0 = column(rect.minX), x1 = max(x0, Int(((CGFloat(SnapshotRenderer.margin) + rect.maxX) * CGFloat(scale)).rounded(.up)))
        let y0 = row(rect.minY), y1 = max(y0, Int(((CGFloat(SnapshotRenderer.margin) + rect.maxY) * CGFloat(scale)).rounded(.up)))
        return (x0..<x1, y0..<y1)
    }

    static func near(_ p: PixelColor, _ c: RGBColor, tolerance: Int = 2) -> Bool {
        p.a >= 250 && abs(p.r - Int(c.red)) <= tolerance && abs(p.g - Int(c.green)) <= tolerance
            && abs(p.b - Int(c.blue)) <= tolerance
    }

    /// The distance of a pixel from a colour: the sum of the channel differences.
    static func distance(_ p: PixelColor, _ c: RGBColor) -> Int {
        abs(p.r - Int(c.red)) + abs(p.g - Int(c.green)) + abs(p.b - Int(c.blue))
    }

    /// How many pixels of `rect` are within `tolerance` of `color`.
    func count(in rect: CGRect, near color: RGBColor, tolerance: Int = 2) -> Int {
        let range = pixelRange(rect)
        var n = 0
        for y in range.y { for x in range.x {
            let p = image.pixel(x, y)
            if Self.near(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), color, tolerance: tolerance) { n += 1 }
        } }
        return n
    }

    /// The pixels of `rect` that differ from `background` by more than `threshold` (sum of the channel
    /// differences), as a count and the bounding box in window points; nil when there are none.
    func ink(in rect: CGRect, background: RGBColor, threshold: Int = 60) -> (count: Int, bounds: CGRect)? {
        let range = pixelRange(rect)
        var count = 0, minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in range.y { for x in range.x {
            let p = image.pixel(x, y)
            if p.a < 250 || Self.distance(PixelColor(r: p.r, g: p.g, b: p.b, a: p.a), background) > threshold {
                count += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        } }
        if count == 0 { return nil }
        let s = CGFloat(scale), m = CGFloat(SnapshotRenderer.margin)
        return (count, CGRect(x: CGFloat(minX) / s - m, y: CGFloat(minY) / s - m,
                              width: CGFloat(maxX + 1 - minX) / s, height: CGFloat(maxY + 1 - minY) / s))
    }

    /// The first pixel (window points) of the canvas outside the window that is not transparent.
    func firstOpaquePixelOutsideWindow() -> (x: Int, y: Int, color: PixelColor)? {
        let left = SnapshotRenderer.margin * scale, top = SnapshotRenderer.margin * scale
        let right = left + Int(windowSize.width.rounded(.up)) * scale
        let bottom = top + Int(windowSize.height.rounded(.up)) * scale
        for y in 0..<image.height {
            for x in 0..<image.width where x < left || x >= right || y < top || y >= bottom {
                let p = image.pixel(x, y)
                if p.a != 0 { return (x, y, PixelColor(r: p.r, g: p.g, b: p.b, a: p.a)) }
            }
        }
        return nil
    }
}

extension CGRect {
    func grown(_ dx: CGFloat, _ dy: CGFloat) -> CGRect { insetBy(dx: -dx, dy: -dy) }
}
