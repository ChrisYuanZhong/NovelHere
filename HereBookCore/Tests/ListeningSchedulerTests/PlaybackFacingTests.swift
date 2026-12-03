import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// What the coordinator reads: events, `ChapterAudio` (stored pieces only), the hand-off
// from the on-device voice, and what retention leaves.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct EventTests {
    /// `events()`: the latest `.link` and `.buffer` first, then everything after. The first
    /// `.audio` after a response began already has its piece stored (decision 83: nothing
    /// is announced while the response arrives).
    @Test func aNewReaderGetsTheLatestLinkAndBufferFirst() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        let stream = await harness.scheduler.events()
        var iterator = stream.makeAsyncIterator()
        guard case .link(let link) = await iterator.next(), case .buffer = await iterator.next() else {
            Issue.record("the stream does not start with the latest link and buffer")
            return
        }
        #expect(link.activeConfigID == "a")

        await harness.answer(0, with: Responses.whole(Fixture.audio, chunks: 4))
        while let event = await iterator.next() {
            guard case .audio(let audio) = event else { continue }
            #expect(audio.voices.first?.coverage.isCovered(0) == true)
            return
        }
        Issue.record("no audio event for the stored piece")
    }

    /// Decision 83: a response is playable only once its whole answer is stored. While it
    /// arrives its sentences are missing from the chapter's audio; when it ends the piece
    /// is in its voice's coverage under the sink's id.
    @Test func aResponseIsPlayableOnlyOnceItIsStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        let events = Responses.whole(Fixture.audio, chunks: 4)
        await harness.answer(0, with: Array(events.prefix(4)))
        let arriving = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        guard case .missing = arriving.source(forSentence: 0), case .missing = arriving.source(forSentence: 1) else {
            Issue.record("a response still arriving is playable")
            return
        }
        let pieceID = try #require(await harness.scheduler.flights.values.first?.sink?.pieceID)

        await harness.answer(0, with: Array(events.dropFirst(4)))
        let stored = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(stored.voices.first?.coverage.location(covering: 0)?.pieceID == pieceID)
        guard case .stored = stored.source(forSentence: 1) else {
            Issue.record("the stored piece is not playable")
            return
        }
        #expect(stored.revision > arriving.revision)
    }

    /// However many bytes come, nothing is announced while the response arrives; the piece
    /// is announced once, as soon as it is stored, before anything else of the request's
    /// end (no timer, no refresh).
    @Test func aResponseIsAnnouncedOnceWhenItIsStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        let announced = Mutex<[ChapterAudio]>([])
        let stream = await harness.scheduler.events()
        let reader = Task {
            for await event in stream {
                if case .audio(let audio) = event { announced.withLock { $0.append(audio) } }
            }
        }
        defer { reader.cancel() }
        func seen() async -> [ChapterAudio] {
            for _ in 0..<100 { await Task.yield() }
            return announced.withLock { $0 }
        }
        let before = await seen().count
        // About 97 s of audio in 60 chunks of more than a second each, all at one moment.
        let events = Responses.whole(Fixture.audio(copies: 6), chunks: 60)
        await harness.answer(0, with: Array(events.dropLast()))
        await harness.advance(by: 5)
        #expect(await seen().count == before)
        await harness.answer(0, with: Array(events.suffix(1)))
        let after = await seen()
        #expect(after.count >= before + 1)
        #expect(after.dropFirst(before).first?.voices.first?.coverage.isCovered(0) == true)
        #expect(await harness.scheduler.flights.isEmpty)
    }
}

@Suite struct HandoffTests {
    /// PLAN 6.7 hand-off: with the on-device voice speaking, the cloud piece starts at a
    /// sentence ahead of it, at most 80 characters; when the voice reaches that sentence
    /// before the audio arrives, the target is re-set once, further ahead.
    @Test func theHandOffPieceIsAimedAheadOfTheOnDeviceVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        func local(at sentence: Int) -> ListeningActivity {
            .localVoice(LocalVoicePlayhead(
                sentence: SentencePosition(chapterIndex: 0, sentenceIndex: sentence), remainingSeconds: 1,
                secondsPerCharacter: 0.2))
        }
        await harness.listen(local(at: 10), at: 10)
        await harness.advance(by: 0.6)
        let first = try #require(await harness.piece(of: 0))
        #expect(first.range.lowerBound > 10)
        #expect(harness.requests[0].request.text.count <= 80)

