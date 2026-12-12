import CoreModel
import OSLog
import UIKit

// Scrolling (PLAN 4.5, 6.11): the finger moves the text and the strip follows the screen;
// following the voice scrolls without fighting the finger; every frame tells the reader's
// model what is on screen (回到朗读位置, requests-6 decision 47); and every rest reports the
// place to the model, which saves it. A scrub (`+Scrub`) moves the text with no rest until it
// ends; the status bar's tap goes to the chapter's start (`+ChapterStart`).
extension ScrollReaderController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Other lines are in the band now, shifted or scrolled.
        self.scrollView.readingElement.linesMoved()
        guard !isShifting else { return }
        applyWindow()
        if isAttached { reader.surfaceVisibleTextChanged() }
    }

    /// The finger takes the text: the place is live from now on, the menu goes, our own
    /// animation stops, and read-along detaches until the text rests (decision 73).
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        keepsAnchor = false
        isAnimatingFollow = false
        isAnimatingToStart = false
        endReturnGlide()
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

    /// A fling's momentum ran out: the end of the user's move, a touch for read-along. Not
    /// a rest when an explicit reveal stopped it: the text moves on to the sentence.
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        reader.surfaceEndedMoving()
        guard !isStoppingMomentum else { return }
        settle()
    }

    /// Our own animation reached its end: a rest. Not when we stopped it to move on
    /// (`isStoppingOwnAnimation`): the move that follows reports its own rest.
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isAnimatingFollow = false
        isAnimatingToStart = false
        guard !isStoppingOwnAnimation else { return }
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
        stopOwnScrollAnimation()
        scrollView.contentOffset = CGPoint(x: 0, y: offset)
    }

    /// Stops our own animated scroll (following the voice, to a chapter's start, or an
    /// explicit reveal's glide) where it is, with no rest reported there: UIKit ends the
    /// animation at once (`scrollViewDidEndScrollingAnimation`), but every caller moves the
    /// text on and reports its own rest. A rest here would decide a user's jump or chapter
    /// move at the place it left (decision 73), and mark a search hit on the old screen.
    func stopOwnScrollAnimation() {
        endReturnGlide()
        guard isAnimatingFollow || isAnimatingToStart else { return }
        isAnimatingFollow = false
        isAnimatingToStart = false
        isStoppingOwnAnimation = true
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        isStoppingOwnAnimation = false
    }

    /// Stops a fling's momentum and a drag's hold on the offset where the text is now, with
    /// no rest reported there (`isStoppingMomentum`): setting `contentOffset` alone leaves a
    /// deceleration running from the new offset.
    func stopMomentum() {
        guard scrollView.isDecelerating || scrollView.isDragging else { return }
        isStoppingMomentum = true
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        isStoppingMomentum = false
    }

    /// Scrolls so the sentence's first line is at its target in the readable band (a fifth of
    /// the way down, `ScrollGeometry.followOffset`) as read-along does (`RevealPlan.scroll`):
    /// animated for a move under a band and a half, else at once. The place is live after it.
    /// False when the text is already there.
    @discardableResult
    func follow(_ sentence: ListeningMark) -> Bool {
        guard let geometry,
            let offset = geometry.followOffset(
                for: onStrip(sentence), in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
        else {
            return false
        }
        let position = sentence.start
        let plan = RevealPlan.scroll(
            kind: .follow, sentence: position, distance: offset - scrollView.contentOffset.y,
            bandHeight: geometry.band.height, glidingTo: nil, canAnimate: canAnimateReveal)
        guard plan != .none else { return false }
        move(to: offset, sentence: position, as: plan, stopped: false)
        return true
    }

    // MARK: - The explicit reveals' glide (decisions 58, 69)

    /// Glides the text to `offset` (`ReturnGlide`), bringing `sentence` into view: in the same
    /// time however far, from where it is, or, from farther than the glide's reach, from a
    /// screen short of it, set at once. The place is live after it, and its end is a rest.
    /// While it lasts, changes above the screen wait (`canShiftNow`), so the offsets stay
    /// those of the strip it began in. At once under Reduce Motion and with the app not in
    /// front (`canAnimateReveal`).
    func glide(to offset: CGFloat, sentence: TextPosition) {
        guard let geometry else { return }
        stopOwnScrollAnimation()
        keepsAnchor = false
        guard canAnimateReveal else {
            setOffset(offset)
            settle()
            return
        }
        isGliding = true
        glideSentence = sentence
        #if DEBUG
            Self.glideCount += 1
        #endif
        let current = scrollView.contentOffset.y
        let start = geometry.clamped(
            ReturnGlide.startOffset(from: current, to: offset, screen: geometry.screen), in: strip, room: bottomRoom)
        // Drawn before the screen is next drawn (`ReadingScrollView.tile`).
        if abs(start - current) >= 0.5 { scrollView.contentOffset = CGPoint(x: 0, y: start) }
        returnGlide = ReturnGlide(from: start, to: offset, start: CACurrentMediaTime())
        #if DEBUG
            glideTrace = GlideTrace(distance: offset - current, jumped: start - current)
        #endif
        glideLink?.invalidate()
        glideLink = ScrollDisplayLink.make(for: self, name: "Glide") { controller, link in controller.glideFrame(link) }
    }

    /// One display frame of the glide: the offset for when the frame shows, on the pixel
    /// grid; the last frame comes to rest.
    private func glideFrame(_ link: CADisplayLink) {
        guard let glide = returnGlide else {
            endReturnGlide()
            return
        }
        let scale = max(scrollView.traitCollection.displayScale, 1)
        let offset = (glide.offset(at: link.targetTimestamp) * scale).rounded() / scale
        if abs(offset - scrollView.contentOffset.y) >= 0.5 / scale { scrollView.contentOffset = CGPoint(x: 0, y: offset) }
        #if DEBUG
            // Tiled now, as it would be before this frame's commit, so a slice left blank
            // on screen shows.
            scrollView.layoutIfNeeded()
            glideTrace?.frame(link, blank: hasBlankSlice)
        #endif
        guard glide.isFinished(at: link.targetTimestamp) else { return }
        #if DEBUG
            if let glideTrace { Self.logger.info("\(glideTrace.summary, privacy: .public)") }
        #endif
        endReturnGlide()
        settle()
    }

    /// The glide stops where the text is (a finger took it, or another move of ours began).
    func endReturnGlide() {
        glideLink?.invalidate()
        glideLink = nil
        returnGlide = nil
        glideSentence = nil
        isGliding = false
        #if DEBUG
            glideTrace = nil
        #endif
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
        // Nor while the strip's chapters are read again after a change of the book's text
        // (decision 121): the place is the new text's already, and the strip's may not be.
        guard let geometry, !strip.blocks.isEmpty, target == nil, stripLayout == layoutCount, textCheck == nil else { return }
        syncStrip()
        applyWindow()
        // The room the player sheet left behind goes as far as the text no longer uses it.
        updateRoom()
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
        #if DEBUG
            logRest(anchor)
            startBenchIfAsked()
        #endif
        guard isAttached else { return }
        let chapter = blocks[anchor.chapterIndex]?.chapter
        reader.surfaceSettled(
            at: anchor, title: chapter?.title ?? "", visible: onScreen ?? anchor.utf16Offset...anchor.utf16Offset,
            offsets: chapter?.map)
    }

    #if DEBUG
        /// Where the text came to rest, by offsets only (no book text), for the simulator
        /// checks: the chapters resident and the slices alive.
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

        /// A slice view meeting the screen shows nothing although its slice is set: its
        /// render has not come back.
        var hasBlankSlice: Bool {
            let bounds = scrollView.bounds
            return scrollView.live.values.contains { view in
                view.content != nil && view.layer.contents == nil && view.frame.intersects(bounds)
            }
        }
    #endif
}

