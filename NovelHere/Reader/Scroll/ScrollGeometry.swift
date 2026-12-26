import CoreGraphics
import CoreModel
import ReaderLayout

/// Where the scrolling reader's text goes and what is on screen (PLAN 4.5 Scroll, Scroll
/// (Infinite)): built on the pages' own `PageGeometry`, so lines have the pages' width and
/// a chapter's first line sits where a page's first line does. The text scrolls under the
/// Dynamic Island, the status bar's place and the home indicator, as in Photos; the room
/// above a chapter's first line (`lead`) and below its last (`tail`) keeps a chapter's ends
/// clear of them.
///
/// Pure: offsets are the scroll view's content offset, strip y (`ScrollStrip`), and
/// columns are the strip's chapters' `ChapterColumn`s. Offsets it gives are whole points.
struct ScrollGeometry: Equatable {
    let page: PageGeometry
    /// The screen y below which lines count as read: the top of the safe area, or the
    /// bottom of bars that stay (VoiceOver). Lines under the island are read past.
    let readingTop: CGFloat

    /// Slices are about this tall (`ChapterColumn.slices`).
    static let sliceHeight: CGFloat = 400
    /// Slices are made this many screens beyond the screen's edges.
    static let overscanScreens: CGFloat = 0.5
    /// A line whose top is this close above the reading top still counts as below it.
    static let placeSlack: CGFloat = 0.5

    init(page: PageGeometry, readingTop: CGFloat) {
        self.page = page
        self.readingTop = readingTop
    }

    /// Where a page's text goes: a chapter's first line sits at its top, its last can sit
    /// at its bottom.
    var band: CGRect { page.spec.textRect }
    /// The room above a chapter's first line.
    var lead: CGFloat { band.minY }
    /// The room below a chapter's last line.
    var tail: CGFloat { page.spec.size.height - band.maxY }
    var screen: CGFloat { page.spec.size.height }

    /// A block's size from its chapter's column (`ScrollStrip.Extent`): the lead once the
    /// column reaches its chapter's start, the tail once it reaches the end. A chapter that
    /// runs on from the block above it (`ChapterJoins`) has no lead but a paragraph's
    /// spacing (`joinedAbove`), and the block above it no tail (`joinedBelow`), so the two
    /// read as one text.
    func extent(of column: ChapterColumn, joinedAbove: Bool = false, joinedBelow: Bool = false) -> ScrollStrip.Extent {
        ScrollStrip.Extent(
            columnTop: column.top, columnBottom: column.bottom,
            lead: column.reachesStart ? (joinedAbove ? column.paragraphGap : lead) : nil,
            tail: column.reachesEnd ? (joinedBelow ? 0 : tail) : nil)
    }

    // MARK: - What is on screen

    /// The reader's place at `offset`: the first line whose top is at or below the reading
    /// top. A reading top in a chapter's lead gives its offset 0, and one in a chapter's last
    /// line or tail the next chapter's offset 0 when that chapter is in the strip, else the
    /// last line. A chapter without text (an empty page of an EPUB) is its offset 0.
    func place(in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat) -> TextPosition? {
        place(in: strip, columns: columns, offset: offset, screenY: readingTop)
    }

