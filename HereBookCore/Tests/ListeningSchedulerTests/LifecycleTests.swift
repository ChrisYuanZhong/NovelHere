import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// What changes around the scheduler: a book that is being deleted, rules that change the
// spoken text, a store that cannot take audio, Low Data Mode; and what the log is told.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct ForgetBookTests {
    /// `forgetBook`: nothing new is planned for the book; the response still arriving is
    /// received to its end and settled.
    @Test func aForgottenBookGetsNoNewRequestAndItsResponseStillSettles() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.scheduler.forgetBook(TestBook.id)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        await harness.advance(by: 30)
        #expect(harness.requests.count == 1)
        #expect(harness.requestDiagnostics().map(\.outcome) == [.complete])

        // Named again by an update, it is planned again.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 30, generation: 2, rate: 1.5)
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2)
    }
}

@Suite struct TextChangeTests {
    /// A replacement rule that changes a sentence's TTS text frees it (coverage is by the
    /// TTS-text hash), and the scheduler, told by `BookTextSource.changes()`, buys it anew.
    @Test func aRuleChangeThatChangesTheSpokenTextBuysItAgain() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.voices.first?.coverage.isCovered(0) == true)

        harness.text.setRules([ReplacementRule(pattern: "深冬", replacement: "冬天", scope: .ttsOnly)], bookID: TestBook.id)
        await harness.settle()
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.voices.first?.coverage.isCovered(0) == false)
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, generation: 2, rate: 1.5)
        // The same seek target as before: a piece after its first one, paced (~4.3 s).
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.text.contains("冬天"))
    }
}

@Suite struct StoreFailureTests {
    /// A store whose audio directory cannot be made (here: a file is in its place).
    static func harnessWithABrokenStore() async throws -> (SchedulerHarness, URL) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hb-scheduler-file-\(UUID().uuidString)")
        try Data("not a directory".utf8).write(to: file)
        let harness = try SchedulerHarness(audioRoot: file)
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        return (harness, file)
    }

    /// PieceSink: a sink that cannot be opened does not stop the request, which is
    /// received to its end and settled: by the transport with the gate (the link is
    /// fine), as lost with the ledger (PLAN 6.6: nothing was kept). No further text is
    /// bought while the store cannot take a piece, however long playback wants audio; a
    /// store check that costs nothing runs once a minute and lets text go once it passes.
    @Test func noTextIsBoughtUntilTheStoreTakesAPieceAgain() async throws {
        let (harness, file) = try await Self.harnessWithABrokenStore()
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(harness.requestDiagnostics().map(\.outcome) == [.complete])
        let counted = BillableCounter.count(text: harness.requests[0].request.text, config: harness.requests[0].request.config)
        #expect(await harness.scheduler.ledger(forKey: "fp-a")?.totals() == UsageTotals(lost: counted))
        #expect(await harness.link().state == .healthy)
        #expect(await harness.link().lostInLastHour == 0)
        // Playback is told nothing will come (the on-device voice speaks at once), and why.
        #expect(await harness.link().outlook == .unavailable(.audioStoreUnavailable))
        // Lost to the user, but not the link's loss: nothing for rule 6 after a restart.
        #expect(await harness.scheduler.ledger(forKey: "fp-a")?.recentLosses().isEmpty == true)

        for _ in 0..<60 { await harness.advance(by: 10) }
        #expect(harness.requests.count == 1)
        await harness.trigger(.playbackCommand(startsPlayback: true))
        #expect(harness.requests.count == 1)
        #expect(await harness.link().outlook == .unavailable(.audioStoreUnavailable))

        try FileManager.default.removeItem(at: file)
        await harness.advance(by: SchedulerTuning.storeRetrySeconds)
        #expect(harness.requests.count == 2)
        #expect(await harness.link().outlook == .expected)
    }

    /// A play command or the retry tap checks a held store at once.
    @Test(arguments: [SchedulerTrigger.playbackCommand(startsPlayback: true), .retryTap])
    func aTriggerChecksAHeldStoreAtOnce(_ trigger: SchedulerTrigger) async throws {
        let (harness, file) = try await Self.harnessWithABrokenStore()
        defer { try? FileManager.default.removeItem(at: file) }
        await harness.advance(by: 5)
        try FileManager.default.removeItem(at: file)
        await harness.trigger(trigger)
        #expect(harness.requests.count == 2)
    }

    /// Deleting a book may free the space the store lacked: a held store is checked at once.
    @Test func aDeletedBookChecksAHeldStoreAtOnce() async throws {
        let (harness, file) = try await Self.harnessWithABrokenStore()
        defer { try? FileManager.default.removeItem(at: file) }
        let other = "0f3b6c1d-2a4e-4b8f-9c7d-5e6f7a8b9c0d"
        try harness.addBook(other, chapters: TestBook.chapters(count: 1, repeats: 1))
        await harness.advance(by: 5)
        try FileManager.default.removeItem(at: file)
        try await harness.deleteBook(other)
        #expect(harness.requests.count == 2)
    }
}

