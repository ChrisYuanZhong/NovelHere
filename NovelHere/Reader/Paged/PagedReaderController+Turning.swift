import CoreModel
import OSLog
import ReaderLayout
import UIKit

// Turning pages (PLAN 4.5, 10 Reader): by dragging (the page view's own gesture, for
// slide and curl), by a tap on the left or right edge, by a swipe where pages turn without
// animation, by VoiceOver's three-finger swipe, and by the reader itself (a jump, following
// the voice). A tap in the middle shows or hides the controls.
extension PagedReaderController {
    /// The share of the page's width at either edge where a tap turns the page.
    static let edgeShare: CGFloat = 0.3

    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        view.addGestureRecognizer(tap)
        swipes[0].direction = .left
        swipes[1].direction = .right
        for swipe in swipes {
            swipe.addTarget(self, action: #selector(swiped))
            view.addGestureRecognizer(swipe)
        }
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        if current?.consumesTap() == true { return }
        let x = recognizer.location(in: view).x
        let width = view.bounds.width
        if x < width * Self.edgeShare {
            turnPage(forward: false)
        } else if x > width * (1 - Self.edgeShare) {
            turnPage(forward: true)
        } else {
            reader.surfaceTapped()
        }
    }

    @objc private func swiped(_ recognizer: UISwipeGestureRecognizer) {
        turnPage(forward: recognizer.direction == .left)
    }

    /// Turns to the next or previous page, into the next or previous chapter at its ends.
    /// A tap's turn during a turn's animation is made when that ends (one waits; a later
    /// tap replaces it). False when there is no such page, or a finger is turning one.
    @discardableResult
    func turnPage(forward: Bool, animated: Bool = true) -> Bool {
        guard !isScrubbing, !isUserTurning, let current else { return false }
        if isAnimatingTurn {
            guard animated else { return false }
            queuedTurn = forward
            // The later ask wins: this tap's turn, not a reveal asked for before it.
            owedReveal = nil
            return true
        }
        guard let target = forward ? target(after: current) : target(before: current) else { return false }
        reader.surfaceBeganMoving()
        go(to: target, direction: forward ? .forward : .reverse, animated: animated, keepsAnchor: false)
        return true
    }

    /// The turn a tap asked for while the last one animated.
    private func turnQueued() {
        guard let forward = queuedTurn else { return }
        queuedTurn = nil
        turnPage(forward: forward)
    }

    /// VoiceOver's turn: at once, and the new page's number is said when it is shown.
    func accessibilityTurn(forward: Bool) -> Bool {
        announcesPage = true
        let turned = turnPage(forward: forward, animated: false)
        if !turned { announcesPage = false }
        return turned
    }

    // MARK: - Neighbors

    /// The page before `page`: the previous page of its chapter, or the previous chapter's
    /// last. Nil for the book's first page and for a page not drawn yet.
    func target(before page: PageViewController) -> PageTarget? {
        guard let shown = page.shown else { return nil }
        let start = shown.page.range.lowerBound
        if start > 0 { return .containing(chapter: shown.chapter.index, offset: start - 1) }
        return shown.chapter.index > 0 ? .last(chapter: shown.chapter.index - 1) : nil
    }

    /// The page after `page`: the next page of its chapter, or the next chapter's first.
    /// Nil for the book's last page and for a page not drawn yet.
    func target(after page: PageViewController) -> PageTarget? {
        guard let shown = page.shown else { return nil }
        let end = shown.page.range.upperBound
        if end < shown.chapter.chapter.text.length { return .containing(chapter: shown.chapter.index, offset: end) }
        return shown.chapter.index + 1 < reader.chapterCount ? .containing(chapter: shown.chapter.index + 1, offset: 0) : nil
    }

    /// The chapter and text of the page a target comes to, when it is laid out.
    private func pageRange(of target: PageTarget) -> (chapter: Int, range: Range<Int>)? {
        guard let pagination = chapters[target.chapter]?.pagination, let index = target.pageIndex(in: pagination) else {
            return nil
        }
        return (target.chapter, pagination.pages[index].range)
    }

    /// The target is the page after or before the one shown: a turn to it is animated.
    func isNextOrPrevious(_ target: PageTarget) -> Bool {
        guard let current, let page = pageRange(of: target) else { return false }
        return [self.target(after: current), self.target(before: current)].contains { neighbor in
            neighbor.flatMap(pageRange(of:)).map { $0.chapter == page.chapter && $0.range == page.range } ?? false
        }
    }

