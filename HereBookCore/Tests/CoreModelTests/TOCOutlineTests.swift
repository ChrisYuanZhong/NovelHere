import CoreModel
import Testing

/// design-2 §6.1: the table of contents as a tree, collapsed but for the current path.
@Suite struct TOCOutlineTests {
    /// The test book's shape (research2-ui 3.6): 3 front-matter entries, 8 volumes
    /// "第N卷" each a title page of its own with its chapters under it, one group with 10
    /// chapters, and a trailing entry: 13 rows at the top.
    static func testBook() -> [TOCEntry] {
        var entries: [TOCEntry] = []
        var chapter = 0
        func add(_ title: String, level: Int) {
            entries.append(TOCEntry(title: title, level: level, chapterIndex: chapter))
            chapter += 1
        }
        for title in ["封面", "版权信息", "目录"] { add(title, level: 0) }
        for volume in 1...8 {
            add("第\(volume)卷", level: 0)
            for index in 1...(volume == 8 ? 70 : 60) { add("第\(index)章", level: 1) }
        }
        add("番外篇", level: 0)
        for index in 1...10 { add("番外\(index)", level: 1) }
        add("后记", level: 0)
        return entries
    }

    @Test func theTestBookHasThirteenRootsWithTheirChapters() {
        let entries = Self.testBook()
        let outline = TOCOutline(entries)
        #expect(outline.roots.count == 13)
        #expect(outline.roots.prefix(3).allSatisfy { $0.children.isEmpty })
        #expect(outline.roots[3].children.count == 60)
        #expect(outline.roots[10].children.count == 70)
        #expect(outline.roots[11].children.count == 10)
        #expect(outline.roots[12].children.isEmpty)
        #expect(entries[outline.roots[3].entry].title == "第1卷")
        #expect(outline.roots[3].children.first?.entry == outline.roots[3].entry + 1)
        // Every entry is in the tree exactly once.
        var seen: [Int] = []
        func walk(_ nodes: [TOCOutline.Node]) {
            for node in nodes {
                seen.append(node.entry)
                walk(node.children)
            }
        }
        walk(outline.roots)
        #expect(seen == Array(entries.indices))
    }

    /// A jump of two levels nests one step deeper, under the nearest shallower entry.
    @Test func aLevelJumpNestsUnderTheNearestShallowerEntry() {
        let entries = [
            TOCEntry(title: "Part", level: 0, chapterIndex: 0),
            TOCEntry(title: "Deep", level: 2, chapterIndex: 1),
            TOCEntry(title: "Middle", level: 1, chapterIndex: 2),
            TOCEntry(title: "Deeper", level: 2, chapterIndex: 3),
            TOCEntry(title: "Next", level: 0, chapterIndex: 4),
        ]
        let outline = TOCOutline(entries)
        #expect(outline.roots.map(\.entry) == [0, 4])
        #expect(outline.roots[0].children.map(\.entry) == [1, 2])
        #expect(outline.roots[0].children[1].children.map(\.entry) == [3])
        #expect(outline.ancestors(of: 3) == [0, 2])
        #expect(outline.ancestors(of: 1) == [0])
        #expect(outline.ancestors(of: 4) == [])
        #expect(outline.ancestors(of: 99) == [])
        let rows = outline.visibleRows(expanded: [0, 2])
        #expect(rows.map(\.entry) == [0, 1, 2, 3, 4])
        #expect(rows.map(\.depth) == [0, 1, 1, 2, 0])
    }

    @Test func visibleRowsFollowTheExpandedSet() {
        let entries = Self.testBook()
        let outline = TOCOutline(entries)
        let collapsed = outline.visibleRows(expanded: [])
        #expect(collapsed.count == 13)
        #expect(collapsed.allSatisfy { $0.depth == 0 && !$0.isExpanded })
        #expect(collapsed.map(\.isParent) == [false, false, false] + Array(repeating: true, count: 9) + [false])

        let volume2 = outline.roots[4].entry
        let open = outline.visibleRows(expanded: [volume2])
        #expect(open.count == 13 + 60)
        let row = open.first { $0.entry == volume2 }
        #expect(row?.isExpanded == true)
        #expect(open.filter { $0.depth == 1 }.count == 60)
        // A leaf in the set changes nothing.
        #expect(outline.visibleRows(expanded: [0]) == collapsed)
    }

