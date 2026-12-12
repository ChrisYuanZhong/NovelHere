import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import NovelHere

/// Where the status bar's tap takes the scrolling text (design.md §3): a long TXT chapter's
/// heading, the current part of text without a heading, and never the book's start.
struct ScrollChapterStartTests {
    /// A TXT book as the importer lists it: an untitled opening cut into parts 0–2 (one
    /// untitled entry each), "第一章" cut into parts 3–6 (only part 3 has an entry), and
    /// "第二章" in one chapter, 7.
    private let toc = [
        TOCEntry(title: "", chapterIndex: 0), TOCEntry(title: "", chapterIndex: 1), TOCEntry(title: "", chapterIndex: 2),
        TOCEntry(title: "第一章 长章节一", chapterIndex: 3), TOCEntry(title: "第二章", chapterIndex: 7),
    ]

    private var joins: ChapterJoins {
        Self.joins(.txt, chapters: 8, toc: toc)
    }

    /// The joins of a book as the reader reads them (`TXTBook.continuations` for TXT).
    private static func joins(_ format: BookFormat, chapters: Int, toc: [TOCEntry]) -> ChapterJoins {
        ChapterJoins(
            BookRecord(
                id: "b", metadata: BookMetadata(title: "书"), format: format, sourceFileName: "source.\(format.rawValue)",
                toc: toc, chapterCount: chapters, importedAt: Date(timeIntervalSince1970: 0)))
    }

    @Test func theFixtureJoinsAsTheImporterCutsIt() {
        #expect(joins.stretch(containing: 1) == 0...2)
        #expect(joins.stretch(containing: 5) == 3...6)
        #expect(joins.stretch(containing: 7) == 7...7)
    }

    @Test func aLaterPartOfAHeadedChapterGoesToItsHeading() {
        for part in 3...6 {
            #expect(ScrollChapterStart.chapter(of: part, joins: joins, toc: toc) == 3, "part \(part)")
        }
    }

    @Test func anUntitledStretchGoesToTheCurrentPartNeverTheBooksStart() {
        #expect(ScrollChapterStart.chapter(of: 0, joins: joins, toc: toc) == 0)
        #expect(ScrollChapterStart.chapter(of: 1, joins: joins, toc: toc) == 1)
        #expect(ScrollChapterStart.chapter(of: 2, joins: joins, toc: toc) == 2)
    }

    /// A file without any heading: one untitled stretch from the book's start.
    @Test func aFileWithoutHeadingsGoesToTheCurrentPart() {
        let toc = (0..<7).map { TOCEntry(title: "", chapterIndex: $0) }
        let joins = Self.joins(.txt, chapters: 7, toc: toc)
        #expect(joins.stretch(containing: 4) == 0...6)
        for part in 0..<7 {
            #expect(ScrollChapterStart.chapter(of: part, joins: joins, toc: toc) == part)
        }
    }

    @Test func aChapterInOnePieceIsItsOwnStart() {
        #expect(ScrollChapterStart.chapter(of: 7, joins: joins, toc: toc) == 7)
    }

    /// The first chapter titled and cut into parts: its parts go to chapter 0.
    @Test func aHeadedStretchAtTheBooksStartGoesToZero() {
        let toc = [TOCEntry(title: "第一章", chapterIndex: 0), TOCEntry(title: "第二章", chapterIndex: 4)]
        let joins = Self.joins(.txt, chapters: 6, toc: toc)
        #expect(joins.stretch(containing: 2) == 0...3)
        #expect(ScrollChapterStart.chapter(of: 2, joins: joins, toc: toc) == 0)
        #expect(ScrollChapterStart.chapter(of: 5, joins: joins, toc: toc) == 4)
    }

    /// EPUB chapters never run on, titled or not, and a book with no joins at all.
    @Test func epubAndUnjoinedChaptersAreTheirOwnStart() {
        let toc = [TOCEntry(title: "Chapter One", chapterIndex: 1), TOCEntry(title: "Chapter Two", chapterIndex: 3)]
        let epub = Self.joins(.epub, chapters: 5, toc: toc)
        for chapter in 0..<5 {
            #expect(ScrollChapterStart.chapter(of: chapter, joins: epub, toc: toc) == chapter)
            #expect(ScrollChapterStart.chapter(of: chapter, joins: ChapterJoins(nil), toc: toc) == chapter)
        }
    }
}
