import AppIntents
import CoreModel
import Foundation
import ListeningContracts

/// A book on the shelf, as Siri and the Shortcuts app see it (PLAN 8 `PlayBook`, `OpenBook`,
/// `GetStatus`): its title, author and cover, its own or the generated one (decision 117).
/// The id is the library's book id.
struct BookEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Book"
    static let defaultQuery = BookQuery()

    let id: String
    @Property(title: "Title") var title: String
    @Property(title: "Author") var author: String?
    /// The stored cover image; read only when the system shows the book. Without one (or
    /// with one that can't be read) the book shows its generated cover.
    let coverURL: URL?

    init(id: String, title: String, author: String?, coverURL: URL?) {
        self.id = id
        self.coverURL = coverURL
        self.title = title
        self.author = author
    }

    init(_ book: BookRecord, coverURL: URL?) {
        self.init(id: book.id, title: book.metadata.title, author: book.metadata.author, coverURL: coverURL)
    }

    var displayRepresentation: DisplayRepresentation {
        let coverURL = coverURL
        let generated = GeneratedCover(title: title, author: author)
        // Before iOS 27 the cover is made when the representation is, not when it is shown.
        guard #available(iOS 27, *) else {
            return DisplayRepresentation(
                title: "\(title)", subtitle: author.map { "\($0)" },
                image: CoverThumbnail.image(at: coverURL, else: generated))
        }
        return DisplayRepresentation(
            title: "\(title)", subtitle: author.map { "\($0)" },
            image: { CoverThumbnail.image(at: coverURL, else: generated) })
    }

    /// Search by title or author (the Shortcuts app's search field, Siri's "which book"):
    /// a match anywhere in either, as the system compares for a search (case, width and
    /// diacritics do not count).
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return title.localizedStandardContains(query) || (author?.localizedStandardContains(query) ?? false)
    }
}