    /// Which way the page turns to reach a target from the page shown.
    func direction(to target: PageTarget) -> UIPageViewController.NavigationDirection {
        guard let shown = current?.shown else { return .forward }
        if target.chapter != shown.chapter.index { return target.chapter > shown.chapter.index ? .forward : .reverse }
        switch target {
        case .containing(_, let offset): return offset >= shown.page.range.lowerBound ? .forward : .reverse
        case .last: return .forward
        }
    }

    // MARK: - Showing a page

    /// Shows the page for `target`: at once when it can be drawn or nothing better is on
    /// screen, else once it can (the page before stays meanwhile). The menu goes.
    /// `keepsAnchor`: the reader's place stays where it was put, rather than moving to the
    /// new page's first character. `layoutAnchor`: where a chapter not laid out yet is laid
    /// out around (`makePage`).
    func go(
        to target: PageTarget, direction: UIPageViewController.NavigationDirection, animated: Bool, keepsAnchor: Bool,
        layoutAnchor: Int = 0
    ) {
        current?.closeMenu()
        if let current, current.shows(target, in: chapters) {
            waiting = nil
            current.keepsAnchor = keepsAnchor
            settle(current)
            return
        }
        let page = makePage(target, layoutAnchor: layoutAnchor)
        page.keepsAnchor = keepsAnchor
        if page.shown != nil || current?.shown == nil {
            waiting = nil
            present(page, direction: direction, animated: animated)
        } else {
            waiting = (page, direction, animated)
        }
    }

    /// Puts the page on screen and reports it once it is there.
    func present(_ page: PageViewController, direction: UIPageViewController.NavigationDirection, animated: Bool) {
        let animates = animated && turn != .none && view.window != nil
        let controller = pageController
        endReportedTurn()
        isAnimatingTurn = animates
        controller.setViewControllers([page], direction: direction, animated: animates) { [weak self, weak controller] _ in
            guard animates, let self else { return }
            isAnimatingTurn = false
            // A sliding page view keeps the neighbors of the page before an animated
            // change; setting the page again without animation makes it ask anew. Not while
            // scrubbing: there are no neighbors then, and the scrub's next turn may already
            // be under way when this would run; the scrub's end sets the page again. Only
            // while this page is still the one shown: a jump or a new layout put up during
            // the turn is not covered by the page it replaced.
            if turn == .slide, !isScrubbing, page === current, let controller {
                DispatchQueue.main.async {
                    guard controller.viewControllers?.first === page else { return }
                    controller.setViewControllers([page], direction: direction, animated: false)
                }
            }
            settle(page)
            // A scrub's step reached during the turn, or a lift: on the next run-loop turn,
            // once the page view is done with this transition (requests-5 decision 45). So
            // is a tap's turn, or a reveal, asked for during it (after the slide's page is
            // set again above, which would otherwise put this page back over it).
            if isScrubbing { DispatchQueue.main.async { [weak self] in self?.scrubTurnEnded() } }
            DispatchQueue.main.async { [weak self] in self?.turnQueued() }
            if owedReveal != nil { DispatchQueue.main.async { [weak self] in self?.revealOwed() } }
        }
        if !animates { settle(page) }
    }

    /// A sliding page view reports a turn finished from within the last frame of its scroll
    /// view's animation, which may still be ending on the next run-loop turn, when the next
    /// page turn starts (a scrub's step, a tap made during the turn). Begun over it, that turn
    /// is reported finished at once and a later one never, which left the text halfway between
    /// two pages and the reader deaf to taps. The animation is at its end: what is left of it
    /// goes first.
    private func endReportedTurn() {
        guard turn == .slide, !isAnimatingTurn, !isUserTurning,
            let scroll = pageController.view.subviews.lazy.compactMap({ $0 as? UIScrollView }).first,
            scroll.isScrollAnimating
        else { return }
        scroll.stopScrollingAndZooming()
    }