    /// Where the reader's Play starts with no listening progress (decision 93): the line on
    /// the follow line (`FollowLine.line` of the readable band `readable`, screen y), the one
    /// it crosses, which Play's reveal leaves where it is. That is the last line whose top is
    /// at or above it (a top up to `FollowLine.slack` below it counts as on it, as for the
    /// reveal), across chapters: in a paragraph's spacing, a chapter's tail or the next one's
    /// lead, the line just above. A line above the band's top is not read there (it is under
    /// the Dynamic Island or the top bar): then, or with no line above, the first line below,
    /// as `place` finds the reading top's. A chapter without text on the line is its offset 0.
    /// With the line, the lines of its chapter that start inside the band (`ReaderPlayPlace.band`)
    /// unless the text is at the strip's top, where no reveal can lower it. Nil while the strip
    /// has no laid-out chapter there.
    func playPlace(
        in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat, band readable: Range<CGFloat>
    ) -> ReaderPlayPlace? {
        let followLine = max(FollowLine.line(in: readable), readingTop)
        if let block = strip.block(at: offset + followLine), let column = columns[block.chapter], column.lines.isEmpty {
            return column.isComplete ? ReaderPlayPlace(position: TextPosition(chapterIndex: block.chapter)) : nil
        }
        let onLine = offset + followLine + FollowLine.slack
        let bandTop = offset + max(readable.lowerBound, readingTop) - FollowLine.edgeSlack
        let lowers = offset > Self.placeSlack
        /// The first to the last character of `block`'s lines that start inside the band.
        func inBand(_ block: ScrollStrip.Block, _ column: ChapterColumn) -> ClosedRange<Int>? {
            guard lowers, let first = column.firstLine(atOrBelow: bandTop - block.origin) else { return nil }
            let last = (column.firstLine(atOrBelow: offset + readable.upperBound - block.origin) ?? column.lines.count) - 1
            guard last >= first else { return nil }
            let lower = column.lines[first].range.lowerBound
            return lower...max(column.lines[last].range.upperBound - 1, lower)
        }
        for block in strip.blocks.reversed() where block.top <= onLine {
            guard let column = columns[block.chapter] else { return nil }
            // The last line whose top is at or above `onLine`.
            let index = (column.firstLine(atOrBelow: (onLine - block.origin).nextUp) ?? column.lines.count) - 1
            guard index >= 0 else { continue }
            let line = column.lines[index]
            guard block.stripY(line.top) >= bandTop else { break }
            return ReaderPlayPlace(chapter: block.chapter, line: line, band: inBand(block, column))
        }
        guard let below = place(in: strip, columns: columns, offset: offset, screenY: followLine) else { return nil }
        guard let column = columns[below.chapterIndex], let index = column.lineIndex(containing: below.utf16Offset) else {
            return ReaderPlayPlace(position: below)
        }
        let band = strip.block(chapter: below.chapterIndex).flatMap { inBand($0, column) }
        return ReaderPlayPlace(chapter: below.chapterIndex, line: column.lines[index], band: band)
    }

    /// Whether the reader's Play may start at `sentence`, the one listening stopped at (decision
    /// 118, `ReaderPlayStart`): laid out where the text is, with its first line starting inside
    /// the readable band (`FollowLine.startsInside`), so Play's reveal of it leaves the text
    /// where it is or moves it on, never back; or with the text already as near it as the
    /// strip's ends and the `room` under the strip allow (a chapter's title under the top bar
    /// at the book's start), which the reveal leaves too. A sentence above the band, or below
    /// it (behind the reader's player sheet, past the screen), is not.
    func playsStopped(
        _ sentence: ListeningMark, in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat,
        band readable: Range<CGFloat>, room: CGFloat = 0
    ) -> Bool {
        guard let span = screenSpan(of: sentence, in: strip, columns: columns, offset: offset) else { return false }
        if FollowLine.startsInside(top: span.lowerBound, of: readable) { return true }
        let follow = followOffset(for: sentence, in: strip, columns: columns, band: readable, room: room)
        return !Self.moves(from: offset, to: follow)
    }

