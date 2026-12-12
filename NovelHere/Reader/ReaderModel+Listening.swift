import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import OSLog
import QuartzCore
import TTSPlanning

// Listening from the reader (PLAN 4.5, 6.11): the play button, 从这里朗读, the sentence
// highlight and the text following it (read-along, requests-10 decision 64, requests-11
// decision 73), 回到朗读位置 (decision 47).
extension ReaderModel {
    /// The reader's book is being read aloud (or audio for it is on its way): from the
    /// snapshot's book and state alone (`AppModel.playing`). The reading progress follows
    /// the voice only then (`ReadingProgressKeeper`): another book heard moves nothing here.
    var isPlayingHere: Bool {
        app.playing.book?.bookID == bookID && AppModel.isAudible(app.playing.state)
    }

    /// A book is being read aloud, this one or another (or audio for it is on its way): the
    /// bar's play button shows Pause (decision 91), and is not drawn again as the buffer
    /// moves.
    var isListeningAudible: Bool {
        app.playing.book != nil && AppModel.isAudible(app.playing.state)
    }

    /// A book's listening is the active listening progress, this one's or another's (decision
    /// 91, `ListeningProgress`): the bar's Stop shows, and stops it.
    var hasListeningProgress: Bool {
        ListeningProgress.isShown(activeBookID: app.playing.activeBookID)
    }

    /// The title of the book the bar's Play, Pause and Stop act on when it is not this one
    /// (decision 91), for VoiceOver; nil when they act on this book.
    var otherListenedTitle: String? {
        let playing = app.playing
        let target = playing.book.flatMap { AppModel.isAudible(playing.state) ? $0 : nil }?.bookID
            ?? playing.activeBookID
        guard let target, target != bookID else { return nil }
        if playing.book?.bookID == target { return playing.book?.title }
        return app.books.first { $0.id == target }?.metadata.title
    }

    /// Pauses what is read aloud, or plays (requests-5 decisions 38, 39; decision 91,
    /// `ReaderPlay`). Another book's paused listening, the active progress, resumes where it
    /// stopped, and this reader's text stays. Else this book: with a listening position it
    /// resumes wherever the reader is, and the text glides there (decision 69); with none
    /// (never listened to, or stopped: decision 68) it starts at the reader's place (the follow
    /// line of the scrolling text, decision 93, or the first sentence that starts on the page)
    /// and has one once audio starts: nothing is written for a play that fails. When another
    /// book, or none, is open for listening, this one is opened first, at its own listening
    /// position.
    func playOrPause() async {
        // A change of the book's text being laid out comes first: the place Play starts at
        // is found in the text the reader shows.
        await textRefresh?.value
        switch ReaderPlay.choice(snapshot: app.services.coordinator.snapshot, bookID: bookID) {
        case .pause:
            await app.services.coordinator.pause()
            return
        case .resumeActive:
            await playActive()
            return
        case .resume, .fromReadingPlace:
            break
        }
        let bookID = bookID
        let start = await playStart()
        stoppedSentence = nil
        await play { coordinator async throws(PlaybackError) in
            if coordinator.snapshot.book?.bookID != bookID {
                try await coordinator.open(bookID: bookID, at: .resume)
            }
            if ReaderPlay.choice(snapshot: coordinator.snapshot, bookID: bookID) == .fromReadingPlace {
                // Not a seek, which would write a listening position before the play could
                // fail (C16): the play moves there itself (`unheardStart`).
                coordinator.setReadingPlace(start, bookID: bookID)
            }
            try await coordinator.play()
        }
    }

    /// Where the reader's Play starts with no listening progress: the first sentence that
    /// starts on the scrolling text's line on the follow line, else the one holding its first
    /// character (`ReaderSurface.playPlace`, decision 93), so the reveal leaves the text where
    /// it is, and on that line the sentence listening stopped at, while the text has not moved
    /// since (`stoppedSentence`: Stop then Play stays on it); in the pages the first sentence
    /// that starts on the page shown (`ReaderPlayStart`, C6), so the reveal turns no page back.
    /// The page's own first character decides, not the reader's place, which a jump or a new
    /// layout keeps mid-page.
    ///
    /// Found in the text shown, and handed to the coordinator as a place of the stored text
    /// (decision 121), through the map of the chapter the sentences were found in.
    private func playStart() async -> TextPosition {
        let play = surface?.playPlace ?? ReaderPlayPlace(position: currentPosition)
        let chapter = play.position.chapterIndex
        let page = surface?.showsPages == true && chapterIndex == chapter ? visibleOffsets : nil
        let texts = texts
        let start = await ReaderPlayStart.start(play, page: page, stopped: stoppedSentence) { offset in
            try? await texts.sentenceRange(chapter: chapter, containing: offset)
        }
        return ReaderTextRemap.stored(start, in: try? await texts.offsets(chapter: chapter))
    }

