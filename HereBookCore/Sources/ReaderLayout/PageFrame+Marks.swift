import CoreGraphics
import CoreModel
import CoreText
import Foundation

/// A highlight placed on a frame: its rects (`PageFrame.highlightRects(for:)`), in page
/// coordinates.
struct PlacedMark {
    let highlight: PageHighlight
    let rects: [CGRect]

    /// Fills the rects (or `filled`, when given: the rects as drawn again) with the mark's
    /// color, and its underline along the rects' bottoms when it has one.
    func fill(in context: CGContext, filled: [CGRect]? = nil) {
        guard !rects.isEmpty else { return }
        context.setFillColor(highlight.color)
        if let filled {
            context.fill(filled)
        } else {
            Self.fill(rects, in: context)
        }
        if let underline = highlight.underline {
            let thickness = PageHighlight.underlineThickness
            context.setFillColor(underline)
            let lines = rects.map { CGRect(x: $0.minX, y: $0.maxY - thickness, width: $0.width, height: thickness) }
            Self.fill(lines, in: context)
        }
    }

    /// Fills `rects` (of one opaque color) as `CGContext.fill(_:)` does, at a fraction of the
    /// cost: the whole device pixels inside each rect at once, which CoreGraphics fills
    /// without working out how much of each pixel is covered, and only the thin strips around
    /// them antialiased.
    static func fill(_ rects: [CGRect], in context: CGContext) {
        var inner: [CGRect] = []
        var edges: [CGRect] = []
        for rect in rects {
            let whole = PageFrame.wholePixels(inside: rect, in: context)
            guard !whole.isEmpty else {
                edges.append(rect)
                continue
            }
            inner.append(whole)
            // Above and below it, as wide as the rect; then beside it.
            edges.append(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: whole.minY - rect.minY))
            edges.append(CGRect(x: rect.minX, y: whole.maxY, width: rect.width, height: rect.maxY - whole.maxY))
            edges.append(CGRect(x: rect.minX, y: whole.minY, width: whole.minX - rect.minX, height: whole.height))
            edges.append(CGRect(x: whole.maxX, y: whole.minY, width: rect.maxX - whole.maxX, height: whole.height))
        }
        context.fill(inner)
        for group in groupedByPixel(edges.filter { $0.width > 0 && $0.height > 0 }, in: context) {
            // One rect alone the faster way.
            if group.count == 1 { context.fill(group[0]) } else { context.fill(group) }
        }
    }

    /// `strips` in groups that share no device pixel with one another. CoreGraphics works
    /// out the coverage over all the rects of a call at once, so strips are filled one by
    /// one, except those that share a pixel: lines that touch (Line Spacing 0%) end and start
    /// inside a row of pixels, and filled one after the other, the second would cover only
    /// its part of what the first left, the page showing through between the lines; filled
    /// in one call their coverage adds up, as filling the rects at once does. The strips of
    /// one rect share none.
    static func groupedByPixel(_ strips: [CGRect], in context: CGContext) -> [[CGRect]] {
        guard strips.count > 1 else { return strips.map { [$0] } }
        let pixels = strips.map { PageFrame.pixelsTouched(by: $0, in: context) }
        // Each strip's group, by the first strip of it; few strips, so pair by pair.
        var group = Array(strips.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while group[index] != index { index = group[index] }
            return index
        }
        for first in strips.indices {
            for second in strips.indices[(first + 1)...] where pixels[first].intersects(pixels[second]) {
                let (one, other) = (root(first), root(second))
                if one != other { group[max(one, other)] = min(one, other) }
            }
        }
        var groups: [[CGRect]] = Array(repeating: [], count: strips.count)
        for index in strips.indices { groups[root(index)].append(strips[index]) }
        return groups.filter { !$0.isEmpty }
    }

    /// Some of its rects meet, or nearly touch, some of `other`'s: filling one again may
    /// paint over the other's edge.
    func meets(_ other: PlacedMark) -> Bool {
        rects.contains { rect in
            let near = rect.insetBy(dx: -1, dy: -1)
            return other.rects.contains { $0.intersects(near) }
        }
    }
}

