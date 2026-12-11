// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// The pictures of the applied skin: read and decoded when the skin is taken (so that no key press
// waits), composed for the box, the highlight and the two layers around the box, and cached. The
// files are untrusted input: the limits of skin_package.h are checked again here.
//
// The crash guard: decoding and the first drawing of each part happen between the guard's begin and
// end, which the input method connects to the marker file (ZYBService.beginSkinImageUse). A
// process that dies in between starts the next time with that skin's pictures off.

import AppKit
import Foundation
import ImageIO

/// Around work on a skin's pictures. Empty by default (tests and previews).
struct SkinCrashGuard {
    var begin: (String) -> Void = { _ in }
    var end: (String) -> Void = { _ in }
}

enum SkinBitmaps {
    /// A premultiplied sRGB bitmap of `width` x `height` pixels, cleared. Nil beyond any window or
    /// screen.
    static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, width <= 16384, height <= 16384, width * height <= 64 << 20,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return nil }
        context.interpolationQuality = .high
        return context
    }

    /// An image over premultiplied RGBA bytes, row by row from the top.
    static func image(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count == width * height * 4,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true,
                       intent: .defaultIntent)
    }

    /// The premultiplied RGBA bytes of an image, row by row from the top.
    static func pixels(of image: CGImage) -> [UInt8]? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        return [UInt8](UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self),
                                           count: image.width * image.height * 4))
    }

    /// Draws `image` into the rectangle given from the top left of a bitmap `height` pixels high.
    static func draw(_ image: CGImage, in context: CGContext, at rect: CGRect, height: Int) {
        context.draw(image, in: CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY,
                                       width: rect.width, height: rect.height))
    }
}

