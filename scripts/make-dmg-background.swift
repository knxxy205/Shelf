import AppKit

// Render only the backdrop. macOS supplies the real draggable icons and labels.
let args = CommandLine.arguments
precondition(args.count == 4, "Usage: make-dmg-background.swift artwork.svg mark.svg output-directory")
guard let artwork = NSImage(contentsOfFile: args[1]), let mark = NSImage(contentsOfFile: args[2]) else {
    fatalError("Unable to read installer artwork")
}
let output = URL(fileURLWithPath: args[3], isDirectory: true)
let canvas = NSSize(width: 640, height: 300)
let title = NSAttributedString(string: "Shelf", attributes: [
    .font: NSFont.systemFont(ofSize: 27, weight: .bold),
    .foregroundColor: NSColor(srgbRed: 0.12, green: 0.22, blue: 0.23, alpha: 1)
])
let caption = NSAttributedString(string: "Drag Shelf to Applications to install.", attributes: [
    .font: NSFont.systemFont(ofSize: 14, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0.29, green: 0.40, blue: 0.42, alpha: 1)
])
for scale in [1, 2] {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(canvas.width) * scale,
            pixelsHigh: Int(canvas.height) * scale, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Cannot draw installer background") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    context.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    artwork.draw(in: NSRect(origin: .zero, size: canvas))
    let x = ((canvas.width - title.size().width - 36) / 2).rounded()
    mark.draw(in: NSRect(x: x, y: 236, width: 32, height: 32))
    title.draw(at: NSPoint(x: x + 36, y: 236))
    caption.draw(at: NSPoint(x: ((canvas.width - caption.size().width) / 2).rounded(), y: 209))
    NSGraphicsContext.restoreGraphicsState()
    bitmap.size = canvas
    guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot encode installer background") }
    let name = scale == 1 ? "install.png" : "install@2x.png"
    try png.write(to: output.appendingPathComponent(name), options: .withoutOverwriting)
}
