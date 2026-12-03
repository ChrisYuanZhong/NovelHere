import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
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

    /// An answer that is not audio twice: the range goes to the next config ("the range
    /// goes to the next config or the on-device voice").
    @Test func aRangeAnsweredTwiceWithNoAudioIsHandedToTheNextConfig() async throws {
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
        let handedOn = harness.requests.dropFirst(2).first { harness.configID(forHost: $0.request.session.host) == "b" }
        #expect(handedOn?.request.text == harness.requests[0].request.text)
        #expect(await harness.scheduler.chapterAudio(for: chapterZero)?.localOnly == [])
        #expect(harness.requestDiagnostics().prefix(2).map(\.outcome) == [.invalidAudio, .invalidAudio])
    }
}

@Suite struct RejectedPieceTests {
    /// PLAN 6.7 "piece error": a 400 is retried once, then the range is marked for the
    /// next config, so the queue is never blocked.
    @Test func aPieceRejectedTwiceIsHandedOn() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        await harness.answer(0, with: Responses.status(400))
        // The retry is a piece after the seek's first one: the debouncer paces it (~4.3 s).
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        #expect(harness.requests[1].request.text == harness.requests[0].request.text)
        await harness.answer(1, with: Responses.status(400))
        await harness.advance(by: 4)
        let sentences = try await harness.sentences()
        let stored = try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [Configs.azureA.fingerprint], sentences: sentences)
        #expect(stored[Configs.azureA.fingerprint]?.excluded == [0..<2])
        #expect(harness.requests.dropFirst(2).allSatisfy { $0.request.text != harness.requests[0].request.text })
    }

    /// Only a 400 or 415 is about the text. An undocumented status (a 404, or a redirect
    /// from a front door during an incident) is the provider's trouble, which may pass:
    /// after the second the range is handed on for this process only, and nothing is
    /// written to the store, so a later launch asks the voice again.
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

    /// A 400 is about the text as it was: after the book's text changes, the same range
    /// gets its retry again instead of being handed on at its next 400 (audit
    /// scheduler-21).
    @Test func aTextChangeForgetsTheRejections() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await coldStartOnTheFixturesParagraph(harness)
        await harness.answer(0, with: Responses.status(400))
        await harness.advance(by: 4)
        try #require(harness.requests.count == 2)
        try #require(harness.requests[1].request.text == harness.requests[0].request.text)
        // The rules change (none of them touches this text) while the retry is on its way.
        harness.text.setRules([], bookID: TestBook.id)
        await harness.settle()
        await harness.answer(1, with: Responses.status(400))
        await harness.advance(by: 4)
        #expect(harness.requests.dropFirst(2).first?.request.text == harness.requests[0].request.text)
        let sentences = try await harness.sentences()
        let stored = try await harness.store.storedAudio(
            bookID: TestBook.id, chapterIndex: 0, fingerprints: [Configs.azureA.fingerprint], sentences: sentences)
        #expect(stored[Configs.azureA.fingerprint]?.excluded == [])
    }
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

/// The local spike audio (`TestFixtures/local/spike-audio`, not in the repository): real
/// answers of 264 characters of the same story. Tests that need it are skipped without it.
enum SpikeAudio {
    static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("TestFixtures/local/spike-audio")
    static let audio300 = folder.appendingPathComponent("A_300_run1.mp3")
    static let text300 = folder.appendingPathComponent("A_300_run1.txt")
    static var isPresent: Bool {
        FileManager.default.fileExists(atPath: audio300.path) && FileManager.default.fileExists(atPath: text300.path)
    }
}

@Suite struct LongCutResponseTests {
    /// Rule 5 on a longer real answer: a 264-character piece cut after 30 s of its 54.5 s
    /// keeps the sentences whose ends the audio confirms, and the request after it starts at
    /// the first sentence not kept and holds none that was.
    @Test(.enabled(if: SpikeAudio.isPresent)) func aCutPieceOfManySentencesIsResumedAfterItsLastSureEnd() async throws {
        let text300 = try String(contentsOf: SpikeAudio.text300, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let audio300 = try Data(contentsOf: SpikeAudio.audio300)
        // The answer's text ends with the first sentence of the story's fifth paragraph: it
        // is made a paragraph of its own, so that a full piece of 264 characters ends there.
        var paragraphs = Fixture.paragraphs
        let fifth = paragraphs[4]
        let firstEnd = try #require(fifth.firstIndex(of: "。"))
        paragraphs.replaceSubrange(4...4, with: [String(fifth[...firstEnd]), String(fifth[fifth.index(after: firstEnd)...])])
        let chapter = ChapterContent(title: "故乡", text: ([Fixture.audioText] + paragraphs).joined(separator: "\n"))
        let harness = try SchedulerHarness(chapters: [chapter])
        defer { harness.removeFiles() }
        let sized = SchedulerConfig(id: "a", azure: Configs.azureA, tier: .f0, requestSize: 264, keyFingerprint: "fp-a")
        await coldStartOnTheFixturesParagraph(harness, configs: [sized])
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        // Settled playback: the next piece is a full one, from the end of what is stored.
        await harness.listen(.playing, at: 0, stayed: 100)
        await harness.advance(by: 4.5)
        try #require(harness.requests.count == 2)
        try #require(harness.requests[1].request.text == text300)
        let sent = try #require(await harness.piece(of: 1))

        await harness.answer(1, with: Responses.cut(audio300.prefix(30 * 6000)))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        let coverage = try #require(audio.voices.first?.coverage)
        let firstMissing = try #require(sent.range.first { !coverage.isCovered($0) && !audio.sentences[$0].isSkipped })
        #expect(firstMissing > sent.range.lowerBound + 1)            // several sentences were kept
        #expect(sent.range[..<firstMissing].allSatisfy { coverage.isCovered($0) || audio.sentences[$0].isSkipped })

        await harness.listen(.playing, at: 1, stayed: 110)
        await harness.advance(by: 2)
        let resumed = try #require(await harness.piece(of: 2))
        #expect(resumed.range.lowerBound == firstMissing)
        #expect(harness.requests[2].request.text.count <= 80)
    }
}
