import CoreGraphics
import CoreText

/// A colored mark behind part of a page's text: the sentence being read aloud, a selection,
/// a search hit. With an underline color it is also underlined, line by line: a mark that
/// does not rely on color alone (Differentiate Without Color, Increase Contrast), as a
/// light theme's yellow is hardly lighter or darker than its page.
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

// Drawing a page for the app's page view: what `UIView.draw(_:)` calls with the view's
// context. The scrolling reader's slices draw its text alone (`drawText`).
extension PageFrame {
    /// Draws the whole page into `context`, whose coordinates are the page's (origin at the
    /// top left, y downward, as in `UIView.draw(_:)`): the theme's color, the theme's
    /// picture over it when there is one (filling the page, cropped to its shape), the
    /// book's set-off blocks, the highlights, then the text and its pictures: those of
    /// `pictures` (decoded, by `PagePicture.name`) that are given; a picture not given yet
    /// leaves its space empty. Text that does not fit (a line taller than the page) is cut
    /// off at the page's edges.
    public func draw(
        in context: CGContext, backgroundImage: CGImage? = nil, highlights: [PageHighlight] = [],
        pictures bitmaps: [String: CGImage] = [:]
    ) {
        let bounds = CGRect(origin: .zero, size: pageSize)
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        context.setFillColor(text.backgroundColor)
        context.fill(bounds)
        if let backgroundImage { drawFilling(backgroundImage, in: bounds, context: context) }
        drawText(in: context, highlights: highlights, pictures: bitmaps)
    }

    /// Draws the book's blocks (`drawBlocks`), the highlights, the text, its strikethroughs
    /// and its pictures into `context`, in the page's coordinates, over whatever is there:
    /// `draw` without the theme's color and picture. The scrolling reader's slices
    /// (`ColumnSlice`) draw this way over a backdrop that stays put while the text moves,
    /// with blocks `reachingBeyond` the frame's lines.
    func drawText(
        in context: CGContext, highlights: [PageHighlight], pictures bitmaps: [String: CGImage],
        blocksReachingBeyond: Bool = false
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        // Under the marks: the sentence read aloud, paused or not, shows over a box.
        drawBlocks(in: context, reachingBeyond: blocksReachingBeyond)
        for highlight in highlights {
            let rects = highlightRects(for: highlight.range)
            context.setFillColor(highlight.color)
            context.fill(rects)
            if let underline = highlight.underline {
                let thickness = PageHighlight.underlineThickness
                context.setFillColor(underline)
                context.fill(rects.map { CGRect(x: $0.minX, y: $0.maxY - thickness, width: $0.width, height: thickness) })
            }
        }

        // The column's own coordinates: origin at its bottom left, y upward.
        context.translateBy(x: textRect.minX, y: textRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        for (line, origin) in zip(ctLines, origins) {
            context.textPosition = origin
            CTLineDraw(line, context)
        }
        drawStrikethroughs(in: context)
        context.interpolationQuality = .high
        for (picture, rect) in zip(pictures, pictureRects) {
            if let bitmap = bitmaps[picture.name] { context.draw(bitmap, in: rect) }
        }
    }

    /// The picture scaled to cover `rect`, centered, upright in a y-down context.
    private func drawFilling(_ image: CGImage, in rect: CGRect, context: CGContext) {
        guard image.width > 0, image.height > 0 else { return }
        let scale = max(rect.width / CGFloat(image.width), rect.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        let filled = CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        context.saveGState()
        context.translateBy(x: 0, y: rect.maxY + rect.minY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .high
        context.draw(image, in: filled)
        context.restoreGState()
    }
}
