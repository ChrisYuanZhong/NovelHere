import CoreGraphics
import CoreText
import Foundation

/// A picture on a page, in page coordinates: where it is drawn and the book's resource it
/// is (`ChapterPicture.name`). Whoever draws the page decodes it.
public struct PagePicture: Hashable, Sendable {
    public let rect: CGRect
    public let name: String
}

/// One line of a page, in page coordinates (origin at the top left, y downward).
public struct PageLine: Hashable, Sendable {
    /// UTF-16 range in the chapter's display text.
    public let range: Range<Int>
    /// From the line's ascent to its descent, as wide as its glyphs.
    public let rect: CGRect
    /// The baseline's y.
    public let baseline: CGFloat
}

/// A page set for showing: its lines and pictures, where they are, and how to draw them
/// (PLAN 4.5 "highlight rects from `CTLine` offsets"). Made from a `Page` of a `Pagination`
/// on the thread that uses it (the main actor in the app): it holds CoreText layout objects,
/// which are used on one thread at a time.
///
/// It lays out only the page's own text, with up to `leadingContext` characters before it
/// when the page begins inside a paragraph (so its first line is not taken for a
/// paragraph's first) and a little after it (so its last line is justified as a line
/// inside a paragraph is): the same lines the paginator found, at a fraction of the cost
/// of the whole chapter's layout.
///
/// Justification is capped: a line CoreText would spread by more than
/// `maximumJustification` em between each two characters, because what follows cannot
/// start a line (a run of digits, a character kept with the …… after it), is left ragged at
/// its natural spacing instead of letter-spaced across the column. The lines break where
/// they did, so the pages stay the paginator's.
public final class PageFrame {
    public let page: Page
    public let pageSize: CGSize
    /// Where the text goes (`PageSpec.textRect`).
    public let textRect: CGRect
    /// The page's lines, top to bottom.
    public let lines: [PageLine]

    let text: ChapterText
    let ctLines: [CTLine]
    /// Line origins in the text column's own coordinates (origin at its bottom left, y
    /// upward, as CoreText has them).
    let origins: [CGPoint]
    /// The chapter offset of the laid-out string's first character.
    let stringStart: Int
    /// The pictures on the page, in page coordinates, top to bottom.
    public let pictures: [PagePicture]
    /// The same rects in the column's own coordinates, for drawing.
    let pictureRects: [CGRect]
    /// How much of their insets the book's blocks keep in this frame's column
    /// (`ChapterText.blockScale(columnWidth:)`): their text and their shapes alike.
    let blockScale: CGFloat
    /// The book's colors fitted to the marks drawn on this frame (`color(_:onMark:)`).
    var markColors: [MarkColorKey: CGColor] = [:]

    /// The height of the column a page that does not fit (one line taller than the page) is
    /// laid out in; it is drawn cut off.
    static let overflowHeight: CGFloat = 100_000
    /// Characters after the page laid out with it.
    static let trailingContext = 64
    /// Characters before the page laid out with it, when it begins inside a paragraph.
    static let leadingContext = 16
    /// The most space justification adds between two characters, in em of the body font.
    static let maximumJustification: CGFloat = 0.15

    public init(text: ChapterText, page: Page, spec: PageSpec) {
        self.text = text
        self.page = page
        pageSize = spec.size
        textRect = spec.textRect
        let column = textRect.size
        let units = text.string.string as NSString

        // A paragraph's start, or a few characters into the paragraph before the page;
        // never half a surrogate pair either way.
        var start = max(text.paragraphs.start(containing: page.range.lowerBound), page.range.lowerBound - Self.leadingContext)
        if start > 0, start < units.length, UTF16.isTrailSurrogate(units.character(at: start)) { start -= 1 }
        let paragraphEnd = text.paragraphs.end(containing: max(page.range.upperBound - 1, page.range.lowerBound))
        var end = min(max(paragraphEnd, page.range.upperBound), page.range.upperBound + Self.trailingContext, units.length)
        if end < units.length, end > 0, UTF16.isLeadSurrogate(units.character(at: end - 1)) { end += 1 }
        stringStart = start

        let string = NSMutableAttributedString(attributedString: text.string.attributedSubstring(from: NSRange(start..<end)))
        blockScale = text.blockScale(columnWidth: column.width)
        text.scaleBlockInsets(in: string, from: start, scale: blockScale)
        ImageRun.addRuns(for: text.attachments, in: start..<end, to: string, column: column, style: text.style)
        let framesetter = CTFramesetterCreateWithAttributedString(string)
        let range = CFRange(location: page.range.lowerBound - start, length: page.range.count)
        var frame = CTFramesetterCreateFrame(
            framesetter, range, CGPath(rect: CGRect(origin: .zero, size: column), transform: nil), nil)
        var lift: CGFloat = 0
        if CTFrameGetVisibleStringRange(frame).length < page.range.count {
            let tall = CGRect(x: 0, y: 0, width: column.width, height: Self.overflowHeight)
            frame = CTFramesetterCreateFrame(framesetter, range, CGPath(rect: tall, transform: nil), nil)
            lift = Self.overflowHeight - column.height
        }
        let typesetter = CTFramesetterGetTypesetter(framesetter)
        let laidOut = (CTFrameGetLines(frame) as? [CTLine] ?? []).map { line in
            (line: line, capped: Self.capped(line, typesetter: typesetter, em: CTFontGetSize(text.style.body)))
        }
        let ctLines = laidOut.map(\.capped)
        var origins = [CGPoint](repeating: .zero, count: ctLines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        origins = origins.map { CGPoint(x: $0.x, y: $0.y - lift) }
        if text.style.isRightToLeft {
            // A right-to-left line left at its natural spacing ends where the justified line's
            // glyphs end, on the right. Its trailing spaces are on its left, so all of its
            // width goes before that edge.
            for (index, pair) in laidOut.enumerated() where pair.capped !== pair.line {
                let natural = CGFloat(CTLineGetTypographicBounds(pair.capped, nil, nil, nil))
                origins[index].x += Self.visibleWidth(of: pair.line) - natural
            }
        }
        if text.style.isRightToLeft, !text.blocks.isEmpty {
            origins = Self.placedFromTheTrailingInset(origins, of: ctLines, in: string)
        }
        if page.isImagePage { origins = Self.centered(origins, of: ctLines, in: column) }
        self.ctLines = ctLines
        self.origins = origins

        var lines: [PageLine] = []
        var pictures: [PagePicture] = []
        var pictureRects: [CGRect] = []
        for (line, origin) in zip(ctLines, origins) {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            let lineRange = CTLineGetStringRange(line)
            let baseline = textRect.minY + column.height - origin.y
            lines.append(
                PageLine(
                    range: (start + lineRange.location)..<(start + lineRange.location + lineRange.length),
                    rect: CGRect(x: textRect.minX + origin.x, y: baseline - ascent, width: width, height: ascent + descent),
                    baseline: baseline))
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
                guard let image = attributes[.readerLayoutImage] as? LayoutImage else { continue }
                let location = CTRunGetStringRange(run).location
                let size = ImageRun.size(of: image, column: column, style: text.style)
                let x = origin.x + CTLineGetOffsetForStringIndex(line, location, nil)
                let rect = CGRect(x: x, y: origin.y, width: size.width, height: size.height)
                pictureRects.append(rect)
                pictures.append(
                    PagePicture(
                        rect: CGRect(x: textRect.minX + x, y: textRect.maxY - rect.maxY, width: size.width, height: size.height),
                        name: image.picture.name))
            }
        }
        self.lines = lines
        self.pictures = pictures
        self.pictureRects = pictureRects
    }

