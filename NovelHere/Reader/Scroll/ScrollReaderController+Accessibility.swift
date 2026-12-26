import CoreModel
import ReaderLayout
import UIKit

// VoiceOver over the scrolling text (PLAN 10 accessibility): the band's lines for the
// reading element, a band's worth of scrolling on a three-finger swipe or when read-all
// reaches the band's end (`ScrollGeometry+Reading`), and the sentence menu's actions. A
// scroll says where it came to (`ScrollStatus`): the chapter's title when it entered another
// chapter, else how far into the chapter it is. In Scroll, at a chapter's end the next
// chapter's top follows (at its start, the previous chapter's end), so read-all goes on
// through the book as it does through pages.
extension ScrollReaderController: ScrollReadingSource {
    func readingLines() -> [ScrollReadingElement.Line] {
        guard let geometry else { return [] }
        return geometry.readingLines(in: strip, columns: blockColumns, offset: scrollView.contentOffset.y).compactMap { chapter, index in
            guard let block = strip.block(chapter: chapter), let line = blockColumns[chapter]?.lines[index],
                let text = blocks[chapter]?.chapter.text
            else { return nil }
            return ScrollReadingElement.Line(
                position: TextPosition(chapterIndex: chapter, utf16Offset: line.range.lowerBound),
                text: text.accessibilityText(line.range),
                frame: CGRect(
                    x: geometry.band.minX, y: block.stripY(line.top), width: geometry.band.width, height: line.bottom - line.top))
        }
    }

    var readingFrame: CGRect {
        guard let geometry else { return .zero }
        let band = CGRect(
            x: geometry.band.minX, y: geometry.readingTop, width: geometry.band.width,
            height: geometry.band.maxY - geometry.readingTop)
        return UIAccessibility.convertToScreenCoordinates(band, in: view)
    }

    /// On: the first line not wholly shown starts the band. Back: the last line not wholly
    /// shown above ends it. At the strip's end, the next or previous chapter; false at the
    /// book's ends. It is the user's move, as a drag is.
    func readingScroll(forward: Bool) -> Bool {
        guard let geometry, let from = place else { return false }
        closeMenu()
        keepsAnchor = false
        scrollView.readingElement.textMoved()
        let offset = scrollView.contentOffset.y
        let next = forward
            ? geometry.bandForward(from: offset, in: strip, columns: blockColumns)
            : geometry.bandBackward(from: offset, in: strip, columns: blockColumns)
        if let next {
            // The user's own move: read-along detaches until the rest decides (decision 73).
            reader.surfaceBeganMoving()
            announcesFrom = from.chapterIndex
            setOffset(next)
            settle()
            return true
        }
        let chapter = from.chapterIndex + (forward ? 1 : -1)
        guard chapter >= 0, chapter < reader.chapterCount else { return false }
        reader.surfaceBeganMoving()
        announcesFrom = from.chapterIndex
        if forward {
            anchor = TextPosition(chapterIndex: chapter)
            keepsAnchor = true
            keptJump = true
            go(to: Target(position: TextPosition(chapterIndex: chapter), kind: .jump))
        } else {
            go(to: Target(position: TextPosition(chapterIndex: chapter), kind: .chapterEnd))
        }
        return true
    }

    /// After a VoiceOver scroll: the chapter's title when it entered another, else how far
    /// into the chapter the place is, never the status said last (`ScrollStatus`). How far
    /// is the chapter's shown fraction, the scrubber's measure (`shownFraction(of:)`): one
    /// place, one percent.
    func announceScroll(at place: TextPosition, visible: ClosedRange<Int>?) {
        guard let from = announcesFrom else { return }
        announcesFrom = nil
        let chapter = blocks[place.chapterIndex]?.chapter
        let length = Double(max(chapter?.text.length ?? 1, 1))
        let share = shownFraction(of: place.chapterIndex) ?? Double(place.utf16Offset) / length
        let status = ScrollStatus.text(
            title: reader.pdfNavigation == nil ? (from != place.chapterIndex ? chapter?.title : nil) : reader.chapterTitle, share: share,
            step: Double(visible?.count ?? 1) / length, last: lastScrollStatus)
        lastScrollStatus = status
        UIAccessibility.post(notification: .pageScrolled, argument: status)
    }

    /// An action of the sentence menu on the sentence at `position`: VoiceOver cannot
    /// long-press a sentence of its choosing.
    func readingPerform(_ action: SentenceAction, at position: TextPosition) -> Bool {
        guard let chapter = blocks[position.chapterIndex]?.chapter,
            let selection = ReaderSelection.pressed(at: position.utf16Offset, in: chapter, previous: nil)
        else { return false }
        // Copy and Look Up on a picture alone do nothing: VoiceOver hears it failed.
        guard !action.needsText || selection.text(in: chapter) != nil else { return false }
        reader.perform(action, on: selection, in: chapter)
        return true
    }
}
