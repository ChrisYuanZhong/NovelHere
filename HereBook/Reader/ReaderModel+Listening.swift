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

    /// 回到朗读位置, not counting sheets: the book has a listening sentence (read aloud or
    /// paused) and the user moved the text away from it (requests-5 decision 41).
    var showsReturnToListening: Bool {
        ReturnToListening.isShown(listening: listening, isFollowing: isFollowing, isShowingSheet: false)
    }

    /// Pauses this book, or starts it (requests-5 decisions 38, 39, `ReaderPlay`): a book with
    /// a listening position resumes it wherever the reader is, and the text goes there and
    /// follows; a book never listened to starts at the reader's place (the top line, or the
    /// page's first line). When another book, or none, is open for listening, this one is
    /// opened first, at its own listening position.
    func playOrPause() async {
        if ReaderPlay.choice(snapshot: app.services.coordinator.snapshot, bookID: bookID) == .pause {
            await app.services.coordinator.pause()
            return
        }
        let bookID = bookID
        let place = currentPosition
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID != bookID {
                try await coordinator.open(bookID: bookID, at: .resume)
            }
            if ReaderPlay.choice(snapshot: coordinator.snapshot, bookID: bookID) == .fromReadingPlace {
                try await coordinator.seek(to: place)
            }
            try await coordinator.play()
        }
    }

    /// 从这里朗读: the sentence that holds `position`, then play. The only way to move the
    /// listening position from the reader (requests-5 decision 39).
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

    /// The sentence where listening is changed (`ListeningMark.shown`): it is highlighted,
    /// lighter while paused (requests-5 decision 40), and the text keeps it in view while
    /// following, into the next chapter too. Playback starting, from any control, starts
    /// following, so the text goes to where it resumed (decision 39); pausing keeps the
    /// text where it is; a book with no listening position has nothing to follow.
    func listeningChanged(to mark: ListeningMark?) {
        let started = listening?.isActive != true && mark?.isActive == true
        listening = mark
        rememberListening(mark)
        if mark == nil {
            isFollowing = false
        } else if started {
            isFollowing = true
        }
        if isFollowing, let mark { surface?.reveal(mark) }
        surface?.paintListening(mark)
        // A paused sentence that came (read from storage) or moved (a skip in the player)
        // onto the screen hides 回到朗读位置 at once, not at the next move of the text.
        if mark?.isActive == false { followAgainIfShown() }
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
