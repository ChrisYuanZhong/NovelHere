import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// Every request settled once with the gate, the limiter and the ledger (PLAN 6.5, 6.6), and
// what survives a relaunch: the loss record, link memory, a config's first success.

@Suite struct SettlementTests {
    /// Over a link that answers every way PLAN 6.7's table lists, each token is settled
    /// exactly once, nothing stays reserved or in flight, and the ledger's figures are the
    /// gate's.
    @Test func everyTokenIsSettledOnceAndTheLedgerAgreesWithTheGate() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4))
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let endings: [ListeningSimulation.Answer] = [.whole, .cut(share: 0.6), .whole, .status(503), .noAnswer, .whole, .status(429)]
        sim.answer = { index, _, _ in endings[index % endings.count] }
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 240)
        sim.answer = { _, _, _ in .whole }
        await sim.run(for: 30)

        let settled = harness.requestDiagnostics()
        #expect(harness.requests.count >= endings.count)
        #expect(settled.count == harness.requests.count)
        #expect(await harness.scheduler.flights.isEmpty)
        #expect(await harness.scheduler.gate.textsInFlight.isEmpty)
        let ledger = try #require(await harness.scheduler.ledger(forKey: "fp-a"))
        let totals = await ledger.totals()
        #expect(totals.pending == 0)
        #expect(totals.committed == settled.reduce(0) { $0 + $1.receivedCounted })
        #expect(totals.lost == settled.reduce(0) { $0 + $1.lostCounted })
        let reserved = settled.reduce(0) { $0 + $1.reservedCounted }
        #expect(reserved == sim.sent.reduce(0) { $0 + $1.counted })
        #expect(totals.committed + totals.lost <= reserved)
        #expect(Set(settled.map(\.outcome)).isSuperset(of: [.complete, .startedThenDropped, .httpStatus, .possiblySent]))
        let limiter = try #require(await harness.scheduler.keys["fp-a"]?.limiter)
        #expect(limiter.usage().inFlight.values.allSatisfy { $0 == 0 })
        #expect(sim.mostStartsInAnyMinute <= 18)
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// The config's first complete answer is recorded, once; a config that worked before
    /// is not recorded again.
    @Test func theFirstSuccessOfAConfigIsRecordedOnce() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var proven = Configs.b
        proven.hasSucceededBefore = true
        await harness.start([Configs.a])
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 30)
        #expect(sim.sent.count > 2)
        #expect(harness.successes.recorded == ["a"])

        await harness.scheduler.setConfigs([proven])
        await sim.run(for: 120)
        #expect(sim.sent.contains { $0.configID == "b" })
        #expect(harness.successes.recorded == ["a"])
    }
}

@Suite struct RelaunchTests {
    /// PLAN 6.6: the loss record, each host's gap level and size ceiling survive a restart:
    /// a re-created scheduler starts the host degraded, with the gap still running.
    @Test func linkMemoryAndTheLossRecordSurviveARecreatedScheduler() async throws {
        let first = try SchedulerHarness()
        defer { first.removeFiles() }
        await first.start()
        await first.listen(.waitingForNetwork(since: first.clock.now()), at: 0, rate: 1.5)
        await first.advance(by: 0.6)
        await first.answer(0, with: Responses.noAnswer())
        let lostAt = first.clock.now()
        let lost = try #require(first.requestDiagnostics().first?.lostCounted)
        #expect(lost > 0)
        let saved = try #require(try first.database.linkMemory.loadLinkMemory())
        #expect(saved.links.map(\.lossLevel) == [1])

        first.clock.advance(by: 5)
        first.dates.advance(by: 5)
        let second = try SchedulerHarness(sharing: first)
        await second.start()
        let gate = await second.scheduler.gate
        #expect(gate.lostInWindow(now: second.clock.now()) == lost)
        #expect(gate.linkMemory(now: second.clock.now()).map(\.lossLevel) == [1])
        #expect(gate.state(for: "a", now: second.clock.now()) == .degraded)
        #expect(await second.link().lostInLastHour == lost)

        await second.listen(.waitingForNetwork(since: second.clock.now()), at: 0, rate: 1.5)
        for _ in 0..<20 { await second.advance(by: 1) }
        let resent = try #require(second.requests.first)
        #expect(resent.at >= lostAt + 15 - 1e-9)                 // the remembered 15 s gap
        #expect(resent.request.text.count <= 80)
        #expect(second.checks.contains { $0.at <= resent.at && $0.passed })
    }
}

