import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import FB2Import

/// Books in parts: a long section holding chapters is cut into them (PLAN 4.9).
@Suite struct FB2PartTests {
    static let sentence = "The lamps along the quay were lit one by one as the ferry came in. "
    /// About 680 characters.
    static let paragraph = String(repeating: sentence, count: 10)

    static func paragraphs(_ count: Int) -> String {
        String(repeating: "<p>\(paragraph)</p>", count: count)
    }

    /// A section titled `title` with `count` long paragraphs (12: about 8,200 characters),
    /// then `inside`.
    static func section(_ title: String?, paragraphs count: Int = 12, inside: String = "") -> String {
        let head = title.map { "<title><p>\($0)</p></title>" } ?? ""
        return "<section>\(head)\(paragraphs(count))\(inside)</section>"
    }

    static func open(_ bodies: String) throws -> FB2Book {
        try FB2Fixture.open(FB2Fixture.document(bodies: bodies))
    }

    static func titles(_ book: FB2Book) throws -> [String] {
        try (0..<book.chapterCount).map { try book.chapter(at: $0).title }
    }

    static func longestChapter(_ book: FB2Book) throws -> Int {
        try (0..<book.chapterCount).map { try book.chapter(at: $0).text.utf16.count }.max() ?? 0
    }

    // MARK: Several parts

