import CoreGraphics
import CoreText

/// A colored mark behind part of a page's text: the sentence being read aloud, a selection,
/// a search hit. With an underline color it is also underlined, line by line: a mark that
/// does not rely on color alone (Differentiate Without Color, Increase Contrast), as a
/// light theme's yellow is hardly lighter or darker than its page.
///
/// The color is opaque, as the theme's marks are (`ReaderPalette.textMarks`): the book's
/// colors under it are fitted to it alone (`PageFrame.redrawBookColors`).
public struct PageHighlight: Sendable {
    public var range: Range<Int>
    public var color: CGColor
    public var underline: CGColor?

    /// How thick an underline is, in points.
    public static let underlineThickness: CGFloat = 2

    public init(range: Range<Int>, color: CGColor, underline: CGColor? = nil) {
        self.range = range
        self.color = color
        self.underline = underline
    }
}

// Drawing a page for the app's page view, which shows it as a bitmap (`image`). The scrolling
// reader's slices draw its text alone (`drawText`).
extension PageFrame {
    /// The whole page as an opaque bitmap at `scale` (`draw`): what the page view shows, made
    /// off the main thread for a page made ahead. In Display P3 when the screen shows it
    /// (`wideColor`) and a picture on the page or behind it has colors sRGB does not; else in
    /// sRGB, as the theme's colors are. Nil when there is no memory for it.
    public func image(
        scale: CGFloat, wideColor: Bool, backdrop: PageBackdrop? = nil, highlights: [PageHighlight] = [],
        pictures bitmaps: [String: CGImage] = [:]
    ) -> CGImage? {
        let isWide = wideColor
            && (backdrop?.isWide == true
                || pictures.contains { bitmaps[$0.name]?.colorSpace?.isWideGamutRGB == true })
        guard let context = PageBitmap(size: pageSize, scale: scale, isWide: isWide, isOpaque: true)?.context else {
            return nil
        }
        // The pixels a page of a fractional size only partly covers are the page's color too.
        context.setFillColor(text.backgroundColor)
        context.fill(CGRect(x: 0, y: 0, width: pageSize.width + 1, height: pageSize.height + 1))
        draw(in: context, backdrop: backdrop, highlights: highlights, pictures: bitmaps)
        return context.makeImage()
    }

    /// Draws the whole page into `context`, whose coordinates are the page's (origin at the
    /// top left, y downward, as in `UIView.draw(_:)`): the theme's color, the theme's
    /// picture over it when there is one (filling the page, cropped to its shape), the
    /// book's set-off blocks, the highlights, then the text and its pictures: those of
    /// `pictures` (decoded, by `PagePicture.name`) that are given; a picture not given yet
    /// leaves its space empty. Text that does not fit (a line taller than the page) is cut
    /// off at the page's edges.
    public func draw(
        in context: CGContext, backdrop: PageBackdrop? = nil, highlights: [PageHighlight] = [],
        pictures bitmaps: [String: CGImage] = [:]
    ) {
        let bounds = CGRect(origin: .zero, size: pageSize)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        context.setFillColor(text.backgroundColor)
        context.fill(bounds)
        backdrop?.draw(over: pageSize, in: context)
        drawText(in: context, highlights: highlights, pictures: bitmaps)
    }

    /// Draws the book's blocks (`drawBlocks`), the highlights, the text, its strikethroughs
    /// and its pictures into `context`, in the page's coordinates, over whatever is there:
    /// `draw` without the theme's color and picture. The scrolling reader's slices
    /// (`ColumnSlice`) draw this way over a backdrop that stays put while the text moves,
    /// with blocks `reachingBeyond` the frame's lines. The text under a mark that covers some
    /// of the book's colors is drawn again over it, those colors fitted to the mark
    /// (`redrawBookColors`).
    func drawText(
        in context: CGContext, highlights: [PageHighlight], pictures bitmaps: [String: CGImage],
        blocksReachingBeyond: Bool = false
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        // Under the marks: the sentence read aloud, paused or not, shows over a box.
        drawBlocks(in: context, reachingBeyond: blocksReachingBeyond)
        let marks = highlights.map { PlacedMark(highlight: $0, rects: highlightRects(for: $0.range)) }
        for mark in marks { mark.fill(in: context) }

        context.saveGState()
        moveToColumn(context)
        for (line, origin) in zip(ctLines, origins) {
            context.textPosition = origin
            CTLineDraw(line, context)
        }
        drawStrikethroughs(in: context)
        context.restoreGState()
        redrawBookColors(on: marks, in: context)

        moveToColumn(context)
        context.interpolationQuality = .high
        for (picture, rect) in zip(pictures, pictureRects) {
            if let bitmap = bitmaps[picture.name] { context.draw(bitmap, in: rect) }
        }
    }

    /// Moves `context` from the page's coordinates to the column's own: origin at its bottom
    /// left, y upward, as CoreText draws lines.
    func moveToColumn(_ context: CGContext) {
        context.translateBy(x: textRect.minX, y: textRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
    }
}
