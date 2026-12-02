import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import OSLog
import QuartzCore
import TTSPlanning

// Listening from the reader (PLAN 4.5, 6.11): the play button, 从这里朗读, the sentence
// highlight and the text following it (read-along, requests-10 decision 64), 回到朗读位置
// (decision 47).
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
    /// app's stream. The text follows it from then on (decision 64). A failure is shown with
    /// the shared wording (`PlaybackError.message`).
    private func play(_ commands: (PlaybackCoordinator) async throws(PlaybackError) -> Void) async {
        let coordinator = app.services.coordinator
        do throws(PlaybackError) {
            try await commands(coordinator)
            if let playing = ListeningMark.shown(in: coordinator.snapshot, bookID: bookID, stored: storedListening) {
                revealListening(playing, as: .explicit)
            }
        } catch {
            playbackError = error
        }
    }

    // MARK: - Following

    /// The sentence where listening is changed (`ListeningMark.shown`): it is highlighted,
    /// lighter while paused (requests-5 decision 40). Playback starting, from any control,
    /// brings it into view, so the text goes to where it resumed (decision 39), and the text
    /// follows from then on. Another sentence, read aloud or moved while paused by a control,
    /// moves the text as read-along says (requests-10 decision 64, `ReadAlong`): while it
    /// follows, unless held (a finger, the menu, a scrub, the second after a touch: nothing
    /// owed); never once the user moved the text, until an explicit action follows again.
    /// Pausing keeps the text where it is. 回到朗读位置 follows what is on screen at once
    /// (decision 47).
    func listeningChanged(to mark: ListeningMark?) {
        let previous = listening
        listening = mark
        rememberListening(mark)
        // The text moves before the new sentence is painted.
        if let mark, let surface {
            #if DEBUG
                let wasFollowing = readAlong.mode == .following
            #endif
            let isHeld = surface.isMenuUp || !touch.isQuiet(at: CACurrentMediaTime())
            let move = readAlong.sentenceChanged(from: previous, to: mark, isHeld: isHeld)
            if let move { surface.reveal(mark, as: move == .reveal ? .explicit : .follow) }
            #if DEBUG
                if previous != mark {
                    logTransition(to: mark, move: move, wasFollowing: wasFollowing, isHeld: isHeld)
                }
            #endif
        }
        surface?.paintListening(mark)
        updateListeningOnScreen()
    }

    /// An explicit reveal of `mark` (Play, Read from Here, Back to Listening Position, the
    /// reader's headphones): the text follows the voice from now on (decision 64).
    func revealListening(_ mark: ListeningMark, as kind: Reveal) {
        readAlong.engage()
        surface?.reveal(mark, as: kind)
    }

    /// The user moved the text (a drag or fling, a page turn, the status bar's tap, a scrub
    /// that moved, VoiceOver's scroll or Position in Chapter, a jump, a chapter button):
    /// read-along detaches until an explicit action (decision 64), and the quiet second
    /// starts again. A reveal the headphones armed is not made.
    func userMovedText(_ why: StaticString) {
        noteSurfaceActivity()
        disarmPlayerReveal(because: "the user moved the text")
        #if DEBUG
            if readAlong.mode == .following {
                Self.logger.info("Read-along: following → detached (\(why.description, privacy: .public))")
            }
        #endif
        readAlong.userMoved()
    }

    /// Something of the user's on the surface began or ended (a lift, the end of a fling or
    /// of a turn, the sentence menu): read-along waits a second from now (decision 48); the
    /// mode stays.
    func noteSurfaceActivity() {
        touch.noteActivity(at: CACurrentMediaTime())
    }

    #if DEBUG
        /// What a change of the listening sentence did to the text, by offsets only (no book
        /// text), for the simulator checks of decision 64: the mode and the decision (the
        /// surface logs where the sentence was in the follow band).
        private func logTransition(to mark: ListeningMark, move: AutoFollow.Move?, wasFollowing: Bool, isHeld: Bool) {
            let what: String
            switch move {
            case .reveal: what = "revealed"
            case .follow: what = "followed"
            case nil: what = wasFollowing && isHeld ? "held" : "left alone"
            }
            let mode = readAlong.mode == .following ? "following" : "detached"
            Self.logger.info(
                """
                Listening sentence \(mark.chapterIndex):\(mark.utf16Range.lowerBound)\(mark.isActive ? "" : " (paused)", privacy: .public): \
                text \(what, privacy: .public) (\(mode, privacy: .public))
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
    /// (decision 58, `Reveal.back`), and the text follows it from then on (decision 64); the
    /// button goes once it is on screen.
    func returnToListening() {
        guard let listening else { return }
        Self.logger.info("Back to Listening Position: to \(listening.chapterIndex):\(listening.utf16Range.lowerBound)")
        revealListening(listening, as: .back)
    }
}
