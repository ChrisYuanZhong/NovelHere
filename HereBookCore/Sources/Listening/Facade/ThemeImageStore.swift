import CoreGraphics
import CoreModel
import Foundation
import ImageIO

/// Why a theme picture could not be taken. Typed; the app localises.
public enum ThemeImageFailure: Error, Equatable, Sendable {
    /// The picked file could not be read, or the copy not written.
    case unreadableFile
    /// The file is no picture ImageIO can decode.
    case notAnImage
}

/// The reader's theme pictures under Application Support/Themes (PLAN 4.5 "custom ...
/// image"). A picture is stored as a JPEG no larger than a screen needs (`maxPixels` on its
/// longer side), under a name of its own, with its average colour (`ThemeImage`). Only the
/// picture the appearance names is kept: the others go when the appearance changes.
struct ThemeImageStore: Sendable {
    /// The longer side of the largest iPad screen, in pixels: no picture is kept larger
    /// than a page can show.
    static let maxPixels = 2_732
    /// Pixels per side the average colour is measured on.
    static let sampleSide = 16

    let root: URL

    /// The picture's file, when it is there.
    func url(of image: ThemeImage) -> URL? {
        guard !image.fileName.contains("/"), !image.fileName.hasPrefix(".") else { return nil }
        let url = root.appendingPathComponent(image.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Decodes the file (under its security scope: it may come from Files), scales it down
    /// to `maxPixels`, writes it as a JPEG and measures its average colour. Off the main
    /// actor: a photo takes a moment to decode.
    @concurrent
    func importImage(from source: URL) async throws(ThemeImageFailure) -> ThemeImage {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: source) else { throw .unreadableFile }
        guard let image = Self.decode(data) else { throw .notAnImage }
        let fileName = "\(UUID().uuidString).jpg"
        let destination = root.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .unreadableFile
        }
        guard Self.writeJPEG(image, to: destination) else {
            try? FileManager.default.removeItem(at: destination)
            throw .unreadableFile
        }
        return ThemeImage(fileName: fileName, averageColor: Self.averageColor(of: image))
    }

    /// Removes every picture but the one named, if any.
    func removeAll(except kept: String?) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name != kept {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // MARK: - Pictures

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil) else {
            return false
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// The mean of the picture's pixels, drawn small in sRGB (transparent parts count as
    /// white, the page they lie on).
    static func averageColor(of image: CGImage) -> ReaderColor {
        let side = sampleSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return ReaderColor(hex: 0xFFFFFF) }
        var sums = (red: 0, green: 0, blue: 0)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            sums.red += Int(pixels[index])
            sums.green += Int(pixels[index + 1])
            sums.blue += Int(pixels[index + 2])
        }
        let count = Double(side * side) * 255
        return ReaderColor(red: Double(sums.red) / count, green: Double(sums.green) / count, blue: Double(sums.blue) / count)
    }
}
