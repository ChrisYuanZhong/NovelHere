import CoreModel
import OSLog
import UIKit

// Scrolling (PLAN 4.5, 6.11): the finger moves the text and the strip follows the screen;
// following the voice scrolls without fighting the finger; and every rest reports the place
// to the reader's model, which saves it and follows the voice again once the sentence read
// aloud is back in view. A scrub (`+Scrub`) moves the text with no rest until it ends; the
// status bar's tap goes to the chapter's start (`+ChapterStart`).
extension ScrollReaderController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isShifting else { return }
        applyWindow()
    }

    /// The finger takes the text: the place is live from now on, the menu goes, our own
    /// animation stops, and the text stops following the voice.
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        keepsAnchor = false
        isAnimatingFollow = false
        isAnimatingToStart = false
        closeMenu()
        reader.surfaceBeganMoving()
    }

    /// The window is made ready for where a fling lands, as it is let go.
    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>
    ) {
        let y = targetContentOffset.pointee.y
        applyWindow(predicted: y..<(y + scrollView.bounds.height))
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settle()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isAnimatingFollow = false
        isAnimatingToStart = false
        settle()
    }

    /// The status bar's tap: the text goes to the chapter's start, not the strip's top,
    /// which is an earlier chapter or part (`+ChapterStart`); the system's own scroll is
    /// refused.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        scrollToChapterStart()
        return false
    }

    // MARK: - Moving the text ourselves

    /// Sets the offset at once (a jump, a VoiceOver scroll, a long follow).
    func setOffset(_ offset: CGFloat) {
        stopFollowAnimation()
        scrollView.contentOffset = CGPoint(x: 0, y: offset)
    }

    /// Stops our own animated scroll (following the voice, or to a chapter's start) where
    /// it is.
    func stopFollowAnimation() {
        guard isAnimatingFollow || isAnimatingToStart else { return }
        isAnimatingFollow = false
        isAnimatingToStart = false
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
    }

    /// Scrolls so the sentence's first line is a fifth of the way down the band: animated
    /// for a move under a band and a half without Reduce Motion, else at once. The place is
    /// live after it.
    func follow(_ sentence: ListeningMark) {
        guard let geometry, let offset = geometry.followOffset(for: sentence, in: strip, columns: blockColumns) else { return }
        keepsAnchor = false
        let distance = abs(offset - scrollView.contentOffset.y)
        guard distance >= 0.5 else { return }
        if distance < 1.5 * geometry.band.height, !UIAccessibility.isReduceMotionEnabled, view.window != nil {
            isAnimatingFollow = true
            scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: true)
        } else {
            setOffset(offset)
            settle()
        }
    }

    // MARK: - Rest

    /// The text came to rest (the end of a drag or of momentum, of our animation, a jump):
    /// changes that waited apply, the place moves to what is on screen unless it keeps its
    /// anchor, a search hit waiting is marked, the window fills and empties, and the reader
    /// saves the place.
    func settle() {
        // Mid-scrub nothing rests: the scrubber only hears where the chapter is now.
        guard !isScrubbing else {
            if isAttached { reader.surfaceSpanChanged(scrubSpan()) }
            return
        }
        guard let geometry, !strip.blocks.isEmpty, target == nil, stripLayout == layoutCount else { return }
        syncStrip()
        applyWindow()
        let live = livePlace
        if !keepsAnchor || anchor == nil, let live { anchor = live }
        guard let anchor else { return }
        if let mark = pendingMark, blocks[mark.chapter] != nil {
            pendingMark = nil
            flash(mark)
        }
        pruneChapters(around: anchor.chapterIndex)
        let onScreen = live?.chapterIndex == anchor.chapterIndex
            ? geometry.visibleOffsets(in: strip, columns: blockColumns, offset: scrollView.contentOffset.y) : nil
        announceScroll(at: anchor, visible: onScreen)
        logRest(anchor)
        #if DEBUG
            startBenchIfAsked()
        #endif
        guard isAttached else { return }
        let title = blocks[anchor.chapterIndex]?.chapter.title ?? ""
        reader.surfaceSettled(at: anchor, title: title, visible: onScreen ?? anchor.utf16Offset...anchor.utf16Offset)
    }

    /// Where the text came to rest, by offsets only (no book text), for integration: the
    /// chapters resident and the slices alive.
    private func logRest(_ anchor: TextPosition) {
        let shown = strip.chapters.map { "\($0.lowerBound)…\($0.upperBound)" } ?? "none"
        let extents = strip.blocks.map { "\($0.chapter)@\(Int($0.top))-\(Int($0.bottom))" }.joined(separator: " ")
        Self.logger.info(
            """
            Strip at rest: chapters \(shown, privacy: .public), live slices \(self.scrollView.live.count), \
            prepared \(self.chapters.count), place \(anchor.chapterIndex):\(anchor.utf16Offset), kept \(self.keepsAnchor), \
            offset \(Int(self.scrollView.contentOffset.y)), blocks \(extents, privacy: .public)
            """)
    }
}