    @Test func theSheetOpensWithTheCurrentPathOnly() {
        let entries = Self.testBook()
        let outline = TOCOutline(entries)
        let volume2 = outline.roots[4].entry
        let chapter = volume2 + 5
        #expect(outline.initialExpansion(current: chapter) == [volume2])
        // A current entry that is a parent is open too.
        #expect(outline.initialExpansion(current: volume2) == [volume2])
        #expect(outline.initialExpansion(current: 0) == [])
        #expect(outline.initialExpansion(current: nil) == [])
        #expect(outline.initialExpansion(current: 10_000) == [])
        let rows = outline.visibleRows(expanded: outline.initialExpansion(current: chapter))
        #expect(rows.contains { $0.entry == chapter })
    }

    @Test func theCurrentMarkGoesToTheCollapsedParentItIsIn() {
        let entries = [
            TOCEntry(title: "Part", level: 0, chapterIndex: 0),
            TOCEntry(title: "Volume", level: 1, chapterIndex: 1),
            TOCEntry(title: "Chapter", level: 2, chapterIndex: 2),
        ]
        let outline = TOCOutline(entries)
        #expect(outline.shownCurrent(2, expanded: [0, 1]) == 2)
        #expect(outline.shownCurrent(2, expanded: [0]) == 1)
        #expect(outline.shownCurrent(2, expanded: [1]) == 0)
        #expect(outline.shownCurrent(2, expanded: []) == 0)
        #expect(outline.shownCurrent(0, expanded: []) == 0)
        #expect(outline.shownCurrent(nil, expanded: [0]) == nil)
        #expect(outline.shownCurrent(7, expanded: []) == nil)
    }

    /// A 卷 with its own title page goes there; a heading that only labels its first child
    /// toggles instead.
    @Test func aLabelHasNoTargetOfItsOwn() {
        let entries = [
            TOCEntry(title: "第一卷", level: 0, chapterIndex: 0),
            TOCEntry(title: "第一章", level: 1, chapterIndex: 1),
            TOCEntry(title: "Part One", level: 0, chapterIndex: 2, utf16Offset: 0),
            TOCEntry(title: "Chapter 1", level: 1, chapterIndex: 2, utf16Offset: 0),
            TOCEntry(title: "Chapter 2", level: 1, chapterIndex: 3),
            TOCEntry(title: "Afterword", level: 0, chapterIndex: 4),
        ]
        let outline = TOCOutline(entries)
        #expect(outline.hasOwnTarget(0, entries: entries))
        #expect(!outline.hasOwnTarget(2, entries: entries))
        #expect(outline.hasOwnTarget(3, entries: entries))
        #expect(outline.hasOwnTarget(5, entries: entries))
        #expect(outline.isParent(2))
        #expect(!outline.isParent(5))
    }

    @Test func aFlatListHasNoParents() {
        let entries = (0..<20).map { TOCEntry(title: "第\($0)章", chapterIndex: $0) }
        let outline = TOCOutline(entries)
        #expect(outline.roots.count == 20)
        #expect(outline.roots.allSatisfy { $0.children.isEmpty })
        let rows = outline.visibleRows(expanded: Set(entries.indices))
        #expect(rows.count == 20)
        #expect(rows.allSatisfy { !$0.isParent && $0.depth == 0 })
        #expect(outline.initialExpansion(current: 7) == [])
        #expect(outline.shownCurrent(7, expanded: []) == 7)
        #expect(TOCOutline([]).roots.isEmpty)
        #expect(TOCOutline([]).visibleRows(expanded: []).isEmpty)
    }