enum SkinImageDecoder {
    /// The stored size and the type must be what the skin said; the result is turned upright.
    static func decode(_ ref: SkinImageRef) -> CGImage? {
        guard let data = read(ref.file) else { return nil }
        let magic: [UInt8] = ref.jpeg ? [0xFF, 0xD8, 0xFF] : [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > 8, data.prefix(magic.count).elementsEqual(magic) else { return nil }
        let type = (ref.jpeg ? "public.jpeg" : "public.png") as CFString
        let options = [kCGImageSourceTypeIdentifierHint: type, kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetType(source) == type, CGImageSourceGetCount(source) >= 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let turned = ref.orientation >= 5 && ref.orientation <= 8
        guard width == (turned ? ref.height : ref.width), height == (turned ? ref.width : ref.height),
              width <= SkinImageRef.maximumSide, height <= SkinImageRef.maximumSide,
              let stored = CGImageSourceCreateImageAtIndex(source, 0, nil),
              // The properties and the decoder read the file separately.
              stored.width == width, stored.height == height,
              let pixels = SkinBitmaps.pixels(of: stored) else { return nil }
        guard ref.orientation >= 2 && ref.orientation <= 8 else {
            return SkinBitmaps.image(pixels: pixels, width: width, height: height)
        }
        guard let upright = oriented(pixels, width: width, height: height, orientation: ref.orientation)
        else { return nil }
        return SkinBitmaps.image(pixels: upright, width: ref.width, height: ref.height)
    }

    /// The file, if it is an ordinary file (not through a link) within the size limit.
    private static func read(_ path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
              status.st_size > 0, status.st_size <= SkinImageRef.maximumFileBytes,
              let data = try? handle.read(upToCount: Int(status.st_size)),
              data.count == Int(status.st_size) else { return nil }
        return data
    }

    /// The stored pixels turned upright by the EXIF orientation: 2 mirrored, 3 turned half round,
    /// 4 flipped, 5 transposed, 6 turned a quarter clockwise, 7 transversed, 8 a quarter
    /// counter-clockwise. Nil when `stored` is not `w` x `h` pixels.
    static func oriented(_ stored: [UInt8], width w: Int, height h: Int, orientation: Int) -> [UInt8]? {
        guard w > 0, h > 0, stored.count == w * h * 4 else { return nil }
        let turned = orientation >= 5
        let width = turned ? h : w, height = turned ? w : h
        var result = [UInt8](repeating: 0, count: stored.count)
        for y in 0..<height {
            for x in 0..<width {
                var sx = x, sy = y
                switch orientation {
                case 2: sx = w - 1 - x
                case 3: sx = w - 1 - x; sy = h - 1 - y
                case 4: sy = h - 1 - y
                case 5: sx = y; sy = x
                case 6: sx = y; sy = h - 1 - x
                case 7: sx = w - 1 - y; sy = h - 1 - x
                case 8: sx = w - 1 - y; sy = x
                default: break
                }
                let from = (sy * w + sx) * 4, to = (y * width + x) * 4
                result[to..<to + 4] = stored[from..<from + 4]
            }
        }
        return result
    }
}

/// What a skin, or its absence, decides in one layout pass of the window.
@MainActor
struct SkinPass {
    var surface: PanelSurface
    /// Before the "Increase contrast" colours.
    var theme: Theme
    /// The skin drawn: nil without one and under "Increase contrast" (no skin colours, pictures,
    /// shadow or decorations then).
    var skin: SkinLook?
    var preeditIcon: PreeditIconMetrics?

    init(look: Theme, style: CandidateStyle, options: DisplayOptions, pictures: SkinPictures?) {
        // A skin is on the material only when it asks for it.
        surface = style.skinApplied && !style.skinGlass ? .opaque : options.surface
        theme = look
        skin = options.increaseContrast ? nil : style.skin
        guard let skin else { return }
        theme = look.applying(skin, backgroundPicture: pictures?.background != nil)
        // A glass skin without its material ("Reduce transparency") is opaque.
        if style.skinGlass && surface == .opaque { theme.background = look.background }
        if pictures?.icon != nil { preeditIcon = skin.preeditIcon?.metrics }
    }
}

/// A layer around the box: the picture and what it covers, in pixels from the box's top left.
struct SkinLayerImage {
    var image: CGImage
    var bounds: CGRect
}

@MainActor
final class SkinPictures {
    /// What the pictures were decoded from: another skin, or another version of one, decodes again.
    struct Key: Equatable {
        var signature: String
        var background: SkinImageRef?
        var highlight: SkinImageRef?
        var icon: SkinImageRef?
        var decorations: [SkinImageRef]

        init(_ skin: SkinLook) {
            signature = skin.imageSignature
            background = skin.background?.image
            highlight = skin.highlight?.image
            icon = skin.preeditIcon?.image
            decorations = skin.decorations.map(\.image)
        }
    }

    /// The parts of the window the crash guard tells apart.
    enum Part: Hashable {
        case box
        case overlay
    }

    let key: Key
    private let crashGuard: SkinCrashGuard
    private(set) var background: CGImage?
    private(set) var highlight: CGImage?
    private(set) var icon: CGImage?
    private(set) var decorations: [CGImage?] = []

    private struct Drawn: Hashable {
        var part: Part
        var scale: Int
    }
    private var drawn: Set<Drawn> = []

    private struct ComposedKey: Equatable {
        var kind: Int
        var width: Int
        var height: Int
        var factor: Int
        var slice: SkinSlice
        var opacity: Int
        var fill: [UInt8]
        var radius: Int
    }
    private static let composedEntries = 16
    private var composed: [(key: ComposedKey, image: CGImage)] = []

    private static let scaledEntries = 24
    private static let scaledBytes = 96 << 20
    private var scaledCache: [(source: CGImage, width: Int, height: Int, image: CGImage)] = []

    init(_ skin: SkinLook, crashGuard: SkinCrashGuard = SkinCrashGuard()) {
        key = Key(skin)
        self.crashGuard = crashGuard
        let refs = [key.background, key.highlight, key.icon].compactMap { $0 } + key.decorations
        guard !refs.isEmpty, !skin.imagesDisabled else {
            decorations = key.decorations.map { _ in nil }
            return
        }
        guarded {
            var decoded: [SkinImageRef: CGImage] = [:]
            var failed: Set<SkinImageRef> = []
            var bytes = 0
            func image(_ ref: SkinImageRef?) -> CGImage? {
                guard let ref, !failed.contains(ref) else { return nil }
                if let known = decoded[ref] { return known }
                let size = ref.width * ref.height * 4
                guard decoded.count < SkinImageRef.maximumFiles, bytes + size <= SkinImageRef.maximumDecodedBytes,
                      let made = SkinImageDecoder.decode(ref) else {
                    failed.insert(ref)
                    return nil
                }
                bytes += size
                decoded[ref] = made
                return made
            }
            background = image(key.background)
            highlight = image(key.highlight)
            icon = image(key.icon)
            decorations = key.decorations.map { image($0) }
        }
    }

    private func guarded(_ body: () -> Void) {
        if key.signature.isEmpty { return body() }
        crashGuard.begin(key.signature)
        defer { crashGuard.end(key.signature) }
        body()
    }

    /// The first drawing of a part at a scale is done under the crash guard.
    func firstDraw(_ part: Part, scale: CGFloat, _ body: () -> Void) {
        let entry = Drawn(part: part, scale: Int((scale * 1000).rounded()))
        if drawn.contains(entry) { return body() }
        guarded(body)
        drawn.insert(entry)
    }

    // MARK: Composition

    private func composedImage(_ key: ComposedKey, _ make: () -> CGImage?) -> CGImage? {
        if let index = composed.firstIndex(where: { $0.key == key }) {
            let entry = composed.remove(at: index)
            composed.insert(entry, at: 0)
            return entry.image
        }
        guard let image = make() else { return nil }
        composed.insert((key, image), at: 0)
        if composed.count > Self.composedEntries { composed.removeLast() }
        return image
    }

    private func drawNineSlice(_ image: CGImage, slice: SkinSlice, factor: Double, in context: CGContext,
                               width: Int, height: Int) {
        for piece in skinNineSlice(sourceWidth: image.width, sourceHeight: image.height, slice: slice,
                                   factor: factor, width: width, height: height) {
            guard let part = image.cropping(to: piece.source) else { continue }
            SkinBitmaps.draw(part, in: context, at: piece.target, height: height)
        }
    }

    /// The box's picture for a box of `width` x `height` pixels at `scale` pixels per point:
    /// nine-sliced, a faded one on `fill` (the box colour), its corners rounded with `radius` pixels.
    func boxPicture(_ spec: SkinBackgroundPicture, width: Int, height: Int, scale: CGFloat,
                    fill: RGBColor, radius: Int) -> CGImage? {
        guard let source = background else { return nil }
        let factor = Double(scale) / spec.image.scale
        let key = ComposedKey(kind: 0, width: width, height: height, factor: Int((factor * 1_000_000).rounded()),
                              slice: spec.slice, opacity: Int((spec.opacity * 1000).rounded()),
                              fill: [fill.red, fill.green, fill.blue, fill.alpha], radius: radius)
        return composedImage(key) {
            guard let context = SkinBitmaps.context(width: width, height: height) else { return nil }
            let r = max(0, min(CGFloat(radius), CGFloat(min(width, height)) / 2))
            if r > 0 {
                context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                                       cornerWidth: r, cornerHeight: r, transform: nil))
                context.clip()
            }
            if spec.opacity < 1 {
                context.setFillColor(red: CGFloat(fill.red) / 255, green: CGFloat(fill.green) / 255,
                                     blue: CGFloat(fill.blue) / 255, alpha: CGFloat(fill.alpha) / 255)
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setAlpha(CGFloat(spec.opacity))
            }
            drawNineSlice(source, slice: spec.slice, factor: factor, in: context, width: width, height: height)
            return context.makeImage()
        }
    }

