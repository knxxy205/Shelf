import CoreGraphics
import Foundation
import ImageIO
import ShelfCore
import UniformTypeIdentifiers

extension ShelfEntry {
    var isPDF: Bool {
        kind == .local && !isDirectory && url.pathExtension.lowercased() == "pdf"
    }

    var isPhoto: Bool {
        if kind == .ownedImage { return true }
        guard kind == .local, !isDirectory, let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }
}

enum ShelfMedia {
    // Render only the first page, on the same serial queue as imported previews.
    static func firstPage(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL), !document.isEncrypted || document.isUnlocked,
              let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        guard !box.isEmpty, box.width.isFinite, box.height.isFinite,
              box.minX.isFinite, box.minY.isFinite else { return nil }
        let rotated = page.rotationAngle % 180 != 0
        let scale = CGFloat(maxPixels) / max(box.width, box.height)
        guard scale.isFinite, scale > 0 else { return nil }
        let width = max(1, Int(((rotated ? box.height : box.width) * scale).rounded()))
        let height = max(1, Int(((rotated ? box.width : box.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(bounds)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    // Never copy a cached thumbnail. Preserve full dimensions and apply EXIF rotation.
    static func clipboardPNG(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard info.isRegularFile == true, let bytes = info.fileSize, bytes <= OwnedArtifactStore.imageLimit else {
            throw OwnedArtifactStore.Failure.oversized
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .image), !type.conforms(to: .svg),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int,
              let h = properties[kCGImagePropertyPixelHeight] as? Int else { throw OwnedArtifactStore.Failure.invalidImage }
        guard w > 0, h > 0, w <= 16_384, h <= 16_384, w * h <= 40_000_000 else { throw OwnedArtifactStore.Failure.oversized }
        let data = NSMutableData()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(w, h)
        ] as CFDictionary), let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw OwnedArtifactStore.Failure.invalidImage
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), data.length > 0 else { throw OwnedArtifactStore.Failure.invalidImage }
        return data as Data
    }
}
