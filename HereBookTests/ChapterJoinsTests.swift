import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import HereBook

/// Which chapters the scrolling reader joins as one text: the parts a TXT stretch was cut
/// into, never EPUB chapters.
struct ChapterJoinsTests {
    private func book(_ format: BookFormat, chapters: Int, toc: [TOCEntry]) -> BookRecord {
        BookRecord(
            id: "b", metadata: BookMetadata(title: "书"), format: format, sourceFileName: "source.\(format.rawValue)", toc: toc,
            chapterCount: chapters, importedAt: Date(timeIntervalSince1970: 0))
    }

    /// 第一章 whole (0), 第二章 in three parts (1–3), 第三章 whole (4).
    private var headed: BookRecord {
        book(
            .txt, chapters: 5,
            toc: [
                TOCEntry(title: "第一章", chapterIndex: 0), TOCEntry(title: "第二章", chapterIndex: 1),
                TOCEntry(title: "第三章", chapterIndex: 4),
            ])
    }

    @Test func laterPartsOfAHeadedChapterRunOn() {
        let joins = ChapterJoins(headed)
        #expect((0..<5).map(joins.continuesPrevious) == [false, false, true, true, false])
        #expect(joins.stretch(containing: 0) == 0...0)
        #expect(joins.stretch(containing: 1) == 1...3)
        #expect(joins.stretch(containing: 2) == 1...3)
        #expect(joins.stretch(containing: 3) == 1...3)
        #expect(joins.stretch(containing: 4) == 4...4)
        #expect(joins.chapterCount == 5)
    }

    /// A file without headings: every part is untitled, and the whole book is one stretch.
    @Test func aFileWithoutHeadingsIsOneStretch() {
        let joins = ChapterJoins(book(.txt, chapters: 4, toc: (0..<4).map { TOCEntry(title: "", chapterIndex: $0) }))
        #expect((0..<4).map(joins.continuesPrevious) == [false, true, true, true])
        #expect(joins.stretch(containing: 2) == 0...3)
    }

    @Test func epubChaptersAndUnknownOnesStandAlone() {
        let epub = ChapterJoins(book(.epub, chapters: 3, toc: [TOCEntry(title: "一", chapterIndex: 0)]))
        #expect((0..<3).map(epub.continuesPrevious) == [false, false, false])
        #expect(epub.stretch(containing: 1) == 1...1)
        #expect(epub.chapterCount == 3)
        let none = ChapterJoins(nil)
        #expect(none.chapterCount == 0)
        #expect(none.stretch(containing: 7) == 7...7)
        #expect(!ChapterJoins(headed).continuesPrevious(9))
    }
}
