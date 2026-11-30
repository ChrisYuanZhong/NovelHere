import CoreGraphics
import CoreModel
import EPUBImport
import Foundation
import Testing
@testable import ReaderLayout

/// The biggest chapter of the owner's test book (`LocalTestBook`; skipped when it is not on
/// this machine), on an iPhone-sized page at the default appearance: how soon the first page
/// is there and how long the whole chapter takes, printed for the record (targets: under
/// 50 ms and under 1 s on the Mac). Nothing of the book's text is kept or printed.
@Suite(.serialized) struct RealChapterTimingTests {
    struct Chapter {
        let content: ChapterContent
        let index: Int
        let pictureSizes: [String: CGSize]
        let language: String?

        func text(appearance: ReaderAppearance = ReaderAppearance()) -> ChapterText {
            ChapterText(
                content: content, appearance: appearance, palette: Fixture.palette, language: language,
                pictureSizes: pictureSizes)
        }
    }

    static func biggestChapter() throws -> Chapter {
        let book = try EPUBBook(url: LocalTestBook.url)
        var biggest: (index: Int, content: ChapterContent)?
        for index in 0..<book.chapterCount {
            let content = try book.chapter(at: index)
            if content.text.utf16.count > biggest?.content.text.utf16.count ?? -1 { biggest = (index, content) }
        }
        let (index, content) = try #require(biggest)
        var sizes: [String: CGSize] = [:]
        for attachment in content.attachments {
            if let data = try? book.resource(named: attachment.resourceName),
                let size = ChapterText.imagePixelSize(data, maxPixelSize: 2622)
            {
                sizes[attachment.resourceName] = size
            }
        }
        return Chapter(content: content, index: index, pictureSizes: sizes, language: book.metadata.language)
    }

    /// Builds the text and paginates it from the start, the middle and the end, printing
    /// the times.
    static func measure(_ label: String, _ build: () -> ChapterText) async throws {
        let clock = ContinuousClock()
        var built: ChapterText?
        let building = clock.measure { built = build() }
        let text = try #require(built)
        print("ReaderLayout timing [\(label)]: \(text.length) UTF-16 units, \(text.pictures.count) images, "
            + "ChapterText built in \(building)")
        for (place, anchor) in [("start", 0), ("middle", text.length / 2), ("end", text.length - 1)] {
            let engine = PageLayoutEngine()
            let start = clock.now
            var firstPage: Duration?
            var final: Pagination?
            var snapshots = 0
            for await pagination in await engine.paginate(text, in: Fixture.phone, around: anchor) {
                if firstPage == nil { firstPage = clock.now - start }
                snapshots += 1
                final = pagination
            }
            let all = clock.now - start
            let pagination = try #require(final)
            print("ReaderLayout timing [\(label)]: anchor at the \(place): first page \(try #require(firstPage)), "
                + "all \(pagination.pages.count) pages \(all), \(snapshots) snapshots")
            PaginationTests.expectCovers(pagination, text)
        }
        // Showing a page on the main actor: one page's frame.
        let pagination = await PageLayoutEngine().pagination(of: text, in: Fixture.phone, around: text.length / 2)
        let middle = pagination.pages[pagination.pages.count / 2]
        var frame: PageFrame?
        let framing = clock.measure { frame = PageFrame(text: text, page: middle, spec: Fixture.phone) }
        #expect(frame?.visibleRange == middle.range)
        print("ReaderLayout timing [\(label)]: one PageFrame \(framing)")
    }

    @Test(.enabled(if: LocalTestBook.isAvailable))
    func biggestChapterPaginatesQuickly() async throws {
        let chapter = try Self.biggestChapter()
        print("ReaderLayout timing: the test book's biggest chapter is \(chapter.index), \"\(chapter.content.title)\"")
        try await Self.measure("test book", { chapter.text() })
    }

    /// A chapter of over 100,000 UTF-16 units, as a TXT book's can be (故乡 over and over).
    @Test func aHundredThousandCharacterChapterPaginatesQuickly() async throws {
        try await Self.measure("100k", { Fixture.text(Fixture.chapter(repeats: 85)) })
    }

    /// PLAN 12 M4: "re-anchoring after a font change lands on the same sentence".
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func reanchoringTheBiggestChapterKeepsTheSentence() async throws {
        let chapter = try Self.biggestChapter()
        let engine = PageLayoutEngine()
        let first = chapter.text()
        let start = await engine.pagination(of: first, in: Fixture.phone, around: first.length / 2)
        let shown = start.pages[start.pages.count * 2 / 3].range.lowerBound
        let sentence = try #require(first.sentenceRange(containing: shown))
        var anchor = shown
        for size in [24.0, 16, 30, 13, 21] {
            let text = chapter.text(appearance: ReaderAppearance(fontSize: size))
            let pagination = await engine.pagination(of: text, in: Fixture.phone, around: anchor)
            let page = pagination.pages[try #require(pagination.pageIndex(containing: anchor))]
            #expect(page.range.contains(anchor))
            #expect(page.range.overlaps(sentence))
            anchor = page.range.lowerBound
        }
    }
}
