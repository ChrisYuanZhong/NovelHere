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
        guard snapshot.book?.bookID == bookID else { return stored?.paused }
        let isAudible = AppModel.isAudible(snapshot.state)
        guard isAudible || snapshot.hasListeningPosition, let sentence = snapshot.sentence else { return nil }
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

    var range: NSRange {
        NSRange(location: utf16Range.lowerBound, length: utf16Range.count)
    }
}
