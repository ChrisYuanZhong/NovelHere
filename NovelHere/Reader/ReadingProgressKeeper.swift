import CoreModel
import Foundation

/// The reading progress the reader keeps for its book (decision 68): where the user last moved
/// the text, or where the text followed the voice while heard. A reveal of a paused listening
/// sentence (the book opening there, the headphones' lift, Back to Listening Position while
/// paused, a paused sentence moved by a control) does not move it: the text shows the
/// listening sentence, and the reading progress stays where the user had read to. Saved at
/// every rest (stamped now, so the book still comes first in Recently Read), by `saveNow`,
/// and handed to Stop, so every place here is a place of the stored text (decision 121): the
/// reader converts a rest's place with the map of the chapter it displays before it comes
/// here. Pure.
struct ReadingProgressKeeper: Equatable {
    /// The reading progress.
    private(set) var place: TextPosition
    /// The text stands where a paused reveal put it: rests keep `place`.
    private(set) var isHeld: Bool

    /// - Parameters:
    ///   - opened: where the text opens.
    ///   - kept: the reading progress to keep while the text opens at a paused listening
    ///     sentence (held), when the book's last progress is its reading position
    ///     (`LastProgress`); nil: `opened` is the reading progress.
    init(opened: TextPosition, keeping kept: TextPosition?) {
        place = kept ?? opened
        isHeld = kept != nil
    }

    /// The user moved the text (a drag or fling, a page turn, a scrub, a jump, a chapter
    /// button): where it comes to rest is the reading progress.
    mutating func userMovedText() {
        isHeld = false
    }

    /// A paused listening sentence is brought into view: the place before it stays the
    /// reading progress until the user moves the text or the voice is heard.
    mutating func pausedReveal() {
        isHeld = true
    }

    /// A rest at `position`: the place follows unless held; audible following ends the hold
    /// (the text follows the voice while heard).
    mutating func rested(at position: TextPosition, isAudible: Bool) {
        if isHeld, !isAudible { return }
        isHeld = false
        place = position
    }

    /// What to save or hand to Stop now: `place` while held, else the live place (mid-fling),
    /// else `place`.
    func placeNow(live: TextPosition?) -> TextPosition {
        isHeld ? place : (live ?? place)
    }
}
