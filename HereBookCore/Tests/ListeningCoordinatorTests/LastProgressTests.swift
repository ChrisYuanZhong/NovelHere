import CoreModel
import Foundation
import Testing
@testable import ListeningCoordinator

/// Decision 40's comparison, kept for what it decides under decision 68: which of a book's
/// two positions is its last progress.
@Suite struct LastProgressTests {
    static let listening = TextPosition(chapterIndex: 4, utf16Offset: 5_000)
    static let earlier = Date(timeIntervalSince1970: 1_000)
    static let later = Date(timeIntervalSince1970: 2_000)

    private func choose(_ reading: TextPosition?, at readingDate: Date?, listeningAt: Date? = earlier) -> LastProgress {
        LastProgress.choose(
            reading: reading, readingSavedAt: readingDate, listening: Self.listening, listeningSavedAt: listeningAt)
    }

    @Test func aReadingPositionSavedLaterSomewhereElseIsTheLastProgress() {
        // Another chapter.
        #expect(choose(TextPosition(chapterIndex: 8, utf16Offset: 0), at: Self.later) == .reading)
        // 3,001 before, in the same chapter.
        #expect(choose(TextPosition(chapterIndex: 4, utf16Offset: 1_999), at: Self.later) == .reading)
        // Ahead of it.
        #expect(choose(TextPosition(chapterIndex: 4, utf16Offset: 5_001), at: Self.later) == .reading)
    }

    @Test func otherwiseTheListeningPositionIs() {
        let elsewhere = TextPosition(chapterIndex: 8, utf16Offset: 0)
        // Saved earlier, or at the same time.
        #expect(choose(elsewhere, at: Self.earlier.addingTimeInterval(-1)) == .listening)
        #expect(choose(elsewhere, at: Self.earlier) == .listening)
        // The same place: 0 and 3,000 before.
        #expect(choose(TextPosition(chapterIndex: 4, utf16Offset: 5_000), at: Self.later) == .listening)
        #expect(choose(TextPosition(chapterIndex: 4, utf16Offset: 2_000), at: Self.later) == .listening)
        // No reading position.
        #expect(choose(nil, at: nil) == .listening)
        // A listening position not written yet is newer than anything stored.
        #expect(choose(elsewhere, at: Self.later, listeningAt: nil) == .listening)
    }

    @Test func theSamePlaceWindow() {
        #expect(LastProgress.samePlaceWindow == 3_000)
        #expect(LastProgress.isSamePlace(reading: TextPosition(chapterIndex: 4, utf16Offset: 2_000), listening: Self.listening))
        #expect(!LastProgress.isSamePlace(reading: TextPosition(chapterIndex: 4, utf16Offset: 1_999), listening: Self.listening))
        #expect(!LastProgress.isSamePlace(reading: TextPosition(chapterIndex: 3, utf16Offset: 5_000), listening: Self.listening))
    }
}

/// What reading position Stop writes (decision 68).
@Suite struct StopReadingPlaceTests {
    static let listening = TextPosition(chapterIndex: 4, utf16Offset: 5_000)
    static let readElsewhere = TextPosition(chapterIndex: 9, utf16Offset: 10)
    static let earlier = Date(timeIntervalSince1970: 1_000)
    static let later = Date(timeIntervalSince1970: 2_000)

    @Test func theReadersPlaceWins() {
        let reader = TextPosition(chapterIndex: 2, utf16Offset: 7)
        #expect(StopReadingPlace.decide(
            readerPlace: reader, listening: Self.listening, listeningSavedAt: Self.earlier, reading: Self.readElsewhere,
            readingSavedAt: Self.later) == reader)
        #expect(StopReadingPlace.decide(
            readerPlace: reader, listening: nil, listeningSavedAt: nil, reading: nil, readingSavedAt: nil) == reader)
    }

    @Test func noListeningPositionWritesNothing() {
        #expect(StopReadingPlace.decide(
            readerPlace: nil, listening: nil, listeningSavedAt: nil, reading: Self.readElsewhere,
            readingSavedAt: Self.later) == nil)
    }

    @Test func whereListeningStoppedWhenThatIsTheLastProgress() {
        #expect(StopReadingPlace.decide(
            readerPlace: nil, listening: Self.listening, listeningSavedAt: Self.later, reading: Self.readElsewhere,
            readingSavedAt: Self.earlier) == Self.listening)
        #expect(StopReadingPlace.decide(
            readerPlace: nil, listening: Self.listening, listeningSavedAt: nil, reading: nil, readingSavedAt: nil)
            == Self.listening)
    }

    @Test func aBookReadElsewhereSinceKeepsItsReadingPosition() {
        #expect(StopReadingPlace.decide(
            readerPlace: nil, listening: Self.listening, listeningSavedAt: Self.earlier, reading: Self.readElsewhere,
            readingSavedAt: Self.later) == nil)
    }

    @Test func theDiagnosticCodes() {
        #expect(ListeningStopPlace.allCases.map(\.diagnosticCode) == [1, 2, 3, 4])
    }
}

/// Remote commands while the open book has no listening position (decision 68, C9).
@Suite struct RemoteGateTests {
    static let all: [RemoteCommand] = [
        .play, .pause, .togglePlayPause, .stop, .nextTrack, .previousTrack, .seekForward(.began), .seekForward(.ended),
        .seekBackward(.began), .seekBackward(.ended), .changePlaybackRate(1.5),
    ]

    @Test func everyCommandIsCarriedOutForABookWithAListeningPosition() {
        for command in Self.all {
            #expect(RemoteGate.accepts(command, isPlaceholder: false), "\(command)")
        }
    }

    @Test func playsAndMovesAreIgnoredForAPlaceholder() {
        let ignored = Self.all.filter { !RemoteGate.accepts($0, isPlaceholder: true) }
        #expect(ignored == [
            .play, .togglePlayPause, .nextTrack, .previousTrack, .seekForward(.began), .seekForward(.ended),
            .seekBackward(.began), .seekBackward(.ended),
        ])
    }
}
