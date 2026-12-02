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

    /// Scrolls the sentence's first line to the follow line, a fifth of the way down the
    /// readable band (raised for a tall sentence), unless `FollowLine` leaves it where it is
    /// (read-along, requests-10 decision 64: continuous, or the step style for `.follow`
    /// under Reduce Motion or VoiceOver; a sentence between the band's top and the line is
    /// never pulled down). Following does nothing while the finger, momentum, a scrub, the
    /// menu or our own animation (other than following) has the text; an explicit reveal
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
        guard needsFollowMove(sentence, kind: kind) else { return }
        var stopped = false
        if kind.isExplicit {
            closeMenu()
            stopped = stopMoving()
            if stopped { Self.logger.info("Reveal stopped the moving text at offset \(Int(self.scrollView.contentOffset.y))") }
        } else {
            guard isAtRest || isAnimatingFollow, !isMenuUp else {
                #if DEBUG
                    Self.logger.info("Follow: refused (\(self.isMenuUp ? "menu up" : "text moving", privacy: .public))")
                #endif
                return
            }
        }
        // A neighbor ready to join joins first.
        applyWindow()
        guard blocks[sentence.chapterIndex]?.layout == layoutCount, stripLayout == layoutCount, let geometry,
            let offset = geometry.followOffset(
                for: sentence, in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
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

    /// Whether the sentence moves (`FollowLine.needsMove` in the readable band): always while
    /// it is not laid out where the text is.
    private func needsFollowMove(_ sentence: ListeningMark, kind: Reveal) -> Bool {
        guard let geometry,
            let span = geometry.screenSpan(of: sentence, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y)
        else { return true }
        let steps = kind == .follow && (UIAccessibility.isReduceMotionEnabled || UIAccessibility.isVoiceOverRunning)
        let band = readableBand
        let needs = FollowLine.needsMove(
            top: span.lowerBound, bottom: span.upperBound, in: band, style: steps ? .step : .continuous)
        #if DEBUG
            let target = FollowLine.target(in: band, sentenceHeight: span.upperBound - span.lowerBound)
            Self.logger.info(
                """
                Follow (\(steps ? "step" : "continuous", privacy: .public)): \(needs ? "to move" : "in place", privacy: .public), \
                band \(Int(band.lowerBound.rounded()))–\(Int(band.upperBound.rounded())), \
                line \(Int(FollowLine.line(in: band).rounded())), top \(Int(span.lowerBound.rounded())) → \
                \(Int((needs ? target : span.lowerBound).rounded()))
                """)
        #endif
        return needs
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

    /// Some of its lines in the readable band (requests-6 decision 54), not only under the
    /// Dynamic Island, the home indicator, the bars shown or the reader's player sheet.
    func isShowing(_ sentence: ListeningMark) -> Bool {
        geometry?.isShowing(
            sentence, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y, readable: readableBand) ?? false
    }

    var place: TextPosition? {
        keepsAnchor ? anchor : (livePlace ?? anchor)
    }

    /// The reader's player sheet came, moved or went: the room under the strip's end follows
    /// it (`updateRoom`); nothing else moves.
    func playerSheetMoved() {
        updateRoom()
    }

    /// Whether Back to Listening Position's reveal would move the text now (`Reveal.back`):
    /// it would unless the sentence is laid out where the text is and the text already
    /// stands where the reveal puts it, as near as the strip's ends and the room under it
    /// allow (a chapter's title under the top bar at the book's start). Always while a
    /// chapter is on its way.
    func revealMoves(_ sentence: ListeningMark) -> Bool {
        guard let geometry, target == nil, stripLayout == layoutCount, blocks[sentence.chapterIndex]?.layout == layoutCount
        else { return true }
        let offset = geometry.followOffset(
            for: sentence, in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
        return ScrollGeometry.moves(from: scrollView.contentOffset.y, to: offset)
    }

    func releaseMemory() {
        releaseWindow()
    }

    func memoryReturned() {
        applyWindow()
    }
}
