import CoreModel
import OSLog
import QuartzCore
import ReaderLayout
import UIKit

// The bottom bar's scrub in the scrolling reader (design.md §1.8 "Scroll", §1.12–§1.13): the
// place's chapter (for a long TXT chapter, the part), scrolled smoothly within its range,
// from its first line at the band's top to its last line at the band's bottom
// (`ScrollGeometry.chapterRange`), which includes where the scrub began. A part joined to
// others reads on into them, but the scrub never leaves it.
//
// One offset per display frame, at most a quarter of a screen per frame (`scrubStep`): a
// slice coming on screen with no image yet would be drawn on the main actor, and within
// that the slices coming on screen were tiled in the overscan (half a screen) two frames
// earlier and drawn off it.
// Offsets are worked out from the block every frame, since joins above move its origin.
// While it lasts the finger's pan is off, the window releases nothing, following the voice
// cannot move the text, and nothing is reported or saved until it ends, with one report and
// one save.
extension ScrollReaderController {
    /// The chapter on screen as the scrubber sees it: nil while a chapter is on its way (a
    /// jump, a new layout). While a scrub goes to a place the text has not reached yet, that
    /// place is the position, so a report mid-scrub (a column that grew) leaves the dot where
    /// the finger put it.
    func scrubSpan() -> ScrubSpan? {
        guard let geometry, target == nil, stripLayout == layoutCount, let chapter = isScrubbing ? scrubChapter : placeChapter,
            let block = strip.block(chapter: chapter), let column = blockColumns[chapter], let range = scrubRange(of: chapter)
        else { return nil }
        let offset = isScrubbing ? scrubTarget.map { block.origin + $0 } ?? scrollView.contentOffset.y : scrollView.contentOffset.y
        let position = geometry.fraction(of: offset, in: range)
        return .fraction(
            chapter: chapter, position: position, fits: ScrollGeometry.fits(range),
            shownFraction: shownFraction(of: chapter, rangeFraction: position, range: range), startIsFinal: column.reachesStart,
            endIsFinal: column.reachesEnd)
    }

    func beginScrub() {
        guard !isScrubbing, let chapter = placeChapter, let block = strip.block(chapter: chapter) else { return }
        isScrubbing = true
        scrubChapter = chapter
        scrubTarget = nil
        closeMenu()
        // Our own animation (following, the chapter's start), then a fling's momentum.
        stopFollowAnimation()
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        // A second finger cannot pan the text the scrub moves.
        scrollView.panGestureRecognizer.isEnabled = false
        scrubHold = scrollView.contentOffset.y - block.origin
    }

    /// Stores where `position` (a fraction of the range) is in the chapter; the next display
    /// frames move the text there.
    func scrub(to position: Double) {
        guard isScrubbing, let geometry, let chapter = scrubChapter, let block = strip.block(chapter: chapter),
            let range = scrubRange(of: chapter)
        else { return }
        scrubTarget = geometry.offset(atFraction: position, in: range) - block.origin
        startScrubLink()
    }

    func endScrub(moved: Bool) {
        guard isScrubbing else { return }
        // What is still pending, at once.
        if let goal = scrubGoal(), abs(goal - scrollView.contentOffset.y) >= 0.5 { setOffset(goal) }
        stopScrubLink()
        scrollView.panGestureRecognizer.isEnabled = true
        isScrubbing = false
        scrubChapter = nil
        scrubHold = nil
        scrubTarget = nil
        if moved { keepsAnchor = false }
        settle()
    }

    /// Something is about to lay the text out again, jump, or leave the screen: a scrub ends
    /// first, saved, and the bar comes back (the model ends it, which calls
    /// `endScrub(moved:)`; a surface no longer the model's ends its own).
    func interruptScrub() {
        guard isScrubbing else { return }
        if isAttached { reader.surfaceScrubInterrupted() }
        guard isScrubbing else { return }
        let held = scrubChapter.flatMap { strip.block(chapter: $0) }.flatMap { block in scrubHold.map { block.origin + $0 } }
        endScrub(moved: scrubTarget != nil || held.map { abs(scrollView.contentOffset.y - $0) >= 0.5 } ?? true)
    }

    // MARK: - The range

