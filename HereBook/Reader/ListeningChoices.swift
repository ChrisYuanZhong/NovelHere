import Foundation
import ListeningCoordinator

/// What the reader's play button does (requests-5 decisions 38, 39), decided from the
/// coordinator's snapshot once the reader's book is open for listening.
enum ReaderPlay: Equatable {
    /// The book is read aloud: pause it.
    case pause
    /// The book has a listening position: resume it, wherever the reader is; the text then
    /// goes to it and follows it. Only 从这里朗读 moves the listening position.
    case resume
    /// The book has never been listened to: start at the sentence that holds the reader's
    /// place (the first line of its page, or of the scrolling text).
    case fromReadingPlace

    static func choice(snapshot: NowPlayingSnapshot, bookID: String) -> ReaderPlay {
        let isOpenHere = snapshot.book?.bookID == bookID
        if isOpenHere, AppModel.isAudible(snapshot.state) { return .pause }
        return isOpenHere && snapshot.hasListeningPosition ? .resume : .fromReadingPlace
    }
}

/// When 回到朗读位置 / Back to Listening Position shows (requests-5 decision 41).
enum ReturnToListening {
    /// Whenever the book has a listening sentence and the text is away from it (it does not
    /// follow it: the user moved the text, and it is not back on screen), playing or paused;
    /// never for a book with no listening position, and not while a sheet covers the page.
    static func isShown(listening: ListeningMark?, isFollowing: Bool, isShowingSheet: Bool) -> Bool {
        listening != nil && !isFollowing && !isShowingSheet
    }
}
