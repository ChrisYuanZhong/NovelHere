import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// How a response ends, through the real store and the real analysis of real Azure audio
// (PLAN 6.7 "What an attempt costs", rule 5).

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

/// A cold start at 1x at sentence 0 with a first request size of 80 (design-2 §2.1): the
/// first piece is exactly the fixture's two sentences (80 characters), the text its 1x
/// audio speaks.
private func coldStartOnTheFixturesParagraph(_ harness: SchedulerHarness, configs: [SchedulerConfig] = [Configs.a]) async {
    await harness.start(configs.map { Configs.withFirstRequestSize(80, $0) })
    await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
    await harness.advance(by: 0.6)
}

@Suite struct CutResponseTests {
    /// Rule 5 after a mid-transfer drop (decision 81): nothing of the received part is kept,
    /// though 14 s of the answer arrived with the pause after its first sentence, and the
    /// piece is asked for again from its first sentence, under rule 3.
    @Test func aCutResponseKeepsNothingAndIsRequestedAgainFromItsFirstSentence() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        #expect(await harness.piece(of: 0)?.range == 0..<2)
        let reserved = harness.requests[0].request.text
        // 14 s of the 16.2 s answer: past the pause after the first sentence (12.72-13.44 s).
        await harness.answer(0, with: Responses.cut(Fixture.audio.prefix(14 * 6000)))

        let audio = await harness.scheduler.chapterAudio(for: chapterZero)
        for sentence in 0..<2 {
            #expect(audio.map { if case .missing = $0.source(forSentence: sentence) { true } else { false } } == true)
        }
        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .startedThenDropped)
        #expect(settled.reservedCounted == BillableCounter.count(text: reserved, config: Configs.azureA))
        #expect(settled.receivedCounted == 0)
        #expect(settled.lostCounted == settled.reservedCounted)

        // Rule 4: a loss at the smallest size opens a 15 s gap; then a check and the piece
        // again.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 14)
        #expect(harness.requests.count == 1)
        await harness.advance(by: 6)
        try #require(harness.requests.count == 2)
        // Rule 3: at most 80 characters, starting at the first sentence of the cut piece.
        let sentences = try await harness.sentences()
        let retry = try #require(await harness.piece(of: 1))
        #expect(retry.range.lowerBound == 0)
        #expect(harness.requests[1].request.text.hasPrefix(sentences[0].ttsText))
        #expect(harness.requests[1].request.text.count <= 80)
        let check = try #require(harness.checks.last)
        #expect(check.at > harness.requests[0].at && check.at <= harness.requests[1].at)
    }
}

@Suite struct WholeResponseSnapshotTests {
    /// Decision 81: playback takes a piece it plays that a snapshot lists neither as
    /// arriving nor as stored for one nothing of was kept, and says the sentence it was in
    /// again. A piece that ends whole is in every snapshot, whenever the snapshot was begun
    /// and finished: here four tasks ask for one after another while the last bytes and the
    /// clean end are handled (with the arriving pieces read after the stored ones, one
    /// snapshot of each task left it out, every run).
    @Test func aPieceThatEndsWholeIsInEverySnapshot() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        let events = Responses.whole(Fixture.audio, chunks: 4)
        try #require(events.count == 6)
        await harness.answer(0, with: Array(events.prefix(4)))
        let scheduler = harness.scheduler
        let pieceID = try #require(await scheduler.chapterAudio(for: chapterZero)?.arriving.first?.pieceID)

        let handled = HandledFlag()
        let askers = (0..<4).map { _ in
            Task { () -> (taken: Int, leftOut: Int) in
                var taken = 0
                var leftOut = 0
                while !handled.isSet {
                    guard let audio = await scheduler.chapterAudio(for: chapterZero) else { continue }
                    taken += 1
                    if !audio.lists(pieceID) { leftOut += 1 }
                }
                return (taken, leftOut)
            }
        }
        await harness.answer(0, with: Array(events.suffix(2)))
        handled.set()
        var taken = 0
        var leftOut = 0
        for asker in askers {
            let counts = await asker.value
            taken += counts.taken
            leftOut += counts.leftOut
        }
        #expect(taken > 0)
        #expect(leftOut == 0)
        let after = try #require(await scheduler.chapterAudio(for: chapterZero))
        #expect(after.arriving.isEmpty)
        #expect(after.voices.contains { $0.coverage.pieces.contains { $0.id == pieceID } })
    }
}