        // The voice reaches the target; the piece has not arrived.
        await harness.listen(local(at: first.range.lowerBound), at: first.range.lowerBound)
        await harness.answer(0, with: Responses.noAnswer())
        await harness.advance(by: 20)
        await harness.listen(local(at: first.range.lowerBound), at: first.range.lowerBound)
        await harness.advance(by: 1)
        let retarget = try #require(await harness.piece(of: 1))
        #expect(retarget.range.lowerBound > first.range.lowerBound)
    }
}

@Suite struct RetentionTests {
    /// PLAN 6.3: after pieces are stored, audio behind the playhead beyond the behind
    /// setting goes (here: none kept behind, no resume reserve).
    @Test func audioBehindThePlayheadIsEvictedAfterPiecesAreStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let settings = SchedulerSettings(buffer: BufferSettings(aheadMinutes: 2, behind: .audioMinutes(0), resumeReserveSeconds: 0))
        await harness.start(settings: settings)
        let sim = ListeningSimulation(harness: harness, rate: 1.5)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 30)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.voices.first?.coverage.isCovered(0) == true)
        await sim.seek(to: SentencePosition(chapterIndex: 0, sentenceIndex: 70))
        await sim.run(for: 90)
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.first?.coverage.isCovered(0) == false)
        #expect(sim.playhead.chapterIndex == 0 && sim.playhead.sentenceIndex > 70)
        #expect(audio.voices.first?.coverage.isCovered(sim.playhead.sentenceIndex) == true)
    }

    /// design-2 §1.8 (C3): audio of a superseded speed gets no ahead spare and goes first
    /// under the size cap; the current speed's audio ahead stays.
    @Test func audioOfASupersededSpeedGoesFirstUnderTheCap() async throws {
        let harness = try SchedulerHarness(chapters: TestBook.chapters(count: 2, repeats: 4))
        defer { harness.removeFiles() }
        let settings = SchedulerSettings(buffer: BufferSettings(
            aheadMinutes: 2, behind: .keepAll, sizeCapBytes: 300_000, resumeReserveSeconds: 0))
        await harness.start(settings: settings)
        let sim = ListeningSimulation(harness: harness)
        await sim.press()
        await sim.run(for: 20)
        func stored(rate: String?) throws -> Int {
            try harness.database.audioPieces.summaries(bookID: TestBook.id)
                .filter { $0.state == .complete && $0.fingerprint.serverRate == rate }.count
        }
        #expect(try stored(rate: nil) > 0)
        // The listener goes to 1.5×: the 1× audio is superseded.
        sim.rate = 1.5
        await sim.run(for: 90)
        #expect(try stored(rate: "1.50") > 0)
        #expect(try stored(rate: nil) == 0)
    }
}

/// design-2 §2.4: the scheduler's stages of the startup trace, measured from the trace's t0
/// on the same clock, each once; and F1 (§2.6): a Play or a retune is not debounced.
@Suite struct StartupTraceStageTests {
    private func stages(_ harness: SchedulerHarness) -> [StartupDiagnostic] {
        harness.diagnostics.events.compactMap { if case .startup(let stage) = $0 { stage } else { nil } }
    }

