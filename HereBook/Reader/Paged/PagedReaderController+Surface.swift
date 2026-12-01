import CoreModel
import OSLog
import ReaderLayout
import UIKit

// What the reader's model asks of the pages (`ReaderSurface`).
extension PagedReaderController: ReaderSurface {
    /// The page that holds the place; a chapter not laid out yet is laid out from its start,
    /// so a search hit's page breaks as it would for a reader turning to it.
    func show(_ position: TextPosition, mark: Range<Int>?) {
        // A jump (Siri, a bookmark, the contents) ends a scrub first, saved.
        interruptScrub()
        anchor = position
        pendingMark = mark.map { (position.chapterIndex, $0) }
        let target = PageTarget.containing(chapter: position.chapterIndex, offset: position.utf16Offset)
        go(to: target, direction: direction(to: target), animated: false, keepsAnchor: true)
    }

    /// Turns to the page where the sentence starts, unless that page is shown; a turn to
    /// the page next to it is animated, a longer move is not. Never while a finger scrubs.
    /// Auto-follow does not turn while a finger turns a page, a menu is up, or a turn
    /// animates: that transition is let go (requests-6 decision 48). An explicit reveal
    /// (requests-6 decision 53) asked for during a turn is made as soon as the turn ends
    /// (`revealOwed`), to the sentence read aloud then.
    func reveal(_ sentence: ListeningMark, explicit: Bool) {
        guard !isScrubbing else { return }
        let target = PageTarget.containing(chapter: sentence.chapterIndex, offset: sentence.utf16Range.lowerBound)
        // Nothing is shown yet: the book opens at the sentence.
        if current?.shown == nil, waiting == nil {
            anchor = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        }
        guard !isUserTurning, !isAnimatingTurn else {
            if explicit {
                owesReveal = true
                queuedTurn = nil
                Self.logger.info("Reveal asked for during a turn: made when the turn ends")
            }
            return
        }
        if explicit { owesReveal = false }
        if !explicit, isMenuUp { return }
        if let current, current.shows(target, in: chapters) { return }
        if let waiting, waiting.page.target == target { return }
        go(to: target, direction: direction(to: target), animated: isNextOrPrevious(target), keepsAnchor: false)
    }

    /// The explicit reveal asked for during a turn, now that no page turns.
    func revealOwed() {
        guard owesReveal, !isUserTurning, !isAnimatingTurn else { return }
        owesReveal = false
        if let listening { reveal(listening, explicit: true) }
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    /// Entirely: the page shown holds its start (where following leaves the pages). Partly:
    /// some of its lines on the page shown lie in the readable band (requests-6 decision
    /// 54), not only behind the bars shown.
    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool {
        guard let shown = current?.shown, shown.chapter.index == sentence.chapterIndex else { return false }
        let holdsStart = shown.holds(sentence.utf16Range.lowerBound)
        if entirely { return holdsStart }
        return PageVisibility.isReadable(
            sentence.utf16Range, lines: shown.frame.lines.map { ($0.range, $0.rect) }, pageRange: shown.page.range,
            holdsStart: holdsStart, readable: readableBand)
    }

    /// Where text counts as on screen now (`ReadableBand`), in page y.
    var readableBand: Range<CGFloat> {
        ReadableBand.of(
            height: view.bounds.height, viewInsets: view.safeAreaInsets,
            windowInsets: view.window?.safeAreaInsets ?? view.safeAreaInsets, bottomBarInset: chrome.bottomBarInset)
    }

    var isMenuUp: Bool { current?.isMenuUp == true }

    var place: TextPosition? { anchor }
}

/// Whether a sentence is on the page shown, in its chapter's offsets and the page's y.
enum PageVisibility {
    /// Some of the sentence is on the page and readable (requests-6 decisions 47, 54): one
    /// of the page's lines that holds some of it lies, at least in part, inside `readable`
    /// (page y), so a line only behind the bars shown does not count; a sentence running on
    /// from the page before shows here too. With no line of the page holding any of it (an
    /// empty sentence at the chapter's very end, which `holdsStart` puts on its last page),
    /// the page holding it is enough.
    static func isReadable(
        _ sentence: Range<Int>, lines: [(range: Range<Int>, rect: CGRect)], pageRange: Range<Int>, holdsStart: Bool,
        readable: Range<CGFloat>
    ) -> Bool {
        let held = lines.filter { $0.range.overlaps(sentence) }
        guard !held.isEmpty else { return holdsStart || pageRange.overlaps(sentence) }
        return held.contains { $0.rect.maxY > readable.lowerBound && $0.rect.minY < readable.upperBound }
    }
}
