import BookLibrary
import CoreModel
import ImageIO
import Listening
import ListeningContracts
import SwiftUI
import UIKit

/// A book's cover in a box of the given size: its stored cover (`BookLibrary.coverImageURL`)
/// when it has one, else one drawn from its title and author (`GeneratedCoverView`, PLAN
/// decision 117), as for every TXT book. The library's rows, the mini player, 听书's card and
/// the full player all show it. A book whose file named no cover shows its generated cover
/// at once, without a lookup. Any other's stored cover is decoded off the main actor at the
/// size shown and kept in memory, as is its having none, so scrolling the library looks each
/// book up once; until that is known the box is an empty fill, so a book with a cover never
/// shows a generated one first.
struct BookCoverView: View {
    let bookID: String
    /// What a generated cover shows.
    let cover: GeneratedCover
    /// The box the cover is drawn in.
    let size: CGSize
    /// `.fill` crops a stored cover to the box, so rows line up, and draws a generated one
    /// at the box's size; `.fit` shows all of a stored cover and draws a generated one 2:3,
    /// both with the same rounded corners.
    var contentMode = ContentMode.fill

    @Environment(AppModel.self) private var model
    @Environment(\.displayScale) private var displayScale
    /// The last lookup, and the key it was made for.
    @State private var loaded: (key: CoverThumbnails.Key, cover: CoverThumbnails.Cover)?

    /// A square box: the cover keeps its own proportions inside it.
    init(bookID: String, title: String, author: String?, side: CGFloat) {
        self.bookID = bookID
        cover = GeneratedCover(title: title, author: author)
        size = CGSize(width: side, height: side)
        contentMode = .fit
    }

    init(bookID: String, title: String, author: String?, size: CGSize) {
        self.bookID = bookID
        cover = GeneratedCover(title: title, author: author)
        self.size = size
    }

    var body: some View {
        let corner = min(size.width, size.height) * 0.06
        let book = model.bookImports[bookID]
        let key = CoverThumbnails.Key(bookID: bookID, importedAt: book?.importedAt, maxPixels: maxPixels)
        let shown = CoverThumbnails.shown(
            for: key, namesCover: book?.namesCover, cached: CoverThumbnails.shared.cached(key), last: loaded)
        Group {
            switch shown {
            case .picture(let image) where contentMode == .fit:
                // The picture's own corners, inside the box, as a generated cover's.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: corner))
                    .frame(maxWidth: size.width, maxHeight: size.height)
            case .picture(let image):
                // Cut to the box, so rows line up.
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: size.width, maxHeight: size.height)
                    .clipShape(.rect(cornerRadius: corner))
            case .generated:
                panel { GeneratedCoverView(cover: cover, cornerRadius: corner).clipShape(.rect(cornerRadius: corner)) }
            case nil:
                // Not known yet (a first appearance, a new import): an empty box. In the
                // player, drawn both ways over its glass and its opaque background
                // (`playerFillBlend`).
                panel { PlayerBlendedFill(shape: RoundedRectangle(cornerRadius: corner), style: .fill.tertiary) }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
        .task(id: key) {
            // A book whose file named no cover has none to look up.
            guard model.bookImports[bookID]?.namesCover != false else { return }
            let found = await CoverThumbnails.shared.thumbnail(key, library: model.services.library)
            // A newer key's task may have written its cover already: an old lookup that
            // finishes later must not replace it.
            guard !Task.isCancelled else { return }
            loaded = (key, found)
        }
    }

    /// A box without a picture: 2:3 in a fitting cover's box, else the whole box.
    @ViewBuilder
    private func panel(@ViewBuilder _ content: () -> some View) -> some View {
        if contentMode == .fit {
            content().aspectRatio(2 / 3, contentMode: .fit)
        } else {
            content()
        }
    }

    /// The thumbnail's longest side in pixels.
    private var maxPixels: Int {
        Int((max(size.width, size.height) * displayScale).rounded(.up))
    }
}

/// The decoded covers, by book, import and size, and the books known to have none, by book
/// and import. "Replace" (an updated file taking the book's place) keeps the book's id and
/// cover file name but brings the new file's cover, or none, with a new import date, so the
/// key changes with it; the caches give way under memory pressure.
final class CoverThumbnails {
    /// One decoded size of one import of a book's cover.
    struct Key: Hashable {
        var bookID: String
        /// `BookRecord.importedAt`; nil until the book list has arrived.
        var importedAt: Date?
        var maxPixels: Int

