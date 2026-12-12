import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import Storage

/// What "Audiobook Continue" (requests-4 decision 21) and the Home Screen menu (decision 78)
/// play, with nothing to choose (decision 91). Pure: the intent hands in the first snapshot of
/// `NovelHereServices.positions()`, the books on the shelf and the coordinator's snapshot (the
/// open book, the active listening progress, whether audio is heard).
///
/// - While audio plays, nothing moves: "continue" keeps playing what plays.
/// - The active listening progress (`NowPlayingSnapshot.activeBookID`), paused, whatever was
///   read since: its book from its listening position (`.resume`). Reading or opening other
///   books never changes it; only listening does.
/// - With none (never listened to, stopped in the app, the book ended, decision 68): the
///   latest reading progress, the book whose reading position was saved last, from there
///   (`OpenPosition.readingProgress`), whatever listening position that book keeps of its
///   own. After a Stop that is usually the stopped book (Stop stamps its reading position),
///   until another book is read. A position of a book no longer on the shelf is skipped.
///   Ties go to the open book, then to the smaller id, so the choice never depends on
///   dictionary order.
/// - No reading position at all: the open book, where it is. No book at all: `.noBookOpen`.
nonisolated struct ContinuePlan: Equatable {
    /// Where the chosen book starts.
    enum Start: Equatable {
        /// The active progress's listening position (`OpenPosition.resume`).
        case listening
        /// The reading progress (`OpenPosition.readingProgress`): the reader's place in the
        /// book, else its stored reading position, kept here for the tests and the log.
        case reading(TextPosition)
    }

    struct Opening: Equatable {
        var bookID: String
        var start: Start

        /// Where the coordinator opens it. Neither writes anything before the play (C16,
        /// C17): a book opened at its reading progress gets a listening position once audio
        /// starts (decision 68).
        var openPosition: OpenPosition {
            switch start {
            case .listening: .resume
            case .reading: .readingProgress
            }
        }
    }

    /// The book that plays.
    var bookID: String
    /// The book to open first, and where; nil plays the open book from where it is.
    var opening: Opening?

    /// - Parameters:
    ///   - openBookID: the book open in the coordinator, if any.
    ///   - activeBookID: the active listening progress's book (`NowPlayingSnapshot
    ///     .activeBookID`), if any.
    ///   - isPlaying: audio is heard now (`AppModel.isAudible`).
    ///   - positions: every book's positions, as stored (`NovelHereServices.positions()`).
    ///   - books: the ids of the books on the shelf.
    /// - Throws: `.playback(.noBookOpen)` when nothing is active, no book has a reading
    ///   position and none is open.
    init(
        openBookID: String?, activeBookID: String?, isPlaying: Bool, positions: [String: BookPositions],
        books: Set<String>
    ) throws(IntentFailure) {
        if isPlaying, let openBookID {
            bookID = openBookID
            opening = nil
            return
        }
        if let activeBookID, books.contains(activeBookID) {
            bookID = activeBookID
            opening = activeBookID == openBookID ? nil : Opening(bookID: activeBookID, start: .listening)
            return
        }
        let candidates = positions.compactMap { id, positions -> (id: String, reading: SavedPosition)? in
            guard books.contains(id), let reading = positions.reading else { return nil }
            return (id, reading)
        }
        let newest = candidates.max { lhs, rhs in
            if lhs.reading.updatedAt != rhs.reading.updatedAt { return lhs.reading.updatedAt < rhs.reading.updatedAt }
            if (lhs.id == openBookID) != (rhs.id == openBookID) { return rhs.id == openBookID }
            return lhs.id > rhs.id
        }
        guard let newest else {
            guard let openBookID else { throw .playback(.noBookOpen) }
            bookID = openBookID
            opening = nil
            return
        }
        bookID = newest.id
        opening = Opening(bookID: newest.id, start: .reading(newest.reading.position))
    }

    /// Opens if the plan says so, then plays; returns what the play committed to.
    /// `retryingRefusal`: as `PlaybackCoordinator.play(retryingRefusal:)` (`startingAudio`).
    @MainActor
    func run(_ services: NovelHereServices, retryingRefusal: Bool = true) async throws(IntentFailure) -> PlayStart {
        let coordinator = services.coordinator
        if let opening {
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await coordinator.open(bookID: opening.bookID, at: opening.openPosition)
            }
        }
        return try await IntentFailure.command { () async throws(PlaybackError) in
            try await coordinator.play(retryingRefusal: retryingRefusal)
        }
    }
}
