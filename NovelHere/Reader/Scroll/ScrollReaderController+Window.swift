import CoreModel
import ListeningShared
import OSLog
import QuartzCore
import ReaderLayout
import UIKit

// The strip and its chapters (PLAN 4.5 Scroll (Infinite): only the chapters near the place
// are laid out): preparing a chapter (its text read and set off the main actor, then its
// column laid out from an anchor outward), joining it to the strip or releasing it as the
// window says (`ScrollWindow`), its column growing, and showing a chapter not in the strip
// (a jump, a new layout, following the voice), whose first report replaces the strip.
//
// Every change to the strip above the screen moves the offset by its height in the same
// pass (`stripChanged(shift:)`); while our own follow animates, or the text is pulled past
// its ends, such a change waits for rest (`needsStripSync`).
extension ScrollReaderController {
    // MARK: - Preparing

    /// Reads and sets the chapter, then lays it out around `anchor` (taken into the
    /// chapter), unless it is already, or being. While the books' list has not arrived the
    /// chapter count is not known: the chapter is read anyway, and one past the end fails
    /// unseen.
    func prepare(_ index: Int, around anchor: Int) {
        guard chapters[index] == nil, reading[index] == nil, !failed.refuses(index), let style,
            let spec = geometry?.page.spec, index >= 0, reader.chapterCount == 0 || index < reader.chapterCount
        else { return }
        readCount += 1
        let id = readCount
        let layout = layoutCount
        let texts = reader.texts
        let task = Task { [weak self] in
            let result: Result<ReaderChapter, BookTextError>?
            do throws(BookTextError) {
                // Nil: asked for in other colors meanwhile, and read again in them.
                result = try await texts.chapter(index, style: style).map { .success($0) }
            } catch {
                result = .failure(error)
            }
            self?.chapterRead(result, index: index, id: id, layout: layout, spec: spec, around: anchor)
        }
        reading[index] = Reading(id: id, anchor: anchor, task: task)
    }

    private func chapterRead(
        _ result: Result<ReaderChapter, BookTextError>?, index: Int, id: Int, layout: Int, spec: PageSpec, around anchor: Int
    ) {
        guard reading[index]?.id == id, layout == layoutCount else { return }
        reading[index] = nil
        switch result {
        case nil:
            break
        case .success(let text):
            let chapter = ScrollChapter(text, layout: layout)
            chapters[index] = chapter
            chapter.layOut(with: engine, in: spec, around: anchor) { [weak self] chapter in
                self?.columnChanged(chapter)
            }
        case .failure(let error):
            failed.add(index)
            if target?.position.chapterIndex == index, isAttached { reader.failed(error) }
        }
        // A glide's neighbor that cannot be read is not waited for (one read is, until its
        // first report).
        if let target, glideNeighbor(of: target) == index { showTargetIfReady() }
    }

    /// Where a target's chapter is laid out around.
    func anchorOffset(of target: Target) -> Int {
        target.kind == .chapterEnd ? Int.max : target.position.utf16Offset
    }

    /// A chapter's column grew: its block follows, a target waiting for it (or for it as
    /// its glide's neighbor) is shown, and the window may join it.
    private func columnChanged(_ chapter: ScrollChapter) {
        let index = chapter.index
        guard chapters[index] === chapter || blocks[index] === chapter, chapter.column != nil else { return }
        if blocks[index] === chapter { updateBlock(chapter) }
        if let target, chapter.layout == layoutCount,
            target.position.chapterIndex == index || glideNeighbor(of: target) == index
        {
            showTargetIfReady()
        }
        applyWindow()
    }

    /// The target, once its chapter's column has its line: moved to in the strip, or shown
    /// in a strip of its own (with its glide's neighbor, once that is read or failed). The
    /// strip's copy of the column may lack the line when its growth above waits for rest
    /// (`updateBlock`): then it is shown in a strip of its own, as `go(to:)` does.
    private func showTargetIfReady() {
        guard let target, let chapter = chapters[target.position.chapterIndex] ?? blocks[target.position.chapterIndex],
            chapter.layout == layoutCount, let column = chapter.column, covers(column, target)
        else { return }
        if blocks[chapter.index] === chapter, stripLayout == layoutCount, offset(for: target) != nil {
            moveTo(target)
        } else if !isAwaitingGlideNeighbor(target) {
            resetStrip(to: chapter, for: target)
        }
    }

