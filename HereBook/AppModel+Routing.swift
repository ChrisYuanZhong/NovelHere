import Foundation
import Listening
import ListeningCoordinator

// The helpers several areas share for moving around and for the play button.
extension AppModel {
    /// Shows the book in the reader, and opens it for listening as `openForReader` decides.
    func openReader(bookID: String) async {
        reader = ReaderRoute(bookID: bookID)
        await openForReader(bookID: bookID)
    }

    /// The reader's book in the player (decision 68, `ReaderBookOpen`): opened (paused, at
    /// its listening position, else its reading progress) when no book is open for listening
    /// or the open one has no listening position; this book with none is placed at the
    /// reader's place; a book that is listened to, playing or paused, stays the one to resume
    /// (PLAN 6.11 keeps reading and listening apart, PLAN 7 resumes what was heard): a glance
    /// at another book does not change it. The reader's opening and its headphones call it;
    /// its play button opens its own book.
    func openForReader(bookID: String) async {
        let coordinator = services.coordinator
        // The coordinator's own state, not the mirror, which may not have caught up yet (an
        // App Shortcut right at a cold start, a command just returned).
        switch ReaderBookOpen.decide(snapshot: coordinator.snapshot, readerBookID: bookID) {
        case .open:
            // A failure shows in the snapshot (`lastError`).
            try? await coordinator.open(bookID: bookID, at: .resume)
        case .refreshPlace:
            await coordinator.placeAtReadingPlace()
        case .keep:
            return
        }
        mirrorSnapshotNow()
    }

    func closeReader() {
        reader = nil
    }

    func showFullPlayer() {
        isFullPlayerPresented = true
    }

    /// 听书, in front of everything: a tapped download notification opens it (design-3 §5.7),
    /// where the downloads show.
    func showListen() {
        isFullPlayerPresented = false
        reader = nil
        selectedTab = .listen
    }

    /// Play or pause the open book. A failure shows in the snapshot (`lastError`, worded by
    /// `PlaybackError.message`).
    func togglePlayPause() async {
        try? await services.coordinator.togglePlayPause()
    }

    /// Pauses the book while it is heard (or on its way): before a sample or a preview, so
    /// two voices never speak at once.
    func pauseIfAudible() async {
        if Self.isAudible(playing.state) { await services.coordinator.pause() }
    }

    /// Audio is heard or on its way after a play command.
    static func isAudible(_ state: PlayState) -> Bool {
        switch state {
        case .playing, .loading, .waitingForNetwork, .onDeviceVoice: true
        case .idle, .paused, .ended: false
        }
    }
}

/// What the reader's book does to the book open for listening (decision 68): a book with no
/// listening position (a "placeholder": never listened to, or stopped in the app) gives way
/// to the reader's book; a book listened to stays. Pure.
enum ReaderBookOpen: Equatable {
    /// Open the reader's book (`.resume`).
    case open
    /// The reader's book is the placeholder: it moves to the reader's place.
    case refreshPlace
    /// Leave the open book alone.
    case keep

    /// - Parameter isPlaceholder: the open book has no listening position and is not heard.
    static func decide(openBookID: String?, isPlaceholder: Bool, readerBookID: String) -> ReaderBookOpen {
        guard let openBookID else { return .open }
        guard isPlaceholder else { return .keep }
        return openBookID == readerBookID ? .refreshPlace : .open
    }

    /// From the coordinator's own snapshot (never the mirror, C5): the open book is a
    /// placeholder while it has no listening position and is not heard.
    static func decide(snapshot: NowPlayingSnapshot, readerBookID: String) -> ReaderBookOpen {
        let isPlaceholder = snapshot.book != nil && !snapshot.hasListeningPosition && !AppModel.isAudible(snapshot.state)
        return decide(openBookID: snapshot.book?.bookID, isPlaceholder: isPlaceholder, readerBookID: readerBookID)
    }
}
