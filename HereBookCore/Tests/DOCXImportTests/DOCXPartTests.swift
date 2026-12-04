import CoreModel
import Foundation
import Testing
import TXTImport
@testable import DOCXImport

/// Documents in parts: a long heading holding chapters at the next level is cut into them,
/// and what stays too long is cut into parts as TXT's chapters are (PLAN 4.9).
@Suite struct DOCXPartTests {
    static let paragraph = String(
        repeating: "The lamps along the quay were lit one by one as the ferry came in. ", count: 10)   // about 680 characters

    static func paragraphs(_ count: Int) -> String {
        String(repeating: para(paragraph), count: count)
    }

    /// A heading in `style` and `count` long paragraphs under it (12: about 8,200 characters).
    static func heading(_ title: String, _ style: String, paragraphs count: Int = 12) -> String {
        para(title, style: style) + paragraphs(count)
    }

    static func open(_ body: String) throws -> DOCXBook {
        var builder = DOCXBuilder(body: body)
        builder.styles = SampleDocument.styles
        return try builder.open()
    }

    static func titles(_ book: DOCXBook) throws -> [String] {
        try (0..<book.chapterCount).map { try book.chapter(at: $0).title }
    }

    static func longestChapter(_ book: DOCXBook) throws -> Int {
        try (0..<book.chapterCount).map { try book.chapter(at: $0).text.utf16.count }.max() ?? 0
    }