    /// Another book's listening, the active progress, plays on where it stopped (decision
    /// 91): opened first in the rare case it is not the open book (a launch that could not
    /// open it, a play of another book that failed). Nothing in this reader moves. A failure
    /// is shown with the shared wording (`PlaybackError.message`).
    private func playActive() async {
        let coordinator = app.services.coordinator
        guard let active = coordinator.snapshot.activeBookID else { return }
        do throws(PlaybackError) {
            if coordinator.snapshot.book?.bookID != active {
                try await coordinator.open(bookID: active, at: .resume)
            }
            try await coordinator.play()
        } catch {
            playbackError = error
        }
    }

    /// The reader's Stop (decisions 68, 91): stops the active listening progress, this book's
    /// or another's. Its listening position goes; the reading progress written is the
    /// reader's kept one (`ReadingProgressKeeper.placeNow`: also mid-fling) only for this
    /// book, never this reader's place as another book's.
    func stopListening() async {
        guard let active = app.services.coordinator.snapshot.activeBookID else { return }
        guard active == bookID else {
            await app.stopListening(bookID: active, readerPlace: nil, from: .reader)
            return
        }
        // In the stored text (decision 121), as the coordinator and the facade take it.
        let live = liveStoredPlace
        let readerPlace = progress?.placeNow(live: live) ?? live ?? TextPosition(chapterIndex: 0)
        // The sentence on screen now, for Play (`listeningStopped` keeps it too, unless the
        // mirror dropped the mark first).
        stoppedSentence = listening?.start
        await app.stopListening(bookID: bookID, readerPlace: readerPlace, from: .reader)
    }