    /// The place found at screen y `screenY` (`place(in:columns:offset:)` at the reading top).
    private func place(
        in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat, screenY: CGFloat
    ) -> TextPosition? {
        let y = offset + screenY - Self.placeSlack
        // Above the first block (its top is in [0, 1)) is the first block's, below the last
        // the last's.
        let isAbove = strip.blocks.first.map { y < $0.top } ?? false
        guard let block = strip.block(at: y) ?? (isAbove ? strip.blocks.first : strip.blocks.last),
            let column = columns[block.chapter]
        else { return nil }
        guard let last = column.lines.last else {
            return column.isComplete ? TextPosition(chapterIndex: block.chapter) : nil
        }
        let columnY = y - block.origin
        if columnY <= column.top {
            let start = block.extent.lead != nil ? 0 : (column.lines.first?.range.lowerBound ?? 0)
            return TextPosition(chapterIndex: block.chapter, utf16Offset: start)
        }
        if let line = column.firstLine(atOrBelow: columnY) {
            return TextPosition(chapterIndex: block.chapter, utf16Offset: column.lines[line].range.lowerBound)
        }
        if block.extent.tail != nil, let next = strip.blocks.first(where: { $0.chapter == block.chapter + 1 }) {
            return TextPosition(chapterIndex: next.chapter, utf16Offset: 0)
        }
        return TextPosition(chapterIndex: block.chapter, utf16Offset: last.range.lowerBound)
    }

    /// The first to the last character of the lines wholly between the reading top and the
    /// band's bottom, in the place's chapter; nil when no line is.
    func visibleOffsets(in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat) -> ClosedRange<Int>? {
        guard let place = place(in: strip, columns: columns, offset: offset),
            let block = strip.block(chapter: place.chapterIndex), let column = columns[place.chapterIndex]
        else { return nil }
        let top = offset + readingTop - Self.placeSlack - block.origin
        let bottom = offset + band.maxY + Self.placeSlack - block.origin
        guard let first = column.firstLine(atOrBelow: top) else { return nil }
        var end = first
        while end < column.lines.count, column.lines[end].bottom <= bottom { end += 1 }
        guard end > first else { return nil }
        let lower = column.lines[first].range.lowerBound
        return lower...max(column.lines[end - 1].range.upperBound - 1, lower)
    }

    // MARK: - Where to scroll

    /// A jump's offset (contents, a bookmark, a search hit): the chapter's top, lead
    /// included, when the line is in the chapter's first band and the chapter begins with
    /// its own lead (not a part running on from the block above); else the line's top at
    /// the band's top. Nil while the chapter is not in the strip or that line not laid out;
    /// a chapter without text is shown from its top.
    func jumpOffset(to position: TextPosition, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        guard let (block, column, line) = locate(position, in: strip, columns: columns) else {
            return emptyTop(of: position.chapterIndex, in: strip, columns: columns)
        }
        if block.extent.lead == lead, line.bottom - column.top <= band.height {
            return clamped(block.top.rounded(), in: strip)
        }
        return clamped((block.stripY(line.top) - band.minY).rounded(), in: strip)
    }

    /// A new layout's offset: the line's top at the band's top, as a page begins with it,
    /// whatever the chapter's top; the place found there is the line again.
    func anchorOffset(for position: TextPosition, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        guard let (block, _, line) = locate(position, in: strip, columns: columns) else {
            return emptyTop(of: position.chapterIndex, in: strip, columns: columns)
        }
        return clamped((block.stripY(line.top) - band.minY).rounded(), in: strip)
    }

    /// The screen y, at `offset`, of the top of the line that holds `position`; nil while its
    /// chapter is not in the strip or that line not laid out (a chapter without text has
    /// none). Taken before the text is laid out again after a change of the book's text
    /// (decision 121), and given to `offset(showing:lineAt:)` in the new strip.
    func lineY(of position: TextPosition, in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat) -> CGFloat? {
        guard let (block, _, line) = locate(position, in: strip, columns: columns) else { return nil }
        return block.stripY(line.top) - offset
    }

    /// The offset that shows the line holding `position` with its top at screen y `lineY`,
    /// where `lineY(of:)` found it in the strip of before: the text laid out again after a
    /// change of the book's text (decision 121) stands where it stood, to the fraction of a
    /// line, wherever the reading top cut it; a text replacement that changed something
    /// elsewhere in the chapter moves nothing on screen. As far as the strip's ends and the
    /// `room` under it allow; not rounded (the caller puts it on the pixel grid, so an
    /// offset at rest between whole points stays). Nil while the line is not in the strip.
    func offset(
        showing position: TextPosition, lineAt lineY: CGFloat, in strip: ScrollStrip, columns: [Int: ChapterColumn],
        room: CGFloat = 0
    ) -> CGFloat? {
        guard let (block, _, line) = locate(position, in: strip, columns: columns) else { return nil }
        return clamped(block.stripY(line.top) - lineY, in: strip, room: room)
    }