/// Set once the end of the response has been handled: the tasks asking for snapshots stop.
private final class HandledFlag: Sendable {
    private let value = Atomic(false)

    var isSet: Bool { value.load(ordering: .acquiring) }

    func set() {
        value.store(true, ordering: .releasing)
    }
}

private extension ChapterAudio {
    /// Whether the piece is listed as arriving or as stored.
    func lists(_ pieceID: UUID) -> Bool {
        arriving.contains { $0.pieceID == pieceID }
            || voices.contains { $0.coverage.pieces.contains { $0.id == pieceID } }
    }
}

@Suite struct SilentResponseTests {
    /// Decision 81: an answer whose transfer ended clean is played whatever it sounds like.
    /// Five frames of silence (0.12 s), which builds before it booked as a loss and gave to
    /// the on-device voice for good, are stored and played in the cloud voice, and their
    /// text is not bought again.
    @Test func aSilentShortAnswerIsStoredAndPlayed() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        await harness.answer(0, with: Responses.whole(Fixture.silence, chunks: 1))

        let settled = try #require(harness.requestDiagnostics().first)
        #expect(settled.outcome == .complete)
        #expect(settled.lostCounted == 0)
        #expect(settled.audio?.check == .valid)
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.localOnly == [])
        guard case .stored = audio.source(forSentence: 1) else {
            Issue.record("the silent answer was not stored")
            return
        }

        let sim = ListeningSimulation(harness: harness)
        await sim.run(for: 60)
        #expect(sim.sent.count > 1)
        #expect(sim.sent.allSatisfy { ($0.range?.lowerBound ?? 0) >= 2 })
    }

    /// An answer that is not audio twice, on a config that has worked: the on-device voice
    /// reads the range, never the next server voice (owner, 2026-12-08: that is only for a
    /// voice set up wrong or out of service by its own word).
    @Test func aRangeAnsweredTwiceWithNoAudioIsLeftToTheOnDeviceVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var a = Configs.a
        a.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [a, Configs.b])
        await harness.answer(0, with: Responses.whole(Data(), chunks: 1))
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.configID(forHost: harness.requests[1].request.session.host) == "a")
        await harness.answer(1, with: Responses.whole(Data(), chunks: 1))
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 4)
        #expect(harness.requests.dropFirst(2).allSatisfy { $0.request.text != harness.requests[0].request.text })
        #expect(harness.requests.allSatisfy { harness.configID(forHost: $0.request.session.host) == "a" })
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.localOnly == [0..<2])
        #expect(await harness.link().activeConfigID == "a")
        #expect(harness.requestDiagnostics().prefix(2).map(\.outcome) == [.invalidAudio, .invalidAudio])
    }
}

