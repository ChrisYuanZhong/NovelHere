import CoreModel
import EPUBImport
import Foundation

/// What the FB2 `<description>` says about the book. Only `title-info` (the book as
/// published) is read for the title, authors and language: `document-info` describes the
/// FB2 file itself, its author is whoever made the file, and only its `id` is the book's.
struct FB2Description: Sendable, Equatable {
    var title: String?
    /// "First Middle Last" (or the nickname) of each author, joined with ", " as EPUB
    /// joins its creators.
    var author: String?
    var language: String?
    var identifier: String?
    /// The id of the cover's `<binary>` (the `l:href` of `coverpage/image` without its "#").
    var coverID: String?

    init(root: LXNode) {
        let description = root.child(named: "description")
        let titleInfo = description?.child(named: "title-info")
        title = titleInfo?.child(named: "book-title").flatMap(Self.line)
        let authors = titleInfo?.children(named: "author").compactMap(Self.authorName) ?? []
        author = authors.isEmpty ? nil : authors.joined(separator: ", ")
        language = titleInfo?.child(named: "lang").flatMap(Self.line)
        identifier = description?.child(named: "document-info")?.child(named: "id").flatMap(Self.line)
        coverID = titleInfo?.child(named: "coverpage")?.child(named: "image").flatMap { FB2Book.binaryID(href: FB2Book.href(of: $0)) }
    }

    private static func authorName(_ author: LXNode) -> String? {
        let names = ["first-name", "middle-name", "last-name"].compactMap { author.child(named: $0).flatMap(line) }
        if !names.isEmpty { return names.joined(separator: " ") }
        return author.child(named: "nickname").flatMap(line)
    }

    /// The element's text on one line; nil when empty. Metadata values are short: a longer
    /// one is cut.
    static func line(_ node: LXNode) -> String? {
        let text = TextNormalizer.normalizeLine(node.textContent)
        guard !text.isEmpty else { return nil }
        return text.count > maxValueLength ? String(text.prefix(maxValueLength)) : text
    }

    static let maxValueLength = 500
}
