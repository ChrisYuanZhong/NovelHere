import CoreModel
import Foundation
import ListeningCoordinator

/// What the reader's play button does (requests-5 decisions 38, 39), decided from the
/// coordinator's snapshot once the reader's book is open for listening.
enum ReaderPlay: Equatable {
    /// The book is read aloud: pause it.
    case pause
    /// The book has a listening position: resume it, wherever the reader is; the text then
    /// glides to it (decision 69) and follows it. Only 从这里朗读 moves the listening position.
    case resume
    /// The book has no listening position (never listened to, or stopped: decision 68):
    /// start at the sentence that holds the reader's place (the top line of the scrolling
    /// text, or the first sentence that starts on the page, `ReaderPlayStart`).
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
    /// as any of the sentence is back in view. With no listening progress (decision 68) there
    /// is no sentence, so never. On screen is the readable band
    /// (`ReadableBand`): a sentence only under the Dynamic Island, over the home indicator,
    /// behind the bars shown or under the reader's compact player is off screen. Never for a
    /// book with no listening position, never while its reveal would not move the text
    /// (`revealMoves`: the text already stands as near the sentence as it can), and not
    /// while a sheet covers the page.
    static func isShown(listening: ListeningMark?, isOnScreen: Bool, revealMoves: Bool, isShowingSheet: Bool) -> Bool {
        listening != nil && !isOnScreen && revealMoves && !isShowingSheet
    }
}

/// Whether the reader's book has listening progress (decision 68): the reader's Stop shows
/// while it has. Open for listening here: the open book's listening position; not open here:
/// a stored listening position (the paused sentence kept, `StoredListening`). Pure.
enum ListeningProgress {
    static func isShown(isOpenHere: Bool, openHasPosition: Bool, stored: ListeningMark?) -> Bool {
        isOpenHere ? openHasPosition : stored != nil
    }
}

/// Where the reader's Play starts in the page turns with no listening progress (decision 68,
/// C6): the first sentence that starts on the page shown, so the reveal that follows turns no
/// page back. Pure.
enum ReaderPlayStart {
    /// Where Play starts with no listening progress: in the pages (`page`: the first and the
    /// last character of the page shown, in `place`'s chapter) the first sentence that starts
    /// on that page, whichever of its characters the reader's place is (a jump, a bookmark, a
    /// new layout or a switch from Scroll keeps the place where it was put, often mid-page);
    /// elsewhere (`page` nil: the scrolling text's top line) `place` itself.
    /// - Parameter sentence: the sentence (listening's own sentences) that holds a character
    ///   of `place`'s chapter.
    static func start(
        place: TextPosition, page: ClosedRange<Int>?, sentence: (Int) async -> Range<Int>?
    ) async -> TextPosition {
        guard let page, page.contains(place.utf16Offset) else { return place }
        let holding = await sentence(page.lowerBound)
        let offset = pageOffset(pageStart: page.lowerBound, pageEnd: page.upperBound, sentenceHoldingStart: holding)
        return TextPosition(chapterIndex: place.chapterIndex, utf16Offset: offset)
    }

    /// - Parameters:
    ///   - pageStart: the page's first character.
    ///   - pageEnd: its last character.
    ///   - sentenceHoldingStart: the sentence (listening's own sentences) that holds the page's
    ///     first character.
    /// - Returns: the end of that sentence when it began on the page before and the next one
    ///   starts on this page; else the page's start.
    static func pageOffset(pageStart: Int, pageEnd: Int, sentenceHoldingStart: Range<Int>?) -> Int {
        guard let sentence = sentenceHoldingStart, sentence.lowerBound < pageStart, sentence.upperBound <= pageEnd else {
            return pageStart
        }
        return sentence.upperBound
    }
}
