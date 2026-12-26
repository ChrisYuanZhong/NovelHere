import AppIntents
import Foundation
import ListeningShared

/// A chapter of a book, for PLAN 8's `GoToChapter`, shown and found by its title and the
/// number that title gives (`ChapterNaming`). The id is "<book id>/<chapter index>": a
/// shortcut that names a chapter goes to that chapter of that book.
struct ChapterEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Chapter"
    static let defaultQuery = ChapterQuery()

    let id: String
    let bookID: String
    /// 0-based, as the library counts.
    let index: Int
    let offset: Int
    /// The title, or "Chapter N" for a chapter without one.
    @Property(title: "Chapter Title") var title: String
    /// The number the title gives ("第3章" is 3); nil for a cover or a volume page.
    @Property(title: "Chapter Number") var number: Int?

    init(bookID: String, chapter: ChapterOutline, offset: Int = 0) {
        self.offset = offset
        let naming = ChapterNaming(index: chapter.index, title: chapter.title)
        id = Self.id(bookID: bookID, index: chapter.index) + (offset == 0 ? "" : "@\(offset)")
        self.bookID = bookID
        index = chapter.index
        self.title = naming.spoken(in: .current)
        number = naming.number
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    static func id(bookID: String, index: Int) -> String {
        "\(bookID)/\(index)"
    }

    /// The book and chapter index an id names; nil for anything else.
    static func place(of id: String) -> (bookID: String, index: Int, offset: Int)? {
        guard let slash = id.lastIndex(of: "/") else { return nil }
        let parts = id[id.index(after: slash)...].split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first, let index = Int(first), index >= 0 else { return nil }
        let offset = parts.count == 2 ? Int(parts[1]) ?? -1 : 0
        guard offset >= 0 else { return nil }
        let bookID = String(id[..<slash])
        return bookID.isEmpty ? nil : (bookID, index, offset)
    }

    /// Search: the text is the number the chapter's title gives, or for a chapter whose
    /// title gives none, the title holds the text.
    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        if let asked = Int(query), let number { return asked == number }
        return title.localizedStandardContains(query)
    }
}