    /// 从这里朗读: the sentence that holds `position`, a place of the stored text (decision
    /// 121: the caller converts with the map of the chapter the selection was made over),
    /// then play. The only way to move the listening position from the reader (requests-5
    /// decision 39).
    func listen(from position: TextPosition) async {
        let bookID = bookID
        await textRefresh?.value
        stoppedSentence = nil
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
    /// touched the text (decision 48: Play and Read from Here always move it; decision 69: it
    /// glides there), from the coordinator's own snapshot: the reader's `listening` comes a
    /// moment later through the app's stream, whose reveal of the same sentence leaves the
    /// glide alone (`RevealPlan`). The text follows it from then on (decision 64). A failure
    /// is shown with the shared wording (`PlaybackError.message`).
    private func play(_ commands: (PlaybackCoordinator) async throws(PlaybackError) -> Void) async {
        let coordinator = app.services.coordinator
        do throws(PlaybackError) {
            try await commands(coordinator)
            // Only this book's sentence: another book's offsets mean nothing in this text.
            if coordinator.snapshot.book?.bookID == bookID,
               let sentence = ListeningMark.shown(in: coordinator.snapshot, bookID: bookID, stored: storedListening) {
                // Where the chapter shown has the sentence (decision 121).
                let playing = await place(sentence)
                revealListening(playing, as: .explicit)
                // Heard now: the text follows the voice, and where it stands is the reading
                // progress (decision 68), also before the glide's own rest (the mirror may not
                // say audible yet).
                if playing.isActive, let live = liveStoredPlace { progress?.rested(at: live, isAudible: true) }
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
    /// moves the text as read-along says (requests-10 decision 64, requests-11 decision 73,
    /// `ReadAlong`): while it follows, unless held (a finger, the menu, a scrub, the second
    /// after a touch: nothing owed); never during the user's move; detached at rest, once the
    /// voice reaches a sentence that starts on screen, which follows again. Pausing keeps the
    /// text where it is. 回到朗读位置 follows what is on screen at once (decision 47).
    ///
    /// `mark` names the sentence in the stored text, as the snapshot and the reader's memory
    /// do (decision 121): it is shown where the chapter the surface displays has it, at once
    /// when the surface displays that chapter in the book's text as it is now, else once the
    /// chapter's map is read (the voice crossing into a chapter not on screen, a change of
    /// the book's text still being laid out). A later change overtakes one still being
    /// placed.
    func listeningChanged(to mark: ListeningMark?) {
        rememberListening(mark)
        markCount &+= 1
        guard let mark else {
            showListening(nil)
            return
        }
        if let placed = placedNow(mark) {
            showListening(placed)
            return
        }
        let count = markCount
        Task {
            let placed = await place(mark)
            guard count == markCount else { return }
            showListening(placed)
        }
    }

    /// The sentence where the chapter the surface displays has it, when that chapter is of
    /// the book's text as it is now.
    private func placedNow(_ mark: ListeningMark) -> ListeningMark? {
        guard let chapter = surface?.shownChapter(mark.chapterIndex), chapter.textVersion == texts.textVersion
        else { return nil }
        return mark.placed(in: chapter.map)
    }

    /// The sentence where its chapter's text has it: on the surface, or as read now. A
    /// chapter that cannot be read leaves it as it came (showing it reports the failure).
    func place(_ mark: ListeningMark) async -> ListeningMark {
        if let placed = placedNow(mark) { return placed }
        guard let map = try? await texts.offsets(chapter: mark.chapterIndex) else { return mark }
        return mark.placed(in: map)
    }

    /// The sentence listening is at now, placed and set with nothing moved or painted: as
    /// the book opens, and after a change of the book's text.
    func deriveListening() async {
        markCount &+= 1
        let count = markCount
        let mark = ListeningMark.shown(in: app.playing, bookID: bookID, stored: storedListening)
        rememberListening(mark)
        guard let mark else {
            listening = nil
            return
        }
        let placed = await place(mark)
        guard count == markCount else { return }
        listening = placed
    }

    /// A placed sentence, or none, is where listening is now (`listeningChanged`).
    private func showListening(_ mark: ListeningMark?) {
        let previous = listening
        listening = mark
        // The text moves before the new sentence is painted.
        if let mark, let surface {
            #if DEBUG
                let wasFollowing = readAlong.mode == .following
            #endif
            let isHeld = surface.isMenuUp || !touch.isQuiet(at: CACurrentMediaTime())
            let move = readAlong.sentenceChanged(
                from: previous, to: mark, startsOnScreen: surface.startsOnScreen(mark), isHeld: isHeld)
            if let move {
                // A paused sentence moved by a control is shown, not read to (decision 68).
                if !mark.isActive { progress?.pausedReveal() }
                surface.reveal(mark, as: move == .reveal ? .explicit : .follow)
            }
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
    /// reader's headphones): the text glides there (decision 69) and follows the voice from
    /// now on (decision 64). A paused sentence's reveal does not move the reading progress
    /// (decision 68).
    func revealListening(_ mark: ListeningMark, as kind: Reveal) {
        readAlong.engage()
        if !mark.isActive { progress?.pausedReveal() }
        surface?.reveal(mark, as: kind)
    }

    /// The user moved the text (a drag or fling, a page turn, the status bar's tap, a scrub
    /// that moved, VoiceOver's scroll or Position in Chapter, a jump, a chapter button):
    /// read-along detaches while the move lasts, and its rest decides (`textRestedAfterMove`,
    /// decision 73); the quiet second starts again. A reveal the headphones armed is not made.
    func userMovedText(_ why: StaticString) {
        noteSurfaceActivity()
        disarmPlayerReveal(because: "the user moved the text")
        #if DEBUG
            if !readAlong.isUserMoving {
                let from = readAlong.mode == .following ? "following → detached" : "detached"
                Self.logger.info(
                    "Read-along: \(from, privacy: .public) (\(why.description, privacy: .public); its rest decides)")
            }
        #endif
        readAlong.userMoved()
        // Play starts on the follow line's own line now, not at a sentence stopped elsewhere.
        stoppedSentence = nil
        // Where the text comes to rest is the reading progress (decision 68).
        progress?.userMovedText()
    }

    /// The text came to rest (`surfaceSettled`, after `updateListeningOnScreen`): after the
    /// user's move, read-along follows again when some of the listening sentence is on
    /// screen (Back to Listening Position's test), else stays detached, the text where the
    /// user put it and the button showing (requests-11 decision 73). Other rests change
    /// nothing.
    func textRestedAfterMove() {
        let onScreen = listening != nil && listeningOnScreen
        guard readAlong.textRested(listeningOnScreen: onScreen) else { return }
        #if DEBUG
            if readAlong.mode == .following {
                Self.logger.info("Read-along: detached → following (rested with the sentence on screen)")
            } else {
                let why = listening == nil ? "no listening sentence" : "rested with the sentence off screen"
                Self.logger.info("Read-along: stays detached (\(why, privacy: .public))")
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
        /// What a change of the listening sentence did to the text, by offsets only (no book
        /// text), for the simulator checks of decisions 64 and 73: the mode and the decision
        /// (the surface logs where the sentence was in the follow band).
        private func logTransition(to mark: ListeningMark, move: AutoFollow.Move?, wasFollowing: Bool, isHeld: Bool) {
            if move == .follow, !wasFollowing {
                Self.logger.info("Read-along: detached → following (the voice reached the screen)")
            }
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
    /// at the listening position stored. Play acts on the active listening progress, another
    /// book's too (decision 91): that book is the one warmed for.
    func prepareToPlay() async {
        await app.prepareToPlay(bookID: app.services.coordinator.snapshot.activeBookID ?? bookID, from: "Reader")
    }

    /// 回到朗读位置: the sentence comes into view at once, even while the text is still
    /// moving from a fling (requests-6 decision 53), always animated however far it is
    /// (decision 58; every explicit reveal, decision 69), and the text follows it from then on
    /// (decision 64); the button goes once it is on screen.
    func returnToListening() {
        guard let listening else { return }
        Self.logger.info("Back to Listening Position: to \(listening.chapterIndex):\(listening.utf16Range.lowerBound)")
        revealListening(listening, as: .explicit)
    }
}
