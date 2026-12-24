import CoreGraphics
import Foundation
import ImageIO

/// A PDF page drawn as the book's cover: a PNG on white, the long side `maxPixels`, with
/// CoreGraphics and ImageIO only (no UIKit or AppKit), so it renders off the main thread
/// on both platforms.
enum CoverRenderer {
    static func png(of page: CGPDFPage, maxPixels: Int) -> Data? {
        guard let image = image(of: page, maxPixels: maxPixels) else { return nil }
        return png(image)
    }

    static func image(of page: CGPDFPage, maxPixels: Int) -> CGImage? {
        let box = page.getBoxRect(.cropBox)
        guard box.isFiniteRect, box.width >= 1, box.height >= 1, maxPixels >= 1 else { return nil }
        let rotation = ((Int(page.rotationAngle) % 360) + 360) % 360
        let size = rotation == 90 || rotation == 270 ? CGSize(width: box.height, height: box.width) : box.size
        let scale = Double(maxPixels) / Double(max(size.width, size.height))
        let width = min(maxPixels, max(1, Int((Double(size.width) * scale).rounded())))
        let height = min(maxPixels, max(1, Int((Double(size.height) * scale).rounded())))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        // At scale 1 the drawing transform only moves and rotates the box into place.
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
