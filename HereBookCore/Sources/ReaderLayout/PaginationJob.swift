import CoreGraphics
import CoreText
import Foundation

/// One pagination of a chapter for one layout (PLAN 4.5: `CTFramesetter` +
/// `CTFrameGetVisibleStringRange`), laid out from an anchor outwards.
///
/// The anchor's page begins at the start of the line that holds the anchor, so the
/// character the reader was looking at is on the first line of the page that opens, and
/// re-anchoring after a change of size or font never drifts. From there pages are laid out
/// alternately after it (each begins where the one before ends) and before it (each ends
/// where the one after begins and holds as many lines as fit). Only the chapter's first
/// page, and the page before a picture that has a page of its own, may be short.
///
/// Lines break the same wherever a page begins: a paragraph's lines are broken from its
/// start, and every page begins at one of those breaks.
///
/// Made and run inside one task: its CoreText objects never leave it.
final class PaginationJob {
    /// Pages laid out between two reports of the pages known so far, once the anchor's
    /// neighbours are known.
    static let reportInterval = 32
    /// How far past an offset a paragraph is laid out to find the line that holds it: more
    /// than any line is long.
    static let lineLookahead = 4096
    /// The height of the column paragraphs are laid out in to find their lines: taller than
    /// any chapter's paragraph.
    static let tallHeight: CGFloat = 1_000_000

    private let text: ChapterText
    private let layout: LayoutString
    private let framesetter: CTFramesetter
    private let column: CGSize
    private let pagePath: CGPath
    private let tallPath: CGPath
    /// The anchor page's length, to size the stretches laid out backwards.
    private var charactersPerPage = 256

    init(text: ChapterText, spec: PageSpec) {
        self.text = text
        column = spec.textRect.size
        layout = LayoutString(text: text, column: column)
        framesetter = CTFramesetterCreateWithAttributedString(layout.string)
        pagePath = CGPath(rect: CGRect(origin: .zero, size: column), transform: nil)
        tallPath = CGPath(rect: CGRect(x: 0, y: 0, width: column.width, height: Self.tallHeight), transform: nil)
    }

    /// Lays out every page, the anchor's first. `report` gets the pages known so far: the
    /// anchor's alone, then with its neighbours, then every `reportInterval` pages, and the
    /// complete pagination last. Nil when the task is cancelled first.
    func run(anchor: Int, report: (Pagination) -> Void) -> Pagination? {
        let length = text.length
        guard length > 0 else {
            let empty = Pagination(pages: [Page(range: 0..<0)], chapterLength: 0)
            report(empty)
            return empty
        }
        let anchorOffset = min(max(anchor, 0), length - 1)
        var forwardSegment = layout.segmentIndex(containing: anchorOffset)
        var backwardSegment = forwardSegment
        let first = firstPage(around: anchorOffset, in: layout.segments[forwardSegment])
        charactersPerPage = max(first.range.count, charactersPerPage)
        var before: [Page] = []
        var after: [Page] = []
        func known() -> Pagination {
            Pagination(pages: before.reversed() + [first] + after, chapterLength: length)
        }
        report(known())
        var reported = 1

        var nextStart = first.range.upperBound
        var previousEnd = first.range.lowerBound
        var lines = BackwardLines(end: previousEnd)
        while nextStart < length || previousEnd > 0 {
            if Task.isCancelled { return nil }
            if nextStart < length {
                if nextStart >= layout.segments[forwardSegment].range.upperBound { forwardSegment += 1 }
                let page = forwardPage(from: nextStart, in: layout.segments[forwardSegment])
                after.append(page)
                nextStart = page.range.upperBound
            }
            if previousEnd > 0 {
                if previousEnd <= layout.segments[backwardSegment].range.lowerBound {
                    backwardSegment -= 1
                    lines = BackwardLines(end: previousEnd)
                }
                let page = backwardPage(endingAt: previousEnd, in: layout.segments[backwardSegment], lines: &lines)
                before.append(page)
                previousEnd = page.range.lowerBound
            }
            let count = before.count + after.count + 1
            if reported == 1 || count - reported >= Self.reportInterval {
                report(known())
                reported = count
            }
        }
        let complete = known()
        if complete.pages.count != reported { report(complete) }
        return complete
    }

    // MARK: - Pages

    private func firstPage(around offset: Int, in segment: LayoutString.Segment) -> Page {
        guard !segment.isImage else { return Page(range: segment.range, isImagePage: true) }
        return forwardPage(from: lineStart(containing: offset, in: segment), in: segment)
    }

    /// The page that begins at `start`: as many lines as fit; one line when not even that
    /// fits (it is drawn cut off).
    private func forwardPage(from start: Int, in segment: LayoutString.Segment) -> Page {
        guard !segment.isImage else { return Page(range: segment.range, isImagePage: true) }
        let end = visibleEnd(from: start, in: segment)
        if end > start { return Page(range: start..<end) }
        let line = tallLines(from: start, to: min(segment.range.upperBound, start + Self.lineLookahead)).first
        return Page(range: start..<(line?.end ?? segment.range.upperBound))
    }