    /// The column has the target's line (its end, for a chapter's end); a chapter without
    /// text has nothing more to wait for once it is laid out.
    func covers(_ column: ChapterColumn, _ target: Target) -> Bool {
        if column.lines.isEmpty { return column.isComplete }
        return target.kind == .chapterEnd ? column.reachesEnd : column.lineIndex(containing: target.position.utf16Offset) != nil
    }

    // MARK: - Showing a place

    /// Shows a target: at once when its chapter is in the strip that far, else once its
    /// chapter's first report has it (the strip on screen stays meanwhile). A chapter
    /// warmed or prepared from elsewhere is laid out again around the target; one that could
    /// not be read is read again, and a second failure is shown again.
    func go(to target: Target) {
        let index = target.position.chapterIndex
        stopOwnScrollAnimation()
        if let chapter = blocks[index], chapter.layout == layoutCount, stripLayout == layoutCount, offset(for: target) != nil {
            moveTo(target)
            return
        }
        self.target = target
        failed.retry(index)
        // The chapter a glide comes from is read beside it, from the edge it joins at.
        if let neighbor = glideNeighbor(of: target) { prepare(neighbor, around: target.glide == .down ? Int.max : 0) }
        guard let chapter = chapters[index], let spec = chapter.spec else {
            prepare(index, around: anchorOffset(of: target))
            return
        }
        guard let column = chapter.column, covers(column, target) else {
            // In the strip, it grows to the target; else it starts from the target.
            if blocks[index] !== chapter {
                chapter.layOut(with: engine, in: spec, around: anchorOffset(of: target)) { [weak self] chapter in
                    self?.columnChanged(chapter)
                }
            }
            return
        }
        guard !isAwaitingGlideNeighbor(target) else { return }
        resetStrip(to: chapter, for: target)
    }

    /// The chapter a glide to a target not in the strip comes from (decision 58): in Scroll
    /// (Infinite), the one before it when the text moves down the book, the one after when it
    /// moves up. Shown beside the target's chapter, the last screen glides across their join
    /// as one text. Nil for other targets, in Scroll, and past the book's ends.
    func glideNeighbor(of target: Target) -> Int? {
        guard isContinuous, let travel = target.glide else { return nil }
        let neighbor = target.position.chapterIndex + (travel == .down ? -1 : 1)
        guard neighbor >= 0, reader.chapterCount == 0 || neighbor < reader.chapterCount else { return nil }
        return neighbor
    }

    /// The glide's neighbor is being read, or has no column yet: its first report, from the
    /// edge it joins at, comes in a moment.
    private func isAwaitingGlideNeighbor(_ target: Target) -> Bool {
        guard let neighbor = glideNeighbor(of: target), !failed.refuses(neighbor) else { return false }
        return reading[neighbor] != nil || (chapters[neighbor].map { $0.column == nil } ?? false)
    }

