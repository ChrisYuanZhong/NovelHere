import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// Decision 118: while a reader shows a book with no listening position (never listened to,
/// stopped, or ended), every play of it starts where the reader's own Play would
/// (`setReaderPlayStart`), asked at the play; the book sits there, also after Stop, which
/// tells the reader the sentence it stopped at; the reading progress stays the reader's place
/// (`setReadingPlace`), which Stop and the end write.
@MainActor @Suite struct ReaderPlayStartTests {
    /// What the reader's start was asked, in order.
    @MainActor final class Asked {
        var stoppedAt: [TextPosition?] = []
    }

    private func twoChapters() -> Harness {
        Harness(chapters: [Fixture.chapter(0, paragraphs: [3, 3]), Fixture.chapter(1, paragraphs: [3, 3])])
    }

    /// The start of sentence `index` of chapter `chapter`.
    private func start(_ harness: Harness, _ chapter: Int, _ index: Int) async -> TextPosition {
        let prepared = await harness.chapter(chapter)
        return TextPosition(chapterIndex: chapter, utf16Offset: prepared.sentences[index].sentence.range.lowerBound)
    }

    /// The reader shows the book, its place at the start of chapter 1 (the top line), and its
    /// own Play would start at sentence 3 of chapter 1 (the follow line's).
    private func readerShowsTheBook(_ harness: Harness, asked: Asked = Asked(), answer: TextPosition?? = nil) async {
        let top = await start(harness, 1, 0)
        let follow = await start(harness, 1, 3)
        harness.coordinator.setReaderBook(Fixture.bookID)
        harness.coordinator.setReadingPlace(top, bookID: Fixture.bookID)
        let given = answer ?? follow
        harness.coordinator.setReaderPlayStart({ stoppedAt in
            asked.stoppedAt.append(stoppedAt)
            return given
        }, bookID: Fixture.bookID)
    }