        var cacheKey: NSString {
            "\(bookKey)/\(maxPixels)" as NSString
        }

        /// The import, at every size: whether it has a cover.
        var bookKey: NSString {
            "\(bookID)/\(importedAt?.timeIntervalSinceReferenceDate ?? 0)" as NSString
        }
    }

    /// What a book's cover box shows.
    enum Cover {
        /// The book's own cover, decoded.
        case picture(UIImage)
        /// One drawn from its title and author: it has no cover, or one that can't be read.
        case generated
    }

    /// What a box shows for `key` before a lookup answers, or without one: the cover known
    /// for it; for an import whose file named no cover (`namesCover` false), its generated
    /// cover; while a new import or size is looked up, the same book's last cover; else
    /// nothing yet (the empty box). Another book's cover never shows.
    static func shown(for key: Key, namesCover: Bool?, cached: Cover?, last: (key: Key, cover: Cover)?) -> Cover? {
        if let cached { return cached }
        if namesCover == false { return .generated }
        if let last, last.key.bookID == key.bookID { return last.cover }
        return nil
    }

    static let shared = CoverThumbnails()
    private let pictures = NSCache<NSString, UIImage>()
    /// The imports known to have no cover file (`Key.bookKey`).
    private let coverless = NSCache<NSString, NSNull>()

    /// What is known without the disk, or nil.
    func cached(_ key: Key) -> Cover? {
        if let image = pictures.object(forKey: key.cacheKey) { return .picture(image) }
        if coverless.object(forKey: key.bookKey) != nil { return .generated }
        return nil
    }

    func thumbnail(_ key: Key, library: BookLibrary) async -> Cover {
        let bookID = key.bookID
        return await thumbnail(key) { library.coverImageURL(bookID: bookID) }
    }

    /// The book's cover, found by `coverFile` (nil: none) and decoded, else `.generated`.
    /// Having no file is remembered for the import; a file that can't be decoded is not,
    /// so it is tried again on the next appearance.
    func thumbnail(_ key: Key, coverFile: @escaping @Sendable () -> URL?) async -> Cover {
        if let known = cached(key) { return known }
        switch await Self.decode(coverFile: coverFile, maxPixels: CGFloat(key.maxPixels)) {
        case .picture(let image):
            pictures.setObject(image, forKey: key.cacheKey)
            return .picture(image)
        case .noFile:
            coverless.setObject(NSNull(), forKey: key.bookKey)
            return .generated
        case .unreadable:
            return .generated
        }
    }

    private enum Decoded {
        case picture(UIImage)
        case noFile
        case unreadable
    }

    /// Off the main actor: the directory lookup and the decode both touch the disk.
    @concurrent
    private nonisolated static func decode(coverFile: @Sendable () -> URL?, maxPixels: CGFloat) async -> Decoded {
        guard let url = coverFile() else { return .noFile }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return .unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return .unreadable
        }
        return .picture(UIImage(cgImage: thumbnail))
    }
}

/// A book's import as its cover box needs it (`AppModel.bookImports`).
struct BookImport: Equatable {
    /// `BookRecord.importedAt`: a cover's key carries it, so a "Replace" is looked up again.
    var importedAt: Date
    /// The file named a cover (`BookMetadata.coverResource`), which the import stored when
    /// it could read it. A book whose file named none has no cover file.
    var namesCover: Bool

    init(importedAt: Date, namesCover: Bool) {
        self.importedAt = importedAt
        self.namesCover = namesCover
    }

    init(_ book: BookRecord) {
        self.init(importedAt: book.importedAt, namesCover: book.metadata.coverResource != nil)
    }
}
