import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Decision 91: one active listening progress. Every book keeps its own listening position,
/// but only the book listened to is active: a play or a chosen place makes it so; the app's
/// Stop, the end of the book and the book's deletion end it; opening a book to read, a pause
/// and the remote stop leave it. Only it is on the lock screen and takes remote plays.
@MainActor @Suite struct ActiveProgressTests {
    static let other = "other book"

    private func twoChapters() -> Harness {
        Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
    }

    private func addOther(_ harness: Harness) {
        harness.text.add(
            bookID: Self.other, metadata: BookMetadata(title: "另一本", author: nil, language: "zh-CN"),
            chapters: [Fixture.chapter(0, paragraphs: [3])])
    }

    /// Sentence `index` of chapter `chapter` as stored, with the chapter's real hash.
    private func stored(_ harness: Harness, _ chapter: Int, _ index: Int) async -> StoredListeningPosition {
        let prepared = await harness.chapter(chapter)
        return StoredListeningPosition(
            position: TextPosition(chapterIndex: chapter, utf16Offset: prepared.sentences[index].sentence.range.lowerBound),
            chapterTextHash: prepared.textHash)
    }

    private func written(_ harness: Harness) async -> String? {
        await harness.coordinator.positionWriter.flushed()
        return harness.positions.active
    }

