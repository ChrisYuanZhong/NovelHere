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
        .task(id: bookID) {
            image = await CoverThumbnails.shared.thumbnail(
                bookID: bookID, library: model.services.library,
                maxPixels: max(size.width, size.height) * displayScale)
        }
    }
}

extension BookCoverView {
    /// A book without a cover: a book shape where the cover would be.
    private func placeholder(corner: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: corner)
            .fill(.fill.tertiary)
            .overlay {
                Image(systemName: "book.closed")
                    .font(.system(size: min(size.width, size.height) * 0.4))
                    .foregroundStyle(.secondary)
            }
    }
}

/// The decoded covers, by book and size. A cover is the book's for life (a re-import keeps
/// the directory's cover name), and the cache gives way under memory pressure.
final class CoverThumbnails {
    static let shared = CoverThumbnails()
    private let cache = NSCache<NSString, UIImage>()

    func thumbnail(bookID: String, library: BookLibrary, maxPixels: CGFloat) async -> UIImage? {
        let key = "\(bookID)/\(Int(maxPixels.rounded(.up)))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = await Self.decode(bookID: bookID, library: library, maxPixels: maxPixels) else { return nil }
        cache.setObject(image, forKey: key)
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