    /// The page shown came to rest: 回到朗读位置 follows what it shows (requests-6 decision
    /// 47, also for each page of a scrub), the reader's place moves to it (unless it keeps
    /// where it was put), a search hit on it is marked, the chapters beside it are made
    /// ready, and the reader saves the place. While scrubbing the place moves with each
    /// page, but nothing is reported or saved until the scrub ends.
    func settle(_ page: PageViewController) {
        guard page === current else { return }
        guard let shown = page.shown else {
            // A page not drawn yet is on screen (a finger turned into a chapter still being
            // read): its chapter is read again if a read failed meanwhile, now as the one
            // awaited, so the failure is shown (`chapterRead`).
            prepareChapter(page.target.chapter, around: 0)
            return
        }
        // A page of the old text, once the reader told of the new one (decision 121): the
        // place is already the new text's, and this page's offsets are not.
        guard !isOfOldText(shown) else { return }
        if isAttached { reader.surfaceVisibleTextChanged() }
        if !page.keepsAnchor || anchor == nil { anchor = shown.position }
        if reader.pdfNavigation != nil { page.updateFooter() }
        if let mark = pendingMark, mark.chapter == shown.chapter.index {
            pendingMark = nil
            page.flash(mark.range)
        }
        keepChapters(around: shown.chapter.index)
        if announcesPage {
            announcesPage = false
            UIAccessibility.post(notification: .pageScrolled, argument: page.pageAnnouncement)
        }
        guard isAttached, !isScrubbing, let anchor else { return }
        #if DEBUG
            logSettled(shown, anchor: anchor)
            startPagedBenchIfAsked()
        #endif
        reader.surfaceSettled(
            at: anchor, title: shown.chapter.chapter.title, visible: shown.visibleOffsets, offsets: shown.chapter.chapter.map)
    }

    #if DEBUG
        /// Where the page came to rest, by offsets only (no book text): the check that a new
        /// layout keeps the sentence at the top (PLAN 12 M4) reads it.
        private func logSettled(_ shown: PageViewController.ShownPage, anchor: TextPosition) {
            let text = shown.chapter.chapter.text
            let top = text.sentenceRange(containing: shown.page.range.lowerBound)
            let anchored = text.sentenceRange(containing: anchor.utf16Offset)
            Self.logger.debug(
                """
                Page shown: chapter \(shown.chapter.index), page \(shown.page.range.lowerBound)..<\(shown.page.range.upperBound), \
                anchor \(anchor.utf16Offset), first character's sentence \(top?.lowerBound ?? -1)..<\(top?.upperBound ?? -1), \
                anchor's sentence \(anchored?.lowerBound ?? -1)..<\(anchored?.upperBound ?? -1)
                """)
        }
    #endif

    /// The page on screen was shown before it could be drawn (a turn into a chapter not
    /// laid out yet) and is drawn now: the page view asks for its neighbors again.
    func currentPageResolved() {
        guard let page = current else { return }
        if !isUserTurning, !isAnimatingTurn {
            pageController.setViewControllers([page], direction: .forward, animated: false)
        }
        settle(page)
    }
}

extension PagedReaderController: UIPageViewControllerDataSource {
    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController)
        -> UIViewController?
    {
        guard let page = viewController as? PageViewController, let target = target(before: page) else { return nil }
        return makePage(target)
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController)
        -> UIViewController?
    {
        guard let page = viewController as? PageViewController, let target = target(after: page) else { return nil }
        return makePage(target)
    }
}

extension PagedReaderController: UIPageViewControllerDelegate {
    /// A finger is turning the page: the menu goes, a jump still waiting is dropped, and
    /// read-along detaches until the turn's rest decides (requests-11 decision 73).
    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        isUserTurning = true
        waiting = nil
        queuedTurn = nil
        current?.closeMenu()
        reader.surfaceBeganMoving()
    }

    /// The finger let go and the page finished moving: on the new page, or back on the old
    /// one. The end of the turn counts as a touch for read-along, and a reveal asked for
    /// during it is made on the next run-loop turn: a sliding page view set to another page
    /// from within this callback keeps showing the old one while it reports the new one.
    func pageViewController(
        _ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController], transitionCompleted completed: Bool
    ) {
        isUserTurning = false
        reader.surfaceEndedMoving()
        // A page the finger turned to moves the reader's place, even when it is the very
        // page a jump or a new layout put up before (the page view keeps that one as the
        // neighbor of the next): its kept anchor would now name another page.
        if completed { current?.keepsAnchor = false }
        if isAttached, let shown = current?.shown, isOfOldText(shown) {
            // A page of the old text, after the reader told of the new one (decision 121).
            if completed {
                // The finger turned to it while the new text's layout waited for the turn:
                // the reader's place is this page's, which only the model can take into the
                // new text (through this chapter's own map to the stored text). It answers
                // with `textChanged(at:)`, and the layout is made then.
                awaitsNewTextPlace = true
                reader.surfaceRestedOnOldText(at: ReaderTextRemap.stored(shown.position, in: shown.chapter.chapter.map))
            } else {
                // The turn went back: the new text's page, which the turn's start let go if
                // it was still waiting, is made again around the place.
                deferredLayout.ask(keepingPages: true)
            }
        } else if let current {
            settle(current)
        }
        layOutDeferred()
        if owedReveal != nil { DispatchQueue.main.async { [weak self] in self?.revealOwed() } }
    }
}