/// A color of the book on a mark, as `PageFrame` keeps it.
struct MarkColorKey: Hashable {
    /// The book's color (`readerBookColor`).
    let source: CGColor
    let mark: ReaderColor
}

// The book's colors under the marks (decision 70, "Adapted to theme"): a color is fitted to
// the page (or a box's tint), which keeps it as vivid as the page allows; where an opaque
// mark covers it (the sentence read aloud, a search hit, a selection), the text there is
// drawn again over the mark, each color fitted to the mark alone. The theme's own text reads
// on every mark, so a mark over it alone costs nothing more.
extension PageFrame {
    /// The marks whose text `redrawBookColors` draws again, by index in `marks`, in drawing
    /// order: those over some of the book's colors on this frame, and those drawn after one
    /// of them and touching it, which drawing it again would otherwise cover; but not one
    /// that marks drawn again after it cover whole (a selection of the sentence read aloud).
    func marksToRedraw(_ marks: [PlacedMark]) -> [Int] {
        guard !text.bookColors.isEmpty, let first = lines.first, let last = lines.last else { return [] }
        let shown = first.range.lowerBound..<last.range.upperBound
        var redrawn: [Int] = []
        for (index, mark) in marks.enumerated() where !mark.rects.isEmpty {
            let covered = mark.highlight.range.clamped(to: shown)
            if !covered.isEmpty && BookFormatting.overlaps(covered, text.bookColors)
                || redrawn.contains(where: { marks[$0].meets(mark) })
            {
                redrawn.append(index)
            }
        }
        return redrawn.enumerated().compactMap { position, index in
            let later = redrawn[(position + 1)...].flatMap { marks[$0].rects }
            let hidden = marks[index].rects.allSatisfy { rect in later.contains { $0.contains(rect) } }
            return hidden ? nil : index
        }
    }

    /// Draws the text under the marks of `marksToRedraw` again over them, in the page's
    /// coordinates: cut to the mark's rects, the mark filled again (and underlined), then the
    /// glyph runs of every line that reaches there, each of the book's colors fitted to the
    /// mark (`ReaderPalette.bookColor(_:onMark:increasedContrast:)`) and the rest as they
    /// are, their underlines and their strikethroughs. Pictures are drawn after it.
    func redrawBookColors(on marks: [PlacedMark], in context: CGContext) {
        for index in marksToRedraw(marks) {
            let mark = marks[index]
            guard let markColor = ReaderColor(mark.highlight.color) else { continue }
            let bounds = mark.rects.reduce(CGRect.null) { $0.union($1) }
            context.saveGState()
            // Whole pixels of the device inside the rects, which CoreGraphics clips to and fills
            // fast, without a mask; the rects' partly covered edge pixels keep what the first
            // pass drew there.
            let filled = mark.rects.map { Self.wholePixels(inside: $0, in: context) }
            context.clip(to: filled)
            mark.fill(in: context, filled: filled)
            moveToColumn(context)
            let recolored = { (source: CGColor) in self.color(source, onMark: markColor) }
            for index in lines.indices where reachesInto(bounds, line: index) {
                redrawLine(at: index, recolored: recolored, in: context)
            }
            drawStrikethroughs(in: context) { attributes in
                // A run's attributes are the string's: its book color a CGColor.
                attributes[.readerBookColor].map { recolored($0 as! CGColor) }
            }
            context.restoreGState()
        }
    }

    /// The line's glyphs may be drawn inside `bounds` (page coordinates): the line is there,
    /// or one beside it reaches there with its ink (a tall glyph, an accent above a capital).
    private func reachesInto(_ bounds: CGRect, line index: Int) -> Bool {
        let rect = lines[index].rect
        if rect.minY < bounds.maxY, rect.maxY > bounds.minY { return true }
        // Only lines near it can.
        guard rect.minY - rect.height < bounds.maxY, rect.maxY + rect.height > bounds.minY else { return false }
        let ink = CTLineGetImageBounds(ctLines[index], nil)
        let origin = origins[index]
        let inked = CGRect(
            x: textRect.minX + origin.x + ink.minX, y: textRect.maxY - origin.y - ink.maxY, width: ink.width,
            height: ink.height)
        return inked.intersects(bounds)
    }

