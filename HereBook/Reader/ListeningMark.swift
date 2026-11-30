import Foundation
import ListeningContracts
import ListeningCoordinator

/// The sentence being read aloud in the reader's book (PLAN 6.11): present while that book
/// is audible, nil while it is paused, another book is open, or nothing is.
struct ListeningMark: Equatable {
    var chapterIndex: Int
    var utf16Range: Range<Int>

    init?(_ snapshot: NowPlayingSnapshot, bookID: String) {
        guard snapshot.book?.bookID == bookID, AppModel.isAudible(snapshot.state), let sentence = snapshot.sentence else {
            return nil
        }
        self.init(sentence)
    }

    init(_ sentence: HighlightedSentence) {
        chapterIndex = sentence.chapterIndex
        utf16Range = sentence.utf16Range
    }

    var range: NSRange {
        NSRange(location: utf16Range.lowerBound, length: utf16Range.count)
    }
}
