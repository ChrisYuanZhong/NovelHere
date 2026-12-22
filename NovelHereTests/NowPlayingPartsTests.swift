import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import Synchronization
import Testing
@testable import NovelHere

/// The snapshot's parts (`NowPlayingParts`): the chapter clock in book time at the speed of
/// the audio heard (app-ui-1), each part observed alone (app-ui-2), and a sleep timer
/// deadline that does not move with the delivery delay, or a held time left (decision 119).
@MainActor struct NowPlayingPartsTests {
    private static let book = OpenBook(bookID: "b", title: "Book", author: nil, chapterCount: 3)
    private static let start = Date(timeIntervalSince1970: 1_000)

    private static func snapshot(
        state: PlayState = .playing, elapsed: TimeInterval = 10, speed: Double = 1, buffer: TimeInterval = 0,
        secondsLeft: TimeInterval? = nil, isCounting: Bool = true
    ) -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            book: book, chapterIndex: 0, chapterTitle: "One", state: state, chapterElapsedSeconds: elapsed,
            chapterDurationSeconds: 100, audibleSpeed: speed, buffer: BufferLevel(storedAheadSeconds: buffer),
            sleepTimer: secondsLeft.map { SleepTimerStatus(setting: .minutes(15), secondsLeft: $0, isCounting: isCounting) })
    }

    /// Between boundaries the clock moves on at the speed of the audio heard: a sentence
    /// heard for 6 s at 0.75x is 4.5 s of book time, at 2x 12 s (the lock screen's rate).
    @Test(arguments: [(0.75, 14.5), (1, 16), (2, 22)])
    func theClockMovesOnAtTheAudiosSpeed(speed: Double, expected: TimeInterval) {
        let parts = NowPlayingParts()
        parts.update(Self.snapshot(speed: speed), now: Self.start)
        #expect(abs(parts.timing.elapsed(at: Self.start.addingTimeInterval(6)) - expected) < 1e-9)
    }

    /// The clock counts from when the snapshot arrived, not from when a view appeared;
    /// paused, it stands; it never passes the chapter's end.
    @Test func theClockCountsFromTheSnapshotAndStopsWhenPaused() {
        let parts = NowPlayingParts()
        parts.update(Self.snapshot(), now: Self.start)
        // A snapshot of the buffer alone does not restart the count.
        parts.update(Self.snapshot(buffer: 30), now: Self.start.addingTimeInterval(4))
        #expect(parts.timing.elapsed(at: Self.start.addingTimeInterval(4)) == 14)
        #expect(parts.timing.elapsed(at: Self.start.addingTimeInterval(500)) == 100)
        parts.update(Self.snapshot(state: .paused, elapsed: 14), now: Self.start.addingTimeInterval(4))
        #expect(parts.timing.elapsed(at: Self.start.addingTimeInterval(60)) == 14)
    }

    /// The players' play button offers Pause while a play waits for its chapter (release
    /// review: it offered Play, a tap joined the wait, and only Stop, which takes the
    /// listening position, ended it), and Play again when the wait is over.
    @Test func thePlayButtonOffersPauseWhileAPlayWaits() {
        let parts = NowPlayingParts()
        var snapshot = Self.snapshot(state: .paused)
        snapshot.hasListeningPosition = true
        parts.update(snapshot, now: Self.start)
        #expect(!parts.offersPause)
        // A move that waits plays nothing.
        snapshot.chapterWait = ChapterWait(bookID: "b", chapterIndex: 1, isLong: true)
        parts.update(snapshot, now: Self.start)
        #expect(!parts.offersPause)
        snapshot.isPlayWaiting = true
        parts.update(snapshot, now: Self.start)
        #expect(parts.isPlayWaiting)
        #expect(parts.offersPause)
        snapshot.chapterWait = nil
        snapshot.isPlayWaiting = false
        parts.update(snapshot, now: Self.start)
        #expect(!parts.offersPause)
        parts.update(Self.snapshot(state: .loading), now: Self.start)
        #expect(parts.offersPause)
    }

    /// A play whose audio has not started turns the button to Pause at the tap, and changes
    /// nothing else: no Stop, no players for a stopped book, no words.
    @Test func thePlayButtonOffersPauseFromTheTap() {
        let parts = NowPlayingParts()
        var snapshot = Self.snapshot(state: .paused)
        snapshot.hasListeningPosition = false
        snapshot.activeBookID = nil
        snapshot.isPlayStarting = true
        parts.update(snapshot, now: Self.start)
        #expect(parts.offersPause)
        #expect(parts.playIsOnItsWay)
        #expect(!parts.isAnyPlayWaiting)
        #expect(!parts.isListened)
        #expect(!PlayerStopButton.shows(for: parts))
        #expect(parts.stateWord == nil)
        snapshot.isPlayStarting = false
        parts.update(snapshot, now: Self.start)
        #expect(!parts.offersPause)
    }

    /// Loading and waiting for the network have no word until they have lasted; the button
    /// follows the state itself. The on-device voice is named at once.
    @Test(arguments: [PlayState.loading, .waitingForNetwork]) func aWaitHasAWordOnlyOnceItLasts(state: PlayState) {
        let parts = NowPlayingParts()
        var snapshot = Self.snapshot(state: state)
        parts.update(snapshot, now: Self.start)
        #expect(parts.stateWord == nil)
        #expect(parts.offersPause)
        snapshot.isWaitWorded = true
        parts.update(snapshot, now: Self.start)
        #expect(parts.stateWord == PlayerStateText.word(for: state))
        parts.update(Self.snapshot(state: .onDeviceVoice), now: Self.start)
        #expect(parts.stateWord == PlayerStateText.onDeviceVoice)
    }

    /// A play that waits for the chapter of a book it opens first (the reader's Play of a
    /// book not open for listening) is not the open book's: the players, which show the
    /// open book, keep Play, and the reader's button is told (`isAnyPlayWaiting`).
    @Test func aPlayThatWaitsForAnotherBookIsNotThePlayersToPause() {
        let parts = NowPlayingParts()
        var snapshot = Self.snapshot(state: .paused)
        snapshot.chapterWait = ChapterWait(bookID: "being opened", chapterIndex: 0, isLong: true)
        snapshot.isPlayWaiting = true
        parts.update(snapshot, now: Self.start)
        #expect(!parts.isPlayWaiting)
        #expect(!parts.offersPause)
        #expect(parts.isAnyPlayWaiting)
        snapshot.chapterWait = nil
        snapshot.isPlayWaiting = false
        parts.update(snapshot, now: Self.start)
        #expect(!parts.isAnyPlayWaiting)
    }

    /// A command's wait for a chapter (decision 121) is the players' to say only when the
    /// chapter is the open book's: a book being opened is not the one they show.
    @Test func aWaitIsThePlayersOnlyForTheOpenBook() {
        let parts = NowPlayingParts()
        var snapshot = Self.snapshot(state: .paused)
        snapshot.chapterWait = ChapterWait(bookID: "b", chapterIndex: 1, isLong: false)
        parts.update(snapshot, now: Self.start)
        #expect(parts.openBookWait == snapshot.chapterWait)
        snapshot.chapterWait = ChapterWait(bookID: "other", chapterIndex: 0, isLong: true)
        parts.update(snapshot, now: Self.start)
        #expect(parts.chapterWait == snapshot.chapterWait)
        #expect(parts.openBookWait == nil)
        snapshot.chapterWait = nil
        parts.update(snapshot, now: Self.start)
        #expect(parts.chapterWait == nil)
    }

    /// A play that waits for its chapter says Loading in place of the unchanged play state,
    /// and once the wait is long, what it waits for; behind audio that is heard only the
    /// long wait is worth a word.
    @Test func aWaitIsWordedInPlaceOfThePlayState() {
        let short = ChapterWait(bookID: "b", chapterIndex: 0, isLong: false)
        let long = ChapterWait(bookID: "b", chapterIndex: 0, isLong: true)
        let loading = PlayerStateText.word(for: .loading)
        let applying = String(localized: "Applying replacements…")
        #expect(PlayerStateText.word(for: .paused) == nil)
        #expect(PlayerStateText.word(for: .paused, waitingFor: short) == loading)
        #expect(PlayerStateText.word(for: .paused, waitingFor: long) == applying)
        #expect(PlayerStateText.word(for: .ended, waitingFor: long) == applying)
        #expect(PlayerStateText.word(for: .playing, waitingFor: short) == nil)
        #expect(PlayerStateText.word(for: .onDeviceVoice, waitingFor: short) == PlayerStateText.onDeviceVoice)
        #expect(PlayerStateText.word(for: .playing, waitingFor: long) == applying)
        #expect(PlayerStateText.subtitle(word: applying, chapterTitle: "One") == "\(applying) · One")
        #expect(PlayerStateText.waitWord(short) == loading)
    }

    /// Every player shows one of the two, the wait's words first (the release check's
    /// finding): the error left by the play before says what the wait says, in red, beside
    /// "Applying replacements…". It shows again when no word is said of a wait (none, or a
    /// short one behind audio that is heard), and a wait of another book's hides nothing.
    @Test func theWaitsWordsComeAheadOfAnErrorFromBefore() {
        let parts = NowPlayingParts()
        let error = PlaybackError.bookUnavailable(.replacementsUnfinished)
        var snapshot = Self.snapshot(state: .paused)
        snapshot.lastError = error
        parts.update(snapshot, now: Self.start)
        #expect(parts.waitWord == nil)
        #expect(parts.shownError == error)

        snapshot.chapterWait = ChapterWait(bookID: "b", chapterIndex: 0, isLong: false)
        parts.update(snapshot, now: Self.start)
        #expect(parts.waitWord == PlayerStateText.word(for: .loading))
        #expect(parts.shownError == nil)
        snapshot.chapterWait?.isLong = true
        snapshot.lastError = .noVoiceAvailable
        parts.update(snapshot, now: Self.start)
        #expect(parts.waitWord == String(localized: "Applying replacements…"))
        #expect(parts.shownError == nil)
        #expect(parts.lastError == .noVoiceAvailable)

        snapshot.chapterWait = ChapterWait(bookID: "other", chapterIndex: 0, isLong: true)
        parts.update(snapshot, now: Self.start)
        #expect(parts.waitWord == nil)
        #expect(parts.shownError == .noVoiceAvailable)

        var playing = Self.snapshot(state: .playing)
        playing.lastError = error
        playing.chapterWait = ChapterWait(bookID: "b", chapterIndex: 1, isLong: false)
        parts.update(playing, now: Self.start)
        #expect(parts.waitWord == nil)
        #expect(parts.shownError == error)
    }

    /// The release check's case: the app's Stop, then a Play given in the reader, which
    /// waits for its chapter; the reader closes. The book is stopped (no active listening
    /// progress, no listening position, the state still paused), and before, the mini player
    /// and 听书's card hid: a wait with no limit, a core busy, and nothing on screen to say so
    /// or to end it. While a command waits for a chapter of the open book the players show,
    /// with a Stop; they go when the wait does, and a wait of another book's shows nothing.
    @Test func aPlayThatWaitsShowsThePlayersAndAStop() {
        let parts = NowPlayingParts()
        var stopped = Self.snapshot(state: .paused)
        stopped.hasListeningPosition = false
        stopped.activeBookID = nil
        parts.update(stopped, now: Self.start)
        #expect(parts.isListened == false)
        #expect(PlayerStopButton.shows(for: parts) == false)

        var waiting = stopped
        waiting.chapterWait = ChapterWait(bookID: "b", chapterIndex: 0, isLong: false)
        parts.update(waiting, now: Self.start)
        #expect(parts.isListened)
        #expect(PlayerStopButton.shows(for: parts))
        #expect(parts.waitWord == PlayerStateText.word(for: .loading))
        waiting.chapterWait?.isLong = true
        parts.update(waiting, now: Self.start)
        #expect(parts.isListened)
        #expect(PlayerStopButton.shows(for: parts))
        #expect(parts.waitWord == String(localized: "Applying replacements…"))

        // The open of another book that waits is not this book's.
        waiting.chapterWait = ChapterWait(bookID: "other", chapterIndex: 0, isLong: true)
        parts.update(waiting, now: Self.start)
        #expect(parts.isListened == false)
        #expect(PlayerStopButton.shows(for: parts) == false)

        // The Stop ended the wait: the players go again.
        parts.update(stopped, now: Self.start)
        #expect(parts.isListened == false)
        #expect(PlayerStopButton.shows(for: parts) == false)
    }

    /// A view that reads the book and the state is not told of a buffer or clock snapshot,
    /// only of a change of what it reads.
    @Test func aPartChangesOnlyWithItsValue() {
        let parts = NowPlayingParts()
        parts.update(Self.snapshot(), now: Self.start)
        let changes = ObservationCounter()
        withObservationTracking {
            _ = parts.book
            _ = parts.state
            _ = parts.chapterTitle
        } onChange: {
            changes.increment()
        }
        parts.update(Self.snapshot(elapsed: 12, buffer: 31), now: Self.start.addingTimeInterval(1))
        #expect(changes.count == 0)
        parts.update(Self.snapshot(state: .paused, elapsed: 12, buffer: 31), now: Self.start.addingTimeInterval(2))
        #expect(changes.count == 1)
        #expect(parts.state == .paused)
    }

    /// Decisions 68, 91: the players' Stop follows the listening position; the mini player /
    /// 听书's card follow the active listening progress and the state.
    @Test func theListeningPartsFollowThePositionAndTheState() {
        func parts(book: OpenBook?, state: PlayState, hasPosition: Bool, active: String? = nil) -> NowPlayingParts {
            let parts = NowPlayingParts()
            parts.update(
                NowPlayingSnapshot(book: book, state: state, hasListeningPosition: hasPosition, activeBookID: active),
                now: Self.start)
            return parts
        }
        let none = parts(book: nil, state: .idle, hasPosition: false)
        #expect(!none.hasListeningPosition && !none.isListened && none.activeBookID == nil)
        let placeholder = parts(book: Self.book, state: .paused, hasPosition: false)
        #expect(!placeholder.hasListeningPosition && !placeholder.isListened)
        let loading = parts(book: Self.book, state: .loading, hasPosition: false)
        #expect(!loading.hasListeningPosition && loading.isListened)
        let paused = parts(book: Self.book, state: .paused, hasPosition: true, active: Self.book.bookID)
        #expect(paused.hasListeningPosition && paused.isListened && paused.activeBookID == Self.book.bookID)
        // Only opened to read, with a listening position of its own: not listened to.
        let read = parts(book: Self.book, state: .paused, hasPosition: true)
        #expect(read.hasListeningPosition && !read.isListened)
        // Just ended: still shown, finished.
        let ended = parts(book: Self.book, state: .ended, hasPosition: true)
        #expect(ended.isListened && ended.activeBookID == nil)
    }

    /// C10: a sentence change does not redraw the tab view or 听书.
    @Test func aSentenceChangeDoesNotNotifyIsListened() {
        func snapshot(sentence: Int) -> NowPlayingSnapshot {
            NowPlayingSnapshot(
                book: Self.book, chapterIndex: 0, sentence: HighlightedSentence(
                    chapterIndex: 0, sentenceIndex: sentence, utf16Range: (sentence * 10)..<(sentence * 10 + 10)),
                state: .playing, hasListeningPosition: true)
        }
        let parts = NowPlayingParts()
        parts.update(snapshot(sentence: 1), now: Self.start)
        let changes = ObservationCounter()
        withObservationTracking {
            _ = parts.isListened
            _ = parts.hasListeningPosition
        } onChange: {
            changes.increment()
        }
        parts.update(snapshot(sentence: 2), now: Self.start.addingTimeInterval(1))
        #expect(changes.count == 0)
    }

    /// Decision 75: the sentence's text is a part of its own, which the full player's fake
    /// lyric reads; the mini player's book, state and chapter are not told of it.
    @Test func theSentenceTextIsAPartOfItsOwn() {
        func snapshot(_ text: String?) -> NowPlayingSnapshot {
            NowPlayingSnapshot(
                book: Self.book, chapterIndex: 0, chapterTitle: "One", sentenceText: text, sentenceLine: text, state: .playing,
                hasListeningPosition: true)
        }
        let parts = NowPlayingParts()
        parts.update(snapshot("第一句。"), now: Self.start)
        #expect(parts.sentenceText == "第一句。")
        let others = ObservationCounter()
        withObservationTracking {
            _ = parts.book
            _ = parts.state
            _ = parts.chapterTitle
        } onChange: {
            others.increment()
        }
        let lyric = ObservationCounter()
        withObservationTracking {
            _ = parts.sentenceText
        } onChange: {
            lyric.increment()
        }
        parts.update(snapshot("第二句。"), now: Self.start.addingTimeInterval(1))
        #expect(others.count == 0)
        #expect(lyric.count == 1)
        #expect(parts.sentenceText == "第二句。")
        #expect(parts.sentenceLine == "第二句。")
    }

    /// The deadline of a minutes timer stays put while snapshots only confirm it (late by
    /// their delivery), and moves when the timer's end moves.
    @Test func theSleepTimerDeadlineMovesOnlyWithTheTimer() throws {
        let parts = NowPlayingParts()
        parts.update(Self.snapshot(secondsLeft: 600), now: Self.start)
        let deadline = Self.start.addingTimeInterval(600)
        #expect(parts.sleepTimerClock == .counting(until: deadline))
        // 10 s later, received 0.3 s late.
        parts.update(Self.snapshot(secondsLeft: 590), now: Self.start.addingTimeInterval(10.3))
        #expect(parts.sleepTimerClock == .counting(until: deadline))
        #expect(parts.sleepTimer?.secondsLeft == nil)
        // Set again to 15 minutes.
        parts.update(Self.snapshot(secondsLeft: 900), now: Self.start.addingTimeInterval(20))
        #expect(parts.sleepTimerClock == .counting(until: Self.start.addingTimeInterval(920)))
        parts.update(Self.snapshot(), now: Self.start.addingTimeInterval(30))
        #expect(parts.sleepTimerClock == nil && parts.sleepTimer == nil)
    }

    /// Count Only Listening Time (decision 119): a held timer stands still at its time left,
    /// however late or often the snapshot comes, and counts down from there once it counts
    /// again; the setting part does not change with it.
    @Test func aHeldSleepTimerStandsStillAndCountsOnFromWhatWasLeft() {
        let parts = NowPlayingParts()
        parts.update(Self.snapshot(state: .paused, secondsLeft: 700, isCounting: false), now: Self.start)
        #expect(parts.sleepTimerClock == .held(secondsLeft: 700))
        let changes = ObservationCounter()
        withObservationTracking {
            _ = parts.sleepTimerClock
            _ = parts.sleepTimer
        } onChange: {
            changes.increment()
        }
        parts.update(Self.snapshot(state: .paused, secondsLeft: 700, isCounting: false), now: Self.start.addingTimeInterval(60))
        #expect(changes.count == 0)
        #expect(parts.sleepTimerClock == .held(secondsLeft: 700))

        parts.update(Self.snapshot(secondsLeft: 700), now: Self.start.addingTimeInterval(100))
        #expect(parts.sleepTimerClock == .counting(until: Self.start.addingTimeInterval(800)))
        #expect(parts.sleepTimer == SleepTimerStatus(setting: .minutes(15)))
        parts.update(Self.snapshot(state: .paused, secondsLeft: 670, isCounting: false), now: Self.start.addingTimeInterval(130))
        #expect(parts.sleepTimerClock == .held(secondsLeft: 670))
    }
}

/// Counts observation callbacks, which may come from any thread.
nonisolated final class ObservationCounter: Sendable {
    private let value = Mutex(0)

    var count: Int { value.withLock { $0 } }

    func increment() {
        value.withLock { $0 += 1 }
    }
}