    @Test func aPlayMakesTheBookActive() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(await written(harness) == Fixture.bookID)
        // Written once, not at every sentence.
        await harness.play(item: 0)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.activeWrites == [Fixture.bookID])
    }

    /// Opening a book only to resume it never makes it active, though it has a listening
    /// position of its own: it is not on the lock screen, and a car's play is ignored.
    @Test func aBookOpenedToReadIsNotActive() async throws {
        let harness = twoChapters()
        await harness.start()
        harness.positions.set(await stored(harness, 1, 2), bookID: Fixture.bookID)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(harness.nowPlaying.infos.isEmpty)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.coordinator.handle(.remoteCommand(.nextTrack))
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase != .playing)
        #expect(harness.highlighted == harness.sentence(1, 2))
        #expect(harness.lifecycleEvents.filter { $0 == .remoteCommandIgnored }.count == 2)
        // A remote stop keeps its position and does not make it active.
        await harness.coordinator.handle(.remoteCommand(.stop))
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(await written(harness) == nil)
        // The app's play resumes its own listening position and makes it active.
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 2))
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(!harness.nowPlaying.infos.isEmpty)
    }

    /// A place chosen (a chapter, Read from Here, the start) writes the listening position
    /// at once, and the book is the one listened to.
    @Test func aChosenPlaceMakesTheBookActive() async throws {
        for start in [OpenPosition.chapter(1), .text(TextPosition(chapterIndex: 0, utf16Offset: 0)), .bookStart] {
            let harness = twoChapters()
            await harness.start()
            try await harness.coordinator.open(bookID: Fixture.bookID, at: start)
            await harness.settle()
            #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID, "\(start)")
            #expect(await written(harness) == Fixture.bookID, "\(start)")
        }
    }

    /// The restored active progress (a relaunch) is on the lock screen and takes a remote
    /// play, as before.
    @Test func theRestoredActiveProgressTakesRemotePlays() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        harness.positions.set(await stored(harness, 0, 1), bookID: Fixture.bookID)
        await harness.coordinator.restoreActiveProgress(bookID: Fixture.bookID)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(!harness.nowPlaying.infos.isEmpty)
        // Restoring writes nothing.
        #expect(await written(harness) == nil)
        await harness.coordinator.handle(.remoteCommand(.play))
        await harness.settle()
        #expect(harness.coordinator.lifecycle.phase == .playing)
    }

    @Test func theAppsStopEndsIt() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: nil, from: .reader)
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(await written(harness) == nil)
        #expect(harness.positions.activeWrites == [Fixture.bookID, nil])
    }

    /// Stopping a book that is not the active one (a player's Stop of a book only opened to
    /// read; the facade clears another book's row) leaves the active progress alone.
    @Test func stoppingAnotherBookKeepsTheActiveProgress() async throws {
        let harness = twoChapters()
        addOther(harness)
        harness.positions.set(
            StoredListeningPosition(position: TextPosition(chapterIndex: 0, utf16Offset: 0), chapterTextHash: "h"),
            bookID: Self.other)
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.stopListening(bookID: Self.other, readerPlace: nil, from: .reader)
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(await written(harness) == Fixture.bookID)
    }

    /// A pause and the remote stop keep it (decision 68 keeps the listening position).
    @Test func aPauseAndTheRemoteStopKeepIt() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.pause()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        await harness.coordinator.handle(.remoteCommand(.stop))
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(await written(harness) == Fixture.bookID)
    }

    /// Opening another book to resume it (the reader's book, while none is active) does not
    /// end the active progress of the book let go; a play of it then replaces it.
    @Test func anotherBookPlayedReplacesIt() async throws {
        let harness = twoChapters()
        addOther(harness)
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.pause()
        try await harness.coordinator.open(bookID: Self.other, at: .resume)
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        // Read from Here in the other book.
        try await harness.coordinator.open(bookID: Self.other, at: .text(TextPosition(chapterIndex: 0, utf16Offset: 0)))
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Self.other)
        #expect(await written(harness) == Self.other)
        // The first book keeps its own listening position.
        #expect(harness.positions.listening[Fixture.bookID] != nil)
    }

    /// Deleting the active book ends it, also when it is not open.
    @Test func forgettingTheDeletedBookEndsIt() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.forgetActiveProgress(bookID: Self.other)
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        await harness.coordinator.forgetActiveProgress(bookID: Fixture.bookID)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(await written(harness) == nil)
    }

    /// `.readingProgress` (Audiobook Continue with none active): the reading progress,
    /// whatever listening position the book keeps; nothing is written before the play, which
    /// starts there and makes the book active.
    @Test func theReadingProgressOpensLikeABookWithNoListeningPosition() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        harness.positions.set(await stored(harness, 0, 1), bookID: Fixture.bookID)
        let reading = await stored(harness, 1, 2)
        harness.positions.setReading(reading.position, hash: reading.chapterTextHash, bookID: Fixture.bookID)
        let saves = harness.positions.saves.count
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .readingProgress)
        await harness.settle()
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.highlighted == harness.sentence(1, 2))
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.listening[Fixture.bookID] == reading)
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
    }

    /// A play of a book that is not the active one (it kept a listening position of its own)
    /// that fails leaves it off the lock screen, where its Play would be ignored; once audio
    /// starts it is the active one and shows there.
    @Test func aFailedPlayOfAnotherBookStaysOffTheLockScreen() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        harness.positions.set(await stored(harness, 0, 1), bookID: Fixture.bookID)
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        _ = try? await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(harness.nowPlaying.infos.isEmpty)
        harness.session.fail(with: nil)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(!harness.nowPlaying.infos.isEmpty)
    }

    /// The book that ended is no longer the active progress (decision 91), like a stopped
    /// one: a play starts at the reader's place in it, not at its last sentence, and makes it
    /// the active one again.
    @Test func aPlayAfterTheEndStartsAtTheReadersPlace() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(
            (await stored(harness, 1, 5)).position))
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        harness.coordinator.setReadingPlace((await stored(harness, 1, 2)).position, bookID: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 2))
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
    }

    /// Closing the book (a deletion, before the library deletes it) keeps its active
    /// progress, so a deletion that fails loses nothing; the book removed ends it.
    @Test func theBookRemovedEndsItNotItsClosing() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 0, [0..<6])
        await harness.start()
        _ = try await harness.openAndPlay(at: .bookStart)
        await harness.coordinator.closeBook()
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
        #expect(await written(harness) == Fixture.bookID)
        await harness.coordinator.handleTextChange(.bookRemoved(bookID: Fixture.bookID))
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        #expect(await written(harness) == nil)
    }

    /// A play after the end that fails leaves nothing to write: the book has no listening
    /// position, as after a Stop (decision 68), so neither opening another book nor a stop
    /// writes the reader's place it moved to, never heard.
    @Test func aFailedPlayAfterTheEndWritesNothing() async throws {
        let harness = twoChapters()
        addOther(harness)
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text((await stored(harness, 1, 5)).position))
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        await harness.coordinator.positionWriter.flushed()
        let saves = harness.positions.saves.count
        harness.coordinator.setReadingPlace((await stored(harness, 1, 2)).position, bookID: Fixture.bookID)
        harness.session.fail(with: .activationFailed(code: 561_017_449))
        _ = try? await harness.coordinator.play()
        await harness.settle()
        harness.session.fail(with: nil)
        await harness.coordinator.stop()
        try await harness.coordinator.open(bookID: Self.other, at: .resume)
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.count == saves)
        #expect(harness.positions.listening[Fixture.bookID] == nil)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
    }

    /// Reopened after its end (another book read, a relaunch), the book opens as a stopped
    /// one: at its reading progress, written where listening ended, with no listening
    /// position, so a play starts there or at the reader's place, not at the last sentence.
    @Test func theBookThatEndedReopensAsAStoppedOne() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text((await stored(harness, 1, 5)).position))
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await harness.deliver(.finished(harness.queue[0].id))
        await harness.relaunch()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.coordinator.snapshot.activeBookID == nil)
        // At the reading progress the end wrote (the memory store keeps no chapter hash for
        // it, so its chapter), not resuming the last sentence.
        #expect(harness.highlighted?.chapterIndex == 1)
        harness.coordinator.setReadingPlace((await stored(harness, 1, 1)).position, bookID: Fixture.bookID)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 1))
        #expect(harness.coordinator.snapshot.activeBookID == Fixture.bookID)
    }
}