    /// For each chapter, whether it runs on from the one before in the scrolling reader.
    static func continuations(_ book: DOCXBook) -> [Bool] {
        TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc)
    }

    /// Whether every chapter after the first of a title runs on from the one before it, and
    /// no other chapter does: each stretch of one title is one run-on text.
    static func runsOnWithinTitles(_ book: DOCXBook) throws -> Bool {
        let titles = try Self.titles(book)
        return continuations(book) == titles.indices.map { $0 > 0 && titles[$0] == titles[$0 - 1] }
    }

    // MARK: Several parts

    @Test func severalLongPartsAreCutIntoTheirChapters() throws {
        let book = try Self.open([
            para("Part One", style: "Heading1"), para("Before the chapters, a word about the coast."),
            Self.heading("The Pier", "Heading2"),
            Self.heading("The Steps", "Heading2"), para("Evening", style: "berschrift3"), para("The wind turned."),
            Self.heading("The Tide", "Heading2"),
            para("Part Two", style: "Heading1"),
            Self.heading("The Ferry", "Heading2"), Self.heading("The Island", "Heading2"), Self.heading("The Return", "Heading2"),
        ].joined())
        #expect(try Self.titles(book) == [
            "Part One", "The Pier", "The Steps", "The Tide", "Part Two", "The Ferry", "The Island", "The Return",
        ])
        let part = try book.chapter(at: 0)
        #expect(part.paragraphs == ["Part One", "Before the chapters, a word about the coast."])
        #expect(part.texts(of: .heading(level: 1)) == ["Part One"])
        #expect(!part.isFrontMatter)
        #expect(try book.chapter(at: 4).text == "Part Two")

        let steps = try book.chapter(at: 2)
        #expect(steps.texts(of: .heading(level: 2)) == ["The Steps"])
        #expect(steps.texts(of: .heading(level: 3)) == ["Evening"])
        let evening = try #require(steps.text.utf16Range(of: "Evening")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "Part One", level: 0, chapterIndex: 0),
            TOCEntry(title: "The Pier", level: 1, chapterIndex: 1),
            TOCEntry(title: "The Steps", level: 1, chapterIndex: 2),
            TOCEntry(title: "Evening", level: 2, chapterIndex: 2, utf16Offset: evening),
            TOCEntry(title: "The Tide", level: 1, chapterIndex: 3),
            TOCEntry(title: "Part Two", level: 0, chapterIndex: 4),
            TOCEntry(title: "The Ferry", level: 1, chapterIndex: 5),
            TOCEntry(title: "The Island", level: 1, chapterIndex: 6),
            TOCEntry(title: "The Return", level: 1, chapterIndex: 7),
        ])
        #expect(try Self.longestChapter(book) < 10_000)
    }

    @Test func severalShortPartsStayWhole() throws {
        let book = try Self.open([
            para("Part One", style: "Heading1"),
            Self.heading("The Pier", "Heading2", paragraphs: 2), Self.heading("The Steps", "Heading2", paragraphs: 2),
            para("Part Two", style: "Heading1"),
            Self.heading("The Ferry", "Heading2", paragraphs: 2), Self.heading("The Island", "Heading2", paragraphs: 2),
        ].joined())
        #expect(try Self.titles(book) == ["Part One", "Part Two"])
        #expect(book.toc.map(\.title) == ["Part One", "The Pier", "The Steps", "Part Two", "The Ferry", "The Island"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 0, 1, 1])
        #expect(try book.chapter(at: 0).texts(of: .heading(level: 2)) == ["The Pier", "The Steps"])
    }

    @Test func numberedChaptersOfAPartAreItsChapters() throws {
        let book = try Self.open([
            para("Часть первая", style: "Heading1"),
            Self.heading("I", "Heading2"), Self.heading("II", "Heading2"), Self.heading("III", "Heading2"),
            para("Часть вторая", style: "Heading1"), Self.heading("IV", "Heading2", paragraphs: 2),
        ].joined())
        #expect(try Self.titles(book) == ["Часть первая", "I", "II", "III", "Часть вторая"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 0, 1])
    }

    // MARK: One top heading

    @Test func titleHeadingAboveLongPartsTakesThePartsAndTheirChapters() throws {
        // The book's title is the one Heading 1, so its parts in Heading 2 are the top
        // level, and those parts hold chapters in Heading 3.
        let book = try Self.open([
            para("The Harbor Road", style: "Heading1"), para("A novel."),
            para("Part One", style: "Heading2"),
            Self.heading("The Pier", "berschrift3"), Self.heading("The Steps", "berschrift3"), Self.heading("The Tide", "berschrift3"),
            para("Part Two", style: "Heading2"),
            Self.heading("The Ferry", "berschrift3", paragraphs: 2), Self.heading("The Island", "berschrift3", paragraphs: 2),
        ].joined())
        #expect(try Self.titles(book) == ["The Harbor Road", "Part One", "The Pier", "The Steps", "The Tide", "Part Two"])
        #expect(try book.chapter(at: 0).isFrontMatter)
        #expect(book.toc.map(\.title) == [
            "The Harbor Road", "Part One", "The Pier", "The Steps", "The Tide", "Part Two", "The Ferry", "The Island",
        ])
        #expect(book.toc.map(\.level) == [0, 0, 1, 1, 1, 0, 1, 1])
        #expect(try book.chapter(at: 2).texts(of: .heading(level: 3)) == ["The Pier"])
    }

    // MARK: Scenes

    @Test func scenesInsideChaptersStayTogether() throws {
        let numbered = ["1", "2", "3"].map { Self.heading($0, "Heading2", paragraphs: 4) }.joined()
        let marked = String(repeating: Self.heading("* * *", "Heading2", paragraphs: 4), count: 3)
        let book = try Self.open([
            Self.heading("Chapter 3", "Heading1", paragraphs: 20) + numbered,
            Self.heading("Night Watch", "Heading1", paragraphs: 20) + marked,
            Self.heading("Chapter 4", "Heading1", paragraphs: 2),
        ].joined())
        let titles = try Self.titles(book)
        // Too long for one chapter, each is cut into parts, never at its scenes into chapters.
        #expect(titles.first == "Chapter 3")
        #expect(titles.last == "Chapter 4")
        #expect(Set(titles) == ["Chapter 3", "Night Watch", "Chapter 4"])
        #expect(titles.count { $0 == "Chapter 3" } > 1)
        #expect(titles.count { $0 == "Night Watch" } > 1)
        // A cut chapter's contents hold its own entry alone, so its parts run on as one text
        // in the scrolling reader; its scenes stay headings in the text.
        #expect(book.toc.map(\.title) == ["Chapter 3", "Night Watch", "Chapter 4"])
        #expect(book.toc.map(\.level) == [0, 0, 0])
        #expect(try Self.runsOnWithinTitles(book))
        #expect(try Self.longestChapter(book) <= 6_000 + 6_000 / 4 + Self.paragraph.utf16.count)
        let sceneHeadings = try (0..<book.chapterCount).flatMap { try book.chapter(at: $0).texts(of: .heading(level: 2)) }
        #expect(sceneHeadings == ["1", "2", "3", "* * *", "* * *", "* * *"])

        // Inside a part, a chapter of numbered scenes keeps them.
        let scenes = ["1", "2"].map { Self.heading($0, "berschrift3", paragraphs: 2) }.joined()
        let parts = try Self.open([
            para("Part One", style: "Heading1"),
            Self.heading("Chapter 1", "Heading2") + scenes, Self.heading("Chapter 2", "Heading2") + scenes,
            Self.heading("Chapter 3", "Heading2"),
            para("Part Two", style: "Heading1"), Self.heading("Chapter 4", "Heading2", paragraphs: 2),
        ].joined())
        #expect(try Self.titles(parts) == ["Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two"])
        #expect(try parts.chapter(at: 1).texts(of: .heading(level: 3)) == ["1", "2"])
        #expect(parts.toc.map(\.title) == ["Part One", "Chapter 1", "1", "2", "Chapter 2", "1", "2", "Chapter 3", "Part Two", "Chapter 4"])
        #expect(parts.toc.map(\.level) == [0, 1, 2, 2, 1, 2, 2, 1, 0, 1])
    }

    @Test func chaptersNumberedBeforeTheirNamesKeepTheirScenes() throws {
        // A number before a name, or a prologue, titles a chapter: the numbers under it are
        // its scenes, however long it is.
        let scenes = ["1", "2", "3"].map { Self.heading($0, "Heading2", paragraphs: 10) }.joined()
        let book = try Self.open([
            Self.heading("3. The Storm", "Heading1", paragraphs: 2) + scenes,
            Self.heading("III. The Calm", "Heading1", paragraphs: 2) + scenes,
            Self.heading("Prologue", "Heading1", paragraphs: 2) + scenes,
        ].joined())
        #expect(try Set(Self.titles(book)) == ["3. The Storm", "III. The Calm", "Prologue"])
        #expect(book.toc.map(\.title) == ["3. The Storm", "III. The Calm", "Prologue"])
        #expect(try Self.runsOnWithinTitles(book))
    }

    @Test func partsNumberedAloneAreCutWhenTheyRunPastAChapter() throws {
        // "I" over "1" to "4" may be a chapter of scenes or a part of chapters: a part when it
        // runs past `SectionTitle.numberedPartLength`, a chapter below that.
        let chapters = (1...4).map { Self.heading("\($0)", "Heading2", paragraphs: 24) }.joined()
        let book = try Self.open([para("I", style: "Heading1") + chapters, para("II", style: "Heading1") + chapters].joined())
        #expect(try Self.titles(book) == ["I", "1", "2", "3", "4", "II", "1", "2", "3", "4"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 1, 0, 1, 1, 1, 1])

        let scenes = (1...4).map { Self.heading("\($0)", "Heading2", paragraphs: 12) }.joined()
        let shorter = try Self.open([para("I", style: "Heading1") + scenes, para("II", style: "Heading1") + scenes].joined())
        #expect(try Set(Self.titles(shorter)) == ["I", "II"])
        #expect(shorter.toc.map(\.title) == ["I", "II"])
        #expect(try Self.runsOnWithinTitles(shorter))
    }

    @Test func singleTopHeadingOverScenesIsOneChapter() throws {
        // A document of one chapter keeps its scenes, in Heading 2, inside it.
        let numbered = try Self.open(Self.heading("Chapter 1", "Heading1", paragraphs: 2)
            + ["1", "2", "3"].map { Self.heading($0, "Heading2", paragraphs: 2) }.joined())
        #expect(try Self.titles(numbered) == ["Chapter 1"])
        #expect(numbered.toc.map(\.title) == ["Chapter 1", "1", "2", "3"])
        #expect(numbered.toc.map(\.level) == [0, 1, 1, 1])
        #expect(try numbered.chapter(at: 0).texts(of: .heading(level: 2)) == ["1", "2", "3"])

        let marked = try Self.open(Self.heading("The Storm", "Heading1", paragraphs: 2)
            + String(repeating: Self.heading("* * *", "Heading2", paragraphs: 2), count: 3))
        #expect(try Self.titles(marked) == ["The Storm"])
        #expect(try !marked.chapter(at: 0).isFrontMatter)
    }

    // MARK: Deep nesting

    @Test func partsInsidePartsAreCutAtEveryLevel() throws {
        func part(_ title: String, _ chapters: [String]) -> String {
            para(title, style: "Heading2") + chapters.map { Self.heading($0, "berschrift3") }.joined()
        }
        let book = try Self.open([
            para("Book One", style: "Heading1"), part("Part One", ["I", "II", "III"]), part("Part Two", ["IV", "V", "VI"]),
            para("Book Two", style: "Heading1"), part("Part Three", ["VII", "VIII", "IX"]),
            Self.heading("Epilogue", "Heading2", paragraphs: 2),
        ].joined())
        #expect(try Self.titles(book) == [
            "Book One", "Part One", "I", "II", "III", "Part Two", "IV", "V", "VI",
            "Book Two", "Part Three", "VII", "VIII", "IX", "Epilogue",
        ])
        #expect(book.toc.map(\.level) == [0, 1, 2, 2, 2, 1, 2, 2, 2, 0, 1, 2, 2, 2, 1])
        #expect(book.toc.map(\.chapterIndex) == Array(0..<15))
        #expect(try book.chapter(at: 2).texts(of: .heading(level: 3)) == ["I"])
        #expect(try Self.longestChapter(book) < 10_000)
    }

    // MARK: Still too long

    @Test func longChapterOfAPartIsCutIntoPartsThatRunOn() throws {
        let book = try Self.open([
            para("Part One", style: "Heading1"),
            Self.heading("The Pier", "Heading2", paragraphs: 36), Self.heading("The Steps", "Heading2"),
            para("Part Two", style: "Heading1"), Self.heading("The Ferry", "Heading2"), Self.heading("The Island", "Heading2"),
        ].joined())
        let titles = try Self.titles(book)
        #expect(titles.count { $0 == "The Pier" } > 1)
        #expect(book.toc.map(\.title) == ["Part One", "The Pier", "The Steps", "Part Two", "The Ferry", "The Island"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 0, 1, 1])
        // The later parts run on from the first, as a TXT book's do.
        let continues = TXTBook.continuations(chapterCount: book.chapterCount, toc: book.toc)
        #expect(continues == titles.indices.map { $0 > 0 && titles[$0] == "The Pier" && titles[$0 - 1] == "The Pier" })
        for index in titles.indices where titles[index] == "The Pier" {
            #expect(try book.chapter(at: index).text.utf16.count <= 6_000 + 6_000 / 4 + Self.paragraph.utf16.count)
        }
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["The Pier"])
        #expect(try book.chapter(at: 2).texts(of: .heading(level: 2)).isEmpty)
    }

    @Test func subheadingsOfACutChapterLeaveItsPartsRunningOn() throws {
        // One subheading naming a chapter does not make a part, so the chapter is cut into
        // parts, wherever its subheading falls.
        let book = try Self.open([
            Self.heading("The Storm", "Heading1", paragraphs: 18) + Self.heading("Aftermath", "Heading2", paragraphs: 18),
            Self.heading("Chapter 4", "Heading1", paragraphs: 2),
        ].joined())
        let titles = try Self.titles(book)
        #expect(titles.count { $0 == "The Storm" } > 2)
        #expect(book.toc.map(\.title) == ["The Storm", "Chapter 4"])
        #expect(try Self.runsOnWithinTitles(book))
        let headings = try (0..<book.chapterCount).flatMap { try book.chapter(at: $0).texts(of: .heading(level: 2)) }
        #expect(headings == ["Aftermath"])

        // Untitled text cut into parts runs on too, a heading inside it or not.
        let untitled = try Self.open(Self.paragraphs(18) + Self.heading("Aftermath", "Heading2", paragraphs: 18)
            + Self.heading("Chapter 4", "Heading1", paragraphs: 2) + Self.heading("Chapter 5", "Heading1", paragraphs: 2))
        let untitledTitles = try Self.titles(untitled)
        #expect(untitledTitles.suffix(2) == ["Chapter 4", "Chapter 5"])
        #expect(untitledTitles.dropLast(2).allSatisfy { $0.isEmpty })
        #expect(untitledTitles.count > 4)
        #expect(untitled.toc.map(\.title).filter { !$0.isEmpty } == ["Chapter 4", "Chapter 5"])
        #expect(try Self.runsOnWithinTitles(untitled))
    }

    @Test func notesOfACutChapterFollowItsLastPart() throws {
        let reference = "<w:r><w:footnoteReference w:id=\"1\"/></w:r>"
        var builder = DOCXBuilder(body: para("One", style: "Heading1") + p(r("The ferry was late.") + reference)
            + Self.paragraphs(36) + Self.heading("Two", "Heading1", paragraphs: 2))
        builder.styles = SampleDocument.styles
        builder.footnotes = "<w:footnote w:id=\"1\"><w:p><w:r><w:t>A note on the ferry.</w:t></w:r></w:p></w:footnote>"
        let book = try builder.open()
        let titles = try Self.titles(book)
        let last = try #require(titles.lastIndex(of: "One"))
        #expect(last > 0)
        for index in 0..<last {
            #expect(try !book.chapter(at: index).text.contains(ChapterContent.notesSeparator))
        }
        #expect(try book.chapter(at: last).text.hasSuffix("\(ChapterContent.notesSeparator)\n[1] A note on the ferry."))
        #expect(try book.chapter(at: 0).text.hasPrefix("One\nThe ferry was late.[1]"))
        #expect(try Self.runsOnWithinTitles(book))
    }

    @Test func headingStaysWithAParagraphLongerThanAPart() throws {
        // Parts hold whole paragraphs: one longer than a part is a part of its own, but a
        // heading before it does not stand alone.
        let long = String(repeating: Self.paragraph, count: 40)
        let book = try Self.open(para("One", style: "Heading1") + para(long) + Self.paragraphs(4)
            + Self.heading("Two", "Heading1", paragraphs: 2))
        #expect(try Self.titles(book) == ["One", "One", "Two"])
        #expect(try book.chapter(at: 0).paragraphs.count == 2)
        #expect(try book.chapter(at: 0).texts(of: .heading(level: 1)) == ["One"])
        #expect(book.toc.map(\.title) == ["One", "Two"])
    }
}
