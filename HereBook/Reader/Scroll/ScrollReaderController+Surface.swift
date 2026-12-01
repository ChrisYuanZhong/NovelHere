import CoreModel
import OSLog
import UIKit

// What the reader's model asks of the scrolling text (`ReaderSurface`). `setStyle`,
// `setBackground` and `setChrome` are the controller's own.
extension ScrollReaderController: ReaderSurface {
    /// The place, kept until the user moves the text: a chapter's top when the position is
    /// in its first band, else the position's line at the band's top. A chapter not in the
    /// strip is read first, the text on screen staying meanwhile; a search hit is marked
    /// once shown. A scrub ends first, saved where it is.
    func show(_ position: TextPosition, mark: Range<Int>?) {
        interruptScrub()
        closeMenu()
        anchor = position
        keepsAnchor = true
        pendingMark = mark.map { (position.chapterIndex, $0) }
        go(to: Target(position: position, kind: .jump))
    }

    /// Scrolls the sentence a fifth of the way down the band, unless it is where following
    /// leaves it. Auto-follow does nothing while the finger, momentum, a scrub, the menu or
    /// our own animation (other than following) has the text; an explicit reveal
    /// (requests-6 decisions 48, 53) closes the menu and stops a fling or our own animation
    /// where it is, then moves, so the first tap on 回到朗读位置 works while the text still
    /// glides. In another chapter: scrolled to when in the strip, else shown as a jump is.
    /// Back to Listening Position always glides there (decision 58, `glide(to:)`); from a
    /// chapter not in the strip, from a screen short of it on the side the text comes from.
    func reveal(_ sentence: ListeningMark, as kind: Reveal) {
        guard !isScrubbing else { return }
        let position = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        var following = Target(position: position, kind: .follow(sentence))
        // Nothing is shown yet: the book opens at the sentence.
        if strip.blocks.isEmpty {
            anchor = position
            keepsAnchor = true
            go(to: following)
            return
        }
        if kind == .back { following.glide = travel(to: position) }
        // Already on its way to the chapter: it goes to this sentence instead (a chapter that
        // could not be read is read again below).
        if let target, target.position.chapterIndex == sentence.chapterIndex, case .follow = target.kind,
            !failed.refuses(sentence.chapterIndex)
        {
            self.target = following
            return
        }
        guard !isShowing(sentence, entirely: true) else { return }
        var stopped = false
        if kind.isExplicit {
            closeMenu()
            stopped = stopMoving()
            if stopped { Self.logger.info("Reveal stopped the moving text at offset \(Int(self.scrollView.contentOffset.y))") }
        } else {
            guard isAtRest || isAnimatingFollow, !isMenuUp else { return }
        }
        // A neighbor ready to join joins first.
        applyWindow()
        guard blocks[sentence.chapterIndex]?.layout == layoutCount, stripLayout == layoutCount, let geometry,
            let offset = geometry.followOffset(for: sentence, in: strip, columns: blockColumns)
        else {
            go(to: following)
            return
        }
        if kind == .back, abs(offset - scrollView.contentOffset.y) >= 0.5 {
            glide(to: offset)
        } else if !follow(sentence), stopped {
            // Already there once stopped: the stopped fling comes to rest here.
            settle()
        }
    }

    /// Which way the text moves through the book to `position` from the place.
    private func travel(to position: TextPosition) -> ReturnGlide.Travel {
        guard let here = livePlace ?? anchor else { return .down }
        let isAfter = (position.chapterIndex, position.utf16Offset) >= (here.chapterIndex, here.utf16Offset)
        return isAfter ? .down : .up
    }

    /// Stops a fling's momentum, a drag's hold on the offset, and our own animation, where
    /// the text is now, with no rest reported there (the scroll view ends the momentum at
    /// once, `isStoppingMomentum`): the reveal's move comes to rest. True when something was
    /// moving.
    private func stopMoving() -> Bool {
        let wasMoving = !isAtRest
        stopOwnScrollAnimation()
        if scrollView.isDecelerating || scrollView.isDragging {
            isStoppingMomentum = true
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            isStoppingMomentum = false
        }
        return wasMoving
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    // `isMenuUp` is `+Selection`'s.

    /// Partly: some of its lines in the readable band (requests-6 decision 54), not only
    /// under the Dynamic Island, the home indicator or the bars shown. Entirely: where
    /// following leaves it, clear of the bars shown too.
    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool {
        geometry?.isShowing(
            sentence, entirely: entirely, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y,
            readable: readableBand) ?? false
    }

    var place: TextPosition? {
        keepsAnchor ? anchor : (livePlace ?? anchor)
    }

    func releaseMemory() {
        releaseWindow()
    }

    func memoryReturned() {
        applyWindow()
    }
}
