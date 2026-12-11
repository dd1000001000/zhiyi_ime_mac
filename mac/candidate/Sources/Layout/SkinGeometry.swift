// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// Where a skin's pictures go: the nine slices of a box or highlight picture, the decorations and
// the shadow around the candidate box, and the shadow's pixels. Ports of
// ui/skin/src/skin_placement.cc, skin_layers.cc and of nine_slice in skin_images.cc.
//
// Everything here is in whole device pixels with the origin at the top left of the box and y
// growing downward, as the Windows code has it; `scale` is device pixels per point. The box's own
// place never depends on any of this.

import CoreGraphics
import Foundation

// MARK: - Nine slices

/// One of the nine pieces: a part of the source picture (pixels, top left origin) and where it
/// goes in the result.
struct SkinSlicePiece: Equatable {
    var source: CGRect
    var target: CGRect
}

/// The pieces of a `width` x `height` result for a `sourceWidth` x `sourceHeight` picture whose
/// borders are drawn at `factor` result pixels per source pixel. A result smaller than both
/// borders shares itself between them; borders that take the whole picture stretch the line at
/// their edge.
func skinNineSlice(sourceWidth: Int, sourceHeight: Int, slice: SkinSlice, factor: Double,
                   width: Int, height: Int) -> [SkinSlicePiece] {
    guard sourceWidth > 0, sourceHeight > 0, width > 0, height > 0, factor > 0 else { return [] }
    func borders(_ first: Int, _ second: Int, _ length: Int) -> (Int, Int) {
        var a = Int((Double(first) * factor).rounded())
        var b = Int((Double(second) * factor).rounded())
        if a + b > length && a + b > 0 {
            a = length * a / (a + b)
            b = length - a
        }
        return (a, b)
    }
    let across = borders(slice.left, slice.right, width)
    let down = borders(slice.top, slice.bottom, height)
    let sourceX = [0, slice.left, sourceWidth - slice.right, sourceWidth]
    let sourceY = [0, slice.top, sourceHeight - slice.bottom, sourceHeight]
    let targetX = [0, across.0, width - across.1, width]
    let targetY = [0, down.0, height - down.1, height]
    var pieces: [SkinSlicePiece] = []
    for row in 0..<3 {
        for column in 0..<3 {
            let w = targetX[column + 1] - targetX[column]
            let h = targetY[row + 1] - targetY[row]
            if w <= 0 || h <= 0 { continue }
            var left = sourceX[column], right = sourceX[column + 1]
            var top = sourceY[row], bottom = sourceY[row + 1]
            if right <= left {
                left = max(0, min(left, sourceWidth - 1))
                right = left + 1
            }
            if bottom <= top {
                top = max(0, min(top, sourceHeight - 1))
                bottom = top + 1
            }
            pieces.append(SkinSlicePiece(
                source: CGRect(x: left, y: top, width: right - left, height: bottom - top),
                target: CGRect(x: targetX[column], y: targetY[row], width: w, height: h)))
        }
    }
    return pieces
}

// MARK: - Placement

enum SkinHideReason: String, Equatable {
    case shown = ""
    /// "placements" leaves out this side of the caret.
    case otherPlacement = "placement"
    /// There is no caret rectangle to trust.
    case noCaret = "no_caret"
    /// "caret_overlap": "hide" and it would cover the caret's line.
    case caretLine = "caret_line"
    /// Nothing of it is on the box's screen.
    case offScreen = "off_screen"
}

struct SkinDecorationPlacement: Equatable {
    /// In the list given.
    var index: Int
    /// As placed.
    var rect: CGRect
    /// Cut to the screen; zero when not shown.
    var visible: CGRect = .zero
    var reason = SkinHideReason.shown

    var shown: Bool { reason == .shown }
}

/// The margin of the caret's line above and below the caret, in device pixels.
let skinCaretLineMargin: CGFloat = 2

/// The caret height up to which a rectangle is believed to be a caret, in points.
let skinMaximumCaretHeight: CGFloat = 256