    /// Following's offset (read-along, requests-10 decision 64): the sentence's first line at
    /// its target in the follow band `readable` (screen y), on the line a fifth of the way
    /// down, raised for a sentence too tall to end above the band's bottom from there
    /// (`FollowLine.target`), as far as the strip's end and the `room` under it allow
    /// (`sheetRoom`: the book's last lines rise above the reader's player sheet). A chapter
    /// without text is shown from its top.
    func followOffset(
        for sentence: ListeningMark, in strip: ScrollStrip, columns: [Int: ChapterColumn], band readable: Range<CGFloat>,
        room: CGFloat = 0
    ) -> CGFloat? {
        let start = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        guard let (block, column, line) = locate(start, in: strip, columns: columns) else {
            return emptyTop(of: sentence.chapterIndex, in: strip, columns: columns)
        }
        let height = lastLine(of: sentence, in: column).map { column.lines[$0].bottom - line.top } ?? (line.bottom - line.top)
        let target = FollowLine.target(in: readable, sentenceHeight: height)
        return clamped((block.stripY(line.top) - target).rounded(), in: strip, room: room)
    }

    /// Whether going to `target` moves the text from `offset`: always while the target is
    /// not known (nil: its chapter or line is not laid out where the text is, so it is read
    /// first), else when it is half a point away or more. Back to Listening Position shows
    /// only while its reveal would move the text (requests-10): never at the strip's end with
    /// the sentence as high as it can go, nor at the book's start with a chapter's title under
    /// the top bar.
    static func moves(from offset: CGFloat, to target: CGFloat?) -> Bool {
        guard let target else { return true }
        return abs(target - offset) >= 0.5
    }

    /// The sentence on screen at `offset`, from its first line's top to its last line's
    /// bottom, in screen y; its first line alone while its last is not laid out. Nil while
    /// its chapter is not in the strip or its first line not laid out.
    func screenSpan(
        of sentence: ListeningMark, in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat
    ) -> ClosedRange<CGFloat>? {
        guard let block = strip.block(chapter: sentence.chapterIndex), let column = columns[sentence.chapterIndex],
            let first = column.lineIndex(containing: sentence.utf16Range.lowerBound)
        else { return nil }
        let last = max(lastLine(of: sentence, in: column) ?? first, first)
        let top = block.stripY(column.lines[first].top) - offset
        let bottom = block.stripY(column.lines[last].bottom) - offset
        return top...max(bottom, top)
    }

    /// The line that holds the sentence's last character; nil while it is not laid out.
    private func lastLine(of sentence: ListeningMark, in column: ChapterColumn) -> Int? {
        column.lineIndex(containing: max(sentence.utf16Range.upperBound - 1, sentence.utf16Range.lowerBound))
    }

    /// Where text counts as on screen with no bars over it (requests-6 decision 54): below
    /// the reading top (the Dynamic Island or the status bar's place, or bars that stay) and
    /// above the home indicator's band (at least the pages' least bottom padding), in screen
    /// y. The surface narrows it to the bars while they show (`ReadableBand`).
    var safeBand: Range<CGFloat> {
        readingTop..<max(readingTop, page.footer.maxY)
    }

    /// At least one of the sentence's lines lies, in part, inside `readable` (screen y;
    /// `safeBand` when nil): a line only under the Dynamic Island, the home indicator, the
    /// bars or the reader's player sheet is not on screen (requests-6 decision 54).
    func isShowing(
        _ sentence: ListeningMark, in strip: ScrollStrip, columns: [Int: ChapterColumn], offset: CGFloat,
        readable: Range<CGFloat>? = nil
    ) -> Bool {
        guard let block = strip.block(chapter: sentence.chapterIndex), let column = columns[sentence.chapterIndex],
            let first = column.lineIndex(containing: sentence.utf16Range.lowerBound),
            let last = lastLine(of: sentence, in: column)
        else { return false }
        let top = block.stripY(column.lines[first].top)
        let bottom = block.stripY(column.lines[last].bottom)
        let readable = readable ?? safeBand
        return bottom > offset + readable.lowerBound && top < offset + readable.upperBound
    }

