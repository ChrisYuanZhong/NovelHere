import CoreModel
import Testing
@testable import NovelHere

/// What the contents list works out from its entries, once for as long as they stay the same.
@MainActor
struct ContentsTreeTests {
    private let entries = [
        TOCEntry(title: "", chapterIndex: 0),
        TOCEntry(title: "第一卷", chapterIndex: 1),
        TOCEntry(title: "第1章", level: 1, chapterIndex: 2),
        TOCEntry(title: "第二卷", chapterIndex: 3),
        TOCEntry(title: "第2章", level: 1, chapterIndex: 4),
    ]

    @Test func opensThePathToWhereTheReaderIs() {
        let tree = ContentsTree(entries: entries, current: TextPosition(chapterIndex: 4, utf16Offset: 10))
        #expect(tree.currentIndex == 4)
        #expect(tree.initialExpansion == [3])
        #expect(tree.partNumbers == [1, nil, nil, nil, nil])
    }

    @Test func isMadeAgainOnlyWhenTheEntriesOrThePlaceChange() {
        let cache = ContentsTreeCache()
        let place = TextPosition(chapterIndex: 2, utf16Offset: 0)
        // A book without contents: none until its chapters are read.
        #expect(cache.tree(entries: [], current: place).currentIndex == nil)
        let tree = cache.tree(entries: entries, current: place)
        #expect(tree.currentIndex == 2)
        #expect(cache.tree(entries: entries, current: place) === tree)
        #expect(cache.tree(entries: entries, current: TextPosition(chapterIndex: 4, utf16Offset: 0)) !== tree)
    }
}
