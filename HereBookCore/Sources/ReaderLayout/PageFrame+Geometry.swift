import CoreGraphics
import CoreText
import Foundation

// Where text is on a page and what is under a finger, in page coordinates (origin at the
// top left, y downwards): the sentence being read aloud, a selection, a search hit.
extension PageFrame {
    /// One rect per line the range touches on this page, from the caret before its first
    /// character on that line to the caret after its last (justified spacing included), as
    /// tall as the line. A space a line ends with hangs past the column; the rect stops at
    /// the line's end. Empty when the range is not on the page.
    public func highlightRects(for range: Range<Int>) -> [CGRect] {
        var rects: [CGRect] = []
        for (index, line) in lines.enumerated() {
            let lower = max(range.lowerBound, line.range.lowerBound)
            let upper = min(range.upperBound, line.range.upperBound)
            guard lower < upper else { continue }
            let from = CTLineGetOffsetForStringIndex(ctLines[index], lower - stringStart, nil)
            let to = min(CTLineGetOffsetForStringIndex(ctLines[index], upper - stringStart, nil), line.rect.width)
            guard to > from else { continue }
            let x = textRect.minX + origins[index].x
            rects.append(CGRect(x: x + from, y: line.rect.minY, width: to - from, height: line.rect.height))
        }
        return rects
    }

    /// The UTF-16 offset of the character under `point`: on the line whose band holds it
    /// (bands meet halfway between lines), the character whose box holds it, or the line's
    /// first or last character beside the line. A line's "\n" and the second half of a
    /// surrogate pair are never answered. Nil above the first line or below the last.
    public func offset(at point: CGPoint) -> Int? {
        guard let index = lineIndex(at: point.y) else { return nil }
        let line = ctLines[index]
        let range = lines[index].range
        let x = point.x - textRect.minX - origins[index].x
        var offset = CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0))
        guard offset != kCFNotFound else { return nil }
        offset += stringStart
        // The index answered is the caret nearest the point; the character is the one
        // whose box holds it.
        if offset > range.lowerBound, CTLineGetOffsetForStringIndex(line, offset - stringStart, nil) > x {
            offset -= 1
        }
        let units = text.string.string as NSString
        var last = range.upperBound - 1
        while last > range.lowerBound, units.character(at: last) == 0x0A { last -= 1 }
        offset = min(max(offset, range.lowerBound), last)
        if offset > range.lowerBound, UTF16.isTrailSurrogate(units.character(at: offset)) { offset -= 1 }
        return offset
    }

    /// The line whose band holds `y`: from halfway to the line above to halfway to the line
    /// below; the first and last lines' bands reach half a line spacing beyond them.
    private func lineIndex(at y: CGFloat) -> Int? {
        guard let first = lines.first, let last = lines.last else { return nil }
        let margin = text.style.lineSpacing / 2
        guard y >= first.rect.minY - margin, y <= last.rect.maxY + margin else { return nil }
        for index in lines.indices.dropLast() {
            let boundary = (lines[index].rect.maxY + lines[index + 1].rect.minY) / 2
            if y < boundary { return index }
        }
        return lines.count - 1
    }
}
