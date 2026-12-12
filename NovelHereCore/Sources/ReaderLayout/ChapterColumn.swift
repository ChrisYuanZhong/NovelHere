import CoreGraphics

/// One line of a chapter's column (`ChapterColumn`), in column coordinates (y downward).
public struct ColumnLine: Hashable, Sendable {
    /// UTF-16 range in the chapter's display text.
    public let range: Range<Int>
    /// The top of the line's ascent.
    public let top: CGFloat
    /// The bottom of the line's descent.
    public let bottom: CGFloat
    public let baseline: CGFloat

    public init(range: Range<Int>, top: CGFloat, bottom: CGFloat, baseline: CGFloat) {
        self.range = range
        self.top = top
        self.bottom = bottom
        self.baseline = baseline
    }
}

/// A run of a column's lines drawn as one piece (`ColumnSlice`), and the band of the column
/// it covers. Computed by `ChapterColumn.slices(overlapping:height:)`.
public struct ColumnSliceRange: Hashable, Sendable {
    /// k: the slice holds the lines whose top is in [k·h, (k+1)·h) for the slice height h.
    /// A run of k with no line top in it (under a tall picture) has no slice.
    public let index: Int
    /// Indices into the lines of the column it was computed from.
    public let lines: Range<Int>
    /// Column coordinates, whole points: from halfway between the line above and its first
    /// line to halfway between its last line and the line below, so the bands of neighbor
    /// slices share their edge exactly and together tile the column without gap or overlap.
    /// At a chapter's ends `ChapterColumn.startReach` or `endReach` beyond the line, and
    /// where the neighbor line is not laid out yet half a line spacing, rounded outward.
    public let band: Range<CGFloat>
    /// Both neighbor lines are known, or the slice ends the chapter on that side: its lines
    /// and band never change again as the column grows. A slice that is not final is made
    /// again when the column reaches past it.
    public let isFinal: Bool
}

/// A chapter set as one tall column at the page's text width (PLAN 4.5 Scroll and Scroll
/// (Infinite)), as far as it is laid out: `ColumnLayoutEngine` lays it out from an anchor
/// outward, so a partial column is a run of whole paragraphs around the anchor, and a
/// complete one covers the chapter.
///
/// Its lines break where the pages' do, at the same width and with the same pictures'
/// sizes, so switching between paging and scrolling never rewraps the text.
///
/// Column coordinates: y increases downward and y = 0 is the top of the first line of the
/// paragraph that holds the anchor the column was laid out around. Only differences
/// matter: the column of the same text from another anchor differs by a constant. A line
/// keeps its y while the column grows.
public struct ChapterColumn: Hashable, Sendable {
    /// In text order, contiguous: each begins where the one before it ends.
    public let lines: [ColumnLine]
    /// The UTF-16 length of the chapter.
    public let chapterLength: Int
    /// The text's line spacing: a chapter's first and last slices reach at least half of it
    /// beyond its first and last lines, as a page's first and last lines' bands do
    /// (`PageFrame.offset(at:)`).
    public let lineSpacing: CGFloat
    /// What the text leaves between a body paragraph's last line and the next paragraph's
    /// first (from the descent's bottom to the ascent's top), within a point: where a chapter
    /// that runs on from this one (a TXT part) goes below it, as if it were the next
    /// paragraph.
    public let paragraphGap: CGFloat
    /// How far the chapter's first slice reaches above its first line, and its last slice
    /// below its last line: half the line spacing, or more where something is drawn beyond
    /// the line (a box of the book's around it, `ChapterText.boxReach`), so it is drawn whole.
    public let startReach: CGFloat
    public let endReach: CGFloat

    /// - Parameters:
    ///   - startReach, endReach: what is drawn beyond the chapter's first and last lines;
    ///     the slices reach at least half the line spacing beyond them.
    public init(
        lines: [ColumnLine], chapterLength: Int, lineSpacing: CGFloat = 0, paragraphGap: CGFloat = 0,
        startReach: CGFloat = 0, endReach: CGFloat = 0
    ) {
        self.lines = lines
        self.chapterLength = chapterLength
        self.lineSpacing = lineSpacing
        self.paragraphGap = paragraphGap
        self.startReach = max(lineSpacing / 2, startReach)
        self.endReach = max(lineSpacing / 2, endReach)
    }