@Suite struct LowDataModeTests {
    /// PLAN 6.3: Low Data Mode limits the ahead buffer to 5 minutes.
    @Test func lowDataModeHoldsTheBufferToFiveMinutes() async throws {
        var constrained = NetworkPathReport.wifi
        constrained.isConstrained = true
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 4, repeats: 4), path: constrained)
        defer { harness.removeFiles() }
        await harness.start(settings: SchedulerSettings(downloadsOnWiFiOnly: false))
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 150)
        let level = await harness.scheduler.lastBuffer
        #expect(level.settingAheadSeconds == 300)
        #expect(level.storedAheadSeconds <= 360)
    }
}

@Suite struct DiagnosticsTests {
    /// PLAN 12's log: requests, checks, path reports and state changes; no text.
    @Test func requestsChecksPathsAndStateChangesAreLogged() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        await harness.answer(0, with: Responses.noAnswer())
        await harness.report(.cellular)
        let kinds = Set(harness.diagnostics.events.map(\.kind))
        #expect(kinds.isSuperset(of: [.request, .check, .networkPath, .cloudState]))
        let states = harness.diagnostics.events.compactMap { if case .cloudState(let state) = $0 { state } else { nil } }
        #expect(states.contains { $0.from == .healthy && $0.to == .degraded })
        let encoded = try JSONEncoder().encode(harness.diagnostics.events)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("深冬"))
    }
}

@Suite struct PrimaryVoiceTests {
    /// `VoicePreference.primaryCloud`: back to the top of the list from a held lower choice.
    /// Since requests-6 §3.2 what the lower voice stored is the Short-term Buffer, not
    /// Current: under the default order the higher voice buys from the playhead (it is
    /// heard at once); with the buffer ranked above Current its first piece is aimed after
    /// what the lower one stored, as PLAN 6.7 had it (a piece of the lower one still on its
    /// way at the change does not count: it is not stored yet).
    @Test(arguments: [false, true])
    func thePrimaryVoiceIsTheTopAgain(bufferFirst: Bool) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let order = bufferFirst ? PlayFirstOrder([.buffer, .current, .downloads]) : .default
        await harness.start([Configs.a, Configs.b], settings: SchedulerSettings(playFirstOrder: order))
        let sim = ListeningSimulation(harness: harness, rate: 1.5)
        sim.voice = .nextCloud
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 40)
        let lower = sim.sent.filter { $0.configID == "b" }
        #expect(!lower.isEmpty && lower.count == sim.sent.count)
        // What the lower voice has stored when the choice changes (a piece still on its way
        // is not in the buffer yet).
        let arriving = Set(await harness.scheduler.flights.values.map(\.requestID))
        let stored = lower.filter { !arriving.contains(harness.requests[$0.index].request.id) }

        sim.voice = .primaryCloud
        await sim.run(for: 40)
        #expect(await harness.link().activeConfigID == "a")
        let higher = sim.sent.filter { $0.configID == "a" }
        #expect(!higher.isEmpty)
        let bought = Set(stored.flatMap { record in record.range.map { Array($0) } ?? [] })
        let disjoint = higher.allSatisfy { record in
            record.chapter != 0 || record.range.map { bought.isDisjoint(with: $0) } == true
        }
        if bufferFirst {
            #expect(disjoint, "the buffer plays first: nothing it covers is bought again")
        } else {
            #expect(!disjoint, "the higher voice is bought from the playhead, inside the lower one's range")
        }
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }
}
