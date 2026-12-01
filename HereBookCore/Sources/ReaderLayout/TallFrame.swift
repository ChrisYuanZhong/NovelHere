import CoreGraphics
import CoreText

/// A frame of any height at the text column's width: how both layout jobs find a stretch's
/// lines and their heights before they place them (`PaginationJob` on pages,
/// `ColumnLayoutJob` in the scrolling column). Lines break from a paragraph's start and sit
/// alike wherever the frame begins, so lines found here are the lines of the page or the
/// column.
///
/// Made and used inside one layout job's task, as its framesetter is.
struct TallFrame {
    /// Taller than any stretch a job lays out.
    static let height: CGFloat = 1_000_000

    private let framesetter: CTFramesetter
    private let path: CGPath
    private let lineSpacing: CGFloat

    init(framesetter: CTFramesetter, width: CGFloat, lineSpacing: CGFloat) {
        self.framesetter = framesetter
        path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: Self.height), transform: nil)
        self.lineSpacing = lineSpacing
    }

    /// The lines of `start..<end` (which begins a paragraph or a line), with y = 0 at the
    /// frame's top, y downward; none when `end` is not after `start`. A stretch taller than
    /// the frame goes on in another frame below it, a line spacing apart.
    func lines(from start: Int, to end: Int) -> [ColumnLine] {
        var lines: [ColumnLine] = []
        var location = start
        var base: CGFloat = 0
        while location < end {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: location, length: end - location), path, nil)
            let frameLines = CTFrameGetLines(frame) as? [CTLine] ?? []
            guard !frameLines.isEmpty else { break }
            var origins = [CGPoint](repeating: .zero, count: frameLines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            for (line, origin) in zip(frameLines, origins) {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                let range = CTLineGetStringRange(line)
                let baseline = base + Self.height - origin.y
                lines.append(
                    ColumnLine(
                        range: range.location..<(range.location + range.length), top: baseline - ascent,
                        bottom: baseline + descent, baseline: baseline))
            }
            let visible = CTFrameGetVisibleStringRange(frame)
            location = visible.location + visible.length
            base = (lines.last?.bottom ?? base) + lineSpacing
        }
        return lines
    }
}

extension ColumnLine {
    func shifted(by distance: CGFloat) -> ColumnLine {
        ColumnLine(range: range, top: top + distance, bottom: bottom + distance, baseline: baseline + distance)
    }
}