/// A rectangle of screen coordinates (points, y up) as pixels from the box's top left, y down.
func skinLocalRect(_ rect: CGRect, box: CGRect, scale: CGFloat) -> CGRect {
    let left = ((rect.minX - box.minX) * scale).rounded()
    let right = ((rect.maxX - box.minX) * scale).rounded()
    let top = ((box.maxY - rect.maxY) * scale).rounded()
    let bottom = ((box.maxY - rect.minY) * scale).rounded()
    return CGRect(left: left, top: top, right: right, bottom: bottom)
}

/// The other way: a rectangle of box pixels in screen coordinates.
func skinScreenRect(_ local: CGRect, box: CGRect, scale: CGFloat) -> CGRect {
    CGRect(x: box.minX + local.minX / scale, y: box.maxY - local.maxY / scale,
           width: local.width / scale, height: local.height / scale)
}

/// The decoration's rectangle for a box, wherever the screen and the caret are.
func skinDecorationRect(_ decoration: SkinDecorationSpec, box: CGRect, scale: CGFloat) -> CGRect {
    let s = Double(scale)
    let width = max(1, (decoration.width * s).rounded())
    let height = max(1, (decoration.height * s).rounded())
    let anchorX = Double(box.minX) + decoration.anchor.x * Double(box.width)
    let anchorY = Double(box.minY) + decoration.anchor.y * Double(box.height)
    let left = (anchorX - decoration.pivot.x * width + decoration.offsetX * s).rounded()
    let top = (anchorY - decoration.pivot.y * height + decoration.offsetY * s).rounded()
    return CGRect(x: left, y: top, width: width, height: height)
}

/// `caret` is nil when there is none to trust: every decoration is then hidden. The caret's line
/// is the caret rectangle's height, 2 pixels more on each side, across the whole screen.
/// Decorations are never moved or flipped.
func placeSkinDecorations(_ decorations: [SkinDecorationSpec], box: CGRect, scale: CGFloat,
                          aboveCaret: Bool, caret: CGRect?, monitor: CGRect) -> [SkinDecorationPlacement] {
    decorations.enumerated().map { index, decoration in
        var placement = SkinDecorationPlacement(index: index, rect: skinDecorationRect(decoration, box: box, scale: scale))
        if !(aboveCaret ? decoration.aboveCaret : decoration.belowCaret) {
            placement.reason = .otherPlacement
        } else if let caret {
            let visible = placement.rect.intersection(monitor)
            if decoration.hideOnCaretOverlap && placement.rect.minY < caret.maxY + skinCaretLineMargin
                && placement.rect.maxY > caret.minY - skinCaretLineMargin {
                placement.reason = .caretLine
            } else if visible.isNull || visible.isEmpty {
                placement.reason = .offScreen
            } else {
                placement.visible = visible
            }
        } else {
            placement.reason = .noCaret
        }
        return placement
    }
}

/// What the shadow of a box covers.
func skinShadowRect(_ shadow: SkinShadowSpec, box: CGRect, scale: CGFloat) -> CGRect {
    let blur = CGFloat((shadow.blur * Double(scale)).rounded(.up))
    let x = CGFloat((shadow.offsetX * Double(scale)).rounded())
    let y = CGFloat((shadow.offsetY * Double(scale)).rounded())
    return box.offsetBy(dx: x, dy: y).insetBy(dx: -blur, dy: -blur)
}

/// What one layer window covers: the shown decorations of that layer (and the shadow, for the
/// back one) on the box's screen; nil when it shows nothing.
func skinLayerBounds(_ skin: SkinLook, placements: [SkinDecorationPlacement], layer: SkinLayer,
                     box: CGRect, scale: CGFloat, monitor: CGRect) -> CGRect? {
    var bounds: CGRect?
    func add(_ rect: CGRect) {
        let visible = rect.intersection(monitor)
        if visible.isNull || visible.isEmpty { return }
        bounds = bounds.map { $0.union(visible) } ?? visible
    }
    if layer == .back, let shadow = skin.shadow, shadow.color.alpha > 0 {
        add(skinShadowRect(shadow, box: box, scale: scale))
    }
    for placement in placements {
        let decoration = skin.decorations[placement.index]
        if placement.shown && decoration.layer == layer && decoration.opacity > 0 { add(placement.visible) }
    }
    return bounds
}

// MARK: - Shadow