    /// The first line starts the chapter (or the chapter is empty).
    public var reachesStart: Bool {
        lines.first.map { $0.range.lowerBound == 0 } ?? (chapterLength == 0)
    }

    /// The last line ends the chapter (or the chapter is empty).
    public var reachesEnd: Bool {
        lines.last.map { $0.range.upperBound == chapterLength } ?? (chapterLength == 0)
    }

    public var isComplete: Bool { reachesStart && reachesEnd }

    /// The first line's top; 0 without lines.
    public var top: CGFloat { lines.first?.top ?? 0 }

    /// The last line's bottom; 0 without lines.
    public var bottom: CGFloat { lines.last?.bottom ?? 0 }

    /// The line that shows `utf16Offset`. An offset outside the chapter is taken to its
    /// nearest end, so a stored position past a shortened text lands on the last line. Nil
    /// while that line is not laid out yet.
    public func lineIndex(containing utf16Offset: Int) -> Int? {
        guard let first = lines.first, let last = lines.last else { return nil }
        let offset = min(max(utf16Offset, 0), chapterLength)
        if offset == chapterLength, last.range.upperBound == chapterLength { return lines.count - 1 }
        guard offset >= first.range.lowerBound, offset < last.range.upperBound else { return nil }
        // The first line that ends after the offset.
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].range.upperBound <= offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The first line whose top is at or below `y`; nil when every line's top is above it.
    public func firstLine(atOrBelow y: CGFloat) -> Int? {
        var low = 0
        var high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].top < y { low = middle + 1 } else { high = middle }
        }
        return low < lines.count ? low : nil
    }

    /// The slices of `height` whose bands meet `band` (column coordinates), top to bottom.
    public func slices(overlapping band: Range<CGFloat>, height: CGFloat) -> [ColumnSliceRange] {
        guard !lines.isEmpty, height > 0, !band.isEmpty else { return [] }
        // A band's edges are rounded by at most half a point, so no slice before the one
        // holding the last line whose top is a point above the band reaches into it.
        let below = firstLine(atOrBelow: band.lowerBound - 1) ?? lines.count
        var start = firstLineOfSlice(holding: max(below - 1, 0), height: height)
        var slices: [ColumnSliceRange] = []
        while start < lines.count {
            let slice = self.slice(from: start, height: height)
            if slice.band.lowerBound >= band.upperBound { break }
            if slice.band.overlaps(band) { slices.append(slice) }
            start = slice.lines.upperBound
        }
        return slices
    }

    /// The index of the slice of `height` a line whose top is at `y` belongs to.
    private static func sliceIndex(of y: CGFloat, height: CGFloat) -> Int {
        Int((y / height).rounded(.down))
    }

    private func firstLineOfSlice(holding line: Int, height: CGFloat) -> Int {
        let index = Self.sliceIndex(of: lines[line].top, height: height)
        return min(firstLine(atOrBelow: CGFloat(index) * height) ?? line, line)
    }

    /// The slice whose first line is `start`.
    private func slice(from start: Int, height: CGFloat) -> ColumnSliceRange {
        let index = Self.sliceIndex(of: lines[start].top, height: height)
        let end = max(firstLine(atOrBelow: CGFloat(index + 1) * height) ?? lines.count, start + 1)
        let lower = start > 0
            ? Self.middle(lines[start - 1].bottom, lines[start].top)
            : (lines[start].top - (reachesStart ? startReach : lineSpacing / 2)).rounded(.down)
        let upper = end < lines.count
            ? Self.middle(lines[end - 1].bottom, lines[end].top)
            : (lines[end - 1].bottom + (reachesEnd ? endReach : lineSpacing / 2)).rounded(.up)
        return ColumnSliceRange(
            index: index, lines: start..<end, band: lower..<max(upper, lower),
            isFinal: (start > 0 || reachesStart) && (end < lines.count || reachesEnd))
    }

    /// Halfway across the gap between two lines, to the nearest whole point.
    private static func middle(_ bottom: CGFloat, _ top: CGFloat) -> CGFloat {
        ((bottom + top) / 2).rounded()
    }
}
