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
