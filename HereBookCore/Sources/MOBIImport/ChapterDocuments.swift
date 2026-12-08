import CoreModel
import Foundation

/// A book's text made ready for the converter: one HTML document per chapter, and where its
/// table of contents points. Built once per book, when the text is first needed; documents
/// are made one at a time, on demand.
protocol ChapterDocuments: Sendable {
    var count: Int { get }
    /// The chapter's HTML as UTF-8, with an anchor element wherever a table of contents
    /// entry points into it.
    func document(at index: Int) -> Data
    /// The bytes of the book's text `document(at:)` is made from, known without making it
    /// (the anchors and a conversion to UTF-8 add to it), so an oversized chapter is refused
    /// before memory is spent on it.
    func documentSize(at index: Int) -> Int
    var toc: [PendingTOCEntry] { get }
    /// `toc` by chapter, each chapter's entries in order.
    var tocByChapter: [Int: [PendingTOCEntry]] { get }
    /// The guide's types (lowercased: "toc", "cover", ...) that point into each chapter.
    var declaredTypes: [Int: Set<String>] { get }
    /// A KF8 flow other than the text (a stylesheet); nil for MOBI 6 books.
    func flow(_ number: Int) -> Data?
}

/// A table of contents entry whose chapter is known and whose place in it is not until the
/// chapter is converted: it points at an anchor put into the chapter's HTML, or at the
/// chapter's start.
struct PendingTOCEntry: Sendable, Equatable {
    var title: String
    var level: Int
    var chapterIndex: Int
    var anchor: String?
}

/// The entries of a table of contents index (NCX), as MOBI 6 and KF8 books both have it:
/// tag 1 the position, 3 the label (a CNCX offset), 4 the depth, 6 KF8's fragment and
/// offset, 21 the parent entry.
struct NCXEntry: Sendable, Equatable {
    var title: String
    var level: Int
    /// Tag 1: a byte offset into the text (MOBI 6) or the reassembled flow (KF8).
    var position: Int?
    /// Tag 6 (KF8): the fragment and the offset into it.
    var fragment: FragmentOffset?

    struct FragmentOffset: Sendable, Equatable {
        var number: Int
        var offset: Int
    }

    /// More entries than any book has; the rest are left out.
    static let maxEntries = 50_000
    static let maxLevel = 15

    static func entries(of index: MOBIIndex?) -> [NCXEntry] {
        guard let index else { return [] }
        var levels: [Int] = []
        var result: [NCXEntry] = []
        for (number, entry) in index.entries.prefix(maxEntries).enumerated() {
            var level = 0
            if let depth = entry.value(4) {
                level = depth
            } else if let parent = entry.value(21), parent < number, levels.indices.contains(parent) {
                level = levels[parent] + 1
            }
            level = min(max(level, 0), maxLevel)
            levels.append(level)
            let title = entry.value(3).flatMap(index.string(atCNCXOffset:)).map(TextNormalizer.normalizeLine) ?? ""
            var fragment: FragmentOffset?
            if let number = entry.value(6, at: 0), let offset = entry.value(6, at: 1) {
                fragment = FragmentOffset(number: number, offset: offset)
            }
            result.append(NCXEntry(title: title, level: level, position: entry.value(1), fragment: fragment))
        }
        return result
    }
}

/// The front matter types of a guide (as EPUB's `<guide>` has them).
enum GuideTypes {
    static let frontMatter: Set<String> = [
        "cover", "title-page", "titlepage", "toc", "copyright-page", "colophon", "imprint",
    ]
}