    /// The largest rect of whole device pixels inside `rect` (user space), in user space.
    static func wholePixels(inside rect: CGRect, in context: CGContext) -> CGRect {
        let device = context.convertToDeviceSpace(rect).standardized
        let left = device.minX.rounded(.up)
        let bottom = device.minY.rounded(.up)
        let right = device.maxX.rounded(.down)
        let top = device.maxY.rounded(.down)
        guard right > left, top > bottom else { return .zero }
        return context.convertToUserSpace(CGRect(x: left, y: bottom, width: right - left, height: top - bottom))
    }

    /// The device pixels `rect` (user space) covers some of, in device space, inset by a
    /// quarter of a pixel: two such rects intersect when they share a pixel, not when they
    /// only touch along a pixel's edge. An edge within a hair of a pixel's (a rect of
    /// `wholePixels` converted back) is on it.
    static func pixelsTouched(by rect: CGRect, in context: CGContext) -> CGRect {
        let device = context.convertToDeviceSpace(rect).standardized
        let hair = 1e-6
        let left = (device.minX + hair).rounded(.down)
        let bottom = (device.minY + hair).rounded(.down)
        let right = max((device.maxX - hair).rounded(.up), left + 1)
        let top = max((device.maxY - hair).rounded(.up), bottom + 1)
        return CGRect(x: left, y: bottom, width: right - left, height: top - bottom).insetBy(dx: 0.25, dy: 0.25)
    }

    /// A color of the book (`readerBookColor`) as it is drawn on `mark`, kept for the frame.
    func color(_ source: CGColor, onMark mark: ReaderColor) -> CGColor {
        let key = MarkColorKey(source: source, mark: mark)
        if let kept = markColors[key] { return kept }
        let style = text.style
        let color = ReaderColor(source).map {
            style.palette.bookColor($0, onMark: mark, increasedContrast: style.increasedContrast).cgColor
        } ?? style.textColor
        markColors[key] = color
        return color
    }

