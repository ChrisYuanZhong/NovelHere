import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import TTSPlanning

// Listening from the reader (PLAN 4.5, 6.11): the play button, 从这里朗读, the sentence
// highlight and the text following it, 回到朗读位置.
extension ReaderModel {
    /// The reader's book is being read aloud (or audio for it is on its way).
    var isPlayingHere: Bool {
        app.nowPlaying.book?.bookID == bookID && AppModel.isAudible(app.nowPlaying.state)
    }

    /// The user moved away from the sentence being read aloud.
    var showsReturnToListening: Bool {
        listening != nil && !isFollowing
    }

    /// Pauses this book, or starts it: where listening stopped when that sentence is on
    /// screen, else at the reader's place (the top line, or the page's first line). When
    /// another book, or none, is open for listening, this one is opened first, at its own
    /// listening position.
    func playOrPause() async {
        if isPlayingHere {
            await app.services.coordinator.pause()
            return
        }
        let bookID = bookID
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID != bookID {
                try await coordinator.open(bookID: bookID, at: .resume)
            }
            if !isOnScreen(coordinator.snapshot.sentence) {
                try await coordinator.seek(to: currentPosition)
            }
            try await coordinator.play()
        }
    }

    /// The sentence is at least partly on screen.
    private func isOnScreen(_ sentence: HighlightedSentence?) -> Bool {
        guard let sentence, let surface else { return false }
        return surface.isShowing(ListeningMark(sentence), entirely: false)
    }

    /// 从这里朗读, the play button away from where listening stopped: the sentence that holds
    /// `position`, then play.
    func listen(from position: TextPosition) async {
        let bookID = bookID
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID == bookID {
                try await coordinator.seek(to: position)
            } else {
                try await coordinator.open(bookID: bookID, at: .text(position))
            }
            try await coordinator.play()
        }
    }

    /// Runs the commands; the text follows what plays. A failure is shown with the shared
    /// wording (`PlaybackError.message`).
    private func play(_ commands: (PlaybackCoordinator) async throws(PlaybackError) -> Void) async {
        do throws(PlaybackError) {
            try await commands(app.services.coordinator)
            isFollowing = true
        } catch {
            playbackError = error
        }
    }

    // MARK: - Following

    /// The sentence being read aloud changed (`ListeningMark`): it is highlighted, and the
    /// text keeps it in view while following, into the next chapter too. Playback starting
    /// starts following; playback ending stops it.
    func listeningChanged(to mark: ListeningMark?) {
        let started = listening == nil && mark != nil
        listening = mark
        if mark == nil {
            isFollowing = false
        } else if started {
            isFollowing = true
        }
        if isFollowing, let mark { surface?.reveal(mark) }
        surface?.paintListening(mark)
    }

    /// The reader opened the book (design-2 §2.6 F2): if its Play would ask a cloud voice,
    /// the connection is warmed with a free, keyless check, so the first request does not
    /// wait for DNS, TCP and TLS. The facade decides whether anything is sent: nothing
    /// without consent and a usable cloud voice, nor when the voice in use has the sentence
    /// at the listening position stored.
    func prepareToPlay() async {
        await app.prepareToPlay(bookID: bookID, from: "Reader")
    }

    /// 回到朗读位置.
    func returnToListening() {
        guard let listening else { return }
        isFollowing = true
        surface?.reveal(listening)
    }

    func stopFollowing() {
        if listening != nil { isFollowing = false }
    }

    /// Follows again once the sentence being read aloud is back where following leaves it.
    func followAgainIfShown() {
        if let listening, !isFollowing, surface?.isShowing(listening, entirely: true) == true {
            isFollowing = true
        }
    }
}