    @Test func severalLongPartsAreCutIntoTheirChapters() throws {
        let inner = "<section><title><p>Evening</p></title><p>The wind turned.</p></section>"
        let bodies = """
            <body>
              <title><p>The Harbor Road</p></title>
              <section>
                <title><p>Part One</p><p>The Coast</p></title>
                <epigraph><p>Every road ends at water.</p></epigraph>
                <p>Before the chapters, a word about the coast.</p>
                \(Self.section("Chapter 1"))\(Self.section("Chapter 2", inside: inner))\(Self.section("Chapter 3"))
              </section>
              <section>
                <title><p>Part Two</p></title>
                \(Self.section("Chapter 4"))\(Self.section("Chapter 5"))\(Self.section("Chapter 6"))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == [
            "The Harbor Road", "Part One The Coast", "Chapter 1", "Chapter 2", "Chapter 3",
            "Part Two", "Chapter 4", "Chapter 5", "Chapter 6",
        ])
        #expect(try book.chapter(at: 0).isFrontMatter)

        // The part's head is a short chapter of its own.
        let part = try book.chapter(at: 1)
        #expect(part.paragraphs == [
            "Part One", "The Coast", "Every road ends at water.", "Before the chapters, a word about the coast.",
        ])
        #expect(part.texts(of: .heading(level: 1)) == ["Part One\nThe Coast"])
        #expect(part.texts(of: .block(.quote, accent: nil)) == ["Every road ends at water."])
        #expect(!part.isFrontMatter)
        #expect(try book.chapter(at: 5).text == "Part Two")

        // Its chapters are one level down, their headings too, and keep what they hold.
        let two = try book.chapter(at: 3)
        #expect(two.texts(of: .heading(level: 2)) == ["Chapter 2"])
        #expect(two.texts(of: .heading(level: 3)) == ["Evening"])
        #expect(two.paragraphs.suffix(2) == ["Evening", "The wind turned."])
        let evening = try #require(two.text.utf16Range(of: "Evening")).lowerBound
        #expect(book.toc == [
            TOCEntry(title: "The Harbor Road", level: 0, chapterIndex: 0),
            TOCEntry(title: "Part One The Coast", level: 0, chapterIndex: 1),
            TOCEntry(title: "Chapter 1", level: 1, chapterIndex: 2),
            TOCEntry(title: "Chapter 2", level: 1, chapterIndex: 3),
            TOCEntry(title: "Evening", level: 2, chapterIndex: 3, utf16Offset: evening),
            TOCEntry(title: "Chapter 3", level: 1, chapterIndex: 4),
            TOCEntry(title: "Part Two", level: 0, chapterIndex: 5),
            TOCEntry(title: "Chapter 4", level: 1, chapterIndex: 6),
            TOCEntry(title: "Chapter 5", level: 1, chapterIndex: 7),
            TOCEntry(title: "Chapter 6", level: 1, chapterIndex: 8),
        ])
        #expect(try Self.longestChapter(book) < 10_000)
    }

    @Test func severalShortPartsStayWhole() throws {
        let bodies = """
            <body>
              <section><title><p>Part One</p></title>
                \(Self.section("Chapter 1", paragraphs: 2))\(Self.section("Chapter 2", paragraphs: 2))\(Self.section("Chapter 3", paragraphs: 2))
              </section>
              <section><title><p>Part Two</p></title>
                \(Self.section("Chapter 4", paragraphs: 2))\(Self.section("Chapter 5", paragraphs: 2))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["Part One", "Part Two"])
        #expect(book.toc.map(\.title) == ["Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two", "Chapter 4", "Chapter 5"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 0, 1, 1])
        #expect(book.toc.map(\.chapterIndex) == [0, 0, 0, 0, 1, 1, 1])
        #expect(try book.chapter(at: 0).texts(of: .heading(level: 2)) == ["Chapter 1", "Chapter 2", "Chapter 3"])
    }

    @Test func onlyTheLongPartsAreCut() throws {
        // A short part among long ones stays whole, and a long section of one chapter's
        // length in sections is no part.
        let bodies = """
            <body>
              <section><title><p>Part One</p></title>
                \(Self.section("Chapter 1"))\(Self.section("Chapter 2"))\(Self.section("Chapter 3"))
              </section>
              <section><title><p>Interlude</p></title>
                \(Self.section("Letter", paragraphs: 2))\(Self.section("Reply", paragraphs: 2))
              </section>
              <section><title><p>Part Two</p></title>
                \(Self.paragraphs(30))\(Self.section("Chapter 4", paragraphs: 2))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Interlude", "Part Two"])
        #expect(book.toc.map(\.title) == [
            "Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Interlude", "Letter", "Reply", "Part Two", "Chapter 4",
        ])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 0, 1, 1, 0, 1])
    }

    @Test func numberedChaptersOfAPartAreItsChapters() throws {
        // Chapters numbered only, under a part (here in Russian) and under an untitled one.
        let bodies = """
            <body>
              <section><title><p>Часть первая</p></title>
                \(Self.section("I"))\(Self.section("II"))\(Self.section("III"))
              </section>
              <section>
                \(Self.section("1"))\(Self.section("2"))\(Self.section("3"))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["Часть первая", "I", "II", "III", "1", "2", "3"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 0, 0, 0])
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["I"])
        #expect(try book.chapter(at: 4).texts(of: .heading(level: 1)) == ["1"])
    }

    @Test func chaptersNumberedBeforeTheirNamesKeepTheirScenes() throws {
        // A number before a name, or a prologue, titles a chapter: the numbers under it are
        // its scenes, however long it is.
        let numbered = ["1", "2", "3"].map { Self.section($0, paragraphs: 10) }.joined()
        let titles = ["3. The Storm", "III. The Calm", "Prologue", "Эпилог"]
        let book = try Self.open("<body>\(titles.map { Self.section($0, paragraphs: 2, inside: numbered) }.joined())</body>")
        #expect(try Self.titles(book) == titles)
        for index in titles.indices {
            #expect(try book.chapter(at: index).texts(of: .heading(level: 2)) == ["1", "2", "3"])
            #expect(try book.chapter(at: index).text.utf16.count > 20_000)
        }
    }

    @Test func partsNumberedAloneAreCutWhenTheyRunPastAChapter() throws {
        // "I" over "1" to "4" may be a chapter of scenes or a part of chapters: a part when it
        // runs past `SectionTitle.numberedPartLength`, a chapter below that.
        func numberedParts(paragraphs count: Int) -> String {
            let inside = (1...4).map { Self.section("\($0)", paragraphs: count) }.joined()
            return "<body>\(["I", "II"].map { Self.section($0, paragraphs: 0, inside: inside) }.joined())</body>"
        }
        let book = try Self.open(numberedParts(paragraphs: 24))
        #expect(try Self.titles(book) == ["I", "1", "2", "3", "4", "II", "1", "2", "3", "4"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 1, 0, 1, 1, 1, 1])
        #expect(try Self.longestChapter(book) < 20_000)

        let shorter = try Self.open(numberedParts(paragraphs: 12))
        #expect(try Self.titles(shorter) == ["I", "II"])
        #expect(try shorter.chapter(at: 0).texts(of: .heading(level: 2)) == ["1", "2", "3", "4"])
    }

    @Test func partsWithTheirChaptersInsideAnUntitledSectionAreCut() throws {
        let chapters = "<section>\((1...4).map { Self.section("Chapter \($0)") }.joined())</section>"
        let book = try Self.open("<body>\(["Part One", "Part Two"].map { Self.section($0, paragraphs: 1, inside: chapters) }.joined())</body>")
        #expect(try Self.titles(book) == [
            "Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4",
            "Part Two", "Chapter 1", "Chapter 2", "Chapter 3", "Chapter 4",
        ])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1, 1, 0, 1, 1, 1, 1])
        #expect(try book.chapter(at: 0).paragraphs.count == 2)
        #expect(try Self.longestChapter(book) < 10_000)
    }

    // MARK: One section

    @Test func loneWrapperKeepsItsHeadWithTheTextBefore() throws {
        // A book in one wrapper is descended into whatever its length, as before.
        let bodies = """
            <body>
              <section>
                <title><p>The Long Voyage</p></title>
                <epigraph><p>Out past the light.</p></epigraph>
                \(Self.section("Chapter 1"))\(Self.section("Chapter 2"))\(Self.section("Chapter 3"))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["", "Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(try book.chapter(at: 0).text == "The Long Voyage\nOut past the light.")
        #expect(try book.chapter(at: 0).isFrontMatter)
        #expect(book.toc.map(\.title) == ["The Long Voyage", "Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(book.toc.map(\.level) == [0, 1, 1, 1])
    }

    @Test func loneChapterOfScenesStaysOneChapter() throws {
        // A book in one section titled as a chapter, or in one short section, holding only
        // scenes, is that one chapter.
        let marked = String(repeating: Self.section("* * *", paragraphs: 4), count: 3)
        let chapter = try Self.open("<body>\(Self.section("Chapter 1", paragraphs: 0, inside: marked))</body>")
        #expect(try Self.titles(chapter) == ["Chapter 1"])
        #expect(chapter.toc.map(\.title) == ["Chapter 1", "* * *", "* * *", "* * *"])
        #expect(chapter.toc.map(\.chapterIndex) == [0, 0, 0, 0])

        let untitled = String(repeating: Self.section(nil, paragraphs: 4), count: 3)
        let story = try Self.open("<body>\(Self.section("The Storm", paragraphs: 0, inside: untitled))</body>")
        #expect(try Self.titles(story) == ["The Storm"])
        #expect(story.toc == [TOCEntry(title: "The Storm", level: 0, chapterIndex: 0)])

        // A long book in one untitled section of untitled sections is still cut into them.
        let chapters = String(repeating: Self.section(nil, paragraphs: 8), count: 4)
        let book = try Self.open("<body><section>\(chapters)</section></body>")
        #expect(book.chapterCount == 4)
    }

    @Test func loneLongSectionWithTextBeforeItsChaptersIsAPart() throws {
        let bodies = """
            <body>
              <section>
                <title><p>The Long Voyage</p></title>
                <p>A few words before the voyage.</p>
                \(Self.section("Chapter 1"))\(Self.section("Chapter 2"))\(Self.section("Chapter 3"))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["The Long Voyage", "Chapter 1", "Chapter 2", "Chapter 3"])
        #expect(try book.chapter(at: 0).text == "The Long Voyage\nA few words before the voyage.")
        #expect(try !book.chapter(at: 0).isFrontMatter)
        #expect(book.toc.map(\.level) == [0, 1, 1, 1])
    }

    // MARK: Scenes

    @Test func scenesInsideChaptersStayTogether() throws {
        let untitled = String(repeating: Self.section(nil, paragraphs: 4), count: 3)
        let numbered = Self.section("1", paragraphs: 4) + Self.section("2", paragraphs: 4) + Self.section("3", paragraphs: 4)
        let marked = String(repeating: Self.section("* * *", paragraphs: 4), count: 3)
        // Each chapter of scenes is longer than a chapter may be, alone and inside a part.
        let bodies = """
            <body>
              \(Self.section("Chapter 1", paragraphs: 20, inside: numbered))
              \(Self.section("The Storm", paragraphs: 20, inside: untitled))
              \(Self.section("Night Watch", paragraphs: 20, inside: marked))
              \(Self.section("12", paragraphs: 20, inside: numbered))
              <section><title><p>Part Two</p></title>
                \(Self.section("Глава 5", paragraphs: 20, inside: numbered))
                \(Self.section("Chapter 6", paragraphs: 2, inside: untitled))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["Chapter 1", "The Storm", "Night Watch", "12", "Part Two", "Глава 5", "Chapter 6"])
        let one = try book.chapter(at: 0)
        #expect(one.texts(of: .heading(level: 2)) == ["1", "2", "3"])
        #expect(one.text.utf16.count > 20_000)
        #expect(try book.chapter(at: 1).paragraphs.count == 1 + 20 + 12)
        #expect(try book.chapter(at: 5).texts(of: .heading(level: 3)) == ["1", "2", "3"])
        #expect(book.toc.filter { $0.title == "1" }.map(\.chapterIndex) == [0, 3, 5])
    }

    // MARK: Deep nesting

    @Test func partsInsidePartsAreCutAtEveryLevel() throws {
        func part(_ title: String, _ chapters: [String]) -> String {
            "<section><title><p>\(title)</p></title>\(chapters.map { Self.section($0) }.joined())</section>"
        }
        let bodies = """
            <body>
              <section><title><p>Book One</p></title>
                \(part("Part One", ["I", "II", "III"]))\(part("Part Two", ["IV", "V", "VI"]))
              </section>
              <section><title><p>Book Two</p></title>
                \(part("Part Three", ["VII", "VIII", "IX"]))
                \(Self.section("Epilogue", paragraphs: 2))
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == [
            "Book One", "Part One", "I", "II", "III", "Part Two", "IV", "V", "VI",
            "Book Two", "Part Three", "VII", "VIII", "IX", "Epilogue",
        ])
        #expect(book.toc.map(\.level) == [0, 1, 2, 2, 2, 1, 2, 2, 2, 0, 1, 2, 2, 2, 1])
        #expect(book.toc.map(\.chapterIndex) == Array(0..<15))
        #expect(try book.chapter(at: 1).texts(of: .heading(level: 2)) == ["Part One"])
        #expect(try book.chapter(at: 2).texts(of: .heading(level: 3)) == ["I"])
        #expect(try Self.longestChapter(book) < 10_000)
    }

    @Test func wrapperAroundPartsIsDescendedThenTheParts() throws {
        // The book's own section wraps its parts: its head stays with the text before.
        let bodies = """
            <body>
              <section><title><p>The Harbor Road</p></title>
                <section><title><p>Part One</p></title>\(Self.section("Chapter 1"))\(Self.section("Chapter 2"))\(Self.section("Chapter 3"))</section>
                <section><title><p>Part Two</p></title>\(Self.section("Chapter 4", paragraphs: 2))\(Self.section("Chapter 5", paragraphs: 2))</section>
              </section>
            </body>
            """
        let book = try Self.open(bodies)
        #expect(try Self.titles(book) == ["", "Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two"])
        #expect(book.toc.map(\.title) == [
            "The Harbor Road", "Part One", "Chapter 1", "Chapter 2", "Chapter 3", "Part Two", "Chapter 4", "Chapter 5",
        ])
        #expect(book.toc.map(\.level) == [0, 1, 2, 2, 2, 1, 2, 2])
    }

    // MARK: Length

    @Test func textLengthCountsTheTextNotTheMarkup() throws {
        let markup = "<section>\n  <title>\n    <p>Title</p>\n  </title>\n  <p>One  two\n three.</p>\n  <empty-line/>\n</section>"
        let document = try #require(LXDocument.parseXML(Data(markup.utf8)))
        let section = try #require(document.root)
        // "Title" and "One two three.", each with its break.
        #expect(FB2Converter.textLength(of: section, over: 1_000) == 5 + 1 + 14 + 1)
        // Counting stops once past the limit.
        #expect(FB2Converter.textLength(of: section, over: 3) > 3)
    }
}
