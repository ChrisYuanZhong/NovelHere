import CoreModel
import Testing
@testable import HereBook

/// The contents rows of a TXT book's untitled parts (its text before the first heading, or a
/// file without headings, cut into parts) read "Part 1", "Part 2", … by their place among the
/// untitled entries, so no row is blank.
struct ContentsPartNumberTests {
    @Test func untitledEntriesAreNumberedAmongThemselves() {
        let entries = [
            TOCEntry(title: "", chapterIndex: 0), TOCEntry(title: " \n", chapterIndex: 1),
            TOCEntry(title: "第1章 开场", chapterIndex: 2), TOCEntry(title: "第2章", chapterIndex: 4),
        ]
        #expect(ContentsTOCList.partNumbers(of: entries) == [1, 2, nil, nil])
    }

    @Test func aFileWithoutHeadingsIsAllParts() {
        let entries = (0..<3).map { TOCEntry(title: "", chapterIndex: $0) }
        #expect(ContentsTOCList.partNumbers(of: entries) == [1, 2, 3])
        #expect(ContentsTOCList.partNumbers(of: []).isEmpty)
    }
}