    /// Every path to a play of such a book: the players' and Siri's Play or Pause, a play of
    /// the open book, Continue (opened at the reading progress) and Play Book (opened to
    /// resume), all at the reader's start, not at its top line.
    @Test func everyPlayOfTheShownBookStartsWhereTheReaderWould() async throws {
        let paths: [(String, (Harness) async throws -> Void)] = [
            ("toggle", { harness in
                try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
                await harness.settle()
                try await harness.coordinator.togglePlayPause()
            }),
            ("play", { harness in
                try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
                await harness.settle()
                try await harness.coordinator.play()
            }),
            ("Continue", { harness in
                try await harness.coordinator.open(bookID: Fixture.bookID, at: .readingProgress)
                try await harness.coordinator.play()
            }),
            ("Play Book", { harness in
                try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
                try await harness.coordinator.play()
            }),
        ]
        for (name, play) in paths {
            let harness = twoChapters()
            await harness.start()
            await readerShowsTheBook(harness)
            try await play(harness)
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(1, 3), "\(name)")
            #expect(harness.coordinator.snapshot.hasListeningPosition, "\(name)")
        }
    }

    /// Only the reader that shows the open book gives the start: closed, on another book, a
    /// start handed in for another book, or none given yet (no text shown), the play starts at
    /// the reader's place; a book with a listening position resumes it and asks nothing.
    @Test func theReaderStartNeedsTheReaderOnThatBook() async throws {
        let cases: [(String, (Harness, TextPosition) -> Void)] = [
            ("closed", { harness, _ in harness.coordinator.setReaderBook(nil) }),
            ("closed and back", { harness, _ in
                harness.coordinator.setReaderBook(nil)
                harness.coordinator.setReaderBook(Fixture.bookID)
            }),
            ("another book", { harness, _ in harness.coordinator.setReaderBook("another book") }),
            ("handed in for another book", { harness, other in
                harness.coordinator.setReaderBook("another book")
                harness.coordinator.setReaderPlayStart({ _ in other }, bookID: "another book")
            }),
        ]
        for (name, change) in cases {
            let harness = twoChapters()
            await harness.start()
            await readerShowsTheBook(harness)
            change(harness, await start(harness, 1, 4))
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            try await harness.coordinator.play()
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(1, 0), "\(name)")
        }

        // A reader going cannot hand in a start for its book once another one shows.
        do {
            let harness = twoChapters()
            await harness.start()
            await readerShowsTheBook(harness)
            harness.coordinator.setReaderBook("another book")
            let late = await start(harness, 1, 4)
            harness.coordinator.setReaderPlayStart({ _ in late }, bookID: Fixture.bookID)
            harness.coordinator.setReaderBook(Fixture.bookID)
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            try await harness.coordinator.play()
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(1, 0))
        }

        // The reader told again it shows the same book (the full player going away over the
        // reader opens it again, `AppModel.openReader`): its start stays.
        do {
            let harness = twoChapters()
            await harness.start()
            await readerShowsTheBook(harness)
            harness.coordinator.setReaderBook(Fixture.bookID)
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            try await harness.coordinator.play()
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(1, 3))
        }

        // No start given (the reader shows no text yet): the reader's place.
        do {
            let harness = twoChapters()
            await harness.start()
            await readerShowsTheBook(harness, answer: .some(nil))
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            try await harness.coordinator.play()
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(1, 0))
        }

        // A listening position: resumed, the reader's start never asked (decision 39).
        do {
            let harness = twoChapters()
            let stored = await start(harness, 0, 4)
            harness.positions.set(
                StoredListeningPosition(position: stored, chapterTextHash: (await harness.chapter(0)).textHash),
                bookID: Fixture.bookID)
            await harness.start()
            let asked = Asked()
            await readerShowsTheBook(harness, asked: asked)
            try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
            await harness.coordinator.placeAtReadingPlace()
            try await harness.coordinator.play()
            await harness.settle()
            #expect(harness.highlighted == harness.sentence(0, 4))
            #expect(asked.stoppedAt.isEmpty)
        }
    }

    /// The app's Stop of the shown book: the reader is told the sentence listening stopped at,
    /// and the book sits where the reader's Play would then start, which the players show; the
    /// reading progress written is the reader's place (its top line), never that start.
    @Test func theStoppedBookSitsWherePlayWillStartAndWritesTheReadersPlace() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(await start(harness, 1, 2)))
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        #expect(harness.highlighted == harness.sentence(1, 2))
        let asked = Asked()
        let top = await start(harness, 1, 0)
        let readerStart = await start(harness, 1, 4)
        await readerShowsTheBook(harness, asked: asked, answer: .some(readerStart))
        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: top, from: .fullPlayer)
        await harness.settle()
        await harness.coordinator.positionWriter.flushed()
        let stopped = await start(harness, 1, 2)
        #expect(asked.stoppedAt == [stopped])
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        #expect(harness.highlighted == harness.sentence(1, 4))
        #expect(harness.positions.clears.last?.reading?.position == top)
        #expect(harness.coordinator.readingPlace(of: Fixture.bookID) == top)

        // The next play starts there, told of no Stop.
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(asked.stoppedAt.last == .some(nil))
        #expect(harness.highlighted == harness.sentence(1, 4))
        #expect(harness.coordinator.readingPlace(of: Fixture.bookID) == top)
    }

    /// At each rest and band change (and before Where Am I reads) the open book sits where the
    /// reader's Play would start, so the players show it before the play; nothing is written.
    @Test func placeAtReadingPlaceSitsAtTheReaderStart() async throws {
        let harness = twoChapters()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        await harness.settle()
        await readerShowsTheBook(harness)
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
        let chapter = await harness.chapter(1)
        let range = chapter.sentences[3].sentence.range
        let text = String(decoding: Array(chapter.text.utf16)[range], as: UTF16.self)
        #expect(await harness.coordinator.currentSentenceText() == text)
        await harness.coordinator.positionWriter.flushed()
        #expect(harness.positions.saves.isEmpty)
    }

    /// The end of the shown book writes the reader's place as the reading progress (decision
    /// 91), not the start its Play would take, and keeps it the reader's place; a play after
    /// the end starts where the reader's Play would, not at the last sentence.
    @Test func theEndKeepsTheReadersPlace() async throws {
        let harness = twoChapters()
        await harness.store(chapter: 1, [0..<6])
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .text(await start(harness, 1, 5)))
        await harness.settle()
        _ = try await harness.coordinator.play()
        await harness.settle()
        await harness.play(item: 0)
        await readerShowsTheBook(harness)
        await harness.deliver(.finished(harness.queue[0].id))
        #expect(harness.coordinator.snapshot.state == .ended)
        await harness.coordinator.positionWriter.flushed()
        let top = await start(harness, 1, 0)
        #expect(harness.positions.clears.last?.reading?.position == top)
        #expect(harness.coordinator.readingPlace(of: Fixture.bookID) == top)
        // The players keep the finished last sentence.
        await harness.coordinator.placeAtReadingPlace()
        #expect(harness.highlighted == harness.sentence(1, 5))
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
    }

    /// Decision 121: the reader's start and the sentence Stop tells it are places of the
    /// STORED text, as every position that crosses into or out of the coordinator is. Under a
    /// text replacement that takes the chapter's first sentence away (every later sentence is
    /// then one earlier in the text shown), a start at the stored start of a sentence plays
    /// that sentence, not the one a shown offset of that size would name, and Stop hands the
    /// same stored place back.
    @Test func theReaderStartAndTheStoppedSentenceAreInTheStoredText() async throws {
        let harness = twoChapters()
        await harness.start()
        let old = await harness.chapter(1)
        func stored(_ index: Int) -> TextPosition {
            TextPosition(chapterIndex: 1, utf16Offset: old.sentences[index].storedRange.lowerBound)
        }
        harness.text.setRules(
            [
                ReplacementRule(
                    pattern: Fixture.sentence(1, 0), replacement: "", isRegex: false, scope: .displayAndTTS,
                    bookID: Fixture.bookID)
            ], bookID: Fixture.bookID)
        let asked = Asked()
        await readerShowsTheBook(harness, asked: asked, answer: .some(stored(4)))
        try await harness.coordinator.open(bookID: Fixture.bookID, at: .resume)
        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(harness.coordinator.snapshot.sentence?.storedRange == old.sentences[4].storedRange)
        #expect(harness.coordinator.snapshot.hasListeningPosition)

        await harness.coordinator.stopListening(bookID: Fixture.bookID, readerPlace: stored(1), from: .fullPlayer)
        await harness.settle()
        #expect(asked.stoppedAt.last == .some(stored(4)))
        #expect(harness.highlighted == harness.sentence(1, 3))
        #expect(!harness.coordinator.snapshot.hasListeningPosition)
    }
}