/// The signed distance of a point to a rounded rectangle, negative inside.
func skinRoundedDistance(_ x: Double, _ y: Double, _ rect: CGRect, radius: Double) -> Double {
    let halfWidth = Double(rect.width) / 2, halfHeight = Double(rect.height) / 2
    let r = max(0, min(radius, min(halfWidth, halfHeight)))
    let dx = abs(x - Double(rect.midX)) - (halfWidth - r)
    let dy = abs(y - Double(rect.midY)) - (halfHeight - r)
    let outside = hypot(max(dx, 0), max(dy, 0))
    return outside + min(max(dx, dy), 0) - r
}

/// How much of the pixel at (x, y) the rounded rectangle covers.
func skinRoundedCoverage(_ x: Double, _ y: Double, _ rect: CGRect, radius: Double) -> Double {
    max(0, min(1, 0.5 - skinRoundedDistance(x, y, rect, radius: radius)))
}

/// The alpha of the box's picture, for the outline of its shadow.
struct SkinShape {
    var width: Int
    var height: Int
    var alpha: [UInt8]

    /// Half opaque or more is the box itself, as a translucent box without a picture is (it casts a
    /// full shadow and has none under it); less fades out, so see-through parts and a faint haze
    /// cast next to nothing.
    func solid(_ x: Int, _ y: Int) -> Float { min(1, Float(alpha[y * width + x]) / 128) }
}

/// The widths of three box blurs that together come close to a Gaussian of this sigma.
func skinBoxBlurWidths(sigma: Double) -> [Int] {
    let passes = 3.0
    let ideal = (12 * sigma * sigma / passes + 1).squareRoot()
    var lower = Int(ideal.rounded(.down))
    if lower % 2 == 0 { lower -= 1 }
    lower = max(1, lower)
    let l = Double(lower)
    let wanted = (12 * sigma * sigma - passes * l * l - 4 * passes * l - 3 * passes) / (-4 * l - 4)
    let smaller = Int(wanted.rounded())
    return (0..<3).map { $0 < smaller ? lower : lower + 2 }
}

/// One box blur of `width` (odd) along rows or columns, zero outside.
private func boxBlur(_ values: inout [Float], columns: Int, rows: Int, width: Int, alongRows: Bool) {
    let radius = width / 2
    if radius <= 0 { return }
    let lines = alongRows ? rows : columns
    let length = alongRows ? columns : rows
    let step = alongRows ? 1 : columns
    var line = [Float](repeating: 0, count: length)
    for index in 0..<lines {
        let start = alongRows ? index * columns : index
        for i in 0..<length { line[i] = values[start + i * step] }
        var sum = 0.0
        for i in 0..<min(radius, length) { sum += Double(line[i]) }
        for i in 0..<length {
            if i + radius < length { sum += Double(line[i + radius]) }
            if i - radius - 1 >= 0 { sum -= Double(line[i - radius - 1]) }
            values[start + i * step] = Float(sum / Double(width))
        }
    }
}

