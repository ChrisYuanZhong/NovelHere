import CoreGraphics
import ReaderLayout

// VoiceOver over the scrolling text (PLAN 10 accessibility), as pure strip arithmetic: the
// lines the reading element reads, and where a three-finger scroll (or read-all reaching
// the band's end) moves the band. Moving on from a band and reading the band it comes to
// reads every line once: none skipped, none twice, across a chapter's tail and the next
// one's lead too.
extension ScrollGeometry {
    /// The lines wholly between the reading top and the band's bottom at `offset`, top to
    /// bottom, by chapter and index in its column.
    func readingLines(in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat) -> [(chapter: Int, line: Int)] {
        let top = offset + readingTop - Self.placeSlack
        let bottom = offset + band.maxY + Self.placeSlack
        var lines: [(chapter: Int, line: Int)] = []
        for block in strip.blocks where block.bottom > top && block.top < bottom {
            guard let column = columns[block.chapter], var index = column.firstLine(atOrBelow: top - block.origin) else {
                continue
            }
            while index < column.lines.count, block.stripY(column.lines[index].bottom) <= bottom {
                lines.append((block.chapter, index))
                index += 1
            }
        }
        return lines
    }

    /// On: the offset that puts the first line not wholly shown (the one the band's bottom
    /// cuts, else the next) at the band's top; nil when the strip has no more below.
    func bandForward(from offset: CGFloat, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        let y = offset + band.maxY + Self.placeSlack
        for block in strip.blocks where block.bottom > y {
            guard let column = columns[block.chapter] else { continue }
            let columnY = y - block.origin
            var first = column.firstLine(atOrBelow: columnY) ?? column.lines.count
            if first > 0, column.lines[first - 1].bottom > columnY { first -= 1 }
            guard first < column.lines.count else { continue }
            let target = clamped((block.stripY(column.lines[first].top) - band.minY).rounded(), in: strip)
            return target > offset + 0.5 ? target : nil
        }
        return nil
    }

    /// Back: the offset that puts the last line not wholly shown above the reading top at
    /// the band's bottom; nil at the strip's top.
    func bandBackward(from offset: CGFloat, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        let y = offset + readingTop - Self.placeSlack
        for block in strip.blocks.reversed() where block.top < y {
            guard let column = columns[block.chapter], !column.lines.isEmpty else { continue }
            let last = (column.firstLine(atOrBelow: y - block.origin) ?? column.lines.count) - 1
            guard last >= 0 else { continue }
            let target = clamped((block.stripY(column.lines[last].bottom) - band.maxY).rounded(), in: strip)
            return target < offset - 0.5 ? target : nil
        }
        return nil
    }
}