    /// The page that ends at `end`: it begins at the earliest line from which the lines up
    /// to `end` still fit. Lines are taken from `lines`, which ends at `end`, and laid out
    /// further back as needed; the estimate from their heights is checked with real frames.
    private func backwardPage(endingAt end: Int, in segment: LayoutString.Segment, lines: inout BackwardLines) -> Page {
        guard !segment.isImage else { return Page(range: segment.range, isImagePage: true) }
        while lines.height < column.height * 1.5, lines.start > segment.range.lowerBound {
            prependLines(to: &lines, in: segment)
        }
        var index = lines.estimatedFirstLine(fitting: column.height)
        var fitting: Int?
        var overflowing: Int?
        while true {
            let start = lines.lines[index].start
            let visible = visibleEnd(from: start, in: segment)
            if visible >= end {
                if visible == end { return lines.takePage(from: index) }
                if index == 0, lines.start > segment.range.lowerBound { index += prependLines(to: &lines, in: segment) }
                if index == 0 { return lines.takePage(from: 0) }
                if overflowing == lines.lines[index - 1].start { return lines.takePage(from: index) }
                fitting = start
                index -= 1
            } else {
                // The last line alone is taller than the page: it gets a page, cut off.
                if index == lines.lines.count - 1 { return lines.takePage(from: index) }
                if fitting == lines.lines[index + 1].start { return lines.takePage(from: index + 1) }
                overflowing = start
                index += 1
            }
        }
    }

    // MARK: - Lines

    /// The start of the line that holds `offset`, its paragraph laid out from the start.
    private func lineStart(containing offset: Int, in segment: LayoutString.Segment) -> Int {
        let paragraph = text.paragraphs.start(containing: offset)
        guard paragraph < offset else { return paragraph }
        let end = min(segment.range.upperBound, text.paragraphs.end(containing: offset), offset + Self.lineLookahead)
        return tallLines(from: paragraph, to: end).last { $0.start <= offset }?.start ?? paragraph
    }

    /// Lays out the stretch before `lines` (whole paragraphs, about two pages' worth) and
    /// puts it in front; returns how many lines it added.
    @discardableResult
    private func prependLines(to lines: inout BackwardLines, in segment: LayoutString.Segment) -> Int {
        let end = lines.start
        let from = max(segment.range.lowerBound, end - max(charactersPerPage * 2, 512))
        let start = text.paragraphs.start(containing: from)
        var added = tallLines(from: max(start, segment.range.lowerBound), to: end)
        // Where the earlier stretch sits above the later one: a paragraph's spacing apart.
        if let top = lines.lines.first?.top, let bottom = added.last?.bottom {
            let shift = top - text.style.lineSpacing - text.style.paragraphSpacing - bottom
            added = added.map { $0.shifted(by: shift) }
        }
        lines.lines.insert(contentsOf: added, at: 0)
        return added.count
    }

    /// The lines of `start..<end` (which begins a paragraph or a line) as a column of any
    /// height breaks them, with their vertical extent.
    private func tallLines(from start: Int, to end: Int) -> [LineExtent] {
        var lines: [LineExtent] = []
        var location = start
        var base: CGFloat = 0
        while location < end {
            let frame = CTFramesetterCreateFrame(
                framesetter, CFRange(location: location, length: end - location), tallPath, nil)
            let frameLines = CTFrameGetLines(frame) as? [CTLine] ?? []
            guard !frameLines.isEmpty else { break }
            var origins = [CGPoint](repeating: .zero, count: frameLines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            for (line, origin) in zip(frameLines, origins) {
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                let range = CTLineGetStringRange(line)
                lines.append(
                    LineExtent(
                        start: range.location, end: range.location + range.length,
                        top: base + Self.tallHeight - (origin.y + ascent),
                        bottom: base + Self.tallHeight - (origin.y - descent)))
            }
            let visible = CTFrameGetVisibleStringRange(frame)
            location = visible.location + visible.length
            base = (lines.last?.bottom ?? base) + text.style.lineSpacing
        }
        return lines
    }

    /// Where a page that begins at `start` ends.
    private func visibleEnd(from start: Int, in segment: LayoutString.Segment) -> Int {
        let frame = CTFramesetterCreateFrame(
            framesetter, CFRange(location: start, length: segment.range.upperBound - start), pagePath, nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        return visible.location + visible.length
    }
}

/// A line's string range and vertical extent, y downwards.
struct LineExtent {
    let start: Int
    let end: Int
    let top: CGFloat
    let bottom: CGFloat

    func shifted(by distance: CGFloat) -> LineExtent {
        LineExtent(start: start, end: end, top: top + distance, bottom: bottom + distance)
    }
}

/// The lines before the earliest page laid out so far, in text order, ending where that
/// page begins.
struct BackwardLines {
    var lines: [LineExtent] = []
    /// Where they end: the start of the earliest page laid out.
    private(set) var end: Int

    init(end: Int) {
        self.end = end
    }

    var start: Int { lines.first?.start ?? end }

    var height: CGFloat {
        guard let first = lines.first, let last = lines.last else { return 0 }
        return last.bottom - first.top
    }

    /// The earliest line from which the lines to the end fit `height`, by their extents.
    func estimatedFirstLine(fitting height: CGFloat) -> Int {
        guard let bottom = lines.last?.bottom else { return 0 }
        var index = lines.count - 1
        while index > 0, bottom - lines[index - 1].top <= height { index -= 1 }
        return index
    }

    /// The page from line `index` to the end; the lines left end where it begins.
    mutating func takePage(from index: Int) -> Page {
        let page = Page(range: lines[index].start..<end)
        end = lines[index].start
        lines.removeSubrange(index...)
        return page
    }
}
