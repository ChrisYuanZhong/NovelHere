import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningScheduler

// How often the scheduler reads the piece index: what it read about a chapter is kept until
// that chapter's audio changes, and one read of a chapter's rows serves every voice.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct StoreReadTests {
    /// A harness whose store reads through an `InstrumentedIndex`.
    private static func instrumented() throws -> (SchedulerHarness, InstrumentedIndex) {
        var instrumented: InstrumentedIndex?
        let harness = try SchedulerHarness { base in
            let index = InstrumentedIndex(base)
            instrumented = index
            return index
        }
        return (harness, try #require(instrumented))
    }

    /// The index reads `body` makes, once everything before it has settled.
    private static func reads(
        _ index: InstrumentedIndex, _ body: () async -> Void
    ) async -> (records: Int, chapterSummaries: Int, bookSummaries: Int) {
        let before = index.counts
        await body()
        let after = index.counts
        return (
            after.chapterRecords - before.chapterRecords, after.chapterSummaries - before.chapterSummaries,
            after.bookSummaries - before.bookSummaries)
    }

    /// Audio stored in another book (a download's piece) leaves what was read about the
    /// playing book's chapters as it was: playback's `ChapterAudio`, its Play First
    /// fallbacks included, is answered without a read (audit scheduler-2). Every settled
    /// piece anywhere used to cost a whole-book read here.
    @Test func audioStoredElsewhereReadsNothingOfThisChapterAgain() async throws {
        let (harness, index) = try Self.instrumented()
        defer { harness.removeFiles() }
        try harness.addBook("other", chapters: TestBook.chapters(count: 1))
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.listen(.paused, at: 1)
        _ = await harness.scheduler.chapterAudio(for: chapterZero)
        let warm = await Self.reads(index) { _ = await harness.scheduler.chapterAudio(for: chapterZero) }
        #expect(warm.records == 0 && warm.chapterSummaries == 0 && warm.bookSummaries == 0, "\(warm)")

        // A download of the other book stores its pieces.
        let end = TextPosition(chapterIndex: 0, utf16Offset: 200)
        await harness.setDownload(harness.downloadDemand(end: end, book: "other"))
        var first = harness.requests.count
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 300)
        await harness.setDownload(nil)
        let stored = try harness.database.audioPieces.summaries(bookID: "other").filter { $0.state == .complete }
        try #require(!stored.isEmpty)

        let after = await Self.reads(index) { _ = await harness.scheduler.chapterAudio(for: chapterZero) }
        #expect(after.records == 0 && after.chapterSummaries == 0 && after.bookSummaries == 0, "\(after)")
    }

    /// With two voices, a chapter whose audio changed is read again in one read of its rows
    /// for both voices, plus the fallbacks' list of its stored voices (audit scheduler-10:
    /// coverage and exclusions were two reads per voice).
    @Test func aChangedChapterIsReadOnceForEveryVoice() async throws {
        let (harness, index) = try Self.instrumented()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.listen(.paused, at: 1)
        let voices = try #require(await harness.scheduler.chapterAudio(for: chapterZero)).voices
        try #require(voices.count == 2)

        let read = await Self.reads(index) {
            await harness.scheduler.audioChanged(in: chapterZero)
            _ = await harness.scheduler.chapterAudio(for: chapterZero)
        }
        #expect(read.records == 1 && read.chapterSummaries == 1 && read.bookSummaries == 0, "\(read)")
    }
}
