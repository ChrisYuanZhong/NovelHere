import BookLibrary
import ImageIO
import Listening
import SwiftUI
import UIKit

/// A book's stored cover (`BookLibrary.coverImageURL`) in a box of the given size, or a plain
/// placeholder for a book without one (every TXT book). The library's rows, the mini player,
/// 听书's card and the full player all show it. Decoded off the main actor at the size shown
/// and kept in memory, so scrolling the library decodes each cover once.
struct BookCoverView: View {
    let bookID: String
    /// The box the cover is drawn in.
    let size: CGSize
    /// `.fill` crops the cover to the box, so rows line up; `.fit` shows all of it.
    var contentMode = ContentMode.fill

    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    /// A square box: the cover keeps its own proportions inside it.
    init(bookID: String, side: CGFloat) {
        self.bookID = bookID
        size = CGSize(width: side, height: side)
        contentMode = .fit
    }

    init(bookID: String, size: CGSize) {
        self.bookID = bookID
        self.size = size
    }

    var body: some View {
        let corner = min(size.width, size.height) * 0.06
        Group {
            if let image {
                // Clipped at the frame: a filling cover is cut to the box, a fitting one is
                // the box.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(maxWidth: size.width, maxHeight: size.height)
                    .clipShape(.rect(cornerRadius: corner))
            } else if contentMode == .fit {
                placeholder(corner: corner).aspectRatio(2 / 3, contentMode: .fit)
            } else {
                placeholder(corner: corner)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .task(id: CoverThumbnails.Key(bookID: bookID, importedAt: model.importDates[bookID], maxPixels: maxPixels)) {
            let loaded = await CoverThumbnails.shared.thumbnail(
                CoverThumbnails.Key(bookID: bookID, importedAt: model.importDates[bookID], maxPixels: maxPixels),
                library: model.services.library)
            // A newer key's task may have written its cover already: an old decode that
            // finishes later must not replace it.
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

extension BookCoverView {
    /// The thumbnail's longest side in pixels.
    private var maxPixels: Int {
        Int((max(size.width, size.height) * displayScale).rounded(.up))
    }

    /// A book without a cover: a book shape where the cover would be.
    private func placeholder(corner: CGFloat) -> some View {
        // In the player, drawn both ways over its glass and its opaque background
        // (`playerFillBlend`).
        PlayerBlendedFill(shape: RoundedRectangle(cornerRadius: corner), style: .fill.tertiary)
            .overlay {
                Image(systemName: "book.closed")
                    .font(.system(size: min(size.width, size.height) * 0.4))
                    .foregroundStyle(.secondary)
            }
    }
}

/// The decoded covers, by book, import and size. "Replace" (an updated file taking the
/// book's place) keeps the book's id and cover file name but brings the new file's cover,
/// with a new import date, so the key changes with it; the cache gives way under memory
/// pressure.
final class CoverThumbnails {
    /// One decoded size of one import of a book's cover.
    struct Key: Hashable {
        var bookID: String
        /// `BookRecord.importedAt`; nil until the book list has arrived.
        var importedAt: Date?
        var maxPixels: Int

        var cacheKey: NSString {
            "\(bookID)/\(importedAt?.timeIntervalSinceReferenceDate ?? 0)/\(maxPixels)" as NSString
        }
    }

    static let shared = CoverThumbnails()
    private let cache = NSCache<NSString, UIImage>()

    func thumbnail(_ key: Key, library: BookLibrary) async -> UIImage? {
        if let cached = cache.object(forKey: key.cacheKey) { return cached }
        guard let image = await Self.decode(bookID: key.bookID, library: library, maxPixels: CGFloat(key.maxPixels))
        else { return nil }
        cache.setObject(image, forKey: key.cacheKey)
        return image
    }

    /// Off the main actor: the directory lookup and the decode both touch the disk.
    @concurrent
    private nonisolated static func decode(bookID: String, library: BookLibrary, maxPixels: CGFloat) async -> UIImage? {
        guard let url = library.coverImageURL(bookID: bookID),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: thumbnail)
    }
}
