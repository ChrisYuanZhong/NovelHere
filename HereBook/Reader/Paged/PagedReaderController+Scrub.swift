import CoreModel
import ReaderLayout
import UIKit

// The bottom bar's scrub in the paged reader (design.md §1.8 "Paged", §1.12–§1.13): the
// chapter on screen (for a long TXT chapter, the part) page by page. The text follows the
// slider exactly (requests-4 decision 31): the page the finger gives is shown at once, in the
// same frame as the dot, with no turn animation and no page in between, whatever the page
// turn. A finger's touches come once per display frame, so at most one page is made a frame;
// the page view has no data source meanwhile, so each swap makes one page, not three, and no
// finger can drag a turn. Nothing is reported or saved until the scrub ends, with one report
// and one save.
extension PagedReaderController {
    /// The chapter on screen as the scrubber sees it: nil while no page is drawn or a
    /// finger is turning one.
    func scrubSpan() -> ScrubSpan? {
        guard !isUserTurning, let shown = current?.shown, let pagination = shown.chapter.pagination else { return nil }
        return .pages(chapter: shown.chapter.index, pagination: pagination, shown: shown.page.range)
    }

    func beginScrub() {
        guard !isScrubbing, let shown = current?.shown else { return }
        isScrubbing = true
        scrubChapter = shown.chapter.index
        pendingScrubPage = nil
        current?.closeMenu()
        waiting = nil
        queuedTurn = nil
        pageController.dataSource = nil
    }

    /// Shows the page at once (after the page turn animating now, if one is).
    func scrub(to position: Double) {
        guard isScrubbing else { return }
        pendingScrubPage = Int(position.rounded())
        applyPendingScrub()
    }

    func endScrub(moved: Bool) {
        guard isScrubbing else { return }
        applyPendingScrub()
        isScrubbing = false
        scrubChapter = nil
        pendingScrubPage = nil
        pageController.dataSource = turn == .none ? nil : self
        guard let current else { return }
        // The page view asks for the neighbors again.
        if !isAnimatingTurn {
            pageController.setViewControllers([current], direction: .forward, animated: false)
        }
        if moved { current.keepsAnchor = false }
        settle(current)
        if needsLayout { layOutAgain() }
    }

    /// Shows the pending page, if any and if no turn is animating (the turn's end calls
    /// this again). Within the known pages of the scrubbed chapter.
    func applyPendingScrub() {
        guard isScrubbing, !isAnimatingTurn, let index = pendingScrubPage else { return }
        pendingScrubPage = nil
        guard let chapter = scrubChapter, let pagination = chapters[chapter]?.pagination, !pagination.pages.isEmpty
        else { return }
        let page = pagination.pages[min(max(index, 0), pagination.pages.count - 1)]
        let target = PageTarget.containing(chapter: chapter, offset: page.range.lowerBound)
        if current?.shows(target, in: chapters) == true { return }
        go(to: target, direction: direction(to: target), animated: false, keepsAnchor: false)
    }
}