    /// Draws a line's glyph runs at its origin, in the column's coordinates: a run of the
    /// book's colors in the color `recolored` gives it, any other as CoreText draws it; then
    /// CoreText's underlines, those of the book's colors in the same new colors.
    private func redrawLine(at index: Int, recolored: (CGColor) -> CGColor, in context: CGContext) {
        let line = ctLines[index]
        let origin = origins[index]
        var underlines: [(run: CTRun, color: CGColor)] = []
        var isUnderlined = false
        context.saveGState()
        defer { context.restoreGState() }
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            // Looked up without bridging the whole dictionary. A run's attributes are the
            // string's: its book color a CGColor.
            let attributes = CTRunGetAttributes(run) as NSDictionary
            // A picture's placeholder: the picture is drawn over the text.
            guard attributes[NSAttributedString.Key.readerLayoutImage] == nil else { continue }
            let style = attributes[NSAttributedString.Key.coreTextUnderlineStyle] as? NSNumber
            let underlined = (style?.intValue ?? 0) != 0
            isUnderlined = isUnderlined || underlined
            if let source = attributes[NSAttributedString.Key.readerBookColor] {
                let color = recolored(source as! CGColor)
                Self.drawGlyphs(of: run, at: origin, color: color, in: context)
                if underlined { underlines.append((run, color)) }
            } else {
                context.textMatrix = .identity
                context.textPosition = origin
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        if isUnderlined { Self.drawUnderlines(of: line, at: origin, recolored: underlines, in: context) }
    }

    /// Draws a run's glyphs where `CTRunDraw` draws them (its font, positions and text
    /// matrix, the line's origin at `origin`), in `color` rather than the run's own.
    static func drawGlyphs(of run: CTRun, at origin: CGPoint, color: CGColor, in context: CGContext) {
        let count = CTRunGetGlyphCount(run)
        let attributes = CTRunGetAttributes(run) as NSDictionary
        // `.font` holds a CTFont (a `UIFont` is one): the face CoreText set the run in.
        guard count > 0, let value = attributes[NSAttributedString.Key.font] else { return }
        let font = value as! CTFont
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        var matrix = CTRunGetTextMatrix(run)
        matrix.tx = 0
        matrix.ty = 0
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.textMatrix = matrix
        context.setFillColor(color)
        CTFontDrawGlyphs(font, glyphs, positions, count, context)
        context.restoreGState()
        // The text matrix is not part of the graphics state.
        context.textMatrix = .identity
    }

    /// Draws CoreText's underlines of `line` alone, as `CTLineDraw` draws them (gaps at
    /// descenders included) but with invisible glyphs: in each run's own color, and those of
    /// the runs of `recolored` in the color given, painted over the underline where the run
    /// is.
    static func drawUnderlines(
        of line: CTLine, at origin: CGPoint, recolored: [(run: CTRun, color: CGColor)], in context: CGContext
    ) {
        context.saveGState()
        defer { context.restoreGState() }
        context.setTextDrawingMode(.invisible)
        context.textMatrix = .identity
        context.textPosition = origin
        guard !recolored.isEmpty else {
            CTLineDraw(line, context)
            return
        }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        // From a little above the highest of its runs' baselines (a raised run's underline is
        // raised with it, across the line's baseline: a note's reference, `BookFormatting`'s
        // superscript) to further down than any underline is (a font's underline is in its
        // descent): the layer is no bigger than the underlines need.
        var raise: CGFloat = 0
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] where CTRunGetGlyphCount(run) > 0 {
            var position = CGPoint.zero
            CTRunGetPositions(run, CFRange(location: 0, length: 1), &position)
            raise = max(raise, position.y)
        }
        let top = origin.y + raise + descent / 2
        let bottom = origin.y - descent - ascent / 2
        let band = CGRect(x: origin.x - ascent, y: bottom, width: width + ascent * 2, height: top - bottom)
        context.beginTransparencyLayer(in: band, auxiliaryInfo: nil)
        CTLineDraw(line, context)
        context.setBlendMode(.sourceIn)
        for (run, color) in recolored {
            guard let extent = Self.extent(of: run) else { continue }
            context.setFillColor(color)
            let width = extent.upperBound - extent.lowerBound
            context.fill(CGRect(x: origin.x + extent.lowerBound, y: bottom, width: width, height: top - bottom))
        }
        context.endTransparencyLayer()
    }

    /// Where a run's glyphs are along its line, from the line's origin: from the leftmost
    /// glyph's position to the end of the rightmost one's advance, where CoreText set them.
    /// A run of the other direction than its line's (an Arabic word in an English line) is
    /// where the line's order puts it, which the carets of its string's ends
    /// (`CTLineGetOffsetForStringIndex`) are not. Nil for a run without glyphs.
    static func extent(of run: CTRun) -> Range<CGFloat>? {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { return nil }
        var positions = [CGPoint](repeating: .zero, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
        var left = CGFloat.infinity
        var right = -CGFloat.infinity
        for (position, advance) in zip(positions, advances) {
            left = min(left, position.x, position.x + advance.width)
            right = max(right, position.x, position.x + advance.width)
        }
        return left < right ? left..<right : nil
    }
}

extension ReaderColor {
    /// A color's sRGB components, its opacity aside; nil for a color without them (a
    /// pattern).
    init?(_ color: CGColor) {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)
        let converted = color.colorSpace?.name == CGColorSpace.sRGB
            ? color : sRGB.flatMap { color.converted(to: $0, intent: .defaultIntent, options: nil) }
        guard let components = converted?.components, components.count >= 3 else { return nil }
        self.init(red: Double(components[0]), green: Double(components[1]), blue: Double(components[2]))
    }
}
