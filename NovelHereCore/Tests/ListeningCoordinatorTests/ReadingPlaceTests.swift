import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// requests-5 decisions 38 and 39: a book never listened to starts where the reader is,
/// from any play; a book with a listening position always resumes it, wherever the reader is.
@MainActor @Suite struct ReadingPlaceTests {
    private func storeListeningPosition(_ harness: Harness, chapter: Int, sentence: Int) async {
        let prepared = await harness.chapter(chapter)
        harness.positions.set(
            StoredListeningPosition(
                position: TextPosition(chapterIndex: chapter, utf16Offset: prepared.sentences[sentence].sentence.range.lowerBound),
                chapterTextHash: prepared.textHash),
            bookID: Fixture.bookID)
    }

    private func twoChapters() -> Harness {
        Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
    }

    /// Opened to resume with nothing stored: no listening position, though the snapshot
    /// names the book's first sentence. Every explicit start, and a stored position, is one.
    @Test func theSnapshotSaysWhetherTheBookHasAListeningPosition() async throws {
        let harness = twoChapters()
        await harness.start()
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.highlighted == harness.sentence(0, 0))

        for start in [OpenPosition.chapter(1), .bookStart, .chapterStart, .text(TextPosition(chapterIndex: 1, utf16Offset: 3))] {
            let other = twoChapters()
            await other.start()
            try await other.coordinator.open(bookID: Fixture.bookID, at: start)
            #expect(other.coordinator.snapshot.hasListeningPosition, "\(start)")
        }

        let stored = twoChapters()
        await storeListeningPosition(stored, chapter: 1, sentence: 2)
        await stored.start()
        try await stored.coordinator.open(bookID: Fixture.bookID, at: .resume)
        #expect(stored.coordinator.snapshot.hasListeningPosition)
        #expect(stored.highlighted == stored.sentence(1, 2))
    }

    /// Decision 38: with no listening position, play (here the lock screen's or a player's,
    /// which call the same command) starts at the sentence that holds the reader's place,
    /// and from then on the book has one.
    @Test func aBookNeverListenedToStartsWhereTheReaderIs() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        let chapter = await harness.chapter(1)
        let place = TextPosition(chapterIndex: 1, utf16Offset: chapter.sentences[3].sentence.range.lowerBound + 2)
        harness.coordinator.setReadingPlace(place, bookID: Fixture.bookID)
        try await harness.coordinator.togglePlayPause()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.last?.position.chapterIndex == 1)

        // Paused, the reader moves on: play resumes where listening stopped (decision 39).
        await harness.coordinator.pause()
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 0), bookID: Fixture.bookID)
        try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
    }

    /// Decision 39: a stored listening position is resumed wherever the reader is.
    @Test func aListeningPositionIsResumedWhereverTheReaderIs() async throws {
        let harness = twoChapters()
        await storeListeningPosition(harness, chapter: 0, sentence: 4)
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 5), bookID: Fixture.bookID)
        try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 4))
    }

    /// A place in another book is not used.
    @Test func aPlaceInAnotherBookIsIgnored() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.coordinator.setReadingPlace(TextPosition(chapterIndex: 1, utf16Offset: 5), bookID: "another book")
        try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(0, 0))
    }
}
