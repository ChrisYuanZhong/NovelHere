import Foundation
import Listening
import ListeningCoordinator

/// Explicit book selections take priority. With no selection, use the same
/// progress as Continue, honoring a requested chapter or book start.
nonisolated struct PlayPlan: Equatable {
    struct Opening: Equatable {
        var bookID: String
        var position: OpenPosition
    }

    /// The book to open first, and where; nil plays the open book from where it is.
    var opening: Opening?

    init(progress: ContinuePlan, start: PlayFromOption) {
        if start == .whereLeftOff {
            opening = progress.opening.map { Opening(bookID: $0.bookID, position: $0.openPosition) }
        } else {
            opening = Opening(bookID: progress.bookID, position: start.openPosition)
        }
    }

    init(book target: String, start: PlayFromOption, openBookID: String?) {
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
