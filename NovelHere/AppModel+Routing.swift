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

    /// Open in Reader, the player's sheet gone. Another book's reader on screen stays up and
    /// shows this book instead, with no closing and opening of its cover. Under the page
    /// already rising (`ReaderRise`) the cover comes with no animation of its own.
    func openReaderFromPlayer(bookID: String) async {
        if let readerRise {
            readerRise.readerComing()
            withoutAnimation { reader = ReaderRoute(bookID: bookID, replacing: reader) }
        } else {
            reader = ReaderRoute(bookID: bookID, replacing: reader)
        }
        await openForReader(bookID: bookID)
    }

    /// The reader's book in the player (decisions 68, 91, `ReaderBookOpen`): the active
    /// listening progress, playing or paused, stays the one to resume, in whichever book the
    /// reader shows (PLAN 6.11 keeps reading and listening apart, PLAN 7 resumes what was
    /// heard): a glance at another book does not change it, and the reader's Play, Pause and
    /// Stop act on it. With none, the reader's book is opened (paused, at its own listening
    /// position, else its reading progress), or, already open with no listening position,
    /// placed at the reader's place. The reader's opening and its headphones call it.
    func openForReader(bookID: String) async {
        let coordinator = services.coordinator
        // The coordinator's own state, not the mirror, which may not have caught up yet (an
        // App Shortcut right at a cold start, a command just returned).
        switch ReaderBookOpen.decide(snapshot: coordinator.snapshot, readerBookID: bookID) {
        case .openActive(let active):
            // The active progress that is not open (a launch that could not open it, a play
            // of another book that failed); the reader's book if it still cannot be and is
            // another (the same book is not tried twice).
            do throws(PlaybackError) {
                try await coordinator.open(bookID: active, at: .resume)
            } catch {
                if active != bookID { try? await coordinator.open(bookID: bookID, at: .resume) }
            }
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

    /// 听书's Downloads list, in front of everything: a tapped download notification opens it
    /// (design-3 §5.7, decision 99). The reader and the full player close. 听书's stack is made
    /// anew with the list on it (`listenStack`), so what it showed goes, with any sheet
    /// presented from inside it; but 服务器语音 stays as it was left, since a voice's unsaved
    /// edits or the Add Voice sheet may be under way there (then only 听书 shows). Sheets 听书
    /// itself or another tab presented stay over the list.
    func showDownloads() {
        isFullPlayerPresented = false
        reader = nil
        selectedTab = .listen
        guard listenPath.first != .serverVoices else { return }
        listenPath = [.downloads]
        listenStack &+= 1
    }

    /// Play or pause the open book, as the play buttons offer it. A failure shows in the
    /// snapshot (`lastError`, worded by `PlaybackError.message`). While a play starts or waits
    /// for its chapter the buttons offer Pause (`PlayPauseOffer`), and the tap is that Pause:
    /// it ends the play and keeps the listening position (the coordinator's own toggle, given
    /// then, is a play that joins the first).
    func togglePlayPause() async {
        if playing.playIsOnItsWay {
            await services.coordinator.pause()
        } else {
            try? await services.coordinator.togglePlayPause()
        }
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

/// What the reader's book does to the book open for listening (decisions 68, 91): the
/// active listening progress stays, playing or paused; any other open book (a "placeholder":
/// never listened to, stopped in the app, ended, or only opened to read) gives way to the
/// reader's book. Pure.
enum ReaderBookOpen: Equatable {
    /// Open the reader's book (`.resume`).
    case open
    /// Open the active progress's book (`.resume`), which is not the open one.
    case openActive(String)
    /// The reader's book is the open placeholder: with no listening position it moves to the
    /// reader's place (`placeAtReadingPlace`).
    case refreshPlace
    /// Leave the open book alone.
    case keep

    /// - Parameters:
    ///   - isPlaceholder: the open book's listening is not the active progress and it is not
    ///     heard.
    ///   - activeBookID: the active progress's book, when it is not the open one.
    static func decide(
        openBookID: String?, isPlaceholder: Bool, activeBookID: String? = nil, readerBookID: String
    ) -> ReaderBookOpen {
        if openBookID == nil || isPlaceholder, let activeBookID, activeBookID != openBookID {
            return .openActive(activeBookID)
        }
        guard let openBookID else { return .open }
        guard isPlaceholder else { return .keep }
        return openBookID == readerBookID ? .refreshPlace : .open
    }

    /// From the coordinator's own snapshot (never the mirror, C5): the open book is a
    /// placeholder while its listening is not the active progress and it is not heard.
    static func decide(snapshot: NowPlayingSnapshot, readerBookID: String) -> ReaderBookOpen {
        let openBookID = snapshot.book?.bookID
        let isPlaceholder = openBookID != nil && openBookID != snapshot.activeBookID
            && !AppModel.isAudible(snapshot.state)
        return decide(
            openBookID: openBookID, isPlaceholder: isPlaceholder, activeBookID: snapshot.activeBookID,
            readerBookID: readerBookID)
    }
}
