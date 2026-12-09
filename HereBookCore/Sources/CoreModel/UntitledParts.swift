import Foundation

/// The numbers of a book's untitled chapters (a TXT book's text before its first heading,
/// or a file without headings, cut into parts), which the app calls "Part N". They are
/// numbered as the contents number them, so one chapter has one name in the Contents,
/// Bookmarks, Search and Downloads.
///
/// The contents are the book's table of contents, or for a book without one its chapters
/// (`contentsEntries`); their untitled entries are numbered 1, 2, … among themselves. An
/// untitled chapter takes the number of the first untitled entry in it. An untitled chapter
/// the contents leave out (an EPUB's unlisted cover page) is numbered on after the
/// contents' last part, so no two chapters share a number.
public struct UntitledParts: Sendable, Equatable {
    /// Part numbers by chapter index, for the untitled chapters only.
    public let numbers: [Int: Int]

    /// - Parameters:
    ///   - toc: the book's table of contents as stored (`BookRecord.toc`).
    ///   - chapterTitles: every chapter's title, in index order.
    public init(toc: [TOCEntry], chapterTitles: [String]) {
        let entries = Self.contentsEntries(toc: toc, chapterTitles: chapterTitles)
        let entryNumbers = Self.numbers(of: entries)
        var numbers: [Int: Int] = [:]
        for (entry, number) in zip(entries, entryNumbers) {
            guard let number, numbers[entry.chapterIndex] == nil, chapterTitles.indices.contains(entry.chapterIndex),
                  Self.isUntitled(chapterTitles[entry.chapterIndex])
            else { continue }
            numbers[entry.chapterIndex] = number
        }
        var next = (entryNumbers.compactMap(\.self).max() ?? 0) + 1
        for (index, title) in chapterTitles.enumerated() where Self.isUntitled(title) && numbers[index] == nil {
            numbers[index] = next
            next += 1
        }
        self.numbers = numbers
    }

    /// The chapter's part number; nil for a titled chapter, or one this book does not have.
    public func number(ofChapter index: Int) -> Int? {
        numbers[index]
    }

    /// What the contents list: the table of contents, or the chapters of a book without one.
    public static func contentsEntries(toc: [TOCEntry], chapterTitles: [String]) -> [TOCEntry] {
        guard toc.isEmpty else { return toc }
        return chapterTitles.enumerated().map { TOCEntry(title: $1, chapterIndex: $0) }
    }

    /// For each entry, its number among the untitled ones (1, 2, …), or nil when it has a title.
    public static func numbers(of entries: [TOCEntry]) -> [Int?] {
        var count = 0
        return entries.map { entry in
            guard isUntitled(entry.title) else { return nil }
            count += 1
            return count
        }
    }

    /// A title of nothing but white space is none.
    public static func isUntitled(_ title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
