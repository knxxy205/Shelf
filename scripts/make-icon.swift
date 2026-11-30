import AppKit
import Foundation

let arguments = CommandLine.arguments
precondition(arguments.count == 3, "Usage: make-icon.swift <logo.svg> <iconset directory>")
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
        let tileRect = NSRect(x: side * 0.09375, y: side * 0.09375, width: side * 0.8125, height: side * 0.8125)
        let tile = NSBezierPath(roundedRect: tileRect, xRadius: side * 0.18, yRadius: side * 0.18)
        NSColor(srgbRed: 0.105, green: 0.112, blue: 0.126, alpha: 1).setFill()
        tile.fill()
        NSColor.white.withAlphaComponent(0.20).setStroke()
        tile.lineWidth = max(0.5, side * 0.006)
        tile.stroke()

        let markRect = NSRect(x: side * 0.24, y: side * 0.24, width: side * 0.52, height: side * 0.52)
        let graphics = context.cgContext
        graphics.beginTransparencyLayer(auxiliaryInfo: nil)
        logo.draw(in: markRect)
        graphics.setBlendMode(.sourceAtop)
        graphics.setFillColor(red: 0.96, green: 0.98, blue: 0.99, alpha: 1)
        graphics.fill(markRect)
        graphics.endTransparencyLayer()
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("Could not encode the Shelf icon")
        }
        let suffix = scale == 2 ? "@2x" : ""
        try data.write(to: iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