/// The shadow as premultiplied RGBA bytes of `bounds` (box pixels), row by row from the top:
/// a rounded rectangle moved by the offset and blurred, or, with a `shape` of the box's size, that
/// outline. Nothing lies under the box itself, so a translucent box does not turn darker.
func skinShadowPixels(_ shadow: SkinShadowSpec, bounds: CGRect, box: CGRect, cornerRadius: CGFloat,
                      scale: CGFloat, shape: SkinShape?) -> [UInt8] {
    let boundsWidth = max(0, Int(bounds.width)), boundsHeight = max(0, Int(bounds.height))
    var pixels = [UInt8](repeating: 0, count: boundsWidth * boundsHeight * 4)
    let area = skinShadowRect(shadow, box: box, scale: scale).intersection(bounds)
    guard shadow.color.alpha > 0, !area.isNull, !area.isEmpty else { return pixels }
    let s = Double(scale)
    let offsetX = (shadow.offsetX * s).rounded(), offsetY = (shadow.offsetY * s).rounded()
    let sigma = shadow.blur * s / 2
    let colorAlpha = Double(shadow.color.alpha)
    func put(_ x: Int, _ y: Int, _ alpha: Int) {
        let i = ((y - Int(bounds.minY)) * boundsWidth + x - Int(bounds.minX)) * 4
        func premultiplied(_ value: UInt8) -> UInt8 { UInt8((Int(value) * alpha + 127) / 255) }
        pixels[i] = premultiplied(shadow.color.red)
        pixels[i + 1] = premultiplied(shadow.color.green)
        pixels[i + 2] = premultiplied(shadow.color.blue)
        pixels[i + 3] = UInt8(alpha)
    }
    let xs = Int(area.minX)..<Int(area.maxX), ys = Int(area.minY)..<Int(area.maxY)

    if let shape, shape.width == Int(box.width), shape.height == Int(box.height), shape.width > 0, shape.height > 0 {
        let pad = Int((shadow.blur * s).rounded(.up))
        let columns = shape.width + 2 * pad, rows = shape.height + 2 * pad
        var mask = [Float](repeating: 0, count: columns * rows)
        for y in 0..<shape.height {
            for x in 0..<shape.width { mask[(y + pad) * columns + x + pad] = shape.solid(x, y) }
        }
        if sigma >= 0.5 {
            for width in skinBoxBlurWidths(sigma: sigma) {
                boxBlur(&mask, columns: columns, rows: rows, width: width, alongRows: true)
                boxBlur(&mask, columns: columns, rows: rows, width: width, alongRows: false)
            }
        }
        let maskLeft = Int(box.minX) + Int(offsetX) - pad, maskTop = Int(box.minY) + Int(offsetY) - pad
        for y in ys {
            for x in xs {
                let mx = x - maskLeft, my = y - maskTop
                if mx < 0 || my < 0 || mx >= columns || my >= rows { continue }
                var outside = 1.0
                let bx = x - Int(box.minX), by = y - Int(box.minY)
                if bx >= 0 && by >= 0 && bx < shape.width && by < shape.height {
                    outside = 1.0 - Double(shape.solid(bx, by))
                }
                let alpha = Int(colorAlpha * Double(mask[my * columns + mx]) * outside + 0.5)
                if alpha > 0 { put(x, y, min(alpha, 255)) }
            }
        }
        return pixels
    }

    let radius = Double(cornerRadius)
    let moved = box.offsetBy(dx: CGFloat(offsetX), dy: CGFloat(offsetY))
    for y in ys {
        for x in xs {
            let px = Double(x) + 0.5, py = Double(y) + 0.5
            let outside = 1.0 - skinRoundedCoverage(px, py, box, radius: radius)
            if outside <= 0 { continue }
            let distance = skinRoundedDistance(px, py, moved, radius: radius)
            let coverage = sigma < 0.5 ? max(0, min(1, 0.5 - distance))
                                       : 0.5 * erfc(distance / (sigma * 1.4142135623730951))
            let alpha = Int(colorAlpha * coverage * outside + 0.5)
            if alpha > 0 { put(x, y, min(alpha, 255)) }
        }
    }
    return pixels
}

// MARK: - The surroundings of a box on screen

/// Where the box is for the layers around it, all in box pixels.
struct SkinSurroundings: Equatable {
    var box: CGRect
    /// The screen of the box.
    var monitor: CGRect
    var placements: [SkinDecorationPlacement]
}

/// `frame` (the box), `caret` and `monitor` are screen coordinates (points, y up). A caret
/// without a height, or higher than 256 points, is not trusted.
func skinSurroundings(_ skin: SkinLook, frame: CGRect, scale: CGFloat, aboveCaret: Bool, caret: CGRect?,
                      monitor: CGRect) -> SkinSurroundings {
    let box = CGRect(x: 0, y: 0, width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded())
    let screen = skinLocalRect(monitor, box: frame, scale: scale)
    let trusted = caret.flatMap { rect -> CGRect? in
        rect.height > 0 && rect.height <= skinMaximumCaretHeight ? skinLocalRect(rect, box: frame, scale: scale) : nil
    }
    return SkinSurroundings(
        box: box, monitor: screen,
        placements: placeSkinDecorations(skin.decorations, box: box, scale: scale, aboveCaret: aboveCaret,
                                         caret: trusted, monitor: screen))
}
