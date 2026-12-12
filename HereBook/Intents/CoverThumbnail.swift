import AppIntents
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A book's cover as a small picture for Siri and the Shortcuts app. The system shows it out
/// of process, so it gets bytes, not the file URL inside the app's container; a cover can be
/// megabytes, so it is scaled down first. A book without one gets its generated cover (PLAN
/// decision 117), as the app shows it.
nonisolated enum CoverThumbnail {
    /// Longest side in pixels: a list row at 3x.
    static let maxPixels = 180

    /// A book's picture: its stored cover at `url`, else (none, or one that can't be read)
    /// its generated cover.
    static func image(at url: URL?, else generated: GeneratedCover) -> DisplayRepresentation.Image? {
        data(at: url, else: generated).map { DisplayRepresentation.Image(data: $0) }
    }

    /// `image(at:else:)`'s bytes: the stored cover as JPEG, else the generated one as PNG.
    static func data(at url: URL?, else generated: GeneratedCover) -> Data? {
        url.flatMap(data(at:)) ?? data(of: generated)
    }

    /// The generated cover, 2:3 at `maxPixels` high.
    static func data(of cover: GeneratedCover) -> Data? {
        cover.pngData(pixelSize: pixelSize)
    }

    /// A generated cover's size: 120 x 180.
    static var pixelSize: CGSize {
        CGSize(width: maxPixels * 2 / 3, height: maxPixels)
    }

    /// The cover scaled to `maxPixels` and encoded as JPEG; nil when it cannot be read.
    static func data(at url: URL) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
