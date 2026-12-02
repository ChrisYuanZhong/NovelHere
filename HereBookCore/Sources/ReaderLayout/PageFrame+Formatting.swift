import CoreGraphics
import CoreText
import Foundation

/// A block's part on a page or a slice (`BlockDecoration`), in page coordinates: what is
/// drawn and where.
struct BlockShape {
    enum Paint {
        case rule(CGColor)
        case box(fill: CGColor, frame: CGColor?)
    }

    let paint: Paint
    /// Where it shows: the drawing is cut off at it.
    let visible: CGRect
    /// The rule, or the box's rounded rect. Where the block goes on past the frame's lines,
    /// the box's rect reaches past `visible`, so its rounded corners and frame's edge there
    /// are cut off: the box reads as going on.
    let shape: CGRect
    let cornerRadius: CGFloat
}

// The book's formatting that CoreText does not draw (decision 70): the set-off blocks'
// rules and boxes, behind everything else of the text, and strikethrough lines, over the
// glyphs. Both are worked out from the frame's own lines, so a page and a slice draw them
// where their lines are.
extension PageFrame {
    /// The blocks' parts on this frame, in text order (an enclosing block before the blocks
    /// in it). A block that goes on before or after the frame's lines is drawn to them on a
    /// page; with `reachingBeyond` (a slice, cut off at its band) it reaches past them, so
    /// it meets the neighbor slice's part without a seam. Their offsets from the column's
    /// edges, and a quotation's rule, take the column's `blockScale`, as their text does.
    func blockShapes(reachingBeyond: Bool) -> [BlockShape] {
        guard !text.blocks.isEmpty, let first = lines.first, let last = lines.last else { return [] }
        let shown = first.range.lowerBound..<last.range.upperBound
        let style = text.style
        let scale = blockScale
        let far = max(pageSize.height, textRect.height)
        var shapes: [BlockShape] = []
        for block in text.blocks {
            if block.range.lowerBound >= shown.upperBound { break }
            guard block.range.overlaps(shown),
                let top = lines.firstIndex(where: { $0.range.overlaps(block.range) }),
                let bottom = lines.lastIndex(where: { $0.range.overlaps(block.range) })
            else { continue }
            let startsHere = block.range.lowerBound >= lines[top].range.lowerBound
            let endsHere = block.range.upperBound <= lines[bottom].range.upperBound
            let reachUp: CGFloat = !startsHere && reachingBeyond ? far : 0
            let reachDown: CGFloat = !endsHere && reachingBeyond ? far : 0
            switch block.kind {
            case .quote(let rule):
                let width = style.quoteRuleWidth * scale
                let offset = (block.leadingOffset + style.quoteRuleOffset) * scale
                let x = style.isRightToLeft ? textRect.maxX - offset - width : textRect.minX + offset
                let minY = lines[top].rect.minY - reachUp
                let rect = CGRect(x: x, y: minY, width: width, height: lines[bottom].rect.maxY + reachDown - minY)
                shapes.append(BlockShape(paint: .rule(rule), visible: rect, shape: rect, cornerRadius: 0))
            case .box(let fill, let frame):
                let (leading, trailing) = (block.leadingOffset * scale, block.trailingOffset * scale)
                let minX = textRect.minX + (style.isRightToLeft ? trailing : leading)
                let maxX = textRect.maxX - (style.isRightToLeft ? leading : trailing)
                guard maxX > minX else { continue }
                let minY = lines[top].rect.minY - style.boxPadding - reachUp
                var maxY = lines[bottom].rect.maxY + style.boxPadding + reachDown
                // On a page, kept clear of the footer below the text (`PageSpec.insets`).
                if !reachingBeyond { maxY = min(maxY, textRect.maxY + style.boxPadding / 2) }
                let visible = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                let radius = min(style.boxCornerRadius, visible.width / 2)
                let past = radius + TextStyle.boxFrameWidth * 2
                let shapeTop = startsHere ? minY : minY - past
                let shapeBottom = endsHere ? maxY : maxY + past
                let shape = CGRect(x: minX, y: shapeTop, width: maxX - minX, height: shapeBottom - shapeTop)
                shapes.append(
                    BlockShape(paint: .box(fill: fill, frame: frame), visible: visible, shape: shape, cornerRadius: radius))
            }
        }
        return shapes
    }

