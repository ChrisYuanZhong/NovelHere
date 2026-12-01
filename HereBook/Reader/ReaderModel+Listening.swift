import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import OSLog
import QuartzCore
import TTSPlanning

// Listening from the reader (PLAN 4.5, 6.11): the play button, 从这里朗读, the sentence
// highlight and the text following it (requests-6 decision 48), 回到朗读位置 (decision 47).
extension ReaderModel {
    /// The reader's book is being read aloud (or audio for it is on its way): from the
    /// snapshot's book and state alone (`AppModel.playing`), so the bottom bar's play button
    /// is not drawn again as the buffer moves.
    var isPlayingHere: Bool {
        app.playing.book?.bookID == bookID && AppModel.isAudible(app.playing.state)
    }

    /// Pauses this book, or starts it (requests-5 decisions 38, 39, `ReaderPlay`): a book with
    /// a listening position resumes it wherever the reader is, and the text goes there; a
    /// book never listened to starts at the reader's place (the top line, or the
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

    /// Runs the commands, then brings the sentence they play into view at once, whoever
    /// touched the text (decision 48: Play and Read from Here always move it), from the
    /// coordinator's own snapshot: the reader's `listening` comes a moment later through the
    /// app's stream. A failure is shown with the shared wording (`PlaybackError.message`).
    private func play(_ commands: (PlaybackCoordinator) async throws(PlaybackError) -> Void) async {
        let coordinator = app.services.coordinator
        do throws(PlaybackError) {
            try await commands(coordinator)
            if let playing = ListeningMark.shown(in: coordinator.snapshot, bookID: bookID, stored: storedListening) {
                surface?.reveal(playing, as: .explicit)
            }
        } catch {
            playbackError = error
        }
    }

    // MARK: - Following

    /// The sentence where listening is changed (`ListeningMark.shown`): it is highlighted,
    /// lighter while paused (requests-5 decision 40). Playback starting, from any control,
    /// brings it into view, so the text goes to where it resumed (decision 39). Playback
    /// moving on to another sentence moves the text only as auto-follow says (requests-6
    /// decision 48): when the sentence highlighted until now is on screen and the surface
    /// was left alone for a second; else this transition leaves the text where it is, and
    /// nothing is owed. Pausing, and a paused sentence moving, keep the text where it is.
    /// 回到朗读位置 follows what is on screen at once (decision 47).
    func listeningChanged(to mark: ListeningMark?) {
        let previous = listening
        listening = mark
        rememberListening(mark)
        // The sentence highlighted until now is looked for on screen before anything moves
        // or is painted.
        if let mark, let surface {
            let previousOnScreen = previous.map { surface.isShowing($0, entirely: false) } ?? false
            let now = CACurrentMediaTime()
            let move = AutoFollow.move(
                from: previous, to: mark, previousOnScreen: previousOnScreen, menuIsUp: surface.isMenuUp, touch: touch,
                now: now)
            if let move { surface.reveal(mark, as: move == .reveal ? .explicit : .follow) }
            #if DEBUG
                if mark.isActive, previous != mark {
                    logTransition(to: mark, move: move, previousOnScreen: previousOnScreen, quiet: touch.isQuiet(at: now))
                }
            #endif
        }
        surface?.paintListening(mark)
        updateListeningOnScreen()
    }

    #if DEBUG
        /// What a sentence read aloud did to the text, by offsets only (no book text), for the
        /// simulator checks of decision 48.
        private func logTransition(to mark: ListeningMark, move: AutoFollow.Move?, previousOnScreen: Bool, quiet: Bool) {
            let what = switch move {
            case .reveal: "revealed"
            case .follow: "followed"
            case nil: "left alone"
            }
            Self.logger.info(
                """
                Listening sentence \(mark.chapterIndex):\(mark.utf16Range.lowerBound): text \(what, privacy: .public) \
                (previous on screen \(previousOnScreen), quiet \(quiet), menu \(self.surface?.isMenuUp == true))
                """)
        }
    #endif

    /// The reader opened the book (design-2 §2.6 F2): if its Play would ask a cloud voice,
    /// the connection is warmed with a free, keyless check, so the first request does not
    /// wait for DNS, TCP and TLS. The facade decides whether anything is sent: nothing
    /// without consent and a usable cloud voice, nor when the voice in use has the sentence
    /// at the listening position stored.
    func prepareToPlay() async {
        await app.prepareToPlay(bookID: bookID, from: "Reader")
    }

    /// 回到朗读位置: the sentence comes into view at once, even while the text is still
    /// moving from a fling (requests-6 decision 53), always animated however far it is
    /// (decision 58, `Reveal.back`); the button goes once it is on screen.
    func returnToListening() {
        guard let listening else { return }
        Self.logger.info("Back to Listening Position: to \(listening.chapterIndex):\(listening.utf16Range.lowerBound)")
        surface?.reveal(listening, as: .back)
    }

    /// The user moved the text (a drag, a turn, a jump, a scrub's step), or a move of theirs
    /// came to an end: auto-follow waits a second from now.
    func noteUserMove() {
        touch.noteActivity(at: CACurrentMediaTime())
    }
}
