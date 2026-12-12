import CoreGraphics
import CoreText
import Foundation

// Where text is on a page and what is under a finger, in page coordinates (origin at the
// top left, y downward): the sentence being read aloud, a selection, a search hit.
extension PageFrame {
    /// One rect per line the range touches on this page, from the caret before its first
    /// character on that line to the caret after its last (justified spacing included), as
    /// tall as the line; on a line with right-to-left text, one rect per stretch of the
    /// line the range's characters cover. A space a line ends with hangs past the column;
    /// the rect stops at the line's end. Empty when the range is not on the page.
    public func highlightRects(for range: Range<Int>) -> [CGRect] {
        var rects: [CGRect] = []
        for (index, line) in lines.enumerated() {
            let lower = max(range.lowerBound, line.range.lowerBound)
            let upper = min(range.upperBound, line.range.upperBound)
            guard lower < upper else { continue }
            let x = textRect.minX + origins[index].x
            for extent in Self.extents(of: ctLines[index], from: lower - stringStart, to: upper - stringStart, width: line.rect.width) {
                rects.append(CGRect(x: x + extent.lowerBound, y: line.rect.minY, width: extent.upperBound - extent.lowerBound, height: line.rect.height))
            }
        }
        return rects
    }

    /// Where along a line (from its origin, clamped to 0...`width`) the characters
    /// `lower..<upper` of its string are. On a left-to-right line, from the caret before the
    /// first to the caret after the last. On a line with right-to-left runs, where a
    /// character's caret is on its right, the glyphs of the characters, joined where they
    /// touch.
    static func extents(of line: CTLine, from lower: Int, to upper: Int, width: CGFloat) -> [Range<CGFloat>] {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        guard runs.contains(where: { CTRunGetStatus($0).contains(.rightToLeft) }) else {
            let from = CTLineGetOffsetForStringIndex(line, lower, nil)
            let to = min(CTLineGetOffsetForStringIndex(line, upper, nil), width)
            return to > from ? [from..<to] : []
        }
        var spans: [Range<CGFloat>] = []
        for run in runs {
            let runRange = CTRunGetStringRange(run)
            let runEnd = runRange.location + runRange.length
            let count = CTRunGetGlyphCount(run)
            guard runRange.location < upper, runEnd > lower, count > 0 else { continue }
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetAdvances(run, CFRange(location: 0, length: 0), &advances)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            // A glyph stands for its first character up to the next glyph's first one.
            let starts = Set(indices).sorted()
            var next: [CFIndex: CFIndex] = [:]
            for (start, following) in zip(starts, starts.dropFirst() + [runEnd]) { next[start] = following }
            for glyph in 0..<count {
                let first = indices[glyph]
                guard first < upper, next[first, default: runEnd] > lower else { continue }
                let left = max(min(positions[glyph].x, positions[glyph].x + advances[glyph].width), 0)
                let right = min(max(positions[glyph].x, positions[glyph].x + advances[glyph].width), width)
                if right > left { spans.append(left..<right) }
            }
        }
        var joined: [Range<CGFloat>] = []
        for span in spans.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = joined.last, span.lowerBound <= last.upperBound + 0.5 {
                joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, span.upperBound)
            } else {
                joined.append(span)
            }
        }
        return joined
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
        // whose box holds it: right of its caret in left-to-right text, left of it in
        // right-to-left text.
        let caret = CTLineGetOffsetForStringIndex(line, offset - stringStart, nil)
        let rightToLeft = Self.isRightToLeft(line, at: min(offset, range.upperBound - 1) - stringStart)
        if offset > range.lowerBound, rightToLeft ? caret <= x : caret > x {
            offset -= 1
        }
        let units = text.string.string as NSString
        var last = range.upperBound - 1
        while last > range.lowerBound, units.character(at: last) == 0x0A { last -= 1 }
        offset = min(max(offset, range.lowerBound), last)
        if offset > range.lowerBound, UTF16.isTrailSurrogate(units.character(at: offset)) { offset -= 1 }
        return offset
    }

    /// Whether the glyph run that holds the character at `index` (of the line's string) is
    /// set right to left.
    private static func isRightToLeft(_ line: CTLine, at index: Int) -> Bool {
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let range = CTRunGetStringRange(run)
            if index >= range.location, index < range.location + range.length {
                return CTRunGetStatus(run).contains(.rightToLeft)
            }
        }
        return false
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
