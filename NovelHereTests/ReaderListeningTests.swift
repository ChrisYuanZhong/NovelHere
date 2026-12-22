import CoreModel
import Foundation
import ListeningCoordinator
import ListeningShared
import Observation
import ReaderLayout
import Storage
import Testing
import UIKit
@testable import NovelHere

/// requests-5 decisions 38–41, requests-6 decisions 47, 54 and decision 91: what the reader's
/// Play and Stop do, which sentence it marks and how, when 回到朗读位置 shows, and where a
/// book opens.
@MainActor struct ReaderListeningTests {
    private let bookID = "book"
    private let sentence = HighlightedSentence(chapterIndex: 2, sentenceIndex: 5, utf16Range: 40..<60)

    private func snapshot(
        book: String? = "book", state: PlayState = .paused, hasListeningPosition: Bool = true, active: String? = nil
    ) -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            book: book.map { OpenBook(bookID: $0, title: "Title", author: nil, chapterCount: 9) },
            sentence: book == nil ? nil : sentence, state: book == nil ? .idle : state,
            hasListeningPosition: hasListeningPosition, activeBookID: active)
    }

    // MARK: - Play (decisions 38, 39)

    /// Pause while any book is heard (decision 91): this one, or another in this reader.
    @Test func playPausesWhatIsHeard() {
        for state in [PlayState.playing, .loading, .waitingForNetwork, .onDeviceVoice] {
            #expect(ReaderPlay.choice(snapshot: snapshot(state: state, active: bookID), bookID: bookID) == .pause)
            #expect(
                ReaderPlay.choice(snapshot: snapshot(book: "other", state: state, active: "other"), bookID: bookID)
                    == .pause)
        }
    }

    /// Release review: a paused book with a listening position, and its Play waits for its
    /// chapter with no time limit. The play state is still paused, so the button offered
    /// Play, whose tap only joined the wait, and the one control that ended the wait was
    /// Stop, which takes the listening position. While a play waits the button is Pause
    /// (it ends the wait and keeps the position), in this book's reader and in another's;
    /// a move that waits is no play, and the button stays Play.
    @Test func playPausesAPlayThatWaits() {
        var waiting = snapshot(active: bookID)
        waiting.chapterWait = ChapterWait(bookID: bookID, chapterIndex: 2, isLong: true)
        #expect(ReaderPlay.choice(snapshot: waiting, bookID: bookID) == .resume)
        waiting.isPlayWaiting = true
        #expect(ReaderPlay.choice(snapshot: waiting, bookID: bookID) == .pause)
        #expect(ReaderPlay.choice(snapshot: waiting, bookID: "another") == .pause)
        // So is a play whose audio has not started: the button is Pause from the tap on.
        var starting = snapshot(active: bookID)
        starting.isPlayStarting = true
        #expect(ReaderPlay.choice(snapshot: starting, bookID: bookID) == .pause)
        // A stopped book's play that waits is paused the same way.
        var stopped = snapshot(hasListeningPosition: false)
        stopped.isPlayWaiting = true
        #expect(ReaderPlay.choice(snapshot: stopped, bookID: bookID) == .pause)
        for state in [PlayState.idle, .paused, .ended] {
            #expect(!PlayPauseOffer.isPause(state: state, isPlayWaiting: false))
            #expect(PlayPauseOffer.isPause(state: state, isPlayWaiting: true))
        }
        #expect(PlayPauseOffer.isPause(state: .playing, isPlayWaiting: false))
    }

    /// Release review: the reader's Play of a book that is not open for listening yet
    /// (none is open, or another book that is not listened to) opens it first, and waits
    /// for the chapter that open reads. The coordinator says that a play waits though the
    /// book is not the open one; the button pauses then, in a reader made anew as well,
    /// which also shows the Stop and the wait's words. Before, the button stayed Play (a
    /// tap started the wait over), and the only control that ended the wait was Stop.
    @Test func playPausesAPlayThatWaitsForTheBookItOpens() {
        let wait = ChapterWait(bookID: bookID, chapterIndex: 2, isLong: true)
        var nothingOpen = NowPlayingSnapshot()
        nothingOpen.chapterWait = wait
        #expect(ReaderPlay.choice(snapshot: nothingOpen, bookID: bookID) == .fromReadingPlace)
        nothingOpen.isPlayWaiting = true
        #expect(ReaderPlay.choice(snapshot: nothingOpen, bookID: bookID) == .pause)
        var otherOpen = snapshot(book: "other", hasListeningPosition: false)
        otherOpen.chapterWait = wait
        otherOpen.isPlayWaiting = true
        #expect(ReaderPlay.choice(snapshot: otherOpen, bookID: bookID) == .pause)
        #expect(ReaderPlay.offersPause(hasOpenBook: false, state: .idle, isPlayWaiting: true))
        #expect(!ReaderPlay.offersPause(hasOpenBook: false, state: .idle, isPlayWaiting: false))
        // No book open: a state left audible means nothing.
        #expect(!ReaderPlay.offersPause(hasOpenBook: false, state: .playing, isPlayWaiting: false))
        #expect(ReaderPlay.offersPause(hasOpenBook: true, state: .loading, isPlayWaiting: false))
        // A reader made anew (no play of its own) shows the Stop and the words for it.
        #expect(
            ReaderPlayWait.shown(wait, playsStarting: 0, openBookID: "other", isAudible: false, isPlayWaiting: true) == wait)
        #expect(ReaderPlayWait.shown(wait, playsStarting: 0, openBookID: nil, isAudible: false, isPlayWaiting: true) == wait)
        // Not the open a reader makes by itself, which is no play.
        #expect(ReaderPlayWait.shown(wait, playsStarting: 0, openBookID: "other", isAudible: false, isPlayWaiting: false) == nil)
    }

    /// With a listening position, play resumes it wherever the reader is, paused or stopped
    /// from the lock screen: the active progress, or the book's own when none is.
    @Test func aListeningPositionIsResumed() {
        #expect(ReaderPlay.choice(snapshot: snapshot(), bookID: bookID) == .resume)
        #expect(ReaderPlay.choice(snapshot: snapshot(active: bookID), bookID: bookID) == .resume)
    }

    /// Decision 91: the book that ended has no listening position, as after a Stop, so its
    /// Play starts at the reader's place, not at the last sentence.
    @Test func theBookThatEndedStartsAtTheReadersPlace() {
        #expect(
            ReaderPlay.choice(snapshot: snapshot(state: .ended, hasListeningPosition: false), bookID: bookID)
                == .fromReadingPlace)
    }

    /// Decision 91: another book's paused listening, the active progress, is what Play
    /// resumes, not this book (the owner's report: opening another book does not clear it).
    @Test func anotherBooksActiveListeningIsResumed() {
        #expect(ReaderPlay.choice(snapshot: snapshot(book: "other", active: "other"), bookID: bookID) == .resumeActive)
        // Also when this book was open, or none is (the active one could not be opened).
        #expect(ReaderPlay.choice(snapshot: snapshot(active: "other"), bookID: bookID) == .resumeActive)
        #expect(ReaderPlay.choice(snapshot: snapshot(book: nil, active: "other"), bookID: bookID) == .resumeActive)
    }

    /// Never listened to (opened to resume with nothing stored), or not open for listening at
    /// all yet, and no other book's listening active: play starts at the reader's place.
    /// (Once the reader opened its book, the choice is made again from the coordinator's
    /// snapshot.)
    @Test func noListeningPositionStartsAtTheReadersPlace() {
        #expect(ReaderPlay.choice(snapshot: snapshot(hasListeningPosition: false), bookID: bookID) == .fromReadingPlace)
        #expect(ReaderPlay.choice(snapshot: snapshot(book: nil), bookID: bookID) == .fromReadingPlace)
        // Another book open but stopped or ended (not active): this book starts.
        #expect(ReaderPlay.choice(snapshot: snapshot(book: "other", state: .ended), bookID: bookID) == .fromReadingPlace)
        #expect(
            ReaderPlay.choice(snapshot: snapshot(book: "other", hasListeningPosition: false), bookID: bookID)
                == .fromReadingPlace)
    }

    /// The release check's case: Play in the reader's bar waits for its chapter, and the
    /// bar's Stop (or Pause, or Read from Here in another book) follows. The play ended
    /// because of the listener's own later command (`PlaybackError.gaveWay`): the reader
    /// raises no "Couldn't Start Listening" for it. Every real failure is still told.
    @Test func aPlayThatGaveWayToALaterCommandRaisesNoAlert() {
        #expect(ReaderPlayFailure.isShown(.gaveWay) == false)
        let failures: [PlaybackError] = [
            .noBookOpen, .bookUnavailable(.replacementsUnfinished), .bookUnavailable(.textUnavailable),
            .sessionActivationFailed(code: 1), .noVoiceAvailable,
        ]
        for failure in failures { #expect(ReaderPlayFailure.isShown(failure)) }
    }

    // MARK: - The sentence marked (decision 40)

    @Test func theSentenceIsMarkedActiveWhilePlayingAndLighterWhilePaused() {
        let playing = ListeningMark.shown(in: snapshot(state: .playing), bookID: bookID, stored: nil)
        #expect(playing == ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: true))
        let paused = ListeningMark.shown(in: snapshot(state: .paused), bookID: bookID, stored: nil)
        #expect(paused == ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: false))
        #expect(ListeningMark.shown(in: snapshot(state: .ended), bookID: bookID, stored: nil)?.isActive == false)
        // Playing counts even before the first position is written.
        #expect(
            ListeningMark.shown(in: snapshot(state: .playing, hasListeningPosition: false), bookID: bookID, stored: nil)?
                .isActive == true)
    }

    /// A book never listened to has nothing marked: the snapshot's sentence is only where it
    /// would start.
    @Test func aBookWithNoListeningPositionIsNotMarked() {
        let stored = ListeningMark(chapterIndex: 1, utf16Range: 0..<4, isActive: false)
        #expect(ListeningMark.shown(in: snapshot(hasListeningPosition: false), bookID: bookID, stored: nil) == nil)
        #expect(ListeningMark.shown(in: snapshot(hasListeningPosition: false), bookID: bookID, stored: stored) == nil)
    }

    /// Another book, or none, open for listening: the stored place, paused.
    @Test func aBookNotOpenForListeningShowsItsStoredPlacePaused() {
        let stored = ListeningMark(chapterIndex: 1, utf16Range: 0..<4, isActive: true)
        #expect(ListeningMark.shown(in: snapshot(book: "other", state: .playing), bookID: bookID, stored: stored) == stored.paused)
        #expect(ListeningMark.shown(in: snapshot(book: nil), bookID: bookID, stored: stored) == stored.paused)
        #expect(ListeningMark.shown(in: snapshot(book: "other"), bookID: bookID, stored: nil) == nil)
    }

    /// Every page turn draws the marks of `PageMarks`: the paused sentence in the paused
    /// color, only in its own chapter.
    @Test func pageMarksDrawThePausedSentenceLighter() throws {
        let colors = ReaderMarkColors(ReaderTheme.paper.palette)
        let paused = ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: false)
        let marks = PageMarks(listening: paused, chapter: 2)
        #expect(marks.listening == 40..<60 && marks.listeningIsPaused)
        let drawn = try #require(marks.highlights(colors, underlinesListening: false).first)
        #expect(drawn.color == colors.pausedListening.cgColor)
        let active = PageMarks(listening: ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: true), chapter: 2)
        #expect(!active.listeningIsPaused)
        #expect(active.highlights(colors, underlinesListening: false).first?.color == colors.listening.cgColor)
        #expect(PageMarks(listening: paused, chapter: 3) == PageMarks())
        #expect(colors.pausedListening != colors.listening)
    }

    // MARK: - 回到朗读位置 (decision 41, requests-6 decision 47)

    /// Shown while no part of the sentence is on screen, playing or paused; hidden while any
    /// part is (`isOnScreen` is the surfaces' partial test in the readable band, decision 54:
    /// `ReaderFollowTests`, `ScrollGeometryTests`), under a sheet, and for a book with no
    /// listening position.
    @Test func backToListeningShowsWheneverTheSentenceIsOffScreenPlayingOrPaused() {
        let playing = ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: true)
        for mark in [playing, playing.paused] {
            #expect(ReturnToListening.isShown(listening: mark, isOnScreen: false, revealMoves: true, isShowingSheet: false))
            // Partly on screen (a line of it at an edge, or the page it runs on to).
            #expect(!ReturnToListening.isShown(listening: mark, isOnScreen: true, revealMoves: true, isShowingSheet: false))
            #expect(!ReturnToListening.isShown(listening: mark, isOnScreen: false, revealMoves: true, isShowingSheet: true))
        }
        #expect(!ReturnToListening.isShown(listening: nil, isOnScreen: false, revealMoves: true, isShowingSheet: false))
        #expect(!ReturnToListening.isShown(listening: nil, isOnScreen: true, revealMoves: true, isShowingSheet: false))
    }

    /// requests-10: never a button that does nothing. Off screen, but its reveal would not
    /// move the text (the book's last lines as high as the strip's end and the room under it
    /// let them go, a chapter's title under the top bar at the book's start, the page holding
    /// the sentence's start shown with its line behind the bars): hidden.
    @Test func backToListeningHidesWhileItsRevealWouldNotMoveTheText() {
        let mark = ListeningMark(chapterIndex: 0, utf16Range: 0..<12, isActive: true)
        #expect(!ReturnToListening.isShown(listening: mark, isOnScreen: false, revealMoves: false, isShowingSheet: false))
        #expect(
            !ReturnToListening.isShown(listening: mark.paused, isOnScreen: false, revealMoves: false, isShowingSheet: false))
        #expect(ReturnToListening.isShown(listening: mark, isOnScreen: false, revealMoves: true, isShowingSheet: false))
    }

    // MARK: - Where a book opens (decision 68; decision 40's comparison keeps the progress)

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func saved(_ kind: PositionKind, chapter: Int, offset: Int = 0, minutes: Double) -> SavedPosition {
        SavedPosition(
            bookID: bookID, kind: kind, position: TextPosition(chapterIndex: chapter, utf16Offset: offset),
            chapterTextHash: "hash", updatedAt: start.addingTimeInterval(minutes * 60))
    }

    /// A book with a listening position opens at it wherever it was read since, keeping the
    /// reading position as the reading progress only when it is the last progress.
    @Test func aBookWithAListeningPositionOpensAtIt() {
        let listening = saved(.listening, chapter: 4, offset: 4_000, minutes: 10)
        // Listened to last: at the listening sentence, nothing kept.
        let earlierReading = BookPositions(reading: saved(.reading, chapter: 9, minutes: 5), listening: listening)
        #expect(ReaderOpening.choose(
            hasListeningPosition: true, isAudible: false, positions: earlierReading,
            resolvedReading: TextPosition(chapterIndex: 9)) == .listening(keeping: nil))
        // Read on elsewhere since: still at the listening sentence, keeping where it was read.
        for reading in [
            saved(.reading, chapter: 4, offset: 4_500, minutes: 12), saved(.reading, chapter: 2, minutes: 12),
            saved(.reading, chapter: 4, offset: 4_000 - LastProgress.samePlaceWindow - 1, minutes: 12),
        ] {
            let positions = BookPositions(reading: reading, listening: listening)
            #expect(ReaderOpening.choose(
                hasListeningPosition: true, isAudible: false, positions: positions, resolvedReading: reading.position)
                == .listening(keeping: reading.position))
            // Audible: the reader follows the voice, nothing kept.
            #expect(ReaderOpening.choose(
                hasListeningPosition: true, isAudible: true, positions: positions, resolvedReading: reading.position)
                == .listening(keeping: nil))
        }
        // The top of the page that showed the sentence, saved after it: the same place.
        let samePage = BookPositions(reading: saved(.reading, chapter: 4, offset: 3_400, minutes: 12), listening: listening)
        #expect(ReaderOpening.choose(
            hasListeningPosition: true, isAudible: false, positions: samePage,
            resolvedReading: TextPosition(chapterIndex: 4, utf16Offset: 3_400)) == .listening(keeping: nil))
    }

    @Test func aBookWithNoListeningPositionOpensAtItsReadingPosition() {
        let reading = BookPositions(reading: saved(.reading, chapter: 3, minutes: 5))
        #expect(ReaderOpening.choose(
            hasListeningPosition: false, isAudible: false, positions: reading, resolvedReading: nil) == .reading)
        #expect(ReaderOpening.choose(
            hasListeningPosition: false, isAudible: false, positions: BookPositions(), resolvedReading: nil) == .reading)
        // A listening position still to be written is the newest: nothing kept.
        #expect(ReaderOpening.choose(
            hasListeningPosition: true, isAudible: false, positions: reading,
            resolvedReading: TextPosition(chapterIndex: 3)) == .listening(keeping: nil))
        // Heard without a stored position yet: followed.
        #expect(ReaderOpening.choose(
            hasListeningPosition: false, isAudible: true, positions: reading, resolvedReading: nil)
            == .listening(keeping: nil))
    }

    // MARK: - Listening progress (decision 68, C25)

    /// Decision 91: the reader's Stop shows while a book's listening is the active progress,
    /// this book's or another's; a book's own stored listening position that is not the
    /// active one shows none.
    @Test func theReadersStopShowsWhileAListeningIsActive() {
        #expect(ListeningProgress.isShown(activeBookID: bookID))
        #expect(ListeningProgress.isShown(activeBookID: "other"))
        #expect(!ListeningProgress.isShown(activeBookID: nil))
    }

    /// The release check's case: the app's Stop, then Play in the reader's bar, which waits
    /// for its chapter with no time limit. No listening is active: the bar's Stop shows for
    /// the book that waits, and ends the wait (as the play button's Pause does). The active
    /// progress comes first when there is one.
    @Test func theReadersStopShowsWhileAPlayWaitsForItsChapter() {
        let wait = ChapterWait(bookID: bookID, chapterIndex: 2, isLong: true)
        #expect(ListeningProgress.isShown(activeBookID: nil, waitingFor: wait))
        #expect(ListeningProgress.stopTarget(activeBookID: nil, waitingFor: wait) == bookID)
        #expect(ListeningProgress.stopTarget(activeBookID: "other", waitingFor: wait) == "other")
        #expect(ListeningProgress.stopTarget(activeBookID: nil, waitingFor: nil) == nil)
        #expect(!ListeningProgress.isShown(activeBookID: nil, waitingFor: nil))
    }

    /// Release review: the bar's Stop and the page's words went by the plays this reader's
    /// own model had started, so a reader opened again while the play still waited (each
    /// reader has a new model), or a play given by Siri or the players, had neither. The
    /// wait of the open book, with nothing heard, is a play's or a move's whoever gave it.
    @Test func aReaderOpenedDuringAWaitShowsItsStop() {
        let wait = ChapterWait(bookID: bookID, chapterIndex: 2, isLong: true)
        func shown(_ plays: Int, open: String?, audible: Bool = false) -> ChapterWait? {
            ReaderPlayWait.shown(wait, playsStarting: plays, openBookID: open, isAudible: audible)
        }
        // A reader made anew: no play of its own, the book that waits is the open book.
        #expect(shown(0, open: bookID) == wait)
        #expect(ListeningProgress.isShown(activeBookID: nil, waitingFor: shown(0, open: bookID)))
        #expect(ListeningProgress.stopTarget(activeBookID: nil, waitingFor: shown(0, open: bookID)) == bookID)
        #expect(ReaderPlayWait.isWorded(wait, playsStarting: 0, bookID: bookID))
        // The open for listening this reader makes as it opens: the book is not open yet.
        #expect(shown(0, open: nil) == nil)
        #expect(shown(0, open: "other") == nil)
        // The reader's own play, also while it still opens the book.
        #expect(shown(1, open: "other") == wait)
        // The next chapter behind audio that is heard is no play that waits.
        #expect(shown(0, open: bookID, audible: true) == nil)
        // Another open book's play, given elsewhere: its Stop shows, the page says nothing.
        let other = ChapterWait(bookID: "other", chapterIndex: 0, isLong: false)
        #expect(ReaderPlayWait.shown(other, playsStarting: 0, openBookID: "other", isAudible: false) == other)
        #expect(!ReaderPlayWait.isWorded(other, playsStarting: 0, bookID: bookID))
        #expect(ReaderPlayWait.isWorded(other, playsStarting: 1, bookID: bookID))
        #expect(ReaderPlayWait.shown(nil, playsStarting: 1, openBookID: bookID, isAudible: false) == nil)
    }

    /// Release review: Stop at a sentence, Play (it waits for its chapter), Stop to end the
    /// wait, Play again without moving the text. The second Stop stops no listening (the
    /// book has none, so no mark), and it replaced the sentence kept by the first with none:
    /// Play then started at the follow line's sentence. A Stop that only ends a wait keeps
    /// the sentence; one that stops listening takes the sentence on screen now, as before.
    @Test func aStopThatOnlyEndsAWaitKeepsTheStoppedSentence() {
        let kept = TextPosition(chapterIndex: 1, utf16Offset: 40)
        let listening = TextPosition(chapterIndex: 1, utf16Offset: 90)
        #expect(StoppedSentence.atReaderStop(endsOnlyAWait: true, listening: nil, kept: kept) == kept)
        #expect(StoppedSentence.atReaderStop(endsOnlyAWait: true, listening: nil, kept: nil) == nil)
        #expect(StoppedSentence.atReaderStop(endsOnlyAWait: false, listening: listening, kept: kept) == listening)
        #expect(StoppedSentence.atReaderStop(endsOnlyAWait: false, listening: nil, kept: kept) == nil)
        // The Stop carried out then keeps it as well (`listeningStopped`).
        let stop = ListeningStop(bookID: bookID, id: 2, isEnd: false)
        let atStop = StoppedSentence.atReaderStop(endsOnlyAWait: true, listening: nil, kept: kept)
        #expect(StoppedSentence.after(stop, listening: nil, kept: atStop) == kept)
    }

    /// With no listening progress there is no mark, so no Back to Listening Position.
    @Test func noMarkNoReturnPrompt() {
        #expect(!ReturnToListening.isShown(listening: nil, isOnScreen: false, revealMoves: true, isShowingSheet: false))
    }

    @Test func theReadersBookReplacesOnlyAPlaceholder() {
        #expect(ReaderBookOpen.decide(openBookID: nil, isPlaceholder: false, readerBookID: "a") == .open)
        #expect(ReaderBookOpen.decide(openBookID: "b", isPlaceholder: true, readerBookID: "a") == .open)
        #expect(ReaderBookOpen.decide(openBookID: "a", isPlaceholder: true, readerBookID: "a") == .refreshPlace)
        #expect(ReaderBookOpen.decide(openBookID: "b", isPlaceholder: false, readerBookID: "a") == .keep)
        #expect(ReaderBookOpen.decide(openBookID: "a", isPlaceholder: false, readerBookID: "a") == .keep)
        // The active progress not open (decision 91): it is opened, not the reader's book.
        #expect(
            ReaderBookOpen.decide(openBookID: nil, isPlaceholder: false, activeBookID: "c", readerBookID: "a")
                == .openActive("c"))
        #expect(
            ReaderBookOpen.decide(openBookID: "b", isPlaceholder: true, activeBookID: "c", readerBookID: "a")
                == .openActive("c"))
    }

    /// C13: from the coordinator's snapshot, as the reader's opening, its headphones and each
    /// of its rests decide. Only the reader's own book, open with no listening position and
    /// not heard, is placed at the reader's place (each rest moves it there, so the compact
    /// player over the text shows the place read to and its steps move from it).
    @Test func theReadersRestsPlaceOnlyItsOwnPlaceholder() {
        let a = OpenBook(bookID: "a", title: "A", author: nil, chapterCount: 3)
        let b = OpenBook(bookID: "b", title: "B", author: nil, chapterCount: 3)
        func decide(_ book: OpenBook?, _ state: PlayState, hasPosition: Bool, active: String? = nil) -> ReaderBookOpen {
            ReaderBookOpen.decide(
                snapshot: NowPlayingSnapshot(
                    book: book, state: state, hasListeningPosition: hasPosition, activeBookID: active),
                readerBookID: "a")
        }
        #expect(decide(a, .paused, hasPosition: false) == .refreshPlace)
        #expect(decide(a, .idle, hasPosition: false) == .refreshPlace)
        #expect(decide(a, .paused, hasPosition: true, active: "a") == .keep)
        // Its own listening position, not the active one (decision 91): still its placeholder,
        // which the coordinator does not move (`placeAtReadingPlace` needs none).
        #expect(decide(a, .paused, hasPosition: true) == .refreshPlace)
        // Heard (or on its way): it is the active progress, or will be at once.
        #expect(decide(a, .loading, hasPosition: false) == .keep)
        #expect(decide(a, .playing, hasPosition: true, active: "a") == .keep)
        #expect(decide(b, .paused, hasPosition: false) == .open)
        // Another book's paused listening, the active progress, stays (decision 91).
        #expect(decide(b, .paused, hasPosition: true, active: "b") == .keep)
        // Another book stopped, ended or only opened to read gives way.
        #expect(decide(b, .paused, hasPosition: true) == .open)
        #expect(decide(b, .ended, hasPosition: true) == .open)
        #expect(decide(nil, .idle, hasPosition: false) == .open)
    }

    /// C6: in the page turns, Play with no listening progress starts at the first sentence
    /// that starts on the page shown.
    @Test func thePagesPlayFromTheFirstSentenceThatStartsOnThePage() {
        // Begun on the page before, ending on this one: the next sentence's start.
        #expect(ReaderPlayStart.pageOffset(pageStart: 100, pageEnd: 400, sentenceHoldingStart: 80..<130) == 130)
        // Starting at the page's start: the page's start.
        #expect(ReaderPlayStart.pageOffset(pageStart: 100, pageEnd: 400, sentenceHoldingStart: 100..<130) == 100)
        // One sentence running through the page: the page's start.
        #expect(ReaderPlayStart.pageOffset(pageStart: 100, pageEnd: 400, sentenceHoldingStart: 80..<450) == 100)
        // Unknown: the page's start.
        #expect(ReaderPlayStart.pageOffset(pageStart: 100, pageEnd: 400, sentenceHoldingStart: nil) == 100)
    }

    /// Decision 93: the scrolling text's Play starts on the line on the follow line, as the
    /// pages on the page: the first sentence that starts on it, else the one holding its
    /// first character (which following put there), never the one before it.
    @Test func theScrollingTextPlaysFromTheFirstSentenceThatStartsOnItsLine() async {
        let place = TextPosition(chapterIndex: 2, utf16Offset: 100)
        let line = ReaderPlayPlace(position: place, line: 100...160)
        func start(_ play: ReaderPlayPlace, holding: Range<Int>) async -> TextPosition {
            await ReaderPlayStart.start(play, page: nil) { offset in offset == 100 ? holding : nil }
        }
        // Begun on the line above, ending on this one: the next sentence, which starts here.
        #expect(await start(line, holding: 80..<130) == TextPosition(chapterIndex: 2, utf16Offset: 130))
        // Starting at the line's start: the line's start.
        #expect(await start(line, holding: 100..<130) == place)
        // One sentence running through the line: the line's start, the sentence holding it.
        #expect(await start(line, holding: 80..<200) == place)
        // A place with no line (a jump's, the strip's top): the place itself.
        #expect(await start(ReaderPlayPlace(position: place), holding: 80..<130) == place)
        // The pages' page, when the surface gives no line.
        let page = await ReaderPlayStart.start(ReaderPlayPlace(position: place), page: 100...400) { _ in 80..<130 }
        #expect(page == TextPosition(chapterIndex: 2, utf16Offset: 130))
    }

    /// A paragraph's last line, and a page, end with the paragraph's "\n", which no sentence
    /// holds (listening plays the next paragraph's first sentence from it). A line holding only
    /// the end of a sentence begun above it starts at that sentence, not at the "\n", which
    /// would play the next paragraph's first sentence below the follow line (Play's reveal
    /// moved the text up and skipped the sentence), or a page on.
    @Test func aParagraphsLastLineKeepsItsSentenceNotTheNextParagraphs() async {
        let place = TextPosition(chapterIndex: 2, utf16Offset: 100)
        // Sentences 80..<160, then the "\n" at 160, then 161..<200 (as `index(containing:)`
        // gives them: the "\n" is the next sentence's).
        func sentence(_ offset: Int) -> Range<Int>? {
            switch offset {
            case 80..<160: 80..<160
            case 160..<200: 161..<200
            default: nil
            }
        }
        let line = ReaderPlayPlace(position: place, line: 100...160)
        #expect(await ReaderPlayStart.start(line, page: nil) { sentence($0) } == place)
        // The pages: a page ending with the "\n".
        let page = await ReaderPlayStart.start(place: place, page: 100...160) { sentence($0) }
        #expect(page == place)
        // The next paragraph's first sentence starting on the line (the "\n" mid-line): there.
        let longer = ReaderPlayPlace(position: place, line: 100...180)
        #expect(await ReaderPlayStart.start(longer, page: nil) { sentence($0) } == TextPosition(chapterIndex: 2, utf16Offset: 160))
    }

    /// Stop then Play stays on the same sentence (decision 93) where two sentences start on the
    /// line on the follow line: following puts either's first line there, so the line alone
    /// would start at the first of them. The sentence listening stopped at, kept until the text
    /// moves, decides when it starts on the line; elsewhere, or in the pages, it changes nothing.
    @Test func stopThenPlayKeepsTheStoppedSentenceOnItsLine() async {
        // Line 400...419 holds the starts 405 and 415 (sentences 300..<405, 405..<415, 415..<480).
        func sentence(_ offset: Int) -> Range<Int>? {
            [300..<405, 405..<415, 415..<480].first { $0.contains(offset) }
        }
        let line = ReaderPlayPlace(position: TextPosition(chapterIndex: 1, utf16Offset: 400), line: 400...419)
        let place = ReaderPlayPlace(position: TextPosition(chapterIndex: 1, utf16Offset: 400))
        func start(_ play: ReaderPlayPlace, page: ClosedRange<Int>?, stopped: TextPosition?) async -> Int? {
            let start = await ReaderPlayStart.start(play, page: page, stopped: stopped) { sentence($0) }
            return start.chapterIndex == 1 ? start.utf16Offset : nil
        }
        let first = TextPosition(chapterIndex: 1, utf16Offset: 405)
        let second = TextPosition(chapterIndex: 1, utf16Offset: 415)
        // Nothing stopped here (or the text moved since): the first sentence that starts on it.
        #expect(await start(line, page: nil, stopped: nil) == 405)
        // Stopped at either: that one.
        #expect(await start(line, page: nil, stopped: second) == 415)
        #expect(await start(line, page: nil, stopped: first) == 405)
        // Stopped at a sentence that does not start on the line, or in another chapter: the line.
        #expect(await start(line, page: nil, stopped: TextPosition(chapterIndex: 1, utf16Offset: 300)) == 405)
        #expect(await start(line, page: nil, stopped: TextPosition(chapterIndex: 0, utf16Offset: 415)) == 405)
        // The pages (no line): their page's first sentence, whatever was stopped.
        #expect(await start(place, page: 400...600, stopped: second) == 405)
        // A jump's place (no line): the place.
        #expect(await start(place, page: nil, stopped: second) == 400)
    }

    /// Decision 118: Stop then Play stays on the stopped sentence from any Play wherever it is
    /// shown (`stoppedShown`: its first line inside the band, so Play's reveal leaves the text
    /// or moves it on, never back), not only when it starts on the line the follow line
    /// crosses now: the bars or the player's sheet may have moved that line since the Stop,
    /// and at the strip's top or a jump's place there is no line. Never in the pages, which
    /// start at the page's first sentence.
    @Test func stopThenPlayKeepsTheStoppedSentenceWhereItIsShown() async {
        // Sentences 300..<405, 405..<415, 415..<480, 480..<560; the follow line's line 480...499.
        func sentence(_ offset: Int) -> Range<Int>? {
            [300..<405, 405..<415, 415..<480, 480..<560].first { $0.contains(offset) }
        }
        func at(_ offset: Int) -> TextPosition { TextPosition(chapterIndex: 1, utf16Offset: offset) }
        let line = ReaderPlayPlace(position: at(480), line: 480...499)
        let stopped = at(415)
        func start(_ play: ReaderPlayPlace, page: ClosedRange<Int>? = nil, shown: Bool) async -> TextPosition {
            await ReaderPlayStart.start(play, page: page, stopped: stopped, stoppedShown: shown) { sentence($0) }
        }
        // Not on the line (the bars moved the follow line since), shown: the stopped sentence,
        // not the next one.
        #expect(await start(line, shown: true) == stopped)
        // Not shown (above the band, or past it): the line's sentence.
        #expect(await start(line, shown: false) == at(480))
        // The strip's top, or a jump's place kept while the text has not moved (no line): the
        // stopped sentence when shown, else the place. A jump forgets an older sentence, so
        // one kept there was stopped after listening from the jump.
        let top = ReaderPlayPlace(position: at(300))
        #expect(await start(top, shown: true) == stopped)
        #expect(await start(top, shown: false) == at(300))
        // The pages: the page's first sentence that starts on it, whatever was stopped.
        let page = ReaderPlayPlace(position: at(450))
        #expect(await start(page, page: 400...600, shown: true) == at(405))
    }

    /// Decisions 93 and 118: a sentence holding the follow line's line that began above the
    /// band's lines (`ReaderPlayPlace.band`) gives way to the next one when that starts in the
    /// band; one begun in the band, or with no next one in the band, stays; with no band (the
    /// strip's top) or a sentence starting on the line, nothing changes.
    @Test func aSentenceBegunAboveTheBandGivesWayToTheNextOne() async {
        func at(_ offset: Int) -> TextPosition { TextPosition(chapterIndex: 2, utf16Offset: offset) }
        func start(line: ClosedRange<Int> = 100...160, band: ClosedRange<Int>?, _ sentences: [Range<Int>]) async -> Int {
            let play = ReaderPlayPlace(position: at(line.lowerBound), line: line, band: band)
            let found = await ReaderPlayStart.start(play, page: nil) { offset in
                sentences.first { $0.upperBound > offset }
            }
            return found.utf16Offset
        }
        #expect(await start(band: 90...300, [80..<200, 200..<250]) == 200)
        #expect(await start(band: 70...300, [80..<200, 200..<250]) == 100)
        #expect(await start(band: 90...199, [80..<200, 200..<250]) == 100)
        #expect(await start(band: 90...300, [80..<200]) == 100)
        #expect(await start(band: nil, [80..<200, 200..<250]) == 100)
        // A sentence starting on the line, or one begun above ending on it: unchanged.
        #expect(await start(band: 90...300, [80..<100, 100..<200, 200..<250]) == 100)
        #expect(await start(band: 90...300, [80..<130, 130..<200]) == 130)
    }

    /// How the model puts the book on a surface (`ReaderModel.showPlace`): the reader's place
    /// where the book opens or the page turn changed is shown as no jump
    /// (`showReadingPlace`, decision 118), never as one (`show`); the listening sentence the
    /// book opens at is revealed as Play reveals it.
    @Test func theOpeningsPlaceIsNoJump() {
        let place = TextPosition(chapterIndex: 3, utf16Offset: 120)
        let mark = ListeningMark(chapterIndex: 3, utf16Range: 100..<140, isActive: true)
        #expect(ReaderPlaceShowing.choose(reveals: false, listening: mark, place: place) == .place(place))
        #expect(ReaderPlaceShowing.choose(reveals: true, listening: mark, place: place) == .listening(mark))
        #expect(ReaderPlaceShowing.choose(reveals: true, listening: nil, place: place) == .place(place))
        #expect(ReaderPlaceShowing.choose(reveals: false, listening: nil, place: nil) == nil)
        let surface = RecordingSurface()
        ReaderPlaceShowing.place(place).show(on: surface)
        #expect(surface.calls == ["showReadingPlace 3:120"])
        let revealed = RecordingSurface()
        ReaderPlaceShowing.listening(mark).show(on: revealed)
        #expect(revealed.calls == ["reveal 3:100 explicit"])
    }

    /// The end of the book keeps no stopped sentence (decision 91: a play after it never
    /// starts at its last sentence); any other Stop keeps the one the coordinator said it
    /// stopped at, else the sentence the reader still marks (decision 118).
    @Test func theEndKeepsNoStoppedSentence() {
        let listening = TextPosition(chapterIndex: 1, utf16Offset: 40)
        let kept = TextPosition(chapterIndex: 1, utf16Offset: 60)
        let stop = ListeningStop(bookID: bookID, id: 1, isEnd: false)
        let end = ListeningStop(bookID: bookID, id: 2, isEnd: true)
        #expect(StoppedSentence.after(stop, listening: listening, kept: kept) == kept)
        #expect(StoppedSentence.after(stop, listening: listening, kept: nil) == listening)
        #expect(StoppedSentence.after(stop, listening: nil, kept: nil) == nil)
        #expect(StoppedSentence.after(end, listening: listening, kept: kept) == nil)
        #expect(StoppedSentence.after(end, listening: listening, kept: nil) == nil)
    }

    /// Decisions 118, 121: the sentence Stop names by its stored start is the one the reader
    /// finds for that place, also where a replacement holds a sentence end (the second
    /// sentence's stored start is the replacement's, which the shown text has in the first).
    @Test func theStoppedSentenceIsFoundByTheListeningSidesRule() async {
        // Stored "天色渐渐暗了下来。他推开门走进了院子。", with 下来。他推 (6..<11) shown as 下去。她拉.
        let shown = "天色渐渐暗了下去。她拉开门走进了院子。"
        let map = OffsetMap(replacing: [(stored: 6..<11, shownLength: 5)], storedLength: 19)
        let first = ChapterSentence(shown: 0..<9, stored: 0..<11)
        let second = ChapterSentence(shown: 9..<19, stored: 6..<19)
        func sentence(_ stored: Int) async -> ChapterSentence? {
            await ChapterTextLoader.sentence(in: shown, offsets: map, containingStored: stored)
        }
        #expect(await sentence(0) == first)
        #expect(await sentence(5) == first)
        // The second sentence's own stored start, and every place of it.
        #expect(await sentence(6) == second)
        #expect(await sentence(10) == second)
        #expect(await sentence(18) == second)
        #expect(await sentence(100) == second)
        #expect(await ChapterTextLoader.sentence(in: "", offsets: .identity(length: 0), containingStored: 0) == nil)
        // Shown as stored: the sentence that holds the place.
        let plain = OffsetMap.identity(length: 19)
        #expect(
            await ChapterTextLoader.sentence(in: "天色渐渐暗了下来。他推开门走进了院子。", offsets: plain, containingStored: 9)
                == ChapterSentence(shown: 9..<19, stored: 9..<19))
    }

    /// Decision 121: a start found while the book's text changed, or while a change is being
    /// laid out, is found again (`ReaderModel.coordinatorPlayStart`).
    @Test func aStartFoundAcrossAChangeOfTheTextIsFoundAgain() {
        #expect(ReaderPlayStart.holds(foundIn: 3, textNow: 3, isRefreshing: false))
        #expect(!ReaderPlayStart.holds(foundIn: 3, textNow: 4, isRefreshing: false))
        #expect(!ReaderPlayStart.holds(foundIn: 3, textNow: 3, isRefreshing: true))
    }

    /// C6 with the reader's place mid-page (a search hit, a bookmark, a new layout or a switch
    /// from Scroll keeps it where it was put): still the first sentence that starts on the
    /// page, never the sentence after the one holding the place.
    @Test func thePagesPlayFromThePagesFirstSentenceWhereverThePlaceIsOnIt() async {
        let sentences = [0..<4894, 4894..<4988, 4988..<5080, 5080..<5178, 5178..<5276, 5276..<5659, 5659..<5800]
        let sentence: (Int) async -> Range<Int>? = { offset in sentences.first { $0.contains(offset) } }
        let page = 4917...5755
        let pageStart = TextPosition(chapterIndex: 1, utf16Offset: 4988)
        // A search hit inside a sentence that starts on the page, past its first sentence.
        #expect(await ReaderPlayStart.start(place: TextPosition(chapterIndex: 1, utf16Offset: 5244), page: page, sentence: sentence) == pageStart)
        // A place at the page's last sentence (opened where listening stopped).
        #expect(await ReaderPlayStart.start(place: TextPosition(chapterIndex: 1, utf16Offset: 5659), page: page, sentence: sentence) == pageStart)
        // The page's first character.
        #expect(await ReaderPlayStart.start(place: TextPosition(chapterIndex: 1, utf16Offset: 4917), page: page, sentence: sentence) == pageStart)
        // A page that starts with a sentence, the place below it: the page's start.
        let place = TextPosition(chapterIndex: 0, utf16Offset: 26)
        #expect(await ReaderPlayStart.start(place: place, page: 0...250, sentence: { _ in 0..<8 }) == TextPosition(chapterIndex: 0))
        // The scrolling text (no page) or a page that does not hold the place: the place.
        #expect(await ReaderPlayStart.start(place: place, page: nil, sentence: sentence) == place)
        #expect(await ReaderPlayStart.start(place: place, page: 300...500, sentence: sentence) == place)
    }
}

