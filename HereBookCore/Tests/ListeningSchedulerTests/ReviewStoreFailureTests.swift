import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSConfig
import TTSControl
@testable import AudioStore
@testable import ListeningScheduler

/// Review probe: a disk that fills up while a whole response arrives. The network did its
/// part (200, every byte, no error): PLAN 6.7 "200, complete -> used". A local write
/// failure is not a response that "started, then dropped": it must not degrade the link
/// nor count for rules 3, 4 and 6, as the sink that cannot be opened at all does not
/// (`StoreFailureTests`). The ledger books what the store did not keep as lost (PLAN 6.6:
/// received is "sentences whose audio was kept"), and the store is held.
@Suite struct ReviewStoreFailureTests {
    /// A whole 200 of the audio fixture, in 4 chunks, into a store whose file system
    /// fails as `fault` says.
    static func wholeResponse(into fault: @escaping @Sendable (PosixFiles.Step) -> Int32?) async throws -> SchedulerHarness {
        var files = PosixFiles()
        files.fault = fault
        let harness = try SchedulerHarness(files: files)
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio, chunks: 4))
        return harness
    }

    /// The network's part was done: the gate settled it complete and the link is healthy.
    /// The ledger books what the store did not keep as lost, the store is held, and the
    /// voice's pace is not measured on what reached the store.
    static func expectLocalLoss(_ harness: SchedulerHarness, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let outcomes = harness.requestDiagnostics().map(\.outcome)
        #expect(outcomes == [.complete], "\(outcomes)", sourceLocation: sourceLocation)
        let link = await harness.link()
        #expect(link.state == .healthy, "state \(String(describing: link.state))", sourceLocation: sourceLocation)
        #expect(link.lostInLastHour == 0, "lost \(link.lostInLastHour)", sourceLocation: sourceLocation)
        let counted = BillableCounter.count(text: harness.requests[0].request.text, config: harness.requests[0].request.config)
        let kept = try harness.database.audioPieces.summaries(bookID: TestBook.id).filter { $0.state == .complete }
        let totals = try #require(await harness.scheduler.ledger(forKey: "fp-a")?.totals(), sourceLocation: sourceLocation)
        #expect(totals.committed + totals.lost == counted, "ledger \(totals)", sourceLocation: sourceLocation)
        #expect(
            totals.lost > 0 && kept.isEmpty == (totals.committed == 0), "ledger \(totals), kept \(kept.count)",
            sourceLocation: sourceLocation)
        #expect(await harness.scheduler.storeBlockedUntil != nil, sourceLocation: sourceLocation)
        #expect(link.outlook == .unavailable(.audioStoreUnavailable), sourceLocation: sourceLocation)
        #expect(await harness.scheduler.ledger(forKey: "fp-a")?.recentLosses().isEmpty == true, sourceLocation: sourceLocation)
        #expect(await harness.scheduler.measuredAudio.isEmpty, sourceLocation: sourceLocation)
    }

    /// The disk fills up from the second write on.
    @Test func aWriteFailureInTheMiddleOfAWholeResponseIsNoNetworkLoss() async throws {
        let writes = Mutex(0)
        let harness = try await Self.wholeResponse { step in
            guard step == .write else { return nil }
            return writes.withLock { count in
                count += 1
                return count >= 2 ? ENOSPC : nil
            }
        }
        defer { harness.removeFiles() }
        #expect(writes.withLock { $0 } >= 2)
        try await Self.expectLocalLoss(harness)
    }

    /// Decision 81 with a store that stops following the response while it arrives: a
    /// reader of the sink (as the analysis is) has every byte that reached the file and
    /// learns at once, where they end, that no more will come, while the network goes on
    /// delivering the answer. Nothing of it is kept or played; the network's part was done.
    @Test func aReaderHasWhatReachedTheFileAndLearnsThereThatNoMoreWillCome() async throws {
        let writes = Mutex(0)
        var files = PosixFiles()
        files.fault = { step in
            guard step == .write else { return nil }
            return writes.withLock { count in
                count += 1
                return count >= 2 ? ENOSPC : nil
            }
        }
        let harness = try SchedulerHarness(files: files)
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        let events = Responses.whole(Fixture.audio, chunks: 4)
        guard case .bytes(let first) = events[1] else { Issue.record("no bytes"); return }

        // The answer starts and its first chunk reaches the file; a reader waits after it.
        await harness.answer(0, with: Array(events.prefix(2)))
        let chapter = ChapterKey(bookID: TestBook.id, chapterIndex: 0)
        let reader = try #require(await harness.scheduler.flights.values.first?.sink?.bytes)
        let waiting = Task { try await reader.read(at: first.count, maxLength: 1_000) }
        // The second chunk does not reach it: the disk is full.
        await harness.answer(0, with: [events[2]])
        await #expect(throws: PieceReadError.broken) { try await waiting.value }
        #expect(try await reader.read(at: 0, maxLength: 1 << 20) == first)
        guard case .missing = await harness.scheduler.chapterAudio(for: chapter)?.source(forSentence: 0) else {
            Issue.record("audio of a response the store could not follow is playable")
            return
        }
        let left = FileManager.default.enumerator(atPath: harness.root.path)?.allObjects as? [String] ?? []
        #expect(!left.contains { $0.hasSuffix(".mp3") || $0.hasSuffix(".partial") }, "\(left)")

        // The network delivers the rest of the answer.
        await harness.answer(0, with: Array(events.dropFirst(3)))
        try await Self.expectLocalLoss(harness)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).isEmpty)
    }

    /// An index that refuses to end a sink (`PieceWriteError.index`, twice in a row): the
    /// store is held and the ledger books nothing as received. Once the index takes changes
    /// again, the store check ends the sink with nothing kept, lifts the hold, and the text
    /// is bought again (audit scheduler-5). The open sink used to keep its range "on its
    /// way" for the rest of the process.
    @Test func aSinkTheIndexWillNotEndIsEndedByTheStoreCheck() async throws {
        var instrumented: InstrumentedIndex?
        let harness = try SchedulerHarness { base in
            let index = InstrumentedIndex(base)
            instrumented = index
            return index
        }
        defer { harness.removeFiles() }
        let index = try #require(instrumented)
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        index.refusesChanges = true
        await harness.answer(0, with: Responses.whole(Fixture.audio, chunks: 4))
        #expect(await harness.scheduler.storeBlockedUntil != nil)
        let totals = try #require(await harness.scheduler.ledger(forKey: "fp-a")?.totals())
        #expect(totals.committed == 0 && totals.lost > 0, "\(totals)")
        #expect(await harness.scheduler.ledger(forKey: "fp-a")?.recentLosses().isEmpty == true)

        index.refusesChanges = false
        await harness.advance(by: SchedulerTuning.storeRetrySeconds + 1)
        #expect(await harness.scheduler.storeBlockedUntil == nil)
        #expect(harness.requests.dropFirst().contains { $0.request.text == harness.requests[0].request.text })
    }

    /// Every byte was written, and the file cannot be renamed to its final name (`finish`
    /// throws `io`).
    @Test func aWholeResponseTheStoreCannotEndIsNoNetworkLoss() async throws {
        let harness = try await Self.wholeResponse { $0 == .rename ? EIO : nil }
        defer { harness.removeFiles() }
        try await Self.expectLocalLoss(harness)
    }
}
