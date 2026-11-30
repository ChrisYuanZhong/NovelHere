import CoreGraphics
import CoreModel
import Foundation
import Testing
@testable import ReaderLayout

/// How soon a scrolling chapter's first lines are there and what its whole column costs
/// against paginating the same chapter (PLAN 4.5: Scroll (Infinite) costs about as much as
/// one chapter), printed for the record: 故乡 over and over to 100,000 and 400,000 UTF-16
/// units, and the biggest chapter of the owner's test book (`LocalTestBook`; skipped when it
/// is not on this machine; nothing of its text is kept or printed). Each is laid out around
/// its middle three times, the column and the pagination in turn, and the fastest of each
/// counts, so other suites running meanwhile weigh little. The targets are 10 ms (release)
/// and 1.1 times; the asserts are generous, 50 ms and 1.5 times.
@Suite(.serialized) struct ColumnTimingTests {
    static let runs = 3

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    static func measure(_ label: String, _ text: ChapterText) throws {
        let clock = ContinuousClock()
        let anchor = text.length / 2
        var firstReport = Duration.seconds(1_000)
        var column = Duration.seconds(1_000)
        var pagination = Duration.seconds(1_000)
        var lines = 0
        var pages = 0
        var reports = 0
        for _ in 0..<runs {
            let start = clock.now
            var first: Duration?
            reports = 0
            let job = ColumnLayoutJob(text: text, spec: Fixture.phone)
            let result = job.run(anchor: anchor) { _ in
                if first == nil { first = clock.now - start }
                reports += 1
            }
            column = min(column, clock.now - start)
            firstReport = min(firstReport, try #require(first))
            lines = try #require(result).lines.count

            let paginating = clock.now
            let paginated = PaginationJob(text: text, spec: Fixture.phone).run(anchor: anchor) { _ in }
            pagination = min(pagination, clock.now - paginating)
            pages = try #require(paginated).pages.count
        }
        let ratio = milliseconds(column) / milliseconds(pagination)
        print(
            "ReaderLayout column timing [\(label)]: \(text.length) UTF-16 units; first report "
                + String(format: "%.2f ms", milliseconds(firstReport)) + ", whole column of \(lines) lines "
                + String(format: "%.2f ms", milliseconds(column)) + " in \(reports) reports; pagination of \(pages) pages "
                + String(format: "%.2f ms; column / pagination %.2f", milliseconds(pagination), ratio))
        #expect(milliseconds(firstReport) <= 50, "\(label)")
        #expect(ratio <= 1.5, "\(label)")
    }

    @Test func aHundredThousandUnitChapter() throws {
        try Self.measure("100k", Fixture.text(Fixture.chapter(repeats: 85)))
    }

    @Test func aFourHundredThousandUnitChapter() throws {
        try Self.measure("400k", Fixture.text(Fixture.chapter(repeats: 340)))
    }

    @Test(.enabled(if: LocalTestBook.isAvailable))
    func theTestBooksBiggestChapter() throws {
        let chapter = try RealChapterTimingTests.biggestChapter()
        try Self.measure("test book, chapter \(chapter.index)", chapter.text())
    }
}