/// The reader follows the snapshot's parts (`AppModel.playing`), not the whole snapshot: its
/// mark is the same, and it is not told of a snapshot that moves only the buffer or the clock
/// (about one a second while playing), only of a new sentence, state or book.
@MainActor struct ReaderPlayingPartsTests {
    private let book = OpenBook(bookID: "book", title: "Title", author: nil, chapterCount: 9)

    private func snapshot(
        book: OpenBook?, state: PlayState = .playing, sentence: Int = 5, hasListeningPosition: Bool = true,
        elapsed: TimeInterval = 10, buffer: TimeInterval = 0
    ) -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            book: book, sentence: HighlightedSentence(chapterIndex: 2, sentenceIndex: sentence, utf16Range: (sentence * 10)..<(sentence * 10 + 10)),
            state: state, chapterElapsedSeconds: elapsed, buffer: BufferLevel(storedAheadSeconds: buffer),
            hasListeningPosition: hasListeningPosition)
    }

    @Test func theMarkIsTheSnapshotsOwn() {
        let stored = ListeningMark(chapterIndex: 7, utf16Range: 0..<4, isActive: false)
        let cases = [
            snapshot(book: book), snapshot(book: book, state: .paused), snapshot(book: book, state: .paused, hasListeningPosition: false),
            snapshot(book: book, state: .loading, hasListeningPosition: false), snapshot(book: nil, state: .idle),
            snapshot(book: OpenBook(bookID: "other", title: "Other", author: nil, chapterCount: 3)),
        ]
        for snapshot in cases {
            let parts = NowPlayingParts()
            parts.update(snapshot)
            for stored in [nil, stored] {
                #expect(
                    ListeningMark.shown(in: parts, bookID: "book", stored: stored)
                        == ListeningMark.shown(in: snapshot, bookID: "book", stored: stored))
            }
        }
    }

    @Test func aBufferOrClockSnapshotDoesNotRedrawTheReader() {
        let parts = NowPlayingParts()
        parts.update(snapshot(book: book))
        let changes = ObservationCounter()
        withObservationTracking {
            _ = ListeningMark.shown(in: parts, bookID: "book", stored: nil)
        } onChange: {
            changes.increment()
        }
        parts.update(snapshot(book: book, elapsed: 11, buffer: 30))
        #expect(changes.count == 0)
        parts.update(snapshot(book: book, sentence: 6, elapsed: 12, buffer: 30))
        #expect(changes.count == 1)
        #expect(ListeningMark.shown(in: parts, bookID: "book", stored: nil)?.utf16Range == 60..<70)
    }
}