    /// Draws the blocks' rules and boxes into `context`, in page coordinates.
    func drawBlocks(in context: CGContext, reachingBeyond: Bool) {
        for block in blockShapes(reachingBeyond: reachingBeyond) {
            context.saveGState()
            context.clip(to: block.visible)
            switch block.paint {
            case .rule(let color):
                context.setFillColor(color)
                context.fill(block.shape)
            case .box(let fill, let frame):
                context.addPath(Self.roundedRect(block.shape, radius: block.cornerRadius))
                context.setFillColor(fill)
                context.fillPath()
                if let frame {
                    let width = TextStyle.boxFrameWidth
                    let inner = block.shape.insetBy(dx: width / 2, dy: width / 2)
                    context.addPath(Self.roundedRect(inner, radius: block.cornerRadius - width / 2))
                    context.setStrokeColor(frame)
                    context.setLineWidth(width)
                    context.strokePath()
                }
            }
            context.restoreGState()
        }
    }

    /// A rounded rect whose radius fits it (CoreGraphics asks no more than half its sides).
    private static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        guard rect.width > 0, rect.height > 0 else { return CGPath(rect: .zero, transform: nil) }
        let fitting = max(min(radius, rect.width / 2, rect.height / 2), 0)
        return CGPath(roundedRect: rect, cornerWidth: fitting, cornerHeight: fitting, transform: nil)
    }

    /// Draws the book's strikethroughs (`readerStrikethrough`) through the glyphs, in the
    /// column's own coordinates (y upward, as `drawText` draws the lines): a line across each
    /// struck run at about the middle of its capitals (and of Han characters), in its font's
    /// underline thickness and its text color (or the color `recolored` gives for the run's
    /// attributes), raised or lowered with a super- or subscript. A space hanging past the
    /// line's end is not struck.
    func drawStrikethroughs(
        in context: CGContext, recolored: ([NSAttributedString.Key: Any]) -> CGColor? = { _ in nil }
    ) {
        guard !text.strikethroughs.isEmpty else { return }
        for (index, (line, origin)) in zip(ctLines, origins).enumerated()
        where BookFormatting.overlaps(lines[index].range, text.strikethroughs) {
            var visibleWidth: CGFloat?
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let attributes = CTRunGetAttributes(run) as? [NSAttributedString.Key: Any] ?? [:]
                guard attributes[.readerStrikethrough] != nil, CTRunGetGlyphCount(run) > 0 else { continue }
                let width = visibleWidth
                    ?? CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                    - CGFloat(CTLineGetTrailingWhitespaceWidth(line))
                visibleWidth = width
                let range = CTRunGetStringRange(run)
                let start = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let end = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
                let from = min(start, end)
                let to = min(max(start, end), width)
                guard to > from else { continue }
                // A run's attributes are the string's: its font a CTFont, its color a CGColor.
                let font = attributes[.font].map { $0 as! CTFont } ?? text.style.body
                let color = recolored(attributes)
                    ?? attributes[.coreTextForegroundColor].map { $0 as! CGColor } ?? text.style.textColor
                var position = CGPoint.zero
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
                let capHeight = CTFontGetCapHeight(font)
                let height = capHeight > 0 ? capHeight * 0.4 : CTFontGetXHeight(font) / 2
                let thickness = max(CTFontGetUnderlineThickness(font), 1)
                context.setFillColor(color)
                context.fill(
                    CGRect(
                        x: origin.x + from, y: origin.y + position.y + height - thickness / 2, width: to - from,
                        height: thickness))
            }
        }
    }
}
