import CoreModel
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
    /// leaves it, or the finger, momentum, a scrub or the menu has the text. In another
    /// chapter: scrolled to when in the strip, else shown as a jump is.
    func reveal(_ sentence: ListeningMark) {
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
        guard isAtRest || isAnimatingFollow, !isMenuUp, !isShowing(sentence, entirely: true) else { return }
        // A neighbor ready to join joins first.
        applyWindow()
        if blocks[sentence.chapterIndex]?.layout == layoutCount, stripLayout == layoutCount,
            geometry?.followOffset(for: sentence, in: strip, columns: blockColumns) != nil
        {
            follow(sentence)
        } else {
            go(to: following)
        }
    }

    func paintListening(_ sentence: ListeningMark?) {
        setListening(sentence)
    }

    func isShowing(_ sentence: ListeningMark, entirely: Bool) -> Bool {
        geometry?.isShowing(sentence, entirely: entirely, in: strip, columns: blockColumns, offset: scrollView.contentOffset.y)
            ?? false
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
