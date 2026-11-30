import CoreModel
import Foundation
import ReaderLayout

/// What a long-press on the text selects (PLAN 4.5 "long-press selects the sentence or
/// paragraph"): the sentence under the finger, the listening side's own sentence
/// (`ChapterText.sentenceRange`), so 从这里朗读 reads exactly it first; a second long-press
/// on a selected sentence widens it to its paragraph.
struct ReaderSelection: Equatable {
    enum Extent {
        case sentence, paragraph
    }

    var chapterIndex: Int
    var range: Range<Int>
    var extent: Extent

    /// How long after the menu went a long-press still counts as one on the selection: the
    /// system closes the menu as the finger comes down, before the press is recognized.
    static let widenWindow: Duration = .seconds(1)

    /// The selection a long-press at `offset` makes, given the one up (or just closed)
    /// there: its paragraph when it was that sentence, else the sentence at `offset`. Nil
    /// for a chapter without sentences.
    static func pressed(at offset: Int, in chapter: ReaderChapter, previous: ReaderSelection?) -> ReaderSelection? {
        if let previous, previous.chapterIndex == chapter.index, previous.range.contains(offset) {
            let paragraph = chapter.text.paragraphRange(containing: offset)
            return ReaderSelection(chapterIndex: chapter.index, range: paragraph, extent: .paragraph)
        }
        guard let sentence = chapter.text.sentenceRange(containing: offset) else { return nil }
        return ReaderSelection(chapterIndex: chapter.index, range: sentence, extent: .sentence)
    }

    /// The selected characters as text: a picture's placeholder left out.
    func text(in chapter: ReaderChapter) -> String? {
        let units = chapter.text.string.string as NSString
        guard chapter.index == chapterIndex, range.lowerBound >= 0, range.upperBound <= units.length else { return nil }
        let selected = units.substring(with: NSRange(range)).replacingOccurrences(of: "\u{FFFC}", with: "")
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var start: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: range.lowerBound)
    }
}

/// A selection whose menu has just closed, kept for a moment (`ReaderSelection.widenWindow`)
/// so a long-press on it still widens it, and so the tap that closed the menu does not
/// also show or hide the reader's controls.
struct ClosedSelection {
    /// A tap this soon after the menu went is the one that closed it.
    static let tapWindow: Duration = .milliseconds(500)

    let selection: ReaderSelection
    /// Which text it was made over (a surface's count of texts shown).
    let text: Int
    let closedAt: ContinuousClock.Instant

    /// The selection, if it closed over `text` a moment ago.
    func selection(over text: Int) -> ReaderSelection? {
        guard text == self.text, ContinuousClock.now - closedAt < ReaderSelection.widenWindow else { return nil }
        return selection
    }

    /// The menu went this moment ago, over `text`: a tap now is the one that closed it.
    func closedByTap(over text: Int) -> Bool {
        text == self.text && ContinuousClock.now - closedAt < Self.tapWindow
    }
}