    private func demand(
        _ harness: SchedulerHarness, ramp: Ramp?, trace: DemandTrace?, at sentence: Int = 0, generation: UInt64 = 1
    ) -> ListeningDemand {
        ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: sentence),
            activity: .waitingForNetwork(since: harness.clock.now()), seekGeneration: generation, ramp: ramp, trace: trace)
    }

    @Test func aPlayRecordsEveryStageFromTheDemandToTheStoredPiece() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let t0 = harness.clock.now() - 0.05
        let trace = DemandTrace(id: 7, startedAt: t0)
        let start = SentencePosition(chapterIndex: 0, sentenceIndex: 0)
        await harness.scheduler.update(demand(harness, ramp: .start(anchor: start), trace: trace))
        await harness.settle()
        // F1: no debounce for a Play; the unproven link's check first, then the text.
        try #require(harness.requests.count == 1)
        #expect(harness.checks.count == 1)
        await harness.answer(0, with: [.responseStarted(ResponseHead(status: 200, contentType: "audio/mpeg")),
                                       .bytes(Fixture.audio.prefix(7_000))])
        let recorded = stages(harness)
        // Nothing is announced while the response arrives (decision 83).
        #expect(recorded.map(\.stage) == [
            .demandReceived, .debounceSkipped, .checkStarted, .checkFinished, .permitGranted, .requestSent,
            .responseStarted, .firstAudioByte,
        ])
        #expect(recorded.allSatisfy { $0.trace == 7 && $0.kind == .start })
        #expect(recorded.allSatisfy { $0.milliseconds == 50 })        // the manual clock did not move
        let sent = try #require(recorded.first { $0.stage == .requestSent })
        #expect(sent.characters == harness.requests[0].request.text.count)
        #expect(recorded.filter { $0.stage != .requestSent }.allSatisfy { $0.characters == nil })
        // More bytes and more demands of the same trace record nothing again.
        await harness.answer(0, with: [.bytes(Fixture.audio.dropFirst(7_000).prefix(7_000))])
        await harness.scheduler.update(demand(harness, ramp: .start(anchor: start), trace: trace))
        await harness.settle()
        #expect(stages(harness).count == recorded.count)
        // The whole answer is stored and announced: the last stage.
        await harness.answer(0, with: [
            .bytes(Fixture.audio.dropFirst(14_000)),
            .finished(SynthesisCompletion(
                report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: Fixture.audio.count),
                timing: Responses.timing(0, 0.5))),
        ])
        #expect(stages(harness).map(\.stage) == recorded.map(\.stage) + [.storedAnnounced])
    }

    /// A seek while listening is debounced: `debounceEnded` after the 0.6 s.
    @Test func aSeekRecordsTheEndOfItsDebounce() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let t0 = harness.clock.now()
        let target = SentencePosition(chapterIndex: 0, sentenceIndex: 30)
        await harness.scheduler.update(demand(harness, ramp: .seek(anchor: target), trace: DemandTrace(id: 3, startedAt: t0), at: 30))
        await harness.settle()
        #expect(harness.requests.isEmpty)
        await harness.advance(by: 0.6)
        let recorded = stages(harness)
        #expect(recorded.first?.stage == .demandReceived)
        #expect(!recorded.contains { $0.stage == .debounceSkipped })
        let ended = try #require(recorded.first { $0.stage == .debounceEnded })
        #expect(ended.milliseconds == 600)
        #expect(ended.kind == .seek)
        #expect(recorded.contains { $0.stage == .requestSent && $0.milliseconds == 600 })
    }

    /// `.start` and `.retune` give `debounceSkipped`; the gate's holds before the permit are
    /// listed with it.
    @Test func aRetuneSkipsTheDebounceAndListsTheGatesHolds() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .timedOut }
        await harness.start()
        let t0 = harness.clock.now()
        // The release restarts the sentence playing (decision 50): the ramp is anchored there.
        let anchor = SentencePosition(chapterIndex: 0, sentenceIndex: 4)
        var playing = demand(harness, ramp: .retune(anchor: anchor), trace: DemandTrace(id: 9, startedAt: t0), at: 4)
        playing.activity = .playing
        playing.rate = 1.5
        await harness.scheduler.update(playing)
        await harness.settle()
        // The check fails: the gate holds text until one passes.
        harness.probe.answer { _ in .passed }
        for _ in 0..<12 where harness.requests.isEmpty { await harness.advance(by: 1) }
        try #require(harness.requests.count == 1)
        let recorded = stages(harness)
        #expect(recorded.allSatisfy { $0.kind == .retune })
        #expect(recorded.prefix(2).map(\.stage) == [.demandReceived, .debounceSkipped])
        let granted = try #require(recorded.first { $0.stage == .permitGranted })
        #expect(!granted.waitedFor.isEmpty)
        #expect(granted.milliseconds >= 1000)
    }

    /// No trace in the demand: nothing is recorded. 30 s after t0 the recorder stops.
    @Test func withoutATraceOrAfterThirtySecondsNothingIsRecorded() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.scheduler.update(demand(harness, ramp: .start(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 0)), trace: nil))
        await harness.settle()
        #expect(harness.requests.count == 1)
        #expect(stages(harness).isEmpty)
        let old = DemandTrace(id: 11, startedAt: harness.clock.now() - 31)
        await harness.scheduler.update(demand(
            harness, ramp: .start(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 40)), trace: old, at: 40, generation: 2))
        await harness.advance(by: 1)
        #expect(stages(harness).isEmpty)
    }
}
