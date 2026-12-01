import AppKit
import Foundation

let arguments = CommandLine.arguments
precondition(arguments.count == 3, "Usage: make-icon.swift <app-icon.svg> <iconset directory>")
let logoURL = URL(fileURLWithPath: arguments[1])
let iconset = URL(fileURLWithPath: arguments[2], isDirectory: true)

guard let logo = NSImage(contentsOf: logoURL), logo.isValid else {
    fatalError("Could not open the Shelf brand mark")
}

let sizes = [16, 32, 128, 256, 512]
for points in sizes {
    for scale in [1, 2] {
        let pixels = points * scale
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            fatalError("Could not create the Shelf icon bitmap")
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        let side = CGFloat(pixels)
        // The SVG contains the complete colored tile, bevel and paper mark.
        // Fit its 118/128-width tile to the usual macOS 832/1024 icon footprint.
        let artworkSide = side * (0.8125 * 128.0 / 118.0)
        let inset = (side - artworkSide) / 2
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(srgbRed: 0.02, green: 0.10, blue: 0.12, alpha: 0.24)
        shadow.shadowBlurRadius = side * 0.035
        shadow.shadowOffset = NSSize(width: 0, height: -side * 0.018)
        shadow.set()
        logo.draw(in: NSRect(x: inset, y: inset, width: artworkSide, height: artworkSide))
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("Could not encode the Shelf icon")
        }
        let suffix = scale == 2 ? "@2x" : ""
        try data.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