    /// requests-5 decision 37: an open volume heads a section, so it stays pinned at the top
    /// while its chapters scroll; the closed volumes, the front matter and the afterword stay
    /// plain rows, in runs without a header.
    @Test func anOpenVolumeHeadsASection() {
        let entries = Self.testBook()
        let outline = TOCOutline(entries)
        let volume1 = outline.roots[3].entry
        let volume2 = outline.roots[4].entry
        let volume3 = outline.roots[5].entry
        // All closed: the 13 rows as one run, as the list always was.
        let collapsed = outline.sections(expanded: [])
        #expect(collapsed.count == 1)
        #expect(collapsed[0].header == nil && collapsed[0].id == .run(startingAt: 0))
        #expect(collapsed[0].rows == outline.visibleRows(expanded: []))

        let open = outline.sections(expanded: [volume2])
        #expect(open.map(\.id) == [.run(startingAt: 0), .parent(volume2), .run(startingAt: volume3)])
        #expect(open[0].rows.map(\.entry) == [0, 1, 2, volume1])
        #expect(open[1].header == TOCOutline.Row(entry: volume2, depth: 0, isParent: true, isExpanded: true))
        #expect(open[1].rows.map(\.entry) == Array(volume2 + 1...volume2 + 60))
        #expect(open[1].rows.allSatisfy { $0.depth == 1 })
        #expect(open[2].rows.first?.entry == volume3 && open[2].rows.last?.entry == entries.count - 1)
        // The sections hold the visible rows, in order, each once.
        let flattened = open.flatMap { ($0.header.map { [$0] } ?? []) + $0.rows }
        #expect(flattened == outline.visibleRows(expanded: [volume2]))

        // Two open volumes next to each other: two headed sections, no empty run between.
        let both = outline.sections(expanded: [volume1, volume2])
        #expect(both.map(\.id) == [.run(startingAt: 0), .parent(volume1), .parent(volume2), .run(startingAt: volume3)])
    }

    /// Deeper parents stay rows inside their top-level parent's section; only the top level
    /// is pinned.
    @Test func aDeeperParentIsARowOfItsSection() {
        let entries = [
            TOCEntry(title: "Front", level: 0, chapterIndex: 0),
            TOCEntry(title: "Part", level: 0, chapterIndex: 1),
            TOCEntry(title: "Volume", level: 1, chapterIndex: 2),
            TOCEntry(title: "Chapter", level: 2, chapterIndex: 3),
            TOCEntry(title: "Loose", level: 1, chapterIndex: 4),
            TOCEntry(title: "End", level: 0, chapterIndex: 5),
        ]
        let outline = TOCOutline(entries)
        let sections = outline.sections(expanded: [1, 2])
        #expect(sections.map(\.id) == [.run(startingAt: 0), .parent(1), .run(startingAt: 5)])
        #expect(sections[1].rows.map(\.entry) == [2, 3, 4])
        #expect(sections[1].rows.map(\.depth) == [1, 2, 1])
        #expect(sections[1].rows.first?.isExpanded == true)
        // The part closed: no header, whatever is open inside it.
        #expect(outline.sections(expanded: [2]).map(\.id) == [.run(startingAt: 0)])
        #expect(outline.sections(expanded: [2])[0].rows.map(\.entry) == [0, 1, 5])
    }

    /// A flat contents is one section without a header, as the list always was.
    @Test func aFlatListIsOneSectionWithoutAHeader() {
        let entries = (0..<20).map { TOCEntry(title: "第\($0)章", chapterIndex: $0) }
        let sections = TOCOutline(entries).sections(expanded: [3])
        #expect(sections.count == 1)
        #expect(sections[0].header == nil)
        #expect(sections[0].rows.map(\.entry) == Array(0..<20))
        #expect(TOCOutline([]).sections(expanded: []).isEmpty)
    }

    /// A negative level, which no importer writes, counts as the top.
    @Test func aNegativeLevelIsTheTop() {
        let entries = [
            TOCEntry(title: "A", level: 0, chapterIndex: 0),
            TOCEntry(title: "B", level: 1, chapterIndex: 1),
            TOCEntry(title: "C", level: -3, chapterIndex: 2),
        ]
        #expect(TOCOutline(entries).roots.map(\.entry) == [0, 2])
    }
}