@Suite struct LeftoverTests {
    /// A response that was arriving when the process was killed, handed back by the next
    /// launch's reconciliation.
    ///
    /// - Parameter reserved: counted characters the killed process had reserved for the
    ///   request with key "fp-a"'s ledger (pending when it died); nothing when nil.
    private func leftover(
        bytes: Data, hashOverride: Bool = false, reserved: Int? = nil
    ) async throws -> (SchedulerHarness, SchedulerHarness) {
        let first = try SchedulerHarness()
        if let reserved {
            let ledger = UsageLedger(
                keyFingerprint: "fp-a", store: first.database.usage, clock: first.clock, currentDate: { first.dates.now() })
            _ = await ledger.reserve(billable: reserved)
        }
        let sentences = try await first.sentences()
        let entries = sentences[0..<2].map {
            StoredPiece.SentenceEntry(utf16Range: $0.sentence.range, hash: hashOverride ? SentenceHash(ttsText: "另一句话。") : $0.hash!)
        }
        let planned = StoredPiece(
            bookID: TestBook.id, chapterIndex: 0, utf16Range: sentences[0].sentence.range.lowerBound..<sentences[1].sentence.range.upperBound,
            sentences: entries, fingerprint: Configs.azureA.fingerprint, duration: 0, byteCount: 0, createdAt: first.dates.now())
        let sink = try await first.store.openSink(for: planned)
        try await sink.append(bytes)
        // The process dies here: the sink is never ended.
        let second = try SchedulerHarness(sharing: first)
        await second.start()
        return (first, second)
    }

    @Test func aWholeLeftoverIsKeptWithEverySentence() async throws {
        let (first, second) = try await leftover(bytes: Fixture.audio)
        defer { first.removeFiles() }
        let leftovers = try await second.store.reconcile().leftovers
        #expect(leftovers.count == 1)
        let report = await second.scheduler.salvageLeftovers(leftovers)
        #expect(report == LeftoverSalvageReport(kept: 1))
        let audio = try #require(await second.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(audio.voices.first?.coverage.location(covering: 0)?.runLength == 2)
        #expect(try await second.store.reconcile().leftovers.isEmpty)
    }

    @Test func aCutLeftoverKeepsItsConfirmedSentencesOnly() async throws {
        let (first, second) = try await leftover(bytes: Fixture.audio.prefix(14 * 6000))
        defer { first.removeFiles() }
        let report = await second.scheduler.salvageLeftovers(try await second.store.reconcile().leftovers)
        #expect(report == LeftoverSalvageReport(kept: 1))
        let audio = try #require(await second.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(audio.voices.first?.coverage.isCovered(0) == true)
        #expect(audio.voices.first?.coverage.isCovered(1) == false)
    }

    /// The counted characters of the piece the leftover was planned as, from `count` of its
    /// first sentences, as the request carried them.
    private func counted(sentences count: Int, of harness: SchedulerHarness) async throws -> Int {
        let sentences = try await harness.sentences()
        let piece = try #require(PiecePlanner(sentences: sentences, requestSize: RequestSize.range.upperBound)
            .firstPiece(in: 0..<count, maxCharacters: RequestSize.range.upperBound, prefersParagraphEnd: false))
        return BillableCounter.count(text: piece.ttsText, config: Configs.azureA)
    }

    /// PLAN 6.6: received is "sentences whose audio was kept". The relaunch books the
    /// killed request as lost; what the salvage keeps moves back to committed, and out of
    /// the loss record the next relaunch reads.
    @Test(arguments: [true, false])
    func whatASalvageKeepsIsReceivedNotLost(whole: Bool) async throws {
        let reserved = try await counted(sentences: 2, of: try SchedulerHarness())
        let bytes = whole ? Fixture.audio : Fixture.audio.prefix(14 * 6000)
        let (first, second) = try await leftover(bytes: bytes, reserved: reserved)
        defer { first.removeFiles() }
        let ledger = try #require(await second.scheduler.ledger(forKey: "fp-a"))
        #expect(await ledger.totals() == UsageTotals(lost: reserved))

        let report = await second.scheduler.salvageLeftovers(try await second.store.reconcile().leftovers)
        #expect(report == LeftoverSalvageReport(kept: 1))
        let kept = try await counted(sentences: whole ? 2 : 1, of: second)
        #expect(await ledger.totals() == UsageTotals(committed: kept, lost: reserved - kept))
        #expect(await ledger.recentLosses().map(\.counted).reduce(0, +) == reserved - kept)
        let stored = try second.database.usage.loadLossRecord(keyFingerprint: "fp-a").map(\.counted).reduce(0, +)
        #expect(stored == reserved - kept)
    }

    @Test func aLeftoverWhoseTextChangedIsDiscarded() async throws {
        let (first, second) = try await leftover(bytes: Fixture.audio, hashOverride: true)
        defer { first.removeFiles() }
        let report = await second.scheduler.salvageLeftovers(try await second.store.reconcile().leftovers)
        #expect(report == LeftoverSalvageReport(discarded: 1))
        let audio = try #require(await second.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(audio.voices.first?.coverage.isCovered(0) == false)
    }
}
