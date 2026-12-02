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
    /// owed); while detached, only once the voice caught up with what is shown, the user's
    /// move having come to rest. Pausing keeps the text where it is. 回到朗读位置 follows what
    /// is on screen at once (decision 47).
    func listeningChanged(to mark: ListeningMark?) {
        let previous = listening
        listening = mark
        rememberListening(mark)
        // Where the new sentence is is looked for before anything moves or is painted.
        if let mark, let surface {
            let wasFollowing = readAlong.mode == .following
            // Only detached text at rest can be caught up with.
            let asksSpot = !wasFollowing && !readAlong.isUserMoving
            let spot = asksSpot ? surface.followSpot(of: mark) : .away
            let isHeld = surface.isMenuUp || !touch.isQuiet(at: CACurrentMediaTime())
            #if DEBUG
                let wasMoving = readAlong.isUserMoving
                let before = asksSpot ? spot : surface.followSpot(of: mark)
            #endif
            let move = readAlong.sentenceChanged(from: previous, to: mark, spot: spot, isHeld: isHeld)
            if let move { surface.reveal(mark, as: move == .reveal ? .explicit : .follow) }
            #if DEBUG
                if previous != mark {
                    logTransition(
                        to: mark, move: move, wasFollowing: wasFollowing, wasMoving: wasMoving, isHeld: isHeld,
                        spot: before)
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
    /// read-along detaches, keeping where the sentence was as the move began (decision 64),
    /// and the quiet second starts again. A reveal the headphones armed is not made.
    func userMovedText(_ why: StaticString) {
        noteSurfaceActivity()
        disarmPlayerReveal(because: "the user moved the text")
        let spot = listening.flatMap { surface?.followSpot(of: $0) } ?? .away
        #if DEBUG
            let wasFollowing = readAlong.mode == .following
        #endif
        readAlong.userMoved(from: spot)
        #if DEBUG
            if wasFollowing {
                Self.logger.info(
                    "Read-along: following → detached (\(why.description, privacy: .public), \(Self.describe(spot), privacy: .public))")
            }
        #endif
    }

    /// Something of the user's on the surface began or ended (a lift, the end of a fling or
    /// of a turn, the sentence menu): read-along waits a second from now (decision 48); the
    /// mode stays.
    func noteSurfaceActivity() {
        touch.noteActivity(at: CACurrentMediaTime())
    }

    #if DEBUG
        /// What a change of the listening sentence did to the text, by offsets and points only
        /// (no book text), for the simulator checks of decision 64: the mode, the decision, and
        /// where the sentence's first line was in the follow band.
        private func logTransition(
            to mark: ListeningMark, move: AutoFollow.Move?, wasFollowing: Bool, wasMoving: Bool, isHeld: Bool,
            spot: FollowSpot
        ) {
            let what: String
            switch move {
            case .reveal: what = "revealed"
            case .follow: what = wasFollowing ? "followed" : "caught up, followed"
            case nil: what = isHeld && (wasFollowing || (!wasMoving && spot.isCaughtUp)) ? "held" : "left alone"
            }
            let mode =
                readAlong.mode == .following ? "following" : wasMoving ? "detached, the user's move under way" : "detached"
            Self.logger.info(
                """
                Listening sentence \(mark.chapterIndex):\(mark.utf16Range.lowerBound)\(mark.isActive ? "" : " (paused)", privacy: .public): \
                text \(what, privacy: .public) (\(mode, privacy: .public), \(Self.describe(spot), privacy: .public))
                """)
        }

        /// A spot by its numbers: "band 116–580, line 209, top 247", "on its page", "away".
        static func describe(_ spot: FollowSpot) -> String {
            switch spot {
            case .away: return "away"
            case .onPage: return "on its page"
            case .line(let top, let band):
                let line = Int(FollowLine.line(in: band).rounded())
                let lower = Int(band.lowerBound.rounded())
                let upper = Int(band.upperBound.rounded())
                return "band \(lower)–\(upper), line \(line), top \(Int(top.rounded()))"
            }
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
