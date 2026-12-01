import CoreModel
import Foundation
import ListeningCoordinator
import ReaderLayout
import Storage
import Testing
import UIKit
@testable import HereBook

/// requests-5 decisions 38–41: what the reader's Play does, which sentence it marks and how,
/// when 回到朗读位置 shows, and where a book opens.
@MainActor struct ReaderListeningTests {
    private let bookID = "book"
    private let sentence = HighlightedSentence(chapterIndex: 2, sentenceIndex: 5, utf16Range: 40..<60)

    private func snapshot(
        book: String? = "book", state: PlayState = .paused, hasListeningPosition: Bool = true
    ) -> NowPlayingSnapshot {
        NowPlayingSnapshot(
            book: book.map { OpenBook(bookID: $0, title: "Title", author: nil, chapterCount: 9) },
            sentence: book == nil ? nil : sentence, state: book == nil ? .idle : state,
            hasListeningPosition: hasListeningPosition)
    }

    // MARK: - Play (decisions 38, 39)

    @Test func playPausesWhatIsHeard() {
        for state in [PlayState.playing, .loading, .waitingForNetwork, .onDeviceVoice] {
            #expect(ReaderPlay.choice(snapshot: snapshot(state: state), bookID: bookID) == .pause)
        }
    }

    /// With a listening position, play resumes it wherever the reader is, paused, stopped or
    /// at the end.
    @Test func aListeningPositionIsResumed() {
        for state in [PlayState.paused, .ended] {
            #expect(ReaderPlay.choice(snapshot: snapshot(state: state), bookID: bookID) == .resume)
        }
    }

    /// Never listened to (opened to resume with nothing stored), or not open for listening at
    /// all yet: play starts at the reader's place. (Once the reader opened its book, the
    /// choice is made again from the coordinator's snapshot.)
    @Test func noListeningPositionStartsAtTheReadersPlace() {
        #expect(ReaderPlay.choice(snapshot: snapshot(hasListeningPosition: false), bookID: bookID) == .fromReadingPlace)
        #expect(ReaderPlay.choice(snapshot: snapshot(book: nil), bookID: bookID) == .fromReadingPlace)
        #expect(ReaderPlay.choice(snapshot: snapshot(book: "other", state: .playing), bookID: bookID) == .fromReadingPlace)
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

    // MARK: - 回到朗读位置 (decision 41)

    @Test func backToListeningShowsWheneverTheTextIsAwayPlayingOrPaused() {
        let playing = ListeningMark(chapterIndex: 2, utf16Range: 40..<60, isActive: true)
        for mark in [playing, playing.paused] {
            #expect(ReturnToListening.isShown(listening: mark, isFollowing: false, isShowingSheet: false))
            // The sentence is on screen (following it), or a sheet covers the page.
            #expect(!ReturnToListening.isShown(listening: mark, isFollowing: true, isShowingSheet: false))
            #expect(!ReturnToListening.isShown(listening: mark, isFollowing: false, isShowingSheet: true))
        }
        // No listening position: never.
        #expect(!ReturnToListening.isShown(listening: nil, isFollowing: false, isShowingSheet: false))
    }

    // MARK: - Where a book opens (decision 40)

    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func saved(_ kind: PositionKind, chapter: Int, offset: Int = 0, minutes: Double) -> SavedPosition {
        SavedPosition(
            bookID: bookID, kind: kind, position: TextPosition(chapterIndex: chapter, utf16Offset: offset),
            chapterTextHash: "hash", updatedAt: start.addingTimeInterval(minutes * 60))
    }

    @Test func aBookOpensAtTheLaterOfItsTwoPositions() {
        let listening = saved(.listening, chapter: 4, offset: 4_000, minutes: 10)
        // Listened to last: at the listening sentence.
        let earlierReading = BookPositions(reading: saved(.reading, chapter: 9, minutes: 5), listening: listening)
        #expect(ReaderOpening.choose(positions: earlierReading, hasListeningPosition: true, isPlaying: false) == .listening)
        // Read on elsewhere since: at the reading position.
        for reading in [
            saved(.reading, chapter: 4, offset: 4_500, minutes: 12), saved(.reading, chapter: 2, minutes: 12),
            saved(.reading, chapter: 4, offset: 4_000 - ReaderOpening.samePlaceWindow - 1, minutes: 12),
        ] {
            let positions = BookPositions(reading: reading, listening: listening)
            #expect(ReaderOpening.choose(positions: positions, hasListeningPosition: true, isPlaying: false) == .reading)
            // Unless it is playing: the reader follows the voice.
            #expect(ReaderOpening.choose(positions: positions, hasListeningPosition: true, isPlaying: true) == .listening)
        }
        // The top of the page that showed the sentence, saved after it: the same place.
        let samePage = BookPositions(reading: saved(.reading, chapter: 4, offset: 3_400, minutes: 12), listening: listening)
        #expect(ReaderOpening.choose(positions: samePage, hasListeningPosition: true, isPlaying: false) == .listening)
    }

    @Test func aBookWithOneKindOfPositionOpensThere() {
        let reading = BookPositions(reading: saved(.reading, chapter: 3, minutes: 5))
        #expect(ReaderOpening.choose(positions: reading, hasListeningPosition: false, isPlaying: false) == .reading)
        let listening = BookPositions(listening: saved(.listening, chapter: 3, minutes: 5))
        #expect(ReaderOpening.choose(positions: listening, hasListeningPosition: true, isPlaying: false) == .listening)
        // A listening position still to be written is the newest.
        #expect(ReaderOpening.choose(positions: reading, hasListeningPosition: true, isPlaying: false) == .listening)
        #expect(ReaderOpening.choose(positions: BookPositions(), hasListeningPosition: false, isPlaying: false) == .reading)
    }
}