    /// The scrubbed (or the place's) chapter's range, including the offset the scrub began
    /// at; at rest, the offset now, when it is within a screen of the chapter (a reading top
    /// in its lead, or in the previous chapter's tail where the place is this chapter's
    /// start).
    func scrubRange(of chapter: Int) -> ClosedRange<CGFloat>? {
        guard let geometry, let block = strip.block(chapter: chapter) else { return nil }
        if isScrubbing {
            return geometry.chapterRange(
                of: chapter, in: strip, columns: blockColumns, including: scrubHold.map { block.origin + $0 })
        }
        guard let plain = geometry.chapterRange(of: chapter, in: strip, columns: blockColumns) else { return nil }
        let offset = scrollView.contentOffset.y
        let outside = max(plain.lowerBound - offset, offset - plain.upperBound, 0)
        guard outside > 0, outside <= geometry.screen else { return plain }
        return geometry.chapterRange(of: chapter, in: strip, columns: blockColumns, including: offset)
    }

    /// The chapter's shown fraction (design.md §1.6), the measure of the scrubber's label,
    /// "Position in Chapter" and VoiceOver's scroll status: while its column is complete,
    /// where the text is in its range (all of it for a chapter that fits the band); while it
    /// is not, the range covers only what is laid out, so the place's share of its text.
    func shownFraction(of chapter: Int, rangeFraction: Double, range: ClosedRange<CGFloat>) -> Double {
        guard let column = blockColumns[chapter], !column.isComplete else {
            return ScrollGeometry.fits(range) ? 1 : rangeFraction
        }
        guard let place = livePlace, place.chapterIndex == chapter else { return rangeFraction }
        return Double(place.utf16Offset) / Double(max(column.chapterLength, 1))
    }

    /// The shown fraction of the place's chapter now; nil while it is not in the strip.
    func shownFraction(of chapter: Int) -> Double? {
        guard let geometry, let range = scrubRange(of: chapter) else { return nil }
        let position = geometry.fraction(of: scrollView.contentOffset.y, in: range)
        return shownFraction(of: chapter, rangeFraction: position, range: range)
    }

    /// Where the scrub takes the text now, in the strip as it is; nil when nothing is
    /// pending.
    private func scrubGoal() -> CGFloat? {
        guard let target = scrubTarget, let chapter = scrubChapter, let block = strip.block(chapter: chapter),
            let range = scrubRange(of: chapter)
        else { return nil }
        return min(max(block.origin + target, range.lowerBound), range.upperBound)
    }

    // MARK: - Display link

    /// The most the text moves in one frame: a quarter of a screen, half the overscan, so
    /// the slices coming on screen were tiled and set drawing off the main actor two frames
    /// earlier (design.md §10's fallback: at half a screen the bench saw slices come on
    /// screen before their image, and frames over the scroll's own by more than 10%).
    var scrubStep: CGFloat {
        max((scrollView.overscan / 2).rounded(), 1)
    }

    private func startScrubLink() {
        if let scrubLink {
            scrubLink.isPaused = false
            return
        }
        let link = CADisplayLink(target: ScrollScrubLinkProxy(self), selector: #selector(ScrollScrubLinkProxy.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        scrubLink = link
    }

    func stopScrubLink() {
        scrubLink?.invalidate()
        scrubLink = nil
    }

    /// One display frame: the text moves toward the scrub's place by at most `scrubStep`;
    /// the link rests once it is there.
    fileprivate func scrubFrame() {
        guard isScrubbing, let goal = scrubGoal() else {
            scrubTarget = nil
            scrubLink?.isPaused = true
            return
        }
        let current = scrollView.contentOffset.y
        let remaining = goal - current
        guard abs(remaining) >= 0.5 else {
            scrubTarget = nil
            scrubLink?.isPaused = true
            return
        }
        let step = remaining > 0 ? min(remaining, scrubStep) : max(remaining, -scrubStep)
        #if DEBUG
            let measured = bench?.measuresScrubFrames == true ? ScrollBench.FrameStart(self) : nil
        #endif
        setOffset((current + step).rounded())
        #if DEBUG
            if let measured { bench?.scrubFrameApplied(measured, self) }
        #endif
        // A join above may have moved the goal with the text.
        if let goal = scrubGoal(), abs(goal - scrollView.contentOffset.y) < 0.5 {
            scrubTarget = nil
            scrubLink?.isPaused = true
        }
    }
}

/// The display link's target, holding the reader weakly: a `CADisplayLink` retains its
/// target, which would keep a closed reader alive until the link is invalidated.
private final class ScrollScrubLinkProxy: NSObject {
    private weak var controller: ScrollReaderController?

    init(_ controller: ScrollReaderController) {
        self.controller = controller
        super.init()
        #if DEBUG
            Self.logger.debug("Scrub link proxy made (scroll)")
        #endif
    }

    isolated deinit {
        #if DEBUG
            Self.logger.debug("Scrub link proxy released (scroll)")
        #endif
    }

    @objc func tick(_ link: CADisplayLink) {
        controller?.scrubFrame()
    }

    #if DEBUG
        private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Reader")
    #endif
}