    /// The offset kept between the strip's top and its bottom less a screen, and the `room`
    /// under the strip's end (`sheetRoom`, `room(sheetRoom:keeping:in:)`).
    func clamped(_ offset: CGFloat, in strip: ScrollStrip, room: CGFloat = 0) -> CGFloat {
        min(max(offset, 0), maxOffset(in: strip, room: room))
    }

    /// The farthest offset: the strip's bottom less a screen, with `room` under the strip's
    /// end; never above the strip's top.
    func maxOffset(in strip: ScrollStrip, room: CGFloat = 0) -> CGFloat {
        max((strip.height - screen + room).rounded(.down), 0)
    }

    // MARK: - Room under the strip's end (requests-10, the reader's compact player)

    /// The room under the strip's end while the reader's player sheet covers the lower part
    /// of the text, its top at `sheetTop` (screen y; nil: no sheet, or one that does not
    /// count, `SheetCover`): enough for the last line, which otherwise ends at the band's
    /// bottom at the strip's end, to end `FollowLine.margin` above the sheet. So following, the
    /// headphones, Back to Listening Position and the finger can bring the book's last lines
    /// (in Scroll, a chapter's) above the sheet. Whole points.
    func sheetRoom(sheetTop: CGFloat?) -> CGFloat {
        guard let sheetTop else { return 0 }
        return max((band.maxY - sheetTop + FollowLine.margin).rounded(.up), 0)
    }

    /// The room kept under the strip's end: the sheet's (`sheetRoom`), and at least what the
    /// offset uses now, so the sheet going large or away never moves the text; the rest of
    /// it goes once the text rests above it. An offset less than half a point past the
    /// strip's end (the scroll view's own end, on the pixel grid) uses none. Whole points.
    func room(sheetRoom: CGFloat, keeping offset: CGFloat, in strip: ScrollStrip) -> CGFloat {
        let end = strip.height - screen
        guard offset > 0, offset - end >= Self.roomSlack else { return max(sheetRoom, 0) }
        return max(sheetRoom, (offset.rounded(.up) - end).rounded(.up))
    }

    /// Less than this past the strip's end is the end itself.
    static let roomSlack: CGFloat = 0.5

    // MARK: - A chapter's range (the scrubber and the status bar's tap; design.md §1.8, §3)

    /// The offsets that show a chapter from its first line at the band's top (`lowerBound`)
    /// to its last line at the band's bottom (`upperBound`), as far as its column is laid
    /// out. Both come from the column, not from the block's top and bottom, so a part's
    /// joins above or below (`extent(of:joinedAbove:joinedBelow:)`) change neither: a part
    /// joined above shows the part before it above its first line, as one text. A chapter no
    /// taller than the band has `upperBound == lowerBound`.
    ///
    /// `holding`, an offset (where a scrub began), is included, so the first movement from it
    /// never jumps: a reading top in the chapter's lead or in the previous chapter's tail
    /// (where `place` already names this chapter), or the chapter's last lines above the
    /// band's bottom. Nil while the chapter is not in the strip.
    func chapterRange(
        of chapter: Int, in strip: ScrollStrip, columns: [Int: ChapterColumn], section: Range<Int>? = nil, including holding: CGFloat? = nil
    ) -> ClosedRange<CGFloat>? {
        guard let block = strip.block(chapter: chapter), let column = columns[chapter] else { return nil }
        let first = section.flatMap { column.lineIndex(containing: $0.lowerBound) }
        let last = section.flatMap { column.lineIndex(containing: max(0, $0.upperBound - 1)) }
        let top = first.map { column.lines[$0].top } ?? column.top
        let bottom = last.map { column.lines[$0].bottom } ?? column.bottom
        var lower = clamped((block.stripY(top) - lead).rounded(), in: strip)
        var upper = clamped((block.stripY(bottom) + tail - screen).rounded(), in: strip)
        if let holding {
            lower = min(lower, holding)
            upper = max(upper, holding)
        }
        return lower...max(upper, lower)
    }