@Suite struct RejectedPieceTests {
    /// A 400 (the server rejects the voice or the model) is the voice's settings (owner,
    /// 2026-12-08): "Voice settings error" at the first one, the identical request is never
    /// sent again, and the next server voice takes the range. Nothing is written to the
    /// store: the fault is not the text's.
    @Test(arguments: [400, 415])
    func a400Or415MovesToTheNextVoiceAtOnce(status: Int) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var a = Configs.a
        a.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [a, Configs.b])
        await harness.answer(0, with: Responses.status(status))
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 5)
        let link = await harness.link()
        #expect(link.configs.first { $0.configID == "a" }?.state == .configError)
        #expect(link.activeConfigID == "b")
        let later = harness.requests.dropFirst()
        try #require(!later.isEmpty)
        #expect(later.allSatisfy { harness.configID(forHost: $0.request.session.host) == "b" })
        #expect(await harness.piece(of: 1)?.range.lowerBound == 0)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).allSatisfy { $0.state != .unusable })
    }

    /// An undocumented status (a 404, or a redirect from a front door during an incident)
    /// on a config that has worked is the provider's trouble, which may pass: asked once
    /// more, then the on-device voice reads the range for this process only, and nothing
    /// is written to the store, so a later launch asks the voice again.
    @Test func anUndocumentedStatusTwiceIsNotWrittenToTheStore() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        // A config that has worked: an undocumented status is a piece error there.
        var config = Configs.a
        config.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [config])
        await harness.answer(0, with: Responses.status(404))
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.text == harness.requests[0].request.text)
        await harness.answer(1, with: Responses.status(404))
        await harness.advance(by: 4)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).allSatisfy { $0.state != .unusable })
        let sentences = try await harness.sentences()
        let stored = try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [Configs.azureA.fingerprint], sentences: sentences)
        #expect(stored[Configs.azureA.fingerprint]?.excluded.isEmpty != false)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.localOnly == [0..<2])
        #expect(harness.requests.dropFirst(2).allSatisfy { $0.request.text != harness.requests[0].request.text })
    }

    /// Owner, 2026-12-08: piece errors on about three pieces in a row from a voice that
    /// has worked are a "Voice settings error", and playback moves to the next server
    /// voice, which takes the third piece's range. The count is of pieces: here two 404s on
    /// each of the first two pieces, which the on-device voice then reads, and a third on
    /// the next piece. Nothing is written to the store.
    @Test func threePieceErrorsInARowMoveToTheNextVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var a = Configs.a
        a.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [a, Configs.b])
        let next = try await answerTwoPiecesWithTwo404s(harness)
        #expect(harness.requests.allSatisfy { harness.configID(forHost: $0.request.session.host) == "a" })
        let third = try #require(await harness.piece(of: next))

        await harness.answer(next, with: Responses.status(404))
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: third.range.lowerBound)
        await harness.advance(by: 5)
        let link = await harness.link()
        #expect(link.configs.first { $0.configID == "a" }?.state == .configError)
        #expect(link.activeConfigID == "b")
        let later = harness.requests.dropFirst(next + 1)
        try #require(!later.isEmpty)
        #expect(later.allSatisfy { harness.configID(forHost: $0.request.session.host) == "b" })
        // The piece of the third answer goes to "b" as it is.
        #expect(await harness.piece(of: next + 1)?.range.lowerBound == third.range.lowerBound)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).allSatisfy { $0.state != .unusable })
    }

    /// Three pieces answered with a 404 "model not found" make the voice a "Voice settings
    /// error"; the user corrects the voice it asks for, and the voice is healthy again with
    /// the count at 0, and asked again. An edit of what the server does not judge a request
    /// by (the request size, the voice list) leaves the error.
    @Test func anEditOfTheVoiceEndsTheSettingsError() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var a = Configs.a
        a.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [a])
        let next = try await answerTwoPiecesWithTwo404s(harness)
        await harness.answer(next, with: Responses.status(404))
        await harness.settle()
        #expect(await harness.scheduler.gate.health(for: "a")?.state == .configError)

        var unrelated = a
        unrelated.requestSize = 200
        unrelated.azure?.voiceChoices = [.init(name: "zh-CN-XiaochenNeural")]
        await harness.scheduler.setConfigs([Configs.withFirstRequestSize(80, unrelated)])
        await harness.settle()
        #expect(await harness.scheduler.gate.health(for: "a")?.state == .configError)

        var corrected = unrelated
        corrected.azure?.voice = "zh-CN-XiaochenNeural"
        await harness.scheduler.setConfigs([Configs.withFirstRequestSize(80, corrected)])
        await harness.settle()
        let health = try #require(await harness.scheduler.gate.health(for: "a"))
        #expect(health.state == .healthy)
        #expect(health.pieceErrorsInARow == 0)
        #expect(await harness.link().configs.first { $0.configID == "a" }?.state == .healthy)
        let before = harness.requests.count
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, generation: 2)
        await harness.advance(by: 4)
        #expect(harness.requests.count > before)
    }

    /// A 404 then a 400: the 400 is the voice's settings, whatever came before. Nothing is
    /// written to the store; the only voice is out, so the on-device voice reads.
    @Test func anotherErrorThenA400IsAConfigError() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var config = Configs.a
        config.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [config])
        await harness.answer(0, with: Responses.status(404))
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.text == harness.requests[0].request.text)
        await harness.answer(1, with: Responses.status(400))
        await harness.advance(by: 4)
        #expect(try harness.database.audioPieces.summaries(bookID: TestBook.id).allSatisfy { $0.state != .unusable })
        #expect(await harness.link().configs.first?.state == .configError)
        #expect(harness.requests.count == 2)
    }

    /// A piece error is about the text as it was: after the book's text changes, the same
    /// range gets its retry again instead of being left to the on-device voice at its next
    /// one (audit scheduler-21).
    @Test func aTextChangeForgetsTheRejections() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var config = Configs.a
        config.hasSucceededBefore = true
        await coldStartOnTheFixturesParagraph(harness, configs: [config])
        await harness.answer(0, with: Responses.status(404))
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        try #require(harness.requests[1].request.text == harness.requests[0].request.text)
        // The rules change (none of them touches this text) while the retry is on its way.
        harness.text.setRules([], bookID: TestBook.id)
        await harness.settle()
        await harness.answer(1, with: Responses.status(404))
        await harness.advance(by: 4)
        #expect(harness.requests.dropFirst(2).first?.request.text == harness.requests[0].request.text)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.localOnly == [])
    }
}

