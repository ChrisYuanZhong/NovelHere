import CoreGraphics
import Foundation

/// One slice of a chapter's column set for showing (PLAN 4.5 Scroll and Scroll (Infinite)):
/// the lines of a `ColumnSliceRange`, where they are in the slice, and how to draw them.
/// The scrolling reader tiles its text with these, a few hundred points each, so only the
/// slices on screen are laid out, drawn and hold pictures.
///
/// It is a `PageFrame` of the slice's lines plus one neighbor line either side, laid out
/// with the page's own spec, so its lines, justification, pictures, highlights and hit
/// testing are exactly a page's. The frame is moved so that its lines sit where the column
/// has them, less the band's top: CoreText's own placement of a frame's first line drops
/// out. The neighbor lines are drawn too, cut off at the slice's edges, so glyphs and marks
/// that reach across a seam are whole.
///
/// It draws the text alone over a transparent background: the theme's color and picture are
/// a backdrop behind the scrolling text.
///
/// Made and used on one thread at a time (the main actor in the app), as `PageFrame` is.
public final class ColumnSlice {
    public let slice: ColumnSliceRange
    /// The page's width and the band's height.
    public let size: CGSize
    /// The slice's own lines, in slice coordinates (origin at the band's top left, y
    /// downward).
    public let lines: [PageLine]
    /// The pictures that meet the slice, in slice coordinates.
    public let pictures: [PagePicture]

    let frame: PageFrame
    /// What moves the frame's page coordinates to the slice's: added to y.
    let shift: CGFloat
    /// The text of the slice's own lines.
    let span: Range<Int>

    /// - Parameters:
    ///   - column: the column `slice` was computed from (`ChapterColumn.slices`), whose
    ///     lines it indexes.
    ///   - spec: the page spec the column was laid out for, so pictures take the pages'
    ///     sizes.
    public init(text: ChapterText, column: ChapterColumn, slice: ColumnSliceRange, spec: PageSpec) {
        let first = column.lines[slice.lines.lowerBound]
        let above = column.lines[max(slice.lines.lowerBound - 1, 0)]
        let below = column.lines[min(slice.lines.upperBound, column.lines.count - 1)]
        let span = first.range.lowerBound..<column.lines[slice.lines.upperBound - 1].range.upperBound
        let frame = PageFrame(text: text, page: Page(range: above.range.lowerBound..<below.range.upperBound), spec: spec)
        let laidOut = frame.lines.first { $0.range.lowerBound == first.range.lowerBound }
        let shift = first.baseline - slice.band.lowerBound - (laidOut?.baseline ?? first.baseline)
        let size = CGSize(width: spec.size.width, height: slice.band.upperBound - slice.band.lowerBound)
        self.slice = slice
        self.size = size
        self.frame = frame
        self.shift = shift
        self.span = span
        lines = frame.lines
            .filter { span.lowerBound <= $0.range.lowerBound && $0.range.upperBound <= span.upperBound }
            .map { PageLine(range: $0.range, rect: $0.rect.offsetBy(dx: 0, dy: shift), baseline: $0.baseline + shift) }
        let bounds = CGRect(origin: .zero, size: size)
        pictures = frame.pictures
            .map { PagePicture(rect: $0.rect.offsetBy(dx: 0, dy: shift), name: $0.name) }
            .filter { $0.rect.intersects(bounds) }
    }

    /// Draws the book's set-off blocks, the highlights, the text and its pictures into
    /// `context`, whose coordinates are the slice's (origin at the top left, y downward, as
    /// in `UIView.draw(_:)`), cut off at the slice's edges; nothing else, so what is under
    /// the slice shows between the glyphs. A block that goes on into the neighbor slice is
    /// drawn to the edge, so the two meet without a seam. `pictures` are the decoded pictures by `PagePicture.name`; one not given yet
    /// leaves its space empty.
    public func draw(in context: CGContext, highlights: [PageHighlight], pictures: [String: CGImage]) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: shift)
        frame.drawText(in: context, highlights: highlights, pictures: pictures, blocksReachingBeyond: true)
    }

    /// One rect per line of the slice's own that the range touches, in slice coordinates,
    /// as `PageFrame.highlightRects(for:)` makes them; empty when the range is not in the
    /// slice. A range across a seam has its rects split between the two slices.
    public func highlightRects(for range: Range<Int>) -> [CGRect] {
        let own = range.clamped(to: span)
        guard !own.isEmpty else { return [] }
        return frame.highlightRects(for: own).map { $0.offsetBy(dx: 0, dy: shift) }
    }

    /// The UTF-16 offset of the character under `point` (slice coordinates), as
    /// `PageFrame.offset(at:)` finds it.
    public func offset(at point: CGPoint) -> Int? {
        frame.offset(at: CGPoint(x: point.x, y: point.y - shift))
    }
}
