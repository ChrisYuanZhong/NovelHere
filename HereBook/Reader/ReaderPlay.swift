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

/// When 回到朗读位置 / Back to Listening Position shows (requests-5 decision 41, requests-6
/// decisions 47, 54, requests-10).
enum ReturnToListening {
    /// Whenever the book has a listening sentence and no part of it is on screen, playing or
    /// paused, also while the text is still moving (a drag, a fling, a scrub): it goes as soon
    /// as any of the sentence is back in view. On screen is the readable band
    /// (`ReadableBand`): a sentence only under the Dynamic Island, over the home indicator,
    /// behind the bars shown or under the reader's compact player is off screen. Never for a
    /// book with no listening position, never while its reveal would not move the text
    /// (`revealMoves`: the text already stands as near the sentence as it can), and not
    /// while a sheet covers the page.
    static func isShown(listening: ListeningMark?, isOnScreen: Bool, revealMoves: Bool, isShowingSheet: Bool) -> Bool {
        listening != nil && !isOnScreen && revealMoves && !isShowingSheet
    }
}