    /// The range is less than half a point long: the chapter fits the band, and nothing
    /// scrubs.
    static func fits(_ range: ClosedRange<CGFloat>) -> Bool {
        range.upperBound - range.lowerBound < 0.5
    }

    /// The offset at `fraction` (0...1) of the range, exactly: the scrub's place is never
    /// quantized (requests-5 decision 44); the scrub sets offsets on the pixel grid.
    func offset(atFraction fraction: Double, in range: ClosedRange<CGFloat>) -> CGFloat {
        let share = CGFloat(min(max(fraction, 0), 1))
        let offset = range.lowerBound + share * (range.upperBound - range.lowerBound)
        return min(max(offset, range.lowerBound), range.upperBound)
    }

    /// Where `offset` is in the range, 0...1; 0 for a chapter that fits the band.
    func fraction(of offset: CGFloat, in range: ClosedRange<CGFloat>) -> Double {
        guard !Self.fits(range) else { return 0 }
        let share = (offset - range.lowerBound) / (range.upperBound - range.lowerBound)
        return Double(min(max(share, 0), 1))
    }

    /// The status bar's tap (design.md §3): the offset that puts the chapter's first line at
    /// the band's top, clear of the Dynamic Island, with the room above a heading (the
    /// range's lower bound, with no hold). Nil while the chapter is not in the strip or its
    /// column does not reach its start yet.
    func chapterStartTarget(of chapter: Int, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        guard columns[chapter]?.reachesStart == true else { return nil }
        return chapterRange(of: chapter, in: strip, columns: columns)?.lowerBound
    }

    private func locate(
        _ position: TextPosition, in strip: ScrollStrip, columns: [Int: ChapterColumn]
    ) -> (ScrollStrip.Block, ChapterColumn, ColumnLine)? {
        guard let block = strip.block(chapter: position.chapterIndex), let column = columns[position.chapterIndex],
            let index = column.lineIndex(containing: position.utf16Offset)
        else { return nil }
        return (block, column, column.lines[index])
    }

    /// The top of a chapter in the strip that has no text at all; nil for any other.
    private func emptyTop(of chapter: Int, in strip: ScrollStrip, columns: [Int: ChapterColumn]) -> CGFloat? {
        guard let block = strip.block(chapter: chapter), let column = columns[chapter], column.lines.isEmpty,
            column.isComplete
        else { return nil }
        return clamped(block.top.rounded(), in: strip)
    }
}

/// Whether the scrolling text's Play with no listening progress starts on the follow line
/// (decision 93, `ScrollGeometry.playPlace`) or at the reader's place. Pure.
enum ScrollPlayStart {
    /// Why the reader's place is kept (`ScrollReaderController.keepsAnchor`).
    enum Kept: Equatable {
        /// A jump: contents, a bookmark, a search hit, the chapter buttons, the status bar's
        /// tap, VoiceOver's next chapter.
        case jump
        /// No jump: a new layout around the place on screen (a rotation, the text's size, the
        /// window), the book's opening or a switch of the page turn (decision 118).
        case layout
    }

    /// What put the kept place on screen (`ScrollReaderController.TargetKind`).
    enum Shown: Equatable {
        /// A jump (`ReaderSurface.show`).
        case jump
        /// The book's opening or a switch of the page turn (`ReaderSurface.showReadingPlace`).
        case opening
        /// A new layout around the place kept.
        case layout
    }