#if DEBUG
    /// What one glide did, for the simulator checks of decisions 58 and 69: its distance, the part set
    /// at once, its frames, those dropped (a display frame the link missed) and those with a
    /// slice on screen still blank.
    struct GlideTrace {
        let distance: CGFloat
        let jumped: CGFloat
        private var frames = 0
        private var dropped = 0
        private var blank = 0
        private var first: CFTimeInterval?
        private var last: CFTimeInterval?

        init(distance: CGFloat, jumped: CGFloat) {
            self.distance = distance
            self.jumped = jumped
        }

        mutating func frame(_ link: CADisplayLink, blank isBlank: Bool) {
            let interval = link.targetTimestamp - link.timestamp
            if let last, interval > 0 {
                dropped += max(Int(((link.timestamp - last) / interval).rounded()) - 1, 0)
            }
            if first == nil { first = link.timestamp }
            last = link.timestamp
            frames += 1
            if isBlank { blank += 1 }
        }

        var summary: String {
            let milliseconds = ((last ?? 0) - (first ?? 0)) * 1000
            return String(
                format: "Return glide: %.0f pt (%.0f set at once), %d frames over %.0f ms, %d dropped, %d with a blank slice",
                distance, jumped, frames, milliseconds, dropped, blank)
        }
    }
#endif
