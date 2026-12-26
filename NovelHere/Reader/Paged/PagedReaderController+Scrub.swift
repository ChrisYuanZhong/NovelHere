import CoreModel
import OSLog
import QuartzCore
import ReaderLayout
import UIKit

// The bottom bar's scrub in the paged reader (design.md §1.8 "Paged", §1.12–§1.13): the
// chapter on screen (for a long TXT chapter, the part) page by page. The page itself is the
// step (requests-5 decision 44): a continuous follow would need pages between pages, which
// the page view does not have.
//
// Each page step plays the page turn's own animation in the step's direction (requests-5
// decision 45): Slide slides, Curl curls, No Animation stays instant. Only one turn is ever in
// flight. Steps reached during it wait, coalesced to the latest, and the turn after goes
// straight to that page: one animation, however many pages it skips. It starts on the run-loop
// turn after the last one's completion, never inside it, so the page view never sees two
// transitions overlap. It animates only while the finger still moves (it moved within two
// frames); a finger that stopped gets the slider's page at once when the turn in flight ends,
// so the text reaches the slider's page at most one turn after the finger stops (two frames
// more if it stops just as a turn ends). A lift during a turn waits for it, shows the slider's
// page at once, then ends the scrub. A jump or a new layout ends the scrub at once, where it
// is.
//
// The page view has no data source meanwhile, so each turn makes one page, not three, and no
// finger can drag a turn. Nothing is reported or saved until the scrub ends, with one report
// and one save.
extension PagedReaderController {
    func sectionInfo(_ shown: PageViewController.ShownPage) -> (title: String, range: Range<Int>?) {
        let chapter = shown.chapter.chapter
        guard let navigation = reader.pdfNavigation else { return (chapter.title, nil) }
        let offset = anchor.flatMap { $0.chapterIndex == chapter.index && shown.holds($0.utf16Offset) ? $0.utf16Offset : nil }
            ?? shown.position.utf16Offset
        let place = TextPosition(chapterIndex: chapter.index, utf16Offset: chapter.map.stored(fromShown: offset))
        return (navigation.entry(at: place)?.title ?? "", navigation.range(at: place, map: chapter.map))
    }

    /// The chapter on screen as the scrubber sees it: nil while no page is drawn or a
    /// finger is turning one.
    func scrubSpan() -> ScrubSpan? {
        guard !isUserTurning, let shown = current?.shown, let pagination = shown.chapter.pagination else { return nil }
        return ScrubSpan.sectionPages(chapter: shown.chapter.index, pagination: pagination, shown: shown.page.range,
                                      section: isScrubbing ? scrubSection : sectionInfo(shown).range).span
    }

    func beginScrub() {
        guard !isScrubbing, let shown = current?.shown else { return }
        isScrubbing = true
        scrubChapter = shown.chapter.index
        scrubSection = sectionInfo(shown).range
        pendingScrubPage = nil
        endsScrubAfterTurn = nil
        current?.closeMenu()
        waiting = nil
        queuedTurn = nil
        pageController.dataSource = nil
    }

    /// A page step: turns to it now, animated, or after the turn in flight.
    func scrub(to position: Double) {
        guard isScrubbing else { return }
        pendingScrubPage = Int(position.rounded())
        applyPendingScrub(animated: true)
    }

    func endScrub(moved: Bool) {
        guard isScrubbing else { return }
        // The lift during a turn: the turn finishes first (`scrubTurnEnded`).
        if isAnimatingTurn, !isInterruptingScrub {
            endsScrubAfterTurn = (endsScrubAfterTurn ?? false) || moved
            return
        }
        let moved = moved || endsScrubAfterTurn == true
        endsScrubAfterTurn = nil
        if isInterruptingScrub {
            pendingScrubPage = nil
        } else {
            applyPendingScrub(animated: false)
        }
        isScrubbing = false
        scrubChapter = nil
        let sectionStart = scrubSection?.lowerBound
        scrubSection = nil
        pendingScrubPage = nil
        pageController.dataSource = turn == .none ? nil : self
        guard let current else { return }
        // The page view asks for the neighbors again.
        if !isAnimatingTurn {
            pageController.setViewControllers([current], direction: .forward, animated: false)
        }
        if moved {
            // The first page can also show the end of the preceding section.
            if let sectionStart, let shown = current.shown, shown.holds(sectionStart) {
                anchor = TextPosition(chapterIndex: shown.chapter.index, utf16Offset: sectionStart)
                current.keepsAnchor = true
            } else {
                current.keepsAnchor = false
            }
        }
        settle(current)
        layOutDeferred()
    }

    /// Something is about to lay the text out again or jump: the scrub ends now, where it is,
    /// even during a turn (the step waiting for it is dropped). The model ends it, which calls
    /// `endScrub(moved:)`; a surface no longer the model's ends its own.
    func interruptScrub() {
        guard isScrubbing else { return }
        isInterruptingScrub = true
        defer { isInterruptingScrub = false }
        if isAttached { reader.surfaceScrubInterrupted() }
        if isScrubbing { endScrub(moved: true) }
    }

    /// A scrub's turn ended (called on the run-loop turn after its completion): the step
    /// that waited for it, animated while the finger still moves and at once if it stopped;
    /// or, after a lift, the slider's page at once and the end.
    func scrubTurnEnded() {
        #if DEBUG
            pagedBench?.scrubTurnFinished()
        #endif
        guard isScrubbing, !isAnimatingTurn else { return }
        if let moved = endsScrubAfterTurn {
            endScrub(moved: moved)
            return
        }
        applyPendingScrub(animated: isScrubFingerMoving)
    }

    /// The finger moved within the last two frames.
    private var isScrubFingerMoving: Bool {
        return CACurrentMediaTime() - reader.scrubFingerMoved <= 2 * FrameRate.frameDuration(on: view.window?.windowScene?.screen)
    }

    /// Shows the page waiting, if any and if no turn is in flight (the turn's end comes back
    /// here through `scrubTurnEnded`): animated as the page turn animates, or at once. Within
    /// the known pages of the scrubbed chapter.
    func applyPendingScrub(animated: Bool) {
        guard isScrubbing, !isAnimatingTurn, let index = pendingScrubPage else { return }
        pendingScrubPage = nil
        guard let chapter = scrubChapter, let pagination = chapters[chapter]?.pagination, !pagination.pages.isEmpty
        else { return }
        let base = scrubSection.flatMap { pagination.pageIndex(containing: $0.lowerBound) } ?? 0
        let page = pagination.pages[min(max(base + index, 0), pagination.pages.count - 1)]
        let target = PageTarget.containing(chapter: chapter, offset: page.range.lowerBound)
        if current?.shows(target, in: chapters) == true { return }
        #if DEBUG
            let start = CACurrentMediaTime()
        #endif
        go(to: target, direction: direction(to: target), animated: animated, keepsAnchor: false)
        #if DEBUG
            let milliseconds = (CACurrentMediaTime() - start) * 1000
            pagedBench?.scrubTurnStarted(animated: isAnimatingTurn, milliseconds: milliseconds)
            Self.scrubLogger.debug(
                "Scrub turn: page \(index), \(self.isAnimatingTurn ? "animated" : "at once", privacy: .public), \(milliseconds, format: .fixed(precision: 2)) ms on the main thread"
            )
        #endif
    }

    #if DEBUG
        private static let scrubLogger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Scrub")
    #endif
}
