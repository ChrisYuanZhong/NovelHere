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

    /// Turns to the page where the sentence starts, unless that page is shown; a follow to
    /// the page next to it is animated, a longer one is not, and every explicit reveal (Play,
    /// Read from Here, the headphones, Back to Listening Position: decisions 58, 69) plays one
    /// turn toward the sentence's page whenever a page is shown (`RevealPlan.pageTurnAnimated`;
    /// at once with the app not in front, where no frame is drawn). Never while a finger
    /// scrubs. Read-along does not turn while a finger turns a page, a menu is up, a turn
    /// animates or a jump waits for its page (`PagedFollow`): that change is let go
    /// (requests-6 decision 48, requests-10 decision 64). With the reader's player sheet up,
    /// a sentence low on the page sits under it until it starts on the next page. An
    /// explicit reveal (requests-6 decision 53) asked for during a turn is made as soon as
    /// the turn ends (`revealOwed`), to the sentence read aloud then.
    func reveal(_ sentence: ListeningMark, as kind: Reveal) {
        guard !isScrubbing else { return }
        let sentence = laidOut(sentence)
        let target = PageTarget.containing(chapter: sentence.chapterIndex, offset: sentence.utf16Range.lowerBound)
        // Nothing is shown yet: the book opens at the sentence.
        if current?.shown == nil, waiting == nil {
            anchor = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        }
        guard !isUserTurning, !isAnimatingTurn else {
            if kind.isExplicit {
                owedReveal = kind
                queuedTurn = nil
                Self.logger.info("Reveal asked for during a turn: made when the turn ends")
            }
            return
        }
        if kind.isExplicit {
            owedReveal = nil
        } else if !PagedFollow.allows(isMenuUp: isMenuUp, isAwaitingPage: waiting != nil) {
            return
        }
        if let current, current.shows(target, in: chapters) { return }
        if let waiting, waiting.page.target == target { return }
        let animated = RevealPlan.pageTurnAnimated(
            kind: kind, isShowingPage: current?.shown != nil, isNeighbor: isNextOrPrevious(target),
            canAnimate: view.window?.windowScene?.activationState == .foregroundActive)
        go(to: target, direction: direction(to: target), animated: animated, keepsAnchor: false)
    }

    /// The explicit reveal asked for during a turn, now that no page turns.
    func revealOwed() {
        guard let kind = owedReveal, !isUserTurning, !isAnimatingTurn else { return }
        owedReveal = nil
        if let listening { reveal(listening, as: kind) }
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    /// The sentence where the chapter of the current layout has it (`ListeningMark.drawn`,
    /// decision 121): the pages a turn or a reveal goes to are that chapter's. While a new
    /// text's layout waits for a finger's turn, that is still the text of before.
    private func laidOut(_ sentence: ListeningMark) -> ListeningMark {
        sentence.drawn(in: chapters[sentence.chapterIndex]?.chapter)
    }

    /// The chapter of the page on screen, else the one laid out for the current layout.
    func shownChapter(_ index: Int) -> ReaderChapter? {
        if let shown = current?.shown, shown.chapter.index == index { return shown.chapter.chapter }
        return chapters[index]?.chapter
    }

    /// The new text around `place`, as a change of font: the page before stays until the new
    /// one can be drawn. The engine stays (`keepingPages`): it keys a chapter's pages by its
    /// text, so a chapter no replacement touched comes back with the pages it had, the same
    /// page on screen, and a changed one is cut anew around the place, also when the engine
    /// kept pages of that very text from an earlier time (`PagedTextChange`). A layout already put
    /// off for a finger's turn keeps what it asked (a change of font too: a new engine).
    /// What waited on the old text goes: a search hit's mark, a jump's page, a queued turn,
    /// an owed reveal (its sentence's offsets were the old text's).
    func textChanged(at place: TextPosition) {
        pendingMark = nil
        owedReveal = nil
        queuedTurn = nil
        waiting = nil
        awaitsNewTextPlace = false
        newTextVersion = reader.texts.textVersion
        anchor = place
        layOutAgain(keepingPages: deferredLayout.keepsPages ?? true)
    }

    /// The page shows a chapter read before the reader told of the book's new text.
    func isOfOldText(_ shown: PageViewController.ShownPage) -> Bool {
        shown.chapter.chapter.textVersion < newTextVersion
    }

    /// Some of its lines on the page shown lie in the readable band (requests-6 decision 54),
    /// not only behind the bars shown. The reader's player sheet is left out here (the band
    /// without it, `baseReadableBand`): a page cannot be moved to bring a line under the
    /// sheet above it, so the sentence stays there until it starts on the next page
    /// (requests-10 decision 64), and 回到朗读位置 above the compact sheet (addendum A5) would
    /// have nothing to bring back on the page shown.
    func isShowing(_ sentence: ListeningMark) -> Bool {
        guard let shown = current?.shown, shown.chapter.index == sentence.chapterIndex else { return false }
        // In the text of the page on screen, which may still be the text of before a change
        // of the book's text (decision 121): Back to Listening Position does not flash.
        let sentence = sentence.drawn(in: shown.chapter.chapter)
        return PageVisibility.isReadable(
            sentence.utf16Range, lines: shown.frame.lines.map { ($0.range, $0.rect) }, pageRange: shown.page.range,
            holdsStart: shown.holds(sentence.utf16Range.lowerBound), readable: baseReadableBand)
    }

    /// The page shown holds the sentence's start: Back to Listening Position would turn no
    /// page (its lines may be behind the bars shown).
    func revealMoves(_ sentence: ListeningMark) -> Bool {
        !startsOnScreen(sentence)
    }

    /// The page shown holds the sentence's start (its first line may be behind the bars
    /// shown): following it turns no page.
    func startsOnScreen(_ sentence: ListeningMark) -> Bool {
        let sentence = laidOut(sentence)
        let target = PageTarget.containing(chapter: sentence.chapterIndex, offset: sentence.utf16Range.lowerBound)
        return current?.shows(target, in: chapters) == true
    }

    /// No page moves for the sheet: a line under it stays there until the sentence starts on
    /// the next page (decision 65).
    func playerSheetMoved() {}

    /// A page, turned as an edge's tap turns it.
    func keyboardMove(forward: Bool) -> Bool {
        turnPage(forward: forward)
    }

    var isMenuUp: Bool { current?.isMenuUp == true }

    var showsPages: Bool { true }

    var place: TextPosition? { anchor }

    var playPlace: ReaderPlayPlace? { anchor.map { ReaderPlayPlace(position: $0) } }
}

/// When read-along may turn the pages (requests-6 decision 48), once no finger turns a page
/// and no turn animates: not under the sentence menu, nor while a jump or a new layout waits
/// for its page (`PagedReaderController.waiting`): that is the user's own move, which a
/// following turn would throw away, its bookmark or search hit never shown.
enum PagedFollow {
    static func allows(isMenuUp: Bool, isAwaitingPage: Bool) -> Bool {
        !isMenuUp && !isAwaitingPage
    }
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
