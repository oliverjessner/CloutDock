import AppKit
import Foundation

// Code-native vector artwork, rasterized only when building the macOS bundle.
guard CommandLine.arguments.count == 2 else {
    fputs("Usage: swift make-icon.swift output.iconset\n", stderr)
    exit(1)
}
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func iconPNG(pixels: Int) throws -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels,
        pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
        let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
        throw NSError(domain: "CloutDock.Icon", code: 1)
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let tile = NSBezierPath(roundedRect: NSRect(x: 66, y: 66, width: 892, height: 892),
                            xRadius: 216, yRadius: 216)
    NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.22, alpha: 1),
               ending: NSColor(srgbRed: 0.37, green: 0.31, blue: 0.57, alpha: 1))!
        .draw(in: tile, angle: 72)
    NSColor.white.withAlphaComponent(0.25).setStroke()
    tile.lineWidth = 6
    tile.stroke()
    let ring = NSBezierPath(ovalIn: NSRect(x: 254, y: 254, width: 516, height: 516))
    NSColor(srgbRed: 0.83, green: 0.79, blue: 1, alpha: 1).setStroke()
    ring.lineWidth = 66
    ring.stroke()
    NSColor(srgbRed: 0.64, green: 0.93, blue: 0.85, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 678, y: 664, width: 114, height: 114)).fill()
    NSColor.white.withAlphaComponent(0.92).setFill()
    for (x, height) in [(CGFloat(393), CGFloat(130)), (CGFloat(480), CGFloat(204)), (CGFloat(567), CGFloat(280))] {
        NSBezierPath(roundedRect: NSRect(x: x, y: 370, width: 62, height: height),
                     xRadius: 24, yRadius: 24).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "CloutDock.Icon", code: 2)
    }
    return png
}

for logicalSize in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let filename = "icon_\(logicalSize)x\(logicalSize)\(suffix).png"
        try iconPNG(pixels: logicalSize * scale).write(to: destination.appendingPathComponent(filename))
    }
}
