import Foundation
import Listening
import ListeningCoordinator

/// What PLAN 8's `PlayBook` does with its parameters. "Continue" with no book plays the
/// book open for listening from its playhead (the launch opens the one listened to last,
/// PLAN 7); a book that is not the open one, or a start other than 继续, is opened there
/// first (`PlaybackCoordinator.open`, which never plays by itself), then played. 继续 is the
/// listening position, else the reading progress (decision 68: `OpenPosition.resume`).
nonisolated struct PlayPlan: Equatable {
    struct Opening: Equatable {
        var bookID: String
        var position: OpenPosition
    }

    /// The book to open first, and where; nil plays the open book from where it is.
    var opening: Opening?

    /// - Parameters:
    ///   - book: the book the intent names; nil for the current one.
    ///   - openBookID: the book open in the coordinator, if any.
    /// - Throws: `.playback(.noBookOpen)` when no book is named and none is open: nothing is
    ///   guessed, so nothing is bought for a book the listener did not ask for.
    init(book: String?, start: PlayFromOption, openBookID: String?) throws(IntentFailure) {
        guard let target = book ?? openBookID else { throw .playback(.noBookOpen) }
        if target == openBookID, start == .whereLeftOff {
            opening = nil
        } else {
            opening = Opening(bookID: target, position: start.openPosition)
        }
    }

    /// Opens if the plan says so, then plays; returns what the play committed to.
    /// `retryingRefusal`: as `PlaybackCoordinator.play(retryingRefusal:)` (`startingAudio`).
    @MainActor
    func run(_ services: NovelHereServices, retryingRefusal: Bool = true) async throws(IntentFailure) -> PlayStart {
        let coordinator = services.coordinator
        if let opening {
            try await IntentFailure.command { () async throws(PlaybackError) in
                try await coordinator.open(bookID: opening.bookID, at: opening.position)
            }
        }
        return try await IntentFailure.command { () async throws(PlaybackError) in
            try await coordinator.play(retryingRefusal: retryingRefusal)
        }
    }
}
