import CoreModel
import Foundation
import ListeningShared

/// What the Contents, Bookmarks, Search, Downloads and the library call a chapter: its
/// title, or for an untitled one "Part N" with the contents' number (`UntitledParts`), so
/// one chapter has one name everywhere.
nonisolated enum ChapterLabel {
    /// The chapter's title, or "Part N". With the book's parts not read yet, the number is
    /// the chapter's place: the same as the contents' number for the usual untitled parts,
    /// which come before the first heading.
    static func name(_ title: String, index: Int, parts: UntitledParts?, locale: Locale = .current) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty else { return trimmed }
        return part(parts?.number(ofChapter: index) ?? index + 1, locale: locale)
    }

    /// "Part 3".
    static func part(_ number: Int, locale: Locale = .current) -> String {
        var resource = LocalizedStringResource(
            "Part \(number)",
            comment: "An untitled chapter (a TXT book's text without a heading, cut into parts), numbered from 1 among the untitled parts as the contents number them; also in Bookmarks, Search, Downloads and the library.")
        resource.locale = locale
        return String(localized: resource)
    }
}

extension BookOutline {
    /// The book's untitled chapters, numbered as its contents number them.
    nonisolated var untitledParts: UntitledParts {
        UntitledParts(toc: toc, chapterTitles: chapters.map(\.title))
    }
}
