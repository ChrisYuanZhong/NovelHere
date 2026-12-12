import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator

/// The sentence where listening is in the reader's book (PLAN 6.11): the one read aloud
/// while the book is audible, and where it resumes while paused or stopped (requests-5
/// decision 40), marked lighter. Nil for a book with no listening position.
struct ListeningMark: Equatable {
    var chapterIndex: Int
    var utf16Range: Range<Int>
    /// Read aloud now (audio heard or on its way), not paused there.
    var isActive: Bool

    init(chapterIndex: Int, utf16Range: Range<Int>, isActive: Bool) {
        self.chapterIndex = chapterIndex
        self.utf16Range = utf16Range
        self.isActive = isActive
    }

    init(_ sentence: HighlightedSentence, isActive: Bool = true) {
        self.init(chapterIndex: sentence.chapterIndex, utf16Range: sentence.utf16Range, isActive: isActive)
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
        ListeningMark(chapterIndex: chapterIndex, utf16Range: utf16Range, isActive: false)
    }

    /// Where the sentence starts.
    var start: TextPosition {
        TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Range.lowerBound)
    }
}