    /// Whether the place kept once `shown` is on screen is a jump's (`keptJump`): a jump's
    /// is; an opening's is not (decision 118: the book's opening, Open in Reader and a switch
    /// of the page turn are no jumps); a new layout keeps the reason before it
    /// (`keptJumpBefore`, nil when no place was kept), else none.
    static func keptJump(after shown: Shown, keptJumpBefore: Bool?) -> Bool {
        switch shown {
        case .jump: true
        case .opening: false
        case .layout: keptJumpBefore ?? false
        }
    }

    /// Whether the strip on screen is the text Play starts in (`isShown` below): laid out
    /// for the current layout, no chapter on its way (a jump's, a new layout's), and not the
    /// text of before a change of the book's text whose chapters are still read again
    /// (`ScrollReaderController.textCheck`, decision 121: the place kept is the new text's
    /// then, the strip's lines the old one's).
    static func isShown(stripIsLaidOut: Bool, hasTarget: Bool, checksText: Bool) -> Bool {
        stripIsLaidOut && !hasTarget && !checksText
    }

    /// On the follow line, unless the place is a jump's (kept until the text moves), the text
    /// is at the strip's top (`offset`; no reveal can lower the text there), or the place's
    /// chapter is not shown yet (`isShown` false: a jump's or a new layout's on its way). A new
    /// layout's kept place gives way to the follow line once its chapter shows.
    static func usesFollowLine(kept: Kept?, offset: CGFloat, isShown: Bool) -> Bool {
        kept != .jump && offset > ScrollGeometry.placeSlack && isShown
    }

    /// Where the scrolling text's Play starts (`ScrollReaderController.playPlace`), given the
    /// follow line's `line` (`ScrollGeometry.playPlace`; nil while not shown): that line when
    /// `usesFollowLine` says so, and at the strip's top too when the place kept is no jump's
    /// and lies below that line (`placeGivesWay`); else the reader's `place`.
    static func playPlace(
        kept: Kept?, offset: CGFloat, isShown: Bool, place: TextPosition?, line: ReaderPlayPlace?
    ) -> ReaderPlayPlace? {
        if isShown, let line,
            usesFollowLine(kept: kept, offset: offset, isShown: isShown) || placeGivesWay(kept: kept, place: place, line: line)
        {
            return line
        }
        return place.map { ReaderPlayPlace(position: $0) }
    }

    /// At the strip's top, the place kept by an opening, a switch of the page turn or a new
    /// layout (no jump's) gives way to the follow line's line when it lies below that line:
    /// a place in a chapter's first band opens the chapter at its top (`jumpOffset`), so the
    /// place can sit anywhere on the first screen, and Play's reveal of it would raise the
    /// text by up to most of a screen (decision 118: the place an opening keeps gives way to
    /// the follow line once the text is shown). A jump's place stays, and so does one on or
    /// above the line (the chapter's start at the book's opening), which the reveal leaves.
    static func placeGivesWay(kept: Kept?, place: TextPosition?, line: ReaderPlayPlace) -> Bool {
        guard kept == .layout, let place, let end = line.line?.upperBound else { return false }
        return place > TextPosition(chapterIndex: line.position.chapterIndex, utf16Offset: end)
    }

    /// The text, still on screen, is no longer at the strip's top once the strip changed
    /// (a chapter joined above, a column grew above): `usesFollowLine` may now say the follow
    /// line, so where Play starts may have moved without a rest (decision 118: the book's
    /// opening shows its chapter alone first, at the strip's top).
    static func leftStripTop(from before: CGFloat, to after: CGFloat) -> Bool {
        before <= ScrollGeometry.placeSlack && after > ScrollGeometry.placeSlack
    }
}

extension ReaderPlayPlace {
    /// A column's line of `chapter`: its first character, and its first to its last; `band`,
    /// the lines of that chapter inside the readable band.
    fileprivate init(chapter: Int, line: ColumnLine, band: ClosedRange<Int>?) {
        let lower = line.range.lowerBound
        self.init(
            position: TextPosition(chapterIndex: chapter, utf16Offset: lower),
            line: lower...max(line.range.upperBound - 1, lower), band: band)
    }
}
