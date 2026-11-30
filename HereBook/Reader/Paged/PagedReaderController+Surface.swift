import CoreModel
import ReaderLayout
import UIKit

// What the reader's model asks of the pages (`ReaderSurface`).
extension PagedReaderController: ReaderSurface {
    /// The page that holds the place; a chapter not laid out yet is laid out from its start,
    /// so a search hit's page breaks as it would for a reader turning to it.
    func show(_ position: TextPosition, mark: Range<Int>?) {
        // A jump (Siri, a bookmark, the contents) ends a scrub first, saved.
        if isScrubbing { reader.surfaceScrubInterrupted() }
        anchor = position
        pendingMark = mark.map { (position.chapterIndex, $0) }
        let target = PageTarget.containing(chapter: position.chapterIndex, offset: position.utf16Offset)
        go(to: target, direction: direction(to: target), animated: false, keepsAnchor: true)
    }

    /// Turns to the page where the sentence starts, unless that page is shown; a turn to
    /// the page next to it is animated, a longer move is not. Not while a finger turns a
    /// page or scrubs, nor during a turn's animation (the next sentence catches up).
    func reveal(_ sentence: ListeningMark) {
        guard !isScrubbing else { return }
        let target = PageTarget.containing(chapter: sentence.chapterIndex, offset: sentence.utf16Range.lowerBound)
        // Nothing is shown yet: the book opens at the sentence.
        if current?.shown == nil, waiting == nil {
            anchor = TextPosition(chapterIndex: sentence.chapterIndex, utf16Offset: sentence.utf16Range.lowerBound)
        }
        guard !isUserTurning, !isAnimatingTurn else { return }
        if let current, current.shows(target, in: chapters) { return }
        if let waiting, waiting.page.target == target { return }
        go(to: target, direction: direction(to: target), animated: isNextOrPrevious(target), keepsAnchor: false)
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool {
        guard let shown = current?.shown, shown.chapter.index == sentence.chapterIndex else { return false }
        let start = sentence.utf16Range.lowerBound
        if entirely { return shown.holds(start) }
        return shown.holds(start) || shown.page.range.overlaps(sentence.utf16Range)
    }

    var place: TextPosition? { anchor }
}
