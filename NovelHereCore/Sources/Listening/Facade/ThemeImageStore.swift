import CoreGraphics
import CoreModel
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Why a theme picture could not be taken. Typed; the app localizes.
public enum ThemeImageFailure: Error, Equatable, Sendable {
    /// The picked file could not be read, or the copy not written.
    case unreadableFile
    /// The file is no picture ImageIO can decode.
    case notAnImage
}

/// The reader's theme pictures under Application Support/Themes (PLAN 4.5 "custom ...
/// image"). A picture is stored as a JPEG no larger than a screen needs (`maxPixels` on its
/// longer side), under a name of its own, with its average color (`ThemeImage`).
///
/// What is kept (design-2 §4.3): every picture a user theme or the appearance names, and
/// those `held` for a theme being made that is not saved yet. The others go at the next
/// cleanup (`removeAll(except:)`), which the facade runs after each change to the themes or
/// the appearance. A picture taken for a theme the app was killed before saving is held by
/// no one at the next launch, and goes then.
struct ThemeImageStore: Sendable {
    /// The longer side of the largest iPad screen, in pixels (the 13-inch iPad Pro (M4),
    /// 2064 × 2752): no picture is kept larger than a page can show.
    static let maxPixels = 2_752
    /// Pixels per side the average color is measured on.
    static let sampleSide = 16

    let root: URL
    /// The pictures taken in and not yet saved in a theme or let go, and whether this
    /// launch's reconcile of the themes has started (`NovelHereServices+Themes`).
    let state = ThemeImageState()

    /// The picture's file, when it is there.
    func url(of image: ThemeImage) -> URL? {
        guard !image.fileName.contains("/"), !image.fileName.hasPrefix(".") else { return nil }
        let url = root.appendingPathComponent(image.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Decodes the file (under its security scope: it may come from Files), scales it down
    /// to `maxPixels`, writes it as a JPEG and measures its average color. Off the main
    /// actor: a photo takes a moment to decode.
    @concurrent
    func importImage(from source: URL) async throws(ThemeImageFailure) -> ThemeImage {
        let isScoped = source.startAccessingSecurityScopedResource()
        defer { if isScoped { source.stopAccessingSecurityScopedResource() } }
        // Mapped, not copied: ImageIO reads only what the downsampled decode needs of a
        // large photo, and it is decoded before the scope ends.
        guard let data = try? Data(contentsOf: source, options: .mappedIfSafe) else { throw .unreadableFile }
        guard let image = Self.decode(data) else { throw .notAnImage }
        let fileName = "\(UUID().uuidString).jpg"
        let destination = root.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            throw .unreadableFile
        }
        // Held before the file exists, so a cleanup running meanwhile leaves it.
        state.hold(fileName)
        guard Self.writeJPEG(image, to: destination) else {
            state.release(fileName)
            try? FileManager.default.removeItem(at: destination)
            throw .unreadableFile
        }
        return ThemeImage(fileName: fileName, averageColor: Self.averageColor(of: image))
    }

    /// Removes every picture but those named in `kept` and those held.
    func removeAll(except kept: Set<String>) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let held = state.held
        for name in names where !kept.contains(name) && !held.contains(name) {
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
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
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

/// The part of `ThemeImageStore` that changes: shared by every copy of the store the facade
/// made at launch.
final class ThemeImageState: Sendable {
    private struct State {
        var held: Set<String> = []
        var reconcile: Task<Void, Never>?
    }

    private let state = Mutex(State())

    /// The pictures taken in for a theme not saved yet.
    var held: Set<String> {
        state.withLock { $0.held }
    }

    func hold(_ fileName: String) {
        state.withLock { _ = $0.held.insert(fileName) }
    }

    func release(_ fileName: String) {
        state.withLock { _ = $0.held.remove(fileName) }
    }

    /// The reconcile of this launch: `start` makes it the first time only.
    func reconcile(start: () -> Task<Void, Never>) -> Task<Void, Never> {
        state.withLock { state in
            if let running = state.reconcile { return running }
            let task = start()
            state.reconcile = task
            return task
        }
    }
}
