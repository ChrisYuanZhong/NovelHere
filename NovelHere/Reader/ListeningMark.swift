import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator

/// The sentence where listening is in the reader's book (PLAN 6.11): the one read aloud
/// while the book is audible, and where it resumes while paused or stopped (requests-5
/// decision 40), marked lighter. Nil for a book with no listening position.
///
/// It names the sentence in the STORED text (`storedRange`, decision 121), which is what the
/// coordinator's snapshot and a stored listening position mean whatever text the reader shows,
/// and what two marks are the same sentence by. `utf16Range` is where the surface draws it,
/// in the text it displays: a mark from the snapshot or the reader's memory is not placed yet
/// (`utf16Range` is the stored range, right only in a chapter shown as stored), and the
/// reader places it with the map of the chapter it displays (`placed(in:)`) before any
/// surface sees it. Never the snapshot's own `utf16Range`: that is the coordinator's text,
/// which can be a change of the book's text ahead of or behind the page.
struct ListeningMark: Equatable {
    var chapterIndex: Int
    /// In the text the reader displays, once placed.
    var utf16Range: Range<Int>
    /// In the stored text.
    var storedRange: Range<Int>
    /// Read aloud now (audio heard or on its way), not paused there.
    var isActive: Bool

    /// - Parameter storedRange: nil: the same as `utf16Range`, as in a chapter shown as stored.
    init(chapterIndex: Int, utf16Range: Range<Int>, storedRange: Range<Int>? = nil, isActive: Bool) {
        self.chapterIndex = chapterIndex
        self.utf16Range = utf16Range
        self.storedRange = storedRange ?? utf16Range
        self.isActive = isActive
    }

    /// A sentence of the stored text, not placed yet.
    init(chapterIndex: Int, storedRange: Range<Int>, isActive: Bool) {
        self.init(chapterIndex: chapterIndex, utf16Range: storedRange, storedRange: storedRange, isActive: isActive)
    }

    /// The snapshot's sentence, not placed yet: by its stored range.
    init(_ sentence: HighlightedSentence, isActive: Bool = true) {
        self.init(chapterIndex: sentence.chapterIndex, storedRange: sentence.storedRange, isActive: isActive)
    }

    /// The same sentence where a chapter shown with `map` has it: the follow highlight's
    /// range in the displayed text.
    func placed(in map: OffsetMap) -> ListeningMark {
        var mark = self
        mark.utf16Range = map.shown(fromStored: storedRange)
        return mark
    }

    /// The same sentence where `chapter` has it: the chapter a surface draws, or measures
    /// lines in, which is not always the chapter the reader placed the mark in. After a
    /// change of the book's text (decision 121) the text of before stays on screen until the
    /// new one is laid out, while the reader's mark is already placed in the new text;
    /// painted as it came, it would mark other words of the old lines for that time. Each
    /// surface therefore places the mark once more, with the map of the very chapter it
    /// draws; in a chapter of the book's text as it is now that changes nothing. Another
    /// chapter's mark, and one with no chapter to place it in, stay as they came.
    func drawn(in chapter: ReaderChapter?) -> ListeningMark {
        guard let chapter, chapter.index == chapterIndex else { return self }
        return placed(in: chapter.map)
    }

    /// The sentence the reader of `bookID` marks. While that book is open for listening, the
    /// snapshot's sentence: active while audible, paused while not, and none while the book
    /// has no listening position (opened to resume, never listened to: the sentence is only
    /// where it would start). While another book, or none, is open: `stored`, the place
    /// listening stopped in this one (read from storage when the reader opened, or the last
    /// sentence seen here), paused.
    static func shown(in snapshot: NowPlayingSnapshot, bookID: String, stored: ListeningMark?) -> ListeningMark? {
        shown(
            book: snapshot.book, state: snapshot.state,
            listening: NowPlayingParts.Listening(sentence: snapshot.sentence, hasPosition: snapshot.hasListeningPosition),
            bookID: bookID, stored: stored)
    }

    /// The same from the snapshot's parts (`AppModel.playing`), which a view reads to follow
    /// only the book, the state and the sentence: not the buffer or the clock.
    static func shown(in playing: NowPlayingParts, bookID: String, stored: ListeningMark?) -> ListeningMark? {
        shown(book: playing.book, state: playing.state, listening: playing.listening, bookID: bookID, stored: stored)
    }

    private static func shown(
        book: OpenBook?, state: PlayState, listening: NowPlayingParts.Listening, bookID: String, stored: ListeningMark?
    ) -> ListeningMark? {
        guard book?.bookID == bookID else { return stored?.paused }
        let isAudible = AppModel.isAudible(state)
        guard isAudible || listening.hasPosition, let sentence = listening.sentence else { return nil }
        return ListeningMark(sentence, isActive: isAudible)
    }

    /// The same sentence, paused.
    var paused: ListeningMark {
        ListeningMark(chapterIndex: chapterIndex, utf16Range: utf16Range, storedRange: storedRange, isActive: false)
    }

    /// Where the sentence starts, in the text the reader displays.
    var start: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Range.lowerBound)
    }

    /// Where the sentence starts, in the stored text.
    var storedStart: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: storedRange.lowerBound)
    }
}
