import CoreModel
import Testing

/// Untitled chapters are "Part N" by the contents' numbering, wherever they are named.
@Suite struct UntitledPartsTests {
    /// The contents rows of a TXT book's untitled parts are numbered among the untitled
    /// entries, so no row is blank.
    @Test func untitledEntriesAreNumberedAmongThemselves() {
        let entries = [
            TOCEntry(title: "", chapterIndex: 0), TOCEntry(title: " \n", chapterIndex: 1),
            TOCEntry(title: "第1章 开场", chapterIndex: 2), TOCEntry(title: "第2章", chapterIndex: 4),
        ]
        #expect(UntitledParts.numbers(of: entries) == [1, 2, nil, nil])
        #expect(UntitledParts.numbers(of: []).isEmpty)
    }

    /// A TXT book: two untitled parts before the first heading, then a headed chapter cut in
    /// two (its later part keeps the title and has no entry). The chapters' numbers are the
    /// contents' numbers, not their places.
    @Test func aChapterTakesItsContentsNumber() {
        let toc = [
            TOCEntry(title: "", chapterIndex: 0), TOCEntry(title: "", chapterIndex: 1),
            TOCEntry(title: "第1章", chapterIndex: 2), TOCEntry(title: "第2章", chapterIndex: 4),
        ]
        let parts = UntitledParts(toc: toc, chapterTitles: ["", "", "第1章", "第1章", "第2章"])
        #expect(parts.number(ofChapter: 0) == 1)
        #expect(parts.number(ofChapter: 1) == 2)
        #expect(parts.number(ofChapter: 2) == nil)
        #expect(parts.number(ofChapter: 3) == nil)
        #expect(parts.number(ofChapter: 9) == nil)
    }

    /// A book without a table of contents lists its chapters: their untitled ones are
    /// numbered among themselves.
    @Test func withoutContentsTheChaptersAreTheContents() {
        let titles = ["", "Prologue", "  ", ""]
        #expect(UntitledParts.contentsEntries(toc: [], chapterTitles: titles).map(\.chapterIndex) == [0, 1, 2, 3])
        let parts = UntitledParts(toc: [], chapterTitles: titles)
        #expect(parts.numbers == [0: 1, 2: 2, 3: 3])
    }

    /// An untitled chapter the contents leave out (an EPUB's cover page) is numbered after
    /// the contents' parts, never sharing a number with one of them.
    @Test func chaptersLeftOutAreNumberedAfterTheContents() {
        let toc = [TOCEntry(title: "", chapterIndex: 1), TOCEntry(title: "Rain", chapterIndex: 2)]
        let parts = UntitledParts(toc: toc, chapterTitles: ["", "", "Rain", ""])
        #expect(parts.numbers == [1: 1, 0: 2, 3: 3])
    }
}
