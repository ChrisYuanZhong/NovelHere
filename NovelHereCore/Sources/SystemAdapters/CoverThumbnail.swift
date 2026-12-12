import CoreGraphics
import Foundation
import ImageIO

/// A book's cover for the lock screen and Control Center (`SystemNowPlaying`): decoded
/// once, at most `maximumPixelSize` on its longer side. The library keeps covers as the book
/// has them (a 1600 x 2560 cover is 16 MB decoded, a 3000 x 4500 one 54 MB), and Now Playing
/// keeps its artwork for as long as the book is published, suspended time included (PLAN 7:
/// under 50 MB while suspended); the system shows it a few hundred points across at most.
enum CoverThumbnail {
    static let maximumPixelSize: CGFloat = 900

    /// Nil for data that is not an image.
    static func image(from data: Data, maximumPixelSize: CGFloat = maximumPixelSize) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
