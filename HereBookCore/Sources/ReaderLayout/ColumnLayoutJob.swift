import CoreGraphics
import CoreText
import Foundation

/// One layout of a chapter as a tall column (`ChapterColumn`) for one page spec, laid out
/// from an anchor outward (PLAN 4.5 Scroll, Scroll (Infinite): a chapter's first lines are
/// there at once, whatever its size).
///
/// The column is the page's text column (`PageSpec.textRect`) made as tall as the chapter:
/// the same `LayoutString`, so lines break where the pages' do and pictures have the pages'
/// sizes. A picture that has a page of its own when paging is a line of the flow here,
/// centered by its paragraph's style.
///
/// First the whole paragraphs about `firstReach` units either side of the anchor, then
/// stretches of whole paragraphs about `stretch` units long, alternately after and before
/// what is known. Lines break from a paragraph's start and are placed in a frame relative to
/// each other alike wherever the frame begins, so each stretch is laid out from the edge
/// paragraph of the known column (it is laid out again) and placed so that paragraph's first
/// line lands where it is already; the lines it repeats are dropped. The column then equals
/// one frame of the whole chapter. Stacking stretches a computed gap apart would not: the
/// spacing CoreText leaves between paragraphs differs from the sum of the style's spacings,
/// and the column drifted by over a point per join (measured).
///
/// A paragraph is always laid out whole, so a chapter of one very long paragraph (a TXT
/// file without line breaks) gets its first report only once that paragraph is laid out.
///
/// Made and run inside one task: its CoreText objects never leave it.
final class ColumnLayoutJob {
    /// UTF-16 units either side of the anchor the first report reaches.
    static let firstReach = 2_000
    /// About how many units each later stretch adds on one side.
    static let stretch = 4_000
    /// Units laid out between two reports.
    static let reportInterval = 16_000
    /// The height of the frames stretches are laid out in: taller than any stretch.
    static let tallHeight: CGFloat = 1_000_000

    private let text: ChapterText
    private let framesetter: CTFramesetter
    private let tallPath: CGPath

    init(text: ChapterText, spec: PageSpec) {
        self.text = text
        let column = spec.textRect.size
        framesetter = CTFramesetterCreateWithAttributedString(LayoutString(text: text, column: column).string)
        tallPath = CGPath(rect: CGRect(x: 0, y: 0, width: column.width, height: Self.tallHeight), transform: nil)
    }

    /// Lays out the whole column. `report` gets the column known so far: the lines around
    /// the anchor first, then more every `reportInterval` units, and the complete column
    /// last. Nil when the task is canceled first.
    func run(anchor: Int, report: (ChapterColumn) -> Void) -> ChapterColumn? {
        let length = text.length
        let spacing = text.style.lineSpacing
        let gap = Self.paragraphGap(text.style)
        guard length > 0 else {
            let empty = ChapterColumn(lines: [], chapterLength: 0, lineSpacing: spacing, paragraphGap: gap)
            report(empty)
            return empty
        }
        let paragraphs = text.paragraphs
        let anchorOffset = min(max(anchor, 0), length - 1)
        var start = paragraphs.start(containing: max(anchorOffset - Self.firstReach, 0))
        var end = paragraphs.end(containing: min(anchorOffset + Self.firstReach, length - 1))
        // The lines from the first stretch on, and those before it nearest first, so a
        // stretch above is added without moving the rest.
        var lines = tallLines(start..<end)
        var above: [ColumnLine] = []
        // y = 0 at the top of the anchor paragraph's first line.
        let anchorParagraph = paragraphs.start(containing: anchorOffset)
        if let origin = lines.first(where: { $0.range.lowerBound == anchorParagraph })?.top {
            lines = lines.map { $0.shifted(by: -origin) }
        }
        func known() -> ChapterColumn {
            ChapterColumn(lines: above.reversed() + lines, chapterLength: length, lineSpacing: spacing, paragraphGap: gap)
        }
        report(known())
        var reportedComplete = start == 0 && end == length
        var sinceReport = 0

        while start > 0 || end < length {
            if Task.isCancelled { return nil }
            if end < length {
                // From the last known paragraph, placed on its first line.
                let edge = paragraphs.start(containing: end - 1)
                let stretchEnd = paragraphs.end(containing: min(end + Self.stretch, length - 1))
                let part = tallLines(edge..<stretchEnd)
                if let known = lines.lastIndex(where: { $0.range.lowerBound == edge }), let first = part.first {
                    let shift = lines[known].baseline - first.baseline
                    lines += part.lazy.filter { $0.range.lowerBound >= end }.map { $0.shifted(by: shift) }
                }
                sinceReport += stretchEnd - end
                end = stretchEnd
            }
            if start > 0 {
                // Up to the end of the first known paragraph, placed on its first line.
                let edgeEnd = paragraphs.end(containing: start)
                let stretchStart = paragraphs.start(containing: max(start - Self.stretch, 0))
                let part = tallLines(stretchStart..<edgeEnd)
                if let mine = part.firstIndex(where: { $0.range.lowerBound == start }),
                    let first = above.last ?? lines.first
                {
                    let shift = first.baseline - part[mine].baseline
                    above += part[..<mine].reversed().map { $0.shifted(by: shift) }
                }
                sinceReport += start - stretchStart
                start = stretchStart
            }
            if sinceReport >= Self.reportInterval {
                report(known())
                reportedComplete = start == 0 && end == length
                sinceReport = 0
            }
        }
        let complete = known()
        if !reportedComplete { report(complete) }
        return complete
    }

    /// The lines of `range` (which begins a paragraph) as one frame of any height breaks
    /// them, with y = 0 at the frame's top. A range taller than the frame goes on in another
    /// frame below it, a line spacing apart.
    /// Between two body paragraphs, from the descent's bottom to the next ascent's top: the
    /// line spacing and the paragraph spacing, as the paginator stacks stretches. CoreText
    /// sets them within a point of this (its line heights are not whole points).
    static func paragraphGap(_ style: TextStyle) -> CGFloat {
        style.lineSpacing + style.paragraphSpacing
    }

    private func tallLines(_ range: Range<Int>) -> [ColumnLine] {
        var lines: [ColumnLine] = []
        var location = range.lowerBound
        var base: CGFloat = 0
        while location < range.upperBound {
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRange(location: location, length: range.upperBound - location), tallPath, nil)
            let frameLines = CTFrameGetLines(frame) as? [CTLine] ?? []
            guard !frameLines.isEmpty else { break }
            var origins = [CGPoint](repeating: .zero, count: frameLines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            for (line, origin) in zip(frameLines, origins) {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                let lineRange = CTLineGetStringRange(line)
                let baseline = base + Self.tallHeight - origin.y
                lines.append(
                    ColumnLine(
                        range: lineRange.location..<(lineRange.location + lineRange.length), top: baseline - ascent,
                        bottom: baseline + descent, baseline: baseline))
            }
            let visible = CTFrameGetVisibleStringRange(frame)
            location = visible.location + visible.length
            base = (lines.last?.bottom ?? base) + text.style.lineSpacing
        }
        return lines
    }
}

extension ColumnLine {
    func shifted(by distance: CGFloat) -> ColumnLine {
        ColumnLine(range: range, top: top + distance, bottom: bottom + distance, baseline: baseline + distance)
    }
}
