import Foundation
import Listening
import ListeningCoordinator

// The helpers several areas share for moving around and for the play button.
extension AppModel {
    /// Shows the book in the reader. When no book is open for listening, this one is also
    /// opened (paused, at its listening position), so the mini player refers to it. A book
    /// that is open already, playing or paused, stays the one to resume (PLAN 6.11 keeps
    /// reading and listening apart, PLAN 7 resumes what was heard): a glance at another
    /// book does not change it. The reader's play button opens its own book.
    func openReader(bookID: String) async {
        reader = ReaderRoute(bookID: bookID)
        // The coordinator's own state, not the mirror, which may not have caught up yet
        // (an App Shortcut right at a cold start).
        guard services.coordinator.snapshot.book == nil else { return }
        // A failure shows in the snapshot (`lastError`).
        try? await services.coordinator.open(bookID: bookID, at: .resume)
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
