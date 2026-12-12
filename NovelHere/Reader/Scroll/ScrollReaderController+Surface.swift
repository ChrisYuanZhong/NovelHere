import CoreModel
import OSLog
import UIKit

// What the reader's model asks of the scrolling text (`ReaderSurface`). `setStyle`,
// `setBackground` and `setChrome` are the controller's own.
extension ScrollReaderController: ReaderSurface {
    /// A jump: the place, kept until the user moves the text, where Play starts meanwhile
    /// (decision 93); shown as `place(_:mark:kind:)` says.
    func show(_ position: TextPosition, mark: Range<Int>?) {
        place(position, mark: mark, kind: .jump)
    }

    /// The book's opening, or a switch of the page turn: the place, kept as a jump's, but
    /// Play starts on the follow line once the text is shown (decision 118).
    func showReadingPlace(_ position: TextPosition) {
        place(position, mark: nil, kind: .opening)
    }

    /// The place, kept until the user moves the text: a chapter's top when the position is
    /// in its first band, else the position's line at the band's top. A chapter not in the
    /// strip is read first, the text on screen staying meanwhile; a search hit is marked
    /// once shown. A scrub ends first, saved where it is.
    private func place(_ position: TextPosition, mark: Range<Int>?, kind: TargetKind) {
        interruptScrub()
        closeMenu()
        // A fling still coasting stops here, or it would carry the text past the jump's
        // place, and that place would be saved at its rest while the screen showed another.
        stopMomentum()
        anchor = position
        keepsAnchor = true
        keptJump = kind == .jump
        pendingMark = mark.map { (position.chapterIndex, $0) }
        go(to: Target(position: position, kind: kind))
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
    /// How it moves is `RevealPlan.scroll`: every explicit reveal glides there (decisions
    /// 58, 69, `glide(to:sentence:)`), from a chapter not in the strip from a screen short of
    /// it on the side the text comes from; a second explicit reveal of the sentence a glide
    /// is heading to leaves that glide alone; with the app not in front, or under Reduce
    /// Motion, it is set at once.
    func reveal(_ sentence: ListeningMark, as kind: Reveal) {
        guard !isScrubbing else { return }
        let position = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        var following = Target(position: position, kind: .follow(sentence))
        // Nothing is shown yet: the book opens at the sentence.
        if strip.blocks.isEmpty {
            anchor = position
            keepsAnchor = true
            keptJump = false
            go(to: following)
            return
        }
        let canAnimate = canAnimateReveal
        // The second reveal of one Play (the reader's own and the snapshot's): one glide.
        if RevealPlan.scroll(
            kind: kind, sentence: position, distance: nil, bandHeight: 0, glidingTo: glidingTo, canAnimate: canAnimate)
            == .none
        {
            #if DEBUG
                Self.logger.info("Reveal: a glide already goes to \(position.chapterIndex):\(position.utf16Offset)")
            #endif
            return
        }
        if kind.isExplicit, canAnimate { following.glide = travel(to: position) }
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
                for: onStrip(sentence), in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
        else {
            go(to: following)
            return
        }
        let plan = RevealPlan.scroll(
            kind: kind, sentence: position, distance: offset - scrollView.contentOffset.y,
            bandHeight: geometry.band.height, glidingTo: nil, canAnimate: canAnimate)
        #if DEBUG
            Self.logger.info(
                "Reveal (\(kind.isExplicit ? "explicit" : "follow", privacy: .public)): \(String(describing: plan), privacy: .public), \(Int(offset - self.scrollView.contentOffset.y)) pt")
        #endif
        move(to: offset, sentence: position, as: plan, stopped: stopped)
    }

    /// Carries out a reveal's plan: the glide, the animated follow, the offset at once, or
    /// (already there) a stopped fling coming to rest where it is.
    func move(to offset: CGFloat, sentence: TextPosition, as plan: RevealPlan, stopped: Bool) {
        switch plan {
        case .glide:
            glide(to: offset, sentence: sentence)
        case .animated:
            keepsAnchor = false
            isAnimatingFollow = true
            scrollView.setContentOffset(CGPoint(x: 0, y: offset), animated: true)
        case .atOnce:
            keepsAnchor = false
            setOffset(offset)
            settle()
        case .none:
            if stopped { settle() }
        }
    }

    /// Whether a reveal may be animated now (decisions 58, 64, 69): not under Reduce Motion,
    /// and only while the view is in a window whose scene is in front. In the background (the
    /// lock screen, Siri, a car) display frames never come, so every move is made at once.
    var canAnimateReveal: Bool {
        !UIAccessibility.isReduceMotionEnabled && view.window?.windowScene?.activationState == .foregroundActive
    }

    /// The sentence the glide under way, or a glide waiting for its chapter, takes the text to.
    var glidingTo: TextPosition? {
        if let glideSentence { return glideSentence }
        if let target, target.glide != nil { return target.position }
        return nil
    }

    /// Whether the sentence moves (`FollowLine.needsMove` in the readable band): always while
    /// it is not laid out where the text is.
    private func needsFollowMove(_ sentence: ListeningMark, kind: Reveal) -> Bool {
        guard let geometry,
            let span = geometry.screenSpan(of: onStrip(sentence), in: strip, columns: blockColumns, offset: scrollView.contentOffset.y)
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
        stopMomentum()
        return wasMoving
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    /// The chapter a block of the strip draws (an older layout's while a new one comes: the
    /// text on screen, which the live place is found in), else the one made ready.
    func shownChapter(_ index: Int) -> ReaderChapter? {
        (blocks[index] ?? chapters[index])?.chapter
    }

    // `textChanged(at:)` is `+TextChange`'s.

    // `isMenuUp` is `+Selection`'s.

    /// Some of its lines in the readable band (requests-6 decision 54), not only under the
    /// Dynamic Island, the home indicator, the bars shown or the reader's player sheet.
    func isShowing(_ sentence: ListeningMark) -> Bool {
        geometry?.isShowing(
            onStrip(sentence), in: strip, columns: blockColumns, offset: scrollView.contentOffset.y,
            readable: readableBand) ?? false
    }

    /// Its first line's top in the readable band (`FollowLine.startsInside`); false while it
    /// is not laid out where the text is.
    func startsOnScreen(_ sentence: ListeningMark) -> Bool {
        let offset = scrollView.contentOffset.y
        guard let span = geometry?.screenSpan(of: onStrip(sentence), in: strip, columns: blockColumns, offset: offset)
        else { return false }
        return FollowLine.startsInside(top: span.lowerBound, of: readableBand)
    }

    var place: TextPosition? {
        keepsAnchor ? anchor : (livePlace ?? anchor)
    }

    /// The line on the follow line of the band now (decision 93, `ScrollGeometry.playPlace`);
    /// the place after a jump, until the text moves (`keptJump`), at the strip's top and while
    /// a chapter is on its way (`ScrollPlayStart.playPlace`). The place the book opened at
    /// (decision 118) and a new layout's kept place (a rotation, the text's size) are no
    /// jump's: once their chapter shows, Play starts on the follow line, at the strip's top
    /// too when the place lies below that line (`ScrollPlayStart.placeGivesWay`).
    ///
    /// While the strip's chapters are read again after a change of the book's text
    /// (`textCheck`, decision 121) the strip is the text of before and the place kept the
    /// new text's already: the place it is, not a line of the old strip, whose offsets the
    /// reader would take for the new text's (as `settle` and `applyWindow` wait too).
    var playPlace: ReaderPlayPlace? {
        let offset = scrollView.contentOffset.y
        let kept: ScrollPlayStart.Kept? = keepsAnchor ? (keptJump ? .jump : .layout) : nil
        let isShown = ScrollPlayStart.isShown(
            stripIsLaidOut: stripLayout == layoutCount, hasTarget: target != nil, checksText: textCheck != nil)
        let line = isShown ? geometry?.playPlace(in: strip, columns: blockColumns, offset: offset, band: readableBand) : nil
        return ScrollPlayStart.playPlace(kept: kept, offset: offset, isShown: isShown, place: place, line: line)
    }

    /// The scrolling text shows no pages.
    var showsPages: Bool { false }

    /// The reader's player sheet came, moved or went: the room under the strip's end follows
    /// it (`updateRoom`); nothing else moves.
    func playerSheetMoved() {
        updateRoom()
    }

    /// The readable band's worth, as VoiceOver's scroll moves it (`readingScroll`): into the
    /// next or previous chapter at a strip's end. Not under a finger's scrub.
    func keyboardMove(forward: Bool) -> Bool {
        guard !isScrubbing else { return false }
        return readingScroll(forward: forward)
    }

    /// Whether Back to Listening Position's reveal would move the text now (`Reveal.explicit`):
    /// it would unless the sentence is laid out where the text is and the text already
    /// stands where the reveal puts it, as near as the strip's ends and the room under it
    /// allow (a chapter's title under the top bar at the book's start). Always while a
    /// chapter is on its way.
    func revealMoves(_ sentence: ListeningMark) -> Bool {
        guard let geometry, target == nil, stripLayout == layoutCount, blocks[sentence.chapterIndex]?.layout == layoutCount
        else { return true }
        let offset = geometry.followOffset(
            for: onStrip(sentence), in: strip, columns: blockColumns, band: readableBand, room: bottomRoom)
        return ScrollGeometry.moves(from: scrollView.contentOffset.y, to: offset)
    }

    /// The sentence laid out where the text is shown, its first line inside the band, or the
    /// text already as near it as the strip's ends allow (`ScrollGeometry.playsStopped`): Play's
    /// reveal of it leaves the text or moves it on, never back. False while a chapter is on
    /// its way.
    func playsStoppedSentence(_ sentence: ListeningMark) -> Bool {
        guard let geometry, target == nil, stripLayout == layoutCount, blocks[sentence.chapterIndex]?.layout == layoutCount
        else { return false }
        return geometry.playsStopped(
            onStrip(sentence), in: strip, columns: blockColumns, offset: scrollView.contentOffset.y, band: readableBand,
            room: bottomRoom)
    }

    func releaseMemory() {
        releaseWindow()
    }

    func memoryReturned() {
        applyWindow()
    }
}
