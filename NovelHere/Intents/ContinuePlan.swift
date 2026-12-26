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
/// - Otherwise choose the latest listening position still on the shelf, then the latest
///   reading position. A stopped or finished book has its listening position cleared.
/// - With no saved progress, play the open book if it is still on the shelf.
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
    /// - Throws: .noBookOpen if no saved progress or open book remains.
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
        func latest(_ key: KeyPath<BookPositions, SavedPosition?>) -> (id: String, saved: SavedPosition)? {
            positions.compactMap { id, pair -> (id: String, saved: SavedPosition)? in
                guard books.contains(id), let saved = pair[keyPath: key] else { return nil }
                return (id, saved)
            }.max { lhs, rhs in
                if lhs.saved.updatedAt != rhs.saved.updatedAt { return lhs.saved.updatedAt < rhs.saved.updatedAt }
                if (lhs.id == openBookID) != (rhs.id == openBookID) { return rhs.id == openBookID }
                return lhs.id > rhs.id
            }
        }
        if let listening = latest(\.listening) {
            bookID = listening.id
            opening = Opening(bookID: listening.id, start: .listening)
        } else if let reading = latest(\.reading) {
            bookID = reading.id
            opening = Opening(bookID: reading.id, start: .reading(reading.saved.position))
        } else {
            guard let openBookID, books.contains(openBookID) else { throw .playback(.noBookOpen) }
            bookID = openBookID
            opening = nil
        }
    }

    /// Opens if the plan says so, then plays; returns what the play committed to.
    /// `retryingRefusal`: as `PlaybackCoordinator.play(retryingRefusal:)` (`startingAudio`).
    @MainActor
    func run(_ services: NovelHereServices, retryingRefusal: Bool = true) async throws(IntentFailure) -> PlayStart {
        try await PlayPlan(progress: self, start: .whereLeftOff).run(services, retryingRefusal: retryingRefusal)
    }
}