    /// Where a target puts the offset in the strip as it is; nil while its line is not in it.
    func offset(for target: Target) -> CGFloat? {
        guard let geometry else { return nil }
        // The place after a change of the book's text, where its line stood (decision 121).
        if let lineY = target.lineY, target.kind.shown != nil,
            let offset = geometry.offset(
                showing: target.position, lineAt: lineY, in: strip, columns: blockColumns, room: bottomRoom)
        {
            return onPixels(offset)
        }
        switch target.kind {
        case .jump, .opening:
            return geometry.jumpOffset(to: target.position, in: strip, columns: blockColumns)
        case .layout:
            return geometry.anchorOffset(for: target.position, in: strip, columns: blockColumns)
        case .follow(let sentence):
            return geometry.followOffset(
                for: onStrip(sentence), in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
        case .chapterEnd:
            guard let block = strip.block(chapter: target.position.chapterIndex), block.extent.tail != nil else { return nil }
            return geometry.clamped((block.bottom - geometry.screen).rounded(), in: strip)
        }
    }

    /// The target's chapter is in the strip that far: the offset moves there at once, or
    /// glides there (an explicit reveal, decision 69).
    private func moveTo(_ target: Target) {
        guard let offset = offset(for: target) else { return }
        self.target = nil
        placeAfter(target)
        if target.glide != nil {
            glide(to: offset, sentence: target.position)
            return
        }
        setOffset(offset)
        settle()
    }

    /// The target's chapter alone in the strip, the target where it goes, then the window
    /// fills around it. The slices it shows are drawn before the screen is next drawn
    /// (`ReadingScrollView.tile`), so a jump never shows the page without its text. An
    /// explicit reveal shows the chapter a screen short of the target, on the side the text
    /// comes from, and glides from there (decisions 58, 69).
    func resetStrip(to chapter: ScrollChapter, for target: Target) {
        guard let geometry, let column = chapter.column else { return }
        let start = CACurrentMediaTime()
        let index = chapter.index
        stopOwnScrollAnimation()
        // A fling still coasting would carry on in the new strip, away from the target.
        stopMomentum()
        strip.reset(chapter: index, geometry.extent(of: column))
        stripLayout = chapter.layout
        blocks = [index: chapter]
        blockColumns = [index: column]
        joinGlideNeighbor(of: target, in: geometry)
        scrollView.readingElement.linesMoved()
        needsStripSync = false
        self.target = nil
        logAttached(index, since: start)
        let drawing = CACurrentMediaTime()
        let drawn = scrollView.drawnAtOnce
        let offset = offset(for: target) ?? 0
        let shown = target.glide.map { travel in
            let range = geometry.clamped(0, in: strip)...geometry.clamped(strip.height, in: strip, room: bottomRoom)
            return ReturnGlide.startOffset(to: offset, travel: travel, screen: geometry.screen, within: range)
        } ?? offset
        isShifting = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.contentSize = CGSize(width: view.bounds.width, height: strip.height)
        scrollView.contentOffset = CGPoint(x: 0, y: shown)
        CATransaction.commit()
        isShifting = false
        scrollView.tile()
        // The page waiting for new colors waits for this chapter now, no longer for the one gone.
        if isHoldingColors { recolor() }
        logDrawn(scrollView.drawnAtOnce - drawn, since: drawing)
        placeAfter(target)
        if abs(shown - offset) >= 0.5 {
            glide(to: offset, sentence: target.position)
        } else {
            settle()
        }
    }

    /// The glide's neighbor joins the strip just reset to its target's chapter, when it is
    /// laid out to the edge they meet at (and the target's chapter to its own edge there):
    /// nothing is on screen from this strip yet, so nothing shifts.
    private func joinGlideNeighbor(of target: Target, in geometry: ScrollGeometry) {
        let index = target.position.chapterIndex
        guard let neighbor = glideNeighbor(of: target), let chapter = chapters[neighbor], chapter.layout == stripLayout,
            let column = chapter.column, neighbor < index ? column.reachesEnd : column.reachesStart
        else { return }
        let shown = min(index, neighbor)...max(index, neighbor)
        _ = refreshEdge(of: index, shown: shown, in: geometry)
        let extent = extent(of: column, chapter: neighbor, shown: shown, in: geometry)
        if neighbor < index {
            _ = strip.prepend(chapter: neighbor, extent)
        } else {
            strip.append(chapter: neighbor, extent)
        }
        if strip.block(chapter: neighbor) != nil {
            blocks[neighbor] = chapter
            blockColumns[neighbor] = column
        } else {
            // It could not join (the target's chapter does not reach that edge yet): the
            // target's block takes its own room back.
            _ = refreshEdge(of: index, shown: index...index, in: geometry)
        }
    }

    /// The place after a target is shown: kept for a jump, an opening or a layout, live after
    /// following. Why it is kept (`keptJump`, `ScrollPlayStart.keptJump`): a jump's; not an
    /// opening's; a layout keeps the reason before it (a jump's place laid out again is still
    /// a jump's).
    private func placeAfter(_ target: Target) {
        if let shown = target.kind.shown {
            keptJump = ScrollPlayStart.keptJump(after: shown, keptJumpBefore: keepsAnchor ? keptJump : nil)
            anchor = target.position
            keepsAnchor = true
        } else {
            keepsAnchor = false
        }
    }

    // MARK: - The window

    /// Joins, releases and warms chapters as `ScrollWindow` says, for the screen or for
    /// where a fling will land (`predicted`), again after each join while short chapters
    /// leave room. Not while an older layout's strip waits for the new one, nor while the
    /// strip's chapters are read again after a change of the book's text (`textCheck`).
    func applyWindow(predicted: Range<CGFloat>? = nil) {
        guard !isApplyingWindow, !isShifting, let geometry, stripLayout == layoutCount, target == nil, textCheck == nil,
            let place = (keepsAnchor ? anchor : livePlace ?? anchor)?.chapterIndex
        else { return }
        isApplyingWindow = true
        defer { isApplyingWindow = false }
        refreshJoins()
        // Scroll keeps the place's chapter and the parts it is cut into together; the
        // indicator shows only while the strip can hold the whole of what is read.
        var stretch = joins.stretch(containing: place)
        if !isContinuous && keepsVisibleNeighbors {
            let kept = ScrollWindow.keepingVisible(in: strip, visible: visibleRange, stretch: stretch)
            keepsVisibleNeighbors = kept != stretch
            stretch = kept
        }
        let showsIndicator = !isContinuous && stretch.count == 1
        if scrollView.showsVerticalScrollIndicator != showsIndicator { scrollView.showsVerticalScrollIndicator = showsIndicator }
        for _ in 0..<ScrollWindow.maximumBlocks {
            let steps = ScrollWindow.steps(
                strip: strip, visible: predicted ?? visibleRange, screen: geometry.screen, place: place,
                chapterCount: reader.chapterCount, continuous: isContinuous, stretch: stretch, atRest: isAtRest,
                preparing: preparing)
            var joined = false
            for step in steps {
                switch step {
                case .prepend(let index): joined = join(index, above: true) || joined
                case .append(let index): joined = join(index, above: false) || joined
                case .release(let index): release(index)
                case .warm(let index): prepare(index, around: 0)
                }
            }
            guard joined else { break }
        }
    }

    /// Chapters the window waits for: being read, or prepared without reaching the edge they
    /// join at.
    private var preparing: Set<Int> {
        var chapters = Set(reading.keys).union(failed.chapters)
        let shown = strip.chapters
        for (index, chapter) in self.chapters where blocks[index] !== chapter {
            guard let column = chapter.column else {
                chapters.insert(index)
                continue
            }
            let joinsAbove = shown.map { index < $0.lowerBound } ?? false
            if !(joinsAbove ? column.reachesEnd : column.reachesStart) { chapters.insert(index) }
        }
        return chapters
    }

    /// Joins a chapter above or below the strip once its column reaches that edge; else
    /// prepares it. True when it joined. A part running on from the block above it, or into
    /// the block below it, takes the place of their room (`ChapterJoins`): that block's edge
    /// changes in the same pass.
    private func join(_ index: Int, above: Bool) -> Bool {
        guard let geometry, let chapter = chapters[index], let column = chapter.column,
            above ? column.reachesEnd : column.reachesStart, let shown = strip.chapters
        else {
            prepare(index, around: above ? Int.max : 0)
            return false
        }
        guard !above || canShiftNow else {
            needsStripSync = true
            return false
        }
        let start = CACurrentMediaTime()
        let joined = above ? index...shown.upperBound : shown.lowerBound...index
        var shift = refreshEdge(of: above ? index + 1 : index - 1, shown: joined, in: geometry)
        let extent = extent(of: column, chapter: index, shown: joined, in: geometry)
        if above {
            shift += strip.prepend(chapter: index, extent)
        } else {
            strip.append(chapter: index, extent)
        }
        guard strip.block(chapter: index) != nil else {
            stripChanged(shift: shift)
            return false
        }
        blocks[index] = chapter
        blockColumns[index] = column
        stripChanged(shift: shift)
        scrollView.setNeedsLayout()
        logAttached(index, since: start)
        return true
    }

    /// Takes a chapter's block out of the strip (its chapter stays prepared while near); the
    /// block it ran into, or on from, gets its own room back.
    func release(_ index: Int) {
        guard let geometry, strip.block(chapter: index) != nil else { return }
        let isFirst = strip.blocks.first?.chapter == index
        if isFirst, strip.blocks.count > 1, !canShiftNow {
            needsStripSync = true
            return
        }
        var shift = strip.remove(chapter: index)
        guard strip.block(chapter: index) == nil else { return }
        blocks[index] = nil
        blockColumns[index] = nil
        if let shown = strip.chapters {
            shift += refreshEdge(of: isFirst ? index + 1 : index - 1, shown: shown, in: geometry)
        }
        stripChanged(shift: shift)
        scrollView.setNeedsLayout()
    }

    /// Sets a block's extent for the chapters `shown` beside it, when that changes it (a
    /// part's room going or coming back); returns the shift (`ScrollStrip.update`).
    private func refreshEdge(of index: Int, shown: ClosedRange<Int>, in geometry: ScrollGeometry) -> CGFloat {
        guard let column = blockColumns[index], let block = strip.block(chapter: index) else { return 0 }
        let extent = extent(of: column, chapter: index, shown: shown, in: geometry)
        return extent == block.extent ? 0 : strip.update(chapter: index, extent)
    }

    /// A block's column grew: the strip follows (a growth above shifts, or waits for rest),
    /// and its slices not final yet are made again.
    private func updateBlock(_ chapter: ScrollChapter) {
        let index = chapter.index
        guard let geometry, let column = chapter.column, let block = strip.block(chapter: index),
            let shown = strip.chapters, column.lines.count != blockColumns[index]?.lines.count
        else { return }
        let extent = extent(of: column, chapter: index, shown: shown, in: geometry)
        let growsAbove = extent.columnTop != block.extent.columnTop || (extent.lead == nil) != (block.extent.lead == nil)
        if growsAbove, !canShiftNow {
            needsStripSync = true
            return
        }
        blockColumns[index] = column
        stripChanged(shift: strip.update(chapter: index, extent))
        scrollView.tile()
        scrollView.reconfigure { [unfinished] key in key.chapter == index && unfinished.contains(key) }
        // The scrubbed chapter grew: its range did, and the text holds still.
        if isScrubbing, index == scrubChapter, isAttached { reader.surfaceSpanChanged(scrubSpan()) }
    }

    /// The changes that waited for rest, now.
    func syncStrip() {
        guard needsStripSync, canShiftNow else { return }
        needsStripSync = false
        for chapter in Array(blocks.values) { updateBlock(chapter) }
        applyWindow()
    }

    /// A strip change in one pass, without animation: the offset and every slice move by
    /// the shift, and the content takes the strip's height. The content never shrinks under
    /// the offset before it moves: UIScrollView pulls an offset past a smaller content size
    /// back in (seen when a chapter above went in the background), which would undo the
    /// shift's arithmetic.
    func stripChanged(shift: CGFloat) {
        scrollView.readingElement.linesMoved()
        let before = scrollView.contentOffset.y
        isShifting = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = view.bounds.width
        scrollView.contentSize = CGSize(width: width, height: max(strip.height, scrollView.contentSize.height))
        scrollView.shift(by: shift)
        scrollView.contentSize = CGSize(width: width, height: strip.height)
        CATransaction.commit()
        isShifting = false
        // The text left the strip's top: where the reader's Play starts may have moved.
        if isAttached, ScrollPlayStart.leftStripTop(from: before, to: scrollView.contentOffset.y) {
            reader.playStartMayHaveMoved()
        }
        #if DEBUG
            if shift != 0 {
                shiftCount += 1
                shiftTotal += shift
            }
        #endif
    }

    /// The offset may move with the strip now: not during our own animated scroll
    /// (following, to a chapter's start, or a return's glide), nor while the text is pulled
    /// past its ends (bouncing); the room under the strip's end (`bottomRoom`) is not past it.
    var canShiftNow: Bool {
        let y = scrollView.contentOffset.y
        return !isAnimatingFollow && !isAnimatingToStart && !isGliding && y >= 0
            && y <= max(strip.height - scrollView.bounds.height + bottomRoom, 0)
    }

    /// A block's size from its column (`ScrollGeometry.extent`), joined to the chapter above
    /// or below when it runs on from it, or that one from it, and that one is `shown` too.
    func extent(of column: ChapterColumn, chapter: Int, shown: ClosedRange<Int>, in geometry: ScrollGeometry)
        -> ScrollStrip.Extent
    {
        geometry.extent(
            of: column, joinedAbove: joins.continuesPrevious(chapter) && shown.contains(chapter - 1),
            joinedBelow: joins.continuesPrevious(chapter + 1) && shown.contains(chapter + 1))
    }

    /// At rest: chapters prepared far from the place and the strip go.
    func pruneChapters(around place: Int) {
        let shown = strip.chapters
        for (index, chapter) in chapters where blocks[index] !== chapter {
            let isNear = abs(index - place) <= 1 || index == target?.position.chapterIndex
                || shown.map { index == $0.lowerBound - 1 || index == $0.upperBound + 1 } ?? false
            guard !isNear else { continue }
            chapter.cancel()
            chapters[index] = nil
        }
        // So do the chapters still being read far from the place: such a chapter is not
        // waited for any more (it may wait for the book's replacements without end,
        // decision 121).
        for (index, read) in reading {
            let isNear = abs(index - place) <= 1 || index == target?.position.chapterIndex
                || shown.map { index >= $0.lowerBound - 1 && index <= $0.upperBound + 1 } ?? false
            guard !isNear else { continue }
            read.task.cancel()
            reading[index] = nil
        }
    }

    // MARK: - Memory

    /// Every block off the screen goes (never the place's), the chapters not on screen
    /// stop, the slice views off screen and their bitmaps go, and the engine forgets its
    /// columns.
    func releaseWindow() {
        let place = (keepsAnchor ? anchor : livePlace)?.chapterIndex
        // The screen's range is read on each pass: a block released above shifts the strip
        // and the offset with it.
        while let first = strip.blocks.first, strip.blocks.count > 1, first.bottom <= visibleRange.lowerBound,
            first.chapter != place
        {
            release(first.chapter)
            if strip.block(chapter: first.chapter) != nil { break }
        }
        while let last = strip.blocks.last, strip.blocks.count > 1, last.top >= visibleRange.upperBound, last.chapter != place {
            release(last.chapter)
            if strip.block(chapter: last.chapter) != nil { break }
        }
        let awaited = target?.position.chapterIndex
        for (index, chapter) in chapters where blocks[index] !== chapter && index != awaited {
            chapter.cancel()
            chapters[index] = nil
        }
        for (index, read) in reading where index != awaited {
            read.task.cancel()
            reading[index] = nil
        }
        scrollView.recycleOffscreen()
        let engine = engine
        Task { await engine.releaseMemory() }
    }

    // MARK: - Logs

    /// The strip's change alone, as each join is timed: tiling and drawing come after.
    private func logAttached(_ index: Int, since start: CFTimeInterval) {
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.info("Block attached: chapter \(index), \(milliseconds, format: .fixed(precision: 2)) ms")
    }

    /// The new offset and the slices a jump or a new layout drew at once, before the
    /// screen was next drawn.
    private func logDrawn(_ count: Int, since start: CFTimeInterval) {
        let milliseconds = (CACurrentMediaTime() - start) * 1000
        Self.logger.info("Jump drawn: \(count) slices, \(milliseconds, format: .fixed(precision: 2)) ms")
    }
}
