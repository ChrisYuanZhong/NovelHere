import CoreModel
import Foundation
import Testing
@testable import ListeningShared

/// design-3 §8.5: the gray book with its blue downloaded parts.
@Suite struct DownloadBarTests {
    typealias Chapter = DownloadBar.Chapter
    typealias Piece = DownloadBar.Piece

    /// Four chapters of 2,500 units: 10,000 in all.
    let chapters = (0..<4).map { Chapter(index: $0, utf16Length: 2_500) }

    func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func segmentsAreFractionsOfTheBookInListeningOrder() {
        let bar = DownloadBar.make(
            chapters: chapters,
            pieces: [Piece(chapterIndex: 1, utf16Range: 0..<1_000), Piece(chapterIndex: 1, utf16Range: 1_000..<2_500),
                     Piece(chapterIndex: 3, utf16Range: 500..<1_000)],
            position: TextPosition(chapterIndex: 1, utf16Offset: 1_250))
        #expect(bar.parts == 2)
        #expect(close(bar.segments[0].lower, 0.25) && close(bar.segments[0].upper, 0.5))
        #expect(close(bar.segments[1].lower, 0.8) && close(bar.segments[1].upper, 0.85))
        #expect(close(bar.position ?? -1, 0.375))
        #expect(bar.firstChapter == 1 && bar.lastChapter == 3)
        #expect(close(bar.downloadedFraction, 0.3))
    }

    @Test func tinyGapsMerge() {
        // A gap of 10 units is 0.1% of the book: merged. One of 30 (0.3%) is not.
        let merged = DownloadBar.make(chapters: chapters, pieces: [
            Piece(chapterIndex: 0, utf16Range: 0..<100), Piece(chapterIndex: 0, utf16Range: 110..<200),
            Piece(chapterIndex: 0, utf16Range: 230..<300),
        ])
        #expect(merged.parts == 2)
        #expect(close(merged.segments[0].upper, 0.02))
    }

    @Test func twoVoicesAreOneBlue() {
        // The caller passes the pieces of every fingerprint of the download; overlapping
        // pieces of two voices draw as one segment.
        let bar = DownloadBar.make(chapters: chapters, pieces: [
            Piece(chapterIndex: 2, utf16Range: 0..<1_500), Piece(chapterIndex: 2, utf16Range: 1_000..<2_500),
        ])
        #expect(bar.parts == 1)
        #expect(close(bar.segments[0].lower, 0.5) && close(bar.segments[0].upper, 0.75))
    }

    @Test func atMost200Segments() {
        let long = [Chapter(index: 0, utf16Length: 1_000_000)]
        // 300 pieces with gaps of 0.3% between them.
        let pieces = (0..<300).map { Piece(chapterIndex: 0, utf16Range: $0 * 3_300..<$0 * 3_300 + 300) }
        #expect(DownloadBar.make(chapters: long, pieces: Array(pieces.prefix(150))).parts == 150)
        let bar = DownloadBar.make(chapters: long, pieces: pieces)
        #expect(bar.parts == DownloadBar.maxSegments)
        #expect(close(bar.segments.first!.lower, 0))
        #expect(close(bar.segments.last!.upper, (299.0 * 3_300 + 300) / 1_000_000))
        #expect(zip(bar.segments, bar.segments.dropFirst()).allSatisfy { $0.upper <= $1.lower })
    }

    @Test func emptyDownloadsAndOneChapterBooks() {
        let empty = DownloadBar.make(chapters: chapters, pieces: [], position: TextPosition(chapterIndex: 0, utf16Offset: 0))
        #expect(empty.parts == 0 && empty.firstChapter == nil && empty.position == 0)
        #expect(DownloadBar.make(chapters: [], pieces: [Piece(chapterIndex: 0, utf16Range: 0..<10)]) == .empty)
        let one = DownloadBar.make(chapters: [Chapter(index: 0, utf16Length: 400)], pieces: [Piece(chapterIndex: 0, utf16Range: 100..<300)])
        #expect(one.segments == [DownloadBar.Segment(lower: 0.25, upper: 0.75)])
        // Pieces outside the listed chapters (skipped front matter) are left out.
        let skipped = DownloadBar.make(chapters: Array(chapters.dropFirst()), pieces: [Piece(chapterIndex: 0, utf16Range: 0..<100)])
        #expect(skipped.parts == 0)
        // A position outside the chapters has no mark.
        #expect(DownloadBar.make(chapters: chapters, pieces: [], position: TextPosition(chapterIndex: 9, utf16Offset: 0)).position == nil)
    }
}