    /// The line as laid out, or at its natural spacing when justification spreads it by
    /// more than `maximumJustification` em between characters.
    private static func capped(_ line: CTLine, typesetter: CTTypesetter, em: CGFloat) -> CTLine {
        let range = CTLineGetStringRange(line)
        let natural = CTTypesetterCreateLine(typesetter, range)
        let spread = visibleWidth(of: line) - visibleWidth(of: natural)
        let gaps = max(CTLineGetGlyphCount(natural) - 1, 1)
        return spread > CGFloat(gaps) * em * maximumJustification ? natural : line
    }

    /// A line's width without the spaces it ends with.
    private static func visibleWidth(of line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
    }

    /// The text range the page's lines show (the page's range, once laid out).
    public var visibleRange: Range<Int> {
        guard let first = lines.first, let last = lines.last else { return page.range.lowerBound..<page.range.lowerBound }
        return first.range.lowerBound..<last.range.upperBound
    }

    /// How far CoreText sets a line of a right-to-left paragraph with a tail indent (0 or
    /// negative, from the trailing edge: the left) left of where that indent puts it, per
    /// point of the indent. It sets the line's left end at the indent's value, not its
    /// distance from the left, so twice the indent too far left: out of the box it is inset
    /// in, and the column. Measured once rather than assumed, in case CoreText changes.
    static let rightToLeftTailDrift: CGFloat = {
        let style = PlatformMutableParagraphStyle()
        style.baseWritingDirection = .rightToLeft
        style.alignment = .natural
        let indent: CGFloat = 10
        style.tailIndent = -indent
        // A Hebrew letter, in CoreText's default font: right-to-left, so the line sits
        // against the right edge.
        let string = NSAttributedString(string: "\u{05D0}", attributes: [.paragraphStyle: style])
        let width: CGFloat = 100
        let frame = CTFramesetterCreateFrame(
            CTFramesetterCreateWithAttributedString(string), CFRange(location: 0, length: 0),
            CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 100), transform: nil), nil)
        guard let line = (CTFrameGetLines(frame) as? [CTLine])?.first else { return 0 }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin)
        let right = origin.x + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        return ((width - right) / indent).rounded()
    }()

    /// The lines of right-to-left paragraphs with a tail indent (a box's in a right-to-left
    /// book: `BookFormatting` sets those paragraphs' direction) moved to where the indent
    /// puts them (`rightToLeftTailDrift`). Their width is CoreText's, so the lines break as
    /// the paginator's do.
    private static func placedFromTheTrailingInset(
        _ origins: [CGPoint], of lines: [CTLine], in string: NSAttributedString
    ) -> [CGPoint] {
        let drift = rightToLeftTailDrift
        guard drift != 0 else { return origins }
        return zip(lines, origins).map { line, origin in
            let start = CTLineGetStringRange(line).location
            guard start < string.length,
                let style = string.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? PlatformParagraphStyle,
                style.baseWritingDirection == .rightToLeft, style.tailIndent < 0
            else { return origin }
            return CGPoint(x: origin.x - style.tailIndent * drift, y: origin.y)
        }
    }

    /// A picture page's lines moved down so they sit in the middle of the column.
    private static func centered(_ origins: [CGPoint], of lines: [CTLine], in column: CGSize) -> [CGPoint] {
        guard let firstLine = lines.first, let lastLine = lines.last, let first = origins.first,
            let last = origins.last
        else { return origins }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        CTLineGetTypographicBounds(firstLine, &ascent, nil, nil)
        CTLineGetTypographicBounds(lastLine, nil, &descent, nil)
        let top = first.y + ascent
        let used = top - (last.y - descent)
        let drop = max(((column.height - used) / 2).rounded(.down) - (column.height - top), 0)
        return origins.map { CGPoint(x: $0.x, y: $0.y - drop) }
    }
}