    func highlightPicture(_ spec: SkinHighlightPicture, width: Int, height: Int, scale: CGFloat) -> CGImage? {
        guard let source = highlight else { return nil }
        let factor = Double(scale) / spec.image.scale
        let key = ComposedKey(kind: 1, width: width, height: height, factor: Int((factor * 1_000_000).rounded()),
                              slice: spec.slice, opacity: 1000, fill: [], radius: 0)
        return composedImage(key) {
            guard let context = SkinBitmaps.context(width: width, height: height) else { return nil }
            drawNineSlice(source, slice: spec.slice, factor: factor, in: context, width: width, height: height)
            return context.makeImage()
        }
    }

    /// `source` resampled to `width` x `height` pixels.
    func scaled(_ source: CGImage, width: Int, height: Int) -> CGImage? {
        if let index = scaledCache.firstIndex(where: { $0.source === source && $0.width == width && $0.height == height }) {
            let entry = scaledCache.remove(at: index)
            scaledCache.insert(entry, at: 0)
            return entry.image
        }
        guard let context = SkinBitmaps.context(width: width, height: height) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        scaledCache.insert((source, width, height, image), at: 0)
        var bytes = scaledCache.reduce(0) { $0 + $1.width * $1.height * 4 }
        // The newest stays whatever its size.
        while scaledCache.count > 1 && (scaledCache.count > Self.scaledEntries || bytes > Self.scaledBytes) {
            let last = scaledCache.removeLast()
            bytes -= last.width * last.height * 4
        }
        return image
    }

