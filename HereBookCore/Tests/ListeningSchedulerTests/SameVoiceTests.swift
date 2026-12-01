import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// requests-6 decision 52: two configs are the same voice when their fingerprints match
// (service family, voice, style/role/degree/speaking language, pitch, format and speed; the
// key, region, host and name never count). Switching between two such configs, by quota
// failover or by hand, keeps playing their stored and downloaded audio and buys nothing
// again. Another speed is another voice: then the first config's audio is the Short-term
// Buffer and the second buys.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct SameVoiceTests {
    static let voice = "zh-CN-XiaoxiaoMultilingualNeural"
    static let a1 = SchedulerConfig(
        id: "a1", azure: AzureVoiceConfig(region: "westus", voice: voice, maxRequestCharacters: 300), tier: .f0,
        keyFingerprint: "fp-a1")
    static let a2 = SchedulerConfig(
        id: "a2", azure: AzureVoiceConfig(region: "eastus", voice: voice, maxRequestCharacters: 300), tier: .f0,
        keyFingerprint: "fp-a2")

    /// The config a request went to, by its host.
    static func config(of sent: ScriptedProvider.Sent) -> String? {
        [a1, a2].first { $0.azure.map { HostKey($0.host) } == sent.request.session.host }?.id
    }

    /// A 403 whose body says the quota is used up.
    static func quota() -> [SynthesisEvent] {
        [.responseStarted(ResponseHead(status: 403)),
         .finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 403),
            hints: ServerHints(bodyMentionsQuota: true), timing: Responses.timing(0, 0.1)))]
    }

    static func whole(_ request: SynthesisRequest) -> [SynthesisEvent] {
        Responses.whole(SchedulerHarness.audio(for: request), chunks: 3)
    }

    /// The sentences of chapter 0 the requests in `indices` asked for.
    static func sentences(_ harness: SchedulerHarness, _ indices: some Sequence<Int>) -> Set<Int> {
        var result: Set<Int> = []
        for index in indices {
            if let piece = harness.piecesByRequest[index], piece.chapter == 0 { result.formUnion(piece.range) }
        }
        return result
    }

    /// `a1` buys from the start, every answer whole, until nothing new is asked for; returns
    /// the sentences of chapter 0 it stored.
    static func a1Buys(_ harness: SchedulerHarness, speeds: [String: Double] = [:]) async throws -> Set<Int> {
        var first = harness.requests.count
        await harness.listen(.playing, at: 0, stayed: 60, speeds: speeds)
        let answered = await harness.answerDownloads(from: &first, until: harness.clock.now() + 40, quiet: 5) { _, request in
            Self.whole(request)
        }
        let stored = Self.sentences(harness, answered)
        try #require((0...20).allSatisfy(stored.contains), "a1 stored 0…20: \(stored.sorted())")
        return stored
    }

    @Test func twinConfigsShareOneFingerprintAndOneEntry() async throws {
        let roster = ConfigRoster([Self.a1, Self.a2])
        #expect(roster.usable[0].fingerprint == roster.usable[1].fingerprint)
        #expect(roster.voiceOrder(active: "a2").map(\.id) == ["a2"])
        #expect(roster.voiceOrder(active: "a1").map(\.id) == ["a1"])
        // Another speed for one of them: two voices.
        let apart = ConfigRoster([Self.a1, Self.a2], speeds: ["a2": 1.25])
        #expect(apart.usable[0].fingerprint != apart.usable[1].fingerprint)
        #expect(apart.usable[0].fingerprint.isSameVoice(as: apart.usable[1].fingerprint))
        #expect(apart.voiceOrder(active: "a2").map(\.id) == ["a2", "a1"])
    }

    /// `a1` stores 0…20 and more, then answers that its quota is used up: `a2` (another key
    /// and region, the same voice) takes over, the chapter's current voice is the same
    /// fingerprint and still covers what `a1` stored, and `a2` asks for none of it.
    @Test func aQuotaFailoverToATwinBuysNothingAgain() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Self.a1, Self.a2])
        let stored = try await Self.a1Buys(harness)
        let before = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(before.voices.count == 1)
        let fingerprint = try #require(before.voices.first?.fingerprint)

        // From now on a1 is out of quota; the listener moves on, so more is asked for.
        var first = harness.requests.count
        let phase = first
        await harness.listen(.playing, at: 15, stayed: 240)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 60, quiet: 10) { index, request in
            Self.config(of: harness.requests[index]) == "a1" ? Self.quota() : Self.whole(request)
        }
        #expect(await harness.link().activeConfigID == "a2")
        let after = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(after.voices.map(\.fingerprint) == [fingerprint], "one voice, the same fingerprint")
        #expect((0...20).allSatisfy { after.sentences[$0].isSkipped || after.voices[0].coverage.isCovered($0) })
        #expect(after.fallbacks.filter { $0.origin == .buffer }.isEmpty, "nothing of the voice is the buffer")
        let byA2 = harness.requests.indices.dropFirst(phase).filter { Self.config(of: harness.requests[$0]) == "a2" }
        try #require(!byA2.isEmpty, "a2 bought on")
        #expect(Self.sentences(harness, byA2).isDisjoint(with: stored), "nothing a1 stored is bought again")
        #expect(byA2.allSatisfy { harness.requests[$0].request.config.fingerprint == fingerprint })
    }

    /// The listener's switch (`.nextCloud`) while a piece of `a1` is still in flight: `a2`
    /// does not buy that text (in flight for the same fingerprint), and once it arrives it
    /// is the current voice's.
    @Test func aManualSwitchToATwinWaitsForTheTwinsFlightAndBuysNothingStored() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Self.a1, Self.a2])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count >= 1)
        let inFlight = try #require(await harness.piece(of: 0))
        await harness.notePieces()

        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, voice: .nextCloud)
        await harness.advance(by: 1)
        #expect(await harness.link().activeConfigID == "a2")
        let byA2 = harness.requests.indices.filter { Self.config(of: harness.requests[$0]) == "a2" }
        await harness.notePieces()
        #expect(Self.sentences(harness, byA2).isDisjoint(with: Set(inFlight.range)), "a1's flight is not bought again")

        // a1's piece arrives: it is the current voice's audio.
        await harness.answer(0, with: Self.whole(harness.requests[0].request))
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.count == 1 && audio.voices[0].configID == "a2")
        #expect(inFlight.range.allSatisfy { audio.sentences[$0].isSkipped || audio.voices[0].coverage.isCovered($0) })
        if case .current(.stored) = audio.source(forSentence: inFlight.range.lowerBound, order: .default, cloudCanPlay: true, previous: nil) {
        } else {
            Issue.record("a1's piece does not play as Current under a2")
        }

        // Playing on with a2: what a1 stored is never asked for again.
        var first = harness.requests.count
        await harness.listen(.playing, at: 0, stayed: 60, voice: .nextCloud)
        let later = await harness.answerDownloads(from: &first, until: harness.clock.now() + 30, quiet: 5) { _, request in
            Self.whole(request)
        }
        #expect(Self.sentences(harness, later).isDisjoint(with: Set(inFlight.range)))
    }

    /// A download made with `a1` plays as Current under `a2` (the same fingerprint), and
    /// nothing is bought for its range.
    @Test func aDownloadMadeWithATwinPlaysAsCurrentAndIsNotBought() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Self.a1, Self.a2])
        let voice = Configs.downloadVoice(Self.a1, speed: 1)
        let demand = harness.downloadDemand(voice: voice, end: try await harness.position(after: 40), speed: 1)
        var first = harness.requests.count
        await harness.setDownload(demand)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 900)
        await harness.setDownload(nil)
        try #require(try await DownloadSchedulingTests.stored(harness, through: 40, fingerprint: voice.fingerprint))
        await harness.scheduler.setDownloadSources([
            DownloadSource(id: demand.id, hold: demand.hold, voices: [voice], madeAt: PlayFirstExclusionTests.madeAt),
        ])

        let before = harness.requests.count
        first = before
        await harness.listen(.playing, at: 0, stayed: 120, voice: .nextCloud)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 40, quiet: 10)
        #expect(await harness.link().activeConfigID == "a2")
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.first?.configID == "a2")
        if case .current(.stored) = audio.source(forSentence: 1, order: .default, cloudCanPlay: true, previous: nil) {
        } else {
            Issue.record("the download made with a1 does not play as Current under a2")
        }
        let playback = harness.piecesByRequest.filter { $0.key >= before && $0.value.chapter == 0 }.map(\.value.range)
        #expect(playback.allSatisfy { $0.lowerBound > 40 }, "\(playback)")
    }

    /// The counter-case: `a2` at another speed is another voice. Switched to it, what `a1`
    /// stored is the Short-term Buffer, and `a2` buys from the playhead.
    @Test func aTwinAtAnotherSpeedIsAnotherVoice() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Self.a1, Self.a2])
        let speeds = ["a2": 1.25]
        let stored = try await Self.a1Buys(harness, speeds: speeds)

        var first = harness.requests.count
        let phase = first
        await harness.listen(.playing, at: 0, stayed: 60, speeds: speeds, voice: .nextCloud)
        await harness.answerDownloads(from: &first, until: harness.clock.now() + 20, quiet: 5)
        #expect(await harness.link().activeConfigID == "a2")
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        let a1Voice = ConfigRoster.voice(Self.a1.azure!, at: 1).fingerprint
        #expect(audio.voices.first?.fingerprint == ConfigRoster.voice(Self.a2.azure!, at: 1.25).fingerprint)
        #expect(audio.voices.dropFirst().allSatisfy { $0.servesOnly == [] }, "a1 is current nowhere")
        let buffer = audio.fallbacks.first { $0.origin == .buffer && $0.fingerprint == a1Voice }
        #expect(buffer?.coverage.isCovered(1) == true)
        let byA2 = harness.requests.indices.dropFirst(phase).filter { Self.config(of: harness.requests[$0]) == "a2" }
        #expect(!Self.sentences(harness, byA2).isDisjoint(with: stored), "a2 buys where a1's audio is")
        #expect(byA2.allSatisfy { harness.requests[$0].request.config.serverRate == "1.25" })
    }
}
