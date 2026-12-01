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
    /// leaves it. Auto-follow does nothing while the finger, momentum, a scrub or the menu
    /// has the text; an explicit reveal (requests-6 decisions 48, 53) closes the menu and
    /// stops a fling or our own animation where it is, then moves, so the first tap on
    /// 回到朗读位置 works while the text still glides. In another chapter: scrolled to when
    /// in the strip, else shown as a jump is.
    func reveal(_ sentence: ListeningMark, explicit: Bool) {
        guard !isScrubbing else { return }
        let position = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        let following = Target(position: position, kind: .follow(sentence))
        // Nothing is shown yet: the book opens at the sentence.
        if strip.blocks.isEmpty {
            anchor = position
            keepsAnchor = true
            go(to: following)
            return
        }
        if let target, target.position.chapterIndex == sentence.chapterIndex, case .follow = target.kind {
            self.target = following
            return
        }
        guard !isShowing(sentence, entirely: true) else { return }
        var stopped = false
        if explicit {
            closeMenu()
            stopped = stopMoving()
            if stopped { Self.logger.info("Reveal stopped the moving text at offset \(Int(self.scrollView.contentOffset.y))") }
        } else {
            guard isAtRest || isAnimatingFollow, !isMenuUp else { return }
        }
        // A neighbor ready to join joins first.
        applyWindow()
        if blocks[sentence.chapterIndex]?.layout == layoutCount, stripLayout == layoutCount,
            geometry?.followOffset(for: sentence, in: strip, columns: blockColumns) != nil
        {
            // Already there once stopped: the stopped fling comes to rest here.
            if !follow(sentence), stopped { settle() }
        } else {
            go(to: following)
        }
    }

    /// Stops a fling's momentum, a drag's hold on the offset, and our own animation, where
    /// the text is now, with no rest reported there (the scroll view ends the momentum at
    /// once, `isStoppingMomentum`): the reveal's move comes to rest. True when something was
    /// moving.
    private func stopMoving() -> Bool {
        let wasMoving = !isAtRest
        stopFollowAnimation()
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

    // `isMenuUp` is the controller's stored property, set by `+Selection`.

    /// Partly: some of its lines in the readable band (requests-6 decision 54), not only
    /// under the Dynamic Island, the home indicator or the bars shown. Entirely: where
    /// following leaves it, clear of the bars shown too.
    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool {
        geometry?.isShowing(
            sentence, entirely: entirely, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y,
            readable: readableBand) ?? false
    }

    /// Where text counts as on screen now (`ReadableBand`), in screen y.
    var readableBand: Range<CGFloat> {
        ReadableBand.of(
            height: view.bounds.height, viewInsets: view.safeAreaInsets,
            windowInsets: view.window?.safeAreaInsets ?? view.safeAreaInsets, bottomBarInset: chrome.bottomBarInset)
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