    // MARK: The layers around the box

    /// The picture of one layer: the shown decorations of it and, behind the box, the shadow over
    /// them. Everything is relative to the box; nil when the layer shows nothing.
    func layer(_ layer: SkinLayer, of skin: SkinLook, placements: [SkinDecorationPlacement], box: CGRect,
               scale: CGFloat, monitor: CGRect, cornerRadius: CGFloat) -> SkinLayerImage? {
        let fill = skin.colors["background"] ?? RGBColor(red: 0, green: 0, blue: 0)
        guard let bounds = skinLayerBounds(skin, placements: placements, layer: layer, box: box,
                                           scale: scale, monitor: monitor),
              let context = SkinBitmaps.context(width: Int(bounds.width), height: Int(bounds.height)) else { return nil }
        let height = Int(bounds.height)
        for placement in placements {
            let decoration = skin.decorations[placement.index]
            guard placement.shown, decoration.layer == layer, decoration.opacity > 0,
                  placement.index < decorations.count, let source = decorations[placement.index],
                  let picture = scaled(source, width: Int(placement.rect.width), height: Int(placement.rect.height))
            else { continue }
            context.setAlpha(CGFloat(decoration.opacity))
            // The bounds are inside the screen, so cutting to them cuts to the screen too.
            SkinBitmaps.draw(picture, in: context,
                             at: placement.rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY), height: height)
        }
        context.setAlpha(1)
        // The box casts its shadow onto what is behind it, in the outline of its picture if it has one.
        if layer == .back, let shadow = skin.shadow, shadow.color.alpha > 0 {
            var shape: SkinShape?
            if let spec = skin.background,
               let picture = boxPicture(spec, width: Int(box.width), height: Int(box.height), scale: scale,
                                        fill: fill, radius: Int(cornerRadius.rounded())),
               let pixels = SkinBitmaps.pixels(of: picture) {
                shape = SkinShape(width: picture.width, height: picture.height,
                                  alpha: stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] })
            }
            let shade = skinShadowPixels(shadow, bounds: bounds, box: box, cornerRadius: cornerRadius,
                                         scale: scale, shape: shape)
            if let image = SkinBitmaps.image(pixels: shade, width: Int(bounds.width), height: height) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
        }
        guard let image = context.makeImage() else { return nil }
        return SkinLayerImage(image: image, bounds: bounds)
    }
}
