import CoreModel
import Foundation

/// The book bar of a download (design-3 §8.5; the owner's "gray line representing the
/// entire book and blue shows the part of the buffer"): the whole book in listening order,
/// and the downloaded parts as fractions of it. One blue for every voice; the voices and
/// their shares are listed as text. Pure: recomputed on the download's stored events.
public struct DownloadBar: Sendable, Hashable {
    /// Gaps narrower than this share of the book are merged.
    public static let mergeGap = 0.002
    /// At most this many segments are drawn; the narrowest gaps are merged first.
    public static let maxSegments = 200

    /// A chapter of the book in listening order (front matter skipped or not, as the
    /// download's frozen choice says).
    public struct Chapter: Sendable, Hashable {
        public var index: Int
        public var utf16Length: Int

        public init(index: Int, utf16Length: Int) {
            self.index = index
            self.utf16Length = max(utf16Length, 0)
        }
    }

    /// A stored piece of the download, of any of its fingerprints.
    public struct Piece: Sendable, Hashable {
        public var chapterIndex: Int
        public var utf16Range: Range<Int>

        public init(chapterIndex: Int, utf16Range: Range<Int>) {
            self.chapterIndex = chapterIndex
            self.utf16Range = utf16Range
        }
    }

    /// A downloaded part, as fractions of the book: `lower..<upper` within 0...1.
    public struct Segment: Sendable, Hashable {
        public var lower: Double
        public var upper: Double

        public init(lower: Double, upper: Double) {
            self.lower = lower
            self.upper = upper
        }

        public var width: Double { upper - lower }
    }

    /// Merged, in book order.
    public var segments: [Segment]
    /// Where the listening position is, as a fraction; nil when it is outside the chapters.
    public var position: Double?
    /// The chapters the first and last segment start and end in, for the labels under the
    /// bar's ends and the accessibility value ("From 第十二章 to 第六十三章").
    public var firstChapter: Int?
    public var lastChapter: Int?

    public init(segments: [Segment], position: Double?, firstChapter: Int?, lastChapter: Int?) {
        self.segments = segments
        self.position = position
        self.firstChapter = firstChapter
        self.lastChapter = lastChapter
    }

    /// "In 3 parts" when more than one.
    public var parts: Int { segments.count }

    /// The downloaded share of the book.
    public var downloadedFraction: Double { segments.reduce(0) { $0 + $1.width } }

    public static let empty = DownloadBar(segments: [], position: nil, firstChapter: nil, lastChapter: nil)

    /// The bar of `pieces` over `chapters` (in listening order), with the listening
    /// `position` as a mark. Pieces in chapters not listed, and empty ones, are left out.
    public static func make(chapters: [Chapter], pieces: [Piece], position: TextPosition? = nil) -> DownloadBar {
        var startOf: [Int: Int] = [:]
        var lengthOf: [Int: Int] = [:]
        var total = 0
        for chapter in chapters where startOf[chapter.index] == nil {
            startOf[chapter.index] = total
            lengthOf[chapter.index] = chapter.utf16Length
            total += chapter.utf16Length
        }
        guard total > 0 else { return .empty }
        let book = Double(total)

        func fraction(chapter: Int, offset: Int) -> Double? {
            guard let start = startOf[chapter], let length = lengthOf[chapter] else { return nil }
            return Double(start + min(max(offset, 0), length)) / book
        }

        var raw: [(segment: Segment, first: Int, last: Int)] = []
        for piece in pieces {
            guard let lower = fraction(chapter: piece.chapterIndex, offset: piece.utf16Range.lowerBound),
                  let upper = fraction(chapter: piece.chapterIndex, offset: piece.utf16Range.upperBound),
                  upper > lower else { continue }
            raw.append((Segment(lower: lower, upper: upper), piece.chapterIndex, piece.chapterIndex))
        }
        raw.sort { ($0.segment.lower, $0.segment.upper) < ($1.segment.lower, $1.segment.upper) }

        var merged: [(segment: Segment, first: Int, last: Int)] = []
        for item in raw {
            if let last = merged.last, item.segment.lower - last.segment.upper < mergeGap {
                let upper = max(last.segment.upper, item.segment.upper)
                merged[merged.count - 1] = (
                    Segment(lower: last.segment.lower, upper: upper), last.first,
                    item.segment.upper >= last.segment.upper ? item.last : last.last)
            } else {
                merged.append(item)
            }
        }
        // Too many: merge across the narrowest gaps until it fits.
        while merged.count > maxSegments {
            var narrowest = 0
            var gap = Double.infinity
            for index in 0..<(merged.count - 1) {
                let width = merged[index + 1].segment.lower - merged[index].segment.upper
                if width < gap {
                    gap = width
                    narrowest = index
                }
            }
            let left = merged[narrowest]
            let right = merged[narrowest + 1]
            merged[narrowest] = (
                Segment(lower: left.segment.lower, upper: max(left.segment.upper, right.segment.upper)), left.first,
                right.last)
            merged.remove(at: narrowest + 1)
        }
        return DownloadBar(
            segments: merged.map(\.segment),
            position: position.flatMap { fraction(chapter: $0.chapterIndex, offset: $0.utf16Offset) },
            firstChapter: merged.first?.first, lastChapter: merged.last?.last)
    }
}
