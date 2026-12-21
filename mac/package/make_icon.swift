// Copyright (c) 2026 Zhiyi IME Contributors. GPL-3.0-only.
//
// A placeholder icon, drawn by code (no artwork in the repository yet):
//   <out>/menu.tiff     the character 知 in black on transparent, 16 and 32 pixels, for the input
//                       source menu (tsInputMethodIconFileKey; a template image, so the system
//                       tints it);
//   <out>/menu-hant.tiff  the same with 繁, for the Traditional Chinese input mode
//                       (tsInputModeMenuIconFileKey of <BUNDLE_ID>.Hant);
//   <out>/AppIcon.iconset/*.png   a rounded square with the character in white, for iconutil.
// Usage: make_icon <output folder>. build_app.sh compiles and runs it, then runs tiffutil and
// iconutil on the results. Needs AppKit but no window server connection.

import Cocoa

let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let character = "知"

func bitmap(pixels: Int, draw: (CGFloat) -> Void) -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else {
        fatalError("no bitmap")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(pixels))
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func drawCharacter(_ character: String = character, in side: CGFloat, fontSize: CGFloat, color: NSColor,
                   fontName: String = "PingFang SC Semibold") {
    let font = NSFont(name: fontName, size: fontSize)
        ?? NSFont.systemFont(ofSize: fontSize, weight: .semibold)
    let text = NSAttributedString(string: character, attributes: [.font: font, .foregroundColor: color])
    let size = text.size()
    text.draw(at: NSPoint(x: (side - size.width) / 2, y: (side - size.height) / 2))
}

func write(_ rep: NSBitmapImageRep, as type: NSBitmapImageRep.FileType, to url: URL, dpi: CGFloat) {
    rep.size = NSSize(width: CGFloat(rep.pixelsWide) * 72 / dpi, height: CGFloat(rep.pixelsHigh) * 72 / dpi)
    guard let data = rep.representation(using: type, properties: [:]) else { fatalError("encode") }
    try! data.write(to: url)
}

// The menu icons: 16 points at 1x and 2x. 繁 in the Traditional Chinese font, so it has the Taiwan form.
for (pixels, dpi, name) in [(16, 72.0, "icon16.tiff"), (32, 144.0, "icon32.tiff")] {
    let rep = bitmap(pixels: pixels) { side in
        drawCharacter(in: side, fontSize: side * 0.875, color: .black)
    }
    write(rep, as: .tiff, to: output.appendingPathComponent(name), dpi: dpi)
}
for (pixels, dpi, name) in [(16, 72.0, "hant16.tiff"), (32, 144.0, "hant32.tiff")] {
    let rep = bitmap(pixels: pixels) { side in
        drawCharacter("繁", in: side, fontSize: side * 0.875, color: .black, fontName: "PingFang TC Semibold")
    }
    write(rep, as: .tiff, to: output.appendingPathComponent(name), dpi: dpi)
}

// The application icon set.
let iconset = output.appendingPathComponent("AppIcon.iconset", isDirectory: true)
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"), (32, "icon_16x16@2x.png"), (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"), (128, "icon_128x128.png"), (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"), (512, "icon_256x256@2x.png"), (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]
for (pixels, name) in sizes {
    let rep = bitmap(pixels: pixels) { side in
        let inset = side * 0.08
        let body = NSRect(x: inset, y: inset, width: side - 2 * inset, height: side - 2 * inset)
        let path = NSBezierPath(roundedRect: body, xRadius: side * 0.2, yRadius: side * 0.2)
        NSGradient(starting: NSColor(calibratedRed: 0.22, green: 0.45, blue: 0.85, alpha: 1),
                   ending: NSColor(calibratedRed: 0.10, green: 0.25, blue: 0.62, alpha: 1))?
            .draw(in: path, angle: -90)
        drawCharacter(in: side, fontSize: side * 0.6, color: .white)
    }
    write(rep, as: .png, to: iconset.appendingPathComponent(name), dpi: 72)
}