/// A surface that records what the model asks of it (`ReaderPlaceShowing`), and does nothing.
private final class RecordingSurface: ReaderSurface {
    var calls: [String] = []

    func setStyle(_ style: ReaderTextStyle) {}
    func setBackground(_ color: UIColor, picture: UIImage?) {}
    func show(_ position: TextPosition, mark: Range<Int>?) {
        calls.append("show \(position.chapterIndex):\(position.utf16Offset)")
    }
    func showReadingPlace(_ position: TextPosition) {
        calls.append("showReadingPlace \(position.chapterIndex):\(position.utf16Offset)")
    }
    func reveal(_ sentence: ListeningMark, as kind: Reveal) {
        calls.append("reveal \(sentence.chapterIndex):\(sentence.utf16Range.lowerBound) \(kind.isExplicit ? "explicit" : "follow")")
    }
    func paintListening(_ sentence: ListeningMark?) {}
    func isShowing(_ sentence: ListeningMark) -> Bool { false }
    func startsOnScreen(_ sentence: ListeningMark) -> Bool { false }
    func revealMoves(_ sentence: ListeningMark) -> Bool { true }
    func playsStoppedSentence(_ sentence: ListeningMark) -> Bool { false }
    func shownChapter(_ index: Int) -> ReaderChapter? { nil }
    func textChanged(at place: TextPosition) {}
    func playerSheetMoved() {}
    func keyboardMove(forward: Bool) -> Bool { false }
    var isMenuUp: Bool { false }
    var showsPages: Bool { false }
    var place: TextPosition? { nil }
    var playPlace: ReaderPlayPlace? { nil }
    func setChrome(_ chrome: ReaderChrome) {}
    func releaseMemory() {}
    func memoryReturned() {}
    func scrubSpan() -> ScrubSpan? { nil }
    func beginScrub() {}
    func scrub(to position: Double) {}
    func endScrub(moved: Bool) {}
}
