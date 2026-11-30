import CoreGraphics
import CoreText

/// A coloured mark behind part of a page's text: the sentence being read aloud, a selection,
/// a search hit. With an underline colour it is also underlined, line by line: a mark that
/// does not rely on colour alone (Differentiate Without Colour, Increase Contrast), as a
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
// context.
extension PageFrame {
    /// Draws the whole page into `context`, whose coordinates are the page's (origin at the
    /// top left, y downwards, as in `UIView.draw(_:)`): the theme's colour, the theme's
    /// picture over it when there is one (filling the page, cropped to its shape), the
    /// highlights, then the text and its pictures: those of `pictures` (decoded, by
    /// `PagePicture.name`) that are given; a picture not given yet leaves its space empty.
    /// Text that does not fit (a line taller than the page) is cut off at the page's edges.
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

        // The column's own coordinates: origin at its bottom left, y upwards.
        context.translateBy(x: textRect.minX, y: textRect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        for (line, origin) in zip(ctLines, origins) {
            context.textPosition = origin
            CTLineDraw(line, context)
        }
        context.interpolationQuality = .high
        for (picture, rect) in zip(pictures, pictureRects) {
            if let bitmap = bitmaps[picture.name] { context.draw(bitmap, in: rect) }
        }
    }

    /// The picture scaled to cover `rect`, centred, upright in a y-down context.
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
