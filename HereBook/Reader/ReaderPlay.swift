import CoreModel
import Foundation
import ListeningCoordinator

/// What the reader's play button does (requests-5 decisions 38, 39; decision 91), decided
/// from the coordinator's snapshot. It acts on the one active listening progress, in
/// whichever book the reader shows; only with none does it start the reader's own book.
enum ReaderPlay: Equatable {
    /// A book is read aloud, this one or another: pause it.
    case pause
    /// Another book's listening is the active progress, paused: resume it where it stopped.
    /// The reader's text stays where it is.
    case resumeActive
    /// This book's listening is the active progress, or none is and this book has a
    /// listening position: resume it, wherever the reader is; the text then glides to it
    /// (decision 69) and follows it. Only 从这里朗读 moves the listening position.
    case resume
    /// None is active and this book has no listening position (never listened to, stopped:
    /// decision 68, or ended, which the owner counts as a Stop: decision 91): start at the
    /// reader's place (the sentence on the follow line of the scrolling text, decision 93
    /// `FollowLine.share`, or the first sentence that starts on the page; `ReaderPlayStart`).
    case fromReadingPlace

    static func choice(snapshot: NowPlayingSnapshot, bookID: String) -> ReaderPlay {
        if snapshot.book != nil, AppModel.isAudible(snapshot.state) { return .pause }
        if let active = snapshot.activeBookID, active != bookID { return .resumeActive }
        let isOpenHere = snapshot.book?.bookID == bookID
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

/// Whether the reader's Stop shows (decisions 68, 91): while a book's listening is the
/// active listening progress, this book's or another's, playing or paused. A book's own
/// stored listening position that is not the active one (left when another book was started
/// with 从这里朗读, or at the end of the book) shows no Stop: Play resumes it, and 从这里朗读
/// moves it. Pure.
enum ListeningProgress {
    static func isShown(activeBookID: String?) -> Bool {
        activeBookID != nil
    }
}

/// Where the reader's Play starts with no listening progress, as the surface finds it
/// (`ReaderSurface.playPlace`, decision 93).
struct ReaderPlayPlace: Equatable {
    /// The reader's place, or the first character of the scrolling text's line on the follow
    /// line.
    var position: TextPosition
    /// That line, its first to its last character, in `position`'s chapter: Play starts at the
    /// first sentence that starts on it, else at the one that holds its first character
    /// (`ReaderPlayStart`), the sentence following puts on the follow line. Nil for a place
    /// (the pages, whose page the model knows; a jump; the strip's top).
    var line: ClosedRange<Int>?

    init(position: TextPosition, line: ClosedRange<Int>? = nil) {
        self.position = position
        self.line = line
    }
}

/// Where the reader's Play starts with no listening progress (decision 68, C6; decision 93):
/// the first sentence that starts on the page shown, or on the scrolling text's line on the
/// follow line, so the reveal that follows turns no page back and leaves the text where it
/// is. Pure.
enum ReaderPlayStart {
    /// The surface's place (`ReaderSurface.playPlace`): on its line, in the scrolling text;
    /// else as `start(place:page:sentence:)` finds it from the page shown (`page`, the pages).
    /// - Parameter stopped: the start of the sentence listening was at when it stopped in this
    ///   book, while the text has not moved since (`ReaderModel.stoppedSentence`): when it
    ///   starts on the line, Play starts there, so Stop then Play stays on the same sentence
    ///   (decision 93) also where an earlier sentence starts on that line too (following puts
    ///   either one's first line on the follow line).
    static func start(
        _ play: ReaderPlayPlace, page: ClosedRange<Int>?, stopped: TextPosition? = nil,
        sentence: (Int) async -> Range<Int>?
    ) async -> TextPosition {
        if let line = play.line, let stopped, stopped.chapterIndex == play.position.chapterIndex,
            line.contains(stopped.utf16Offset)
        {
            return stopped
        }
        return await start(place: play.position, page: play.line ?? page, sentence: sentence)
    }

    /// Where Play starts with no listening progress: in the pages (`page`: the first and the
    /// last character of the page shown, in `place`'s chapter) the first sentence that starts
    /// on that page, whichever of its characters the reader's place is (a jump, a bookmark, a
    /// new layout or a switch from Scroll keeps the place where it was put, often mid-page),
    /// and in the scrolling text (`page`: the line on the follow line, decision 93) the first
    /// that starts on that line; else the sentence that holds the page's or the line's first
    /// character. With no page or line, `place` itself.
    /// - Parameter sentence: the sentence (listening's own sentences) that holds a character
    ///   of `place`'s chapter.
    static func start(
        place: TextPosition, page: ClosedRange<Int>?, sentence: (Int) async -> Range<Int>?
    ) async -> TextPosition {
        guard let page, page.contains(place.utf16Offset) else { return place }
        let holding = await sentence(page.lowerBound)
        var offset = pageOffset(pageStart: page.lowerBound, pageEnd: page.upperBound, sentenceHoldingStart: holding)
        // A sentence that ends at its paragraph's "\n" (which no sentence holds: listening
        // plays the next paragraph's first sentence from it) is followed by the sentence after
        // that "\n": the next one starts on the page or the line only if that one does. A
        // paragraph's last line, and a page, end with the "\n".
        if offset != page.lowerBound, let next = await sentence(offset), next.lowerBound > page.upperBound {
            offset = page.lowerBound
        }
        return TextPosition(chapterIndex: place.chapterIndex, utf16Offset: offset)
    }

    /// - Parameters:
    ///   - pageStart: the page's first character.
    ///   - pageEnd: its last character.
    ///   - sentenceHoldingStart: the sentence (listening's own sentences) that holds the page's
    ///     first character.
    /// - Returns: the end of that sentence when it began on the page before and ends on this
    ///   page, where the next one starts (unless a paragraph's "\n" comes first, which
    ///   `start(place:page:sentence:)` checks); else the page's start.
    static func pageOffset(pageStart: Int, pageEnd: Int, sentenceHoldingStart: Range<Int>?) -> Int {
        guard let sentence = sentenceHoldingStart, sentence.lowerBound < pageStart, sentence.upperBound <= pageEnd else {
            return pageStart
        }
        return sentence.upperBound
    }
}