/// Answers the first two pieces with a 404 twice each (the piece, then its repeat), each
/// range then read by the on-device voice, and moves playback past them. Returns the index
/// of the request for the third piece.
private func answerTwoPiecesWithTwo404s(_ harness: SchedulerHarness) async throws -> Int {
    var next = 0
    for piece in 0..<2 {
        let range = try #require(await harness.piece(of: next)?.range)
        await harness.answer(next, with: Responses.status(404))
        await harness.advance(by: 4)
        try #require(harness.requests.count == next + 2)
        // The repeat of the piece: its 404 is not counted again.
        #expect(harness.requests[next + 1].request.text == harness.requests[next].request.text)
        await harness.answer(next + 1, with: Responses.status(404))
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: range.upperBound)
        await harness.advance(by: 4)
        try #require(harness.requests.count == next + 3)
        #expect(await harness.link().configs.first { $0.configID == "a" }?.state == .healthy, "piece \(piece)")
        next += 2
    }
    return next
}

@Suite struct LocalFailureTests {
    /// `LocalRequestFailure.nothingToSay`: the range is excluded for every voice.
    @Test func nothingToSayIsLeftToTheOnDeviceVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness, configs: [Configs.a, Configs.b])
        await harness.answer(0, with: Responses.local(.nothingToSay))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.localOnly == [0..<2])
        await harness.advance(by: 2)
        #expect(harness.requests.dropFirst().allSatisfy { $0.request.text != harness.requests[0].request.text })
    }

    /// `LocalRequestFailure.secretStoreUnavailable`: no text for the config until protected
    /// data is available.
    @Test func aConfigWhoseSecretsCannotBeReadIsHeldUntilProtectedDataIsAvailable() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        await harness.answer(0, with: Responses.local(.secretStoreUnavailable))
        await harness.advance(by: 30)
        #expect(harness.requests.count == 1)
        let held = await harness.link()
        #expect(held.configs.first?.state == .secretsUnavailable)
        #expect(held.outlook == .unavailable(.noUsableConfig))

        await harness.trigger(.protectedDataAvailable)
        await harness.advance(by: 1)
        #expect(harness.requests.count == 2)
        #expect(await harness.link().configs.first?.state == .healthy)
    }
}
