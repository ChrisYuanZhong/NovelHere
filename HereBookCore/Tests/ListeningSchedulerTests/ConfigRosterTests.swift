import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// design-2 §1.3: the speed travels in the demand, and the roster asks every usable Azure
// config at it (nil for a Fixed Speed voice). §8.3: the config-revision hold. §1.7: the pace
// chain at the speed.

private let chapterZero = ChapterKey(bookID: TestBook.id, chapterIndex: 0)

@Suite struct ConfigRosterTests {
    static let fixed = SchedulerConfig(
        id: "hd", azure: AzureVoiceConfig(region: "westus", voice: "zh-CN-Xiaoxiao:DragonHDLatestNeural"), tier: .f0,
        keyFingerprint: "fp-a")

    @Test func everyUsableConfigIsAskedAtTheDemandsSpeed() {
        let roster = ConfigRoster([Configs.a, Configs.b, Self.fixed], synthesisRate: 1.35)
        #expect(roster.synthesisRate == 1.35)
        #expect(roster.usable.map(\.voice.serverRate) == ["1.35", "1.35", nil])
        #expect(roster.usable[0].fingerprint.serverRate == "1.35")
        #expect(roster.usable[0].fingerprint.ignoringRate == Configs.azureA.fingerprint)
        // A Fixed Speed voice speaks at 1×: no rate in its request nor its fingerprint.
        #expect(roster.usable[2].fingerprint.serverRate == nil)
        // At 1× nothing is sent, and the fingerprints are build 1's.
        let normal = roster.at(rate: 1)
        #expect(normal.usable.allSatisfy { $0.voice.serverRate == nil })
        #expect(normal.usable[0].fingerprint == Configs.azureA.fingerprint)
        // The speed is normalized to the 0.05 grid.
        #expect(ConfigRoster([Configs.a], synthesisRate: 1.333).usable[0].voice.serverRate == "1.35")
        #expect(ConfigRoster([Configs.a], synthesisRate: 3).usable[0].voice.serverRate == "2.00")
        #expect(ConfigRoster([Configs.a], synthesisRate: .nan).synthesisRate == 1)
        // The fingerprints change with the speed, and only for the configs that take prosody.
        #expect(roster.fingerprints != normal.fingerprints)
        #expect(roster.fingerprints.contains(Self.fixed.azure!.fingerprint))
    }

    /// requests-6 decision 49: each config at its own speed; a config the table doesn't name
    /// at the demand's rate; a Fixed Speed voice at none.
    @Test func eachConfigIsAskedAtItsOwnSpeed() {
        let roster = ConfigRoster([Configs.a, Configs.b, Self.fixed], speeds: ["a": 1.25, "b": 0.8, "hd": 1.5])
        #expect(roster.usable.map(\.voice.serverRate) == ["1.25", "0.80", nil])
        #expect(roster.speeds == ["a": 1.25, "b": 0.8, "hd": 1.5] && roster.synthesisRate == 1)
        #expect(roster.asks(at: 1, speeds: ["a": 1.25, "b": 0.8, "hd": 1.5]))
        #expect(!roster.asks(at: 1, speeds: ["a": 1.25]))
        let partly = ConfigRoster([Configs.a, Configs.b], synthesisRate: 1.5, speeds: ["a": 1])
        #expect(partly.usable.map(\.voice.serverRate) == [nil, "1.50"])
        // Another speed for one config changes its fingerprint alone.
        let changed = roster.at(rate: 1, speeds: ["a": 1.5, "b": 0.8, "hd": 1.5])
        #expect(changed.usable[0].fingerprint != roster.usable[0].fingerprint)
        #expect(changed.usable[1].fingerprint == roster.usable[1].fingerprint)
    }

    /// Each voice is asked within its provider's range (`CloudVoiceConfig.atSpeed`): at 3x
    /// an Azure voice is asked 2x, the most its prosody rate takes, and an OpenAI-compatible
    /// voice 3x (`speed` 3.0 in the body); at 0.1x, 0.5x and 0.25x.
    @Test func eachVoiceIsAskedWithinItsProvidersRange() throws {
        let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")
        let openAI = SchedulerConfig(id: "o", voice: .openAICompatible(server), tier: .f0, keyFingerprint: "fp-o")
        let roster = ConfigRoster([Configs.a, openAI], speeds: ["a": 3, "o": 3])
        #expect(roster.speeds == ["a": 3, "o": 3])
        #expect(roster.usable.map(\.voice.serverRate) == ["2.00", "3.00"])
        #expect(roster.usable.map(\.fingerprint.serverRate) == ["2.00", "3.00"])
        let body = try #require(roster.usable[1].voice.openAICompatible?.body(for: "你好。"))
        #expect(body["speed"]?.looseDouble == 3)
        #expect(roster.at(rate: 1, speeds: ["a": 0.1, "o": 0.1]).usable.map(\.voice.serverRate) == ["0.50", "0.25"])
        #expect(roster.at(rate: 1, speeds: ["a": 9, "o": 9]).usable.map(\.voice.serverRate) == ["2.00", "4.00"])
        #expect(CloudVoiceConfig.azure(Configs.azureA).atSpeed(0.1).serverRate == "0.50")
        #expect(CloudVoiceConfig.openAICompatible(server).atSpeed(0.1).serverRate == "0.25")
    }

    /// Two configs at different speeds send different rates in their requests.
    @Test func theRequestsCarryEachConfigsSpeed() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, speeds: ["a": 1.25, "b": 0.8])
        await harness.advance(by: 0.6)
        try #require(!harness.requests.isEmpty)
        #expect(harness.requests.allSatisfy { harness.configID(forHost: $0.request.session.host) == "a" })
        #expect(harness.requests.allSatisfy { $0.request.config.serverRate == "1.25" })
        for index in harness.requests.indices {
            await harness.answer(index, with: Responses.whole(SchedulerHarness.audio(for: harness.requests[index].request)))
        }
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, speeds: ["a": 1.25, "b": 0.8], voice: .nextCloud)
        for _ in 0..<5 { await harness.advance(by: 1) }
        let byB = harness.requests.filter { harness.configID(forHost: $0.request.session.host) == "b" }
        let link = await harness.link()
        try #require(!byB.isEmpty, "\(link) \(harness.checks.count) \(harness.requests.count)")
        #expect(byB.allSatisfy { $0.request.config.serverRate == "0.80" })
    }

    /// "A rate in an imported template is replaced by the app's speed."
    @Test func aRateInAPushedConfigIsReplaced() {
        var template = Configs.azureA
        template.serverRate = "0.80"
        let pushed = SchedulerConfig(id: "a", azure: template, tier: .f0, keyFingerprint: "fp-a")
        #expect(ConfigRoster([pushed]).usable[0].voice.serverRate == nil)
        #expect(ConfigRoster([pushed], synthesisRate: 1.5).usable[0].voice.serverRate == "1.50")
        // The pushed config stays as it was pushed.
        #expect(ConfigRoster([pushed], synthesisRate: 1.5).usable[0].config.azure?.serverRate == "0.80")
    }

    /// The scheduler's requests carry the demand's speed, every config's, and a new speed
    /// changes the voices `ChapterAudio` names.
    @Test func theRequestsCarryTheDemandsSpeed() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        var template = Configs.azureA
        template.serverRate = "0.90"      // an older facade pushed its speed: ignored
        await harness.start([SchedulerConfig(id: "a", azure: template, tier: .f0, keyFingerprint: "fp-a"), Configs.b])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.25)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        #expect(harness.requests[0].request.config.serverRate == "1.25")
        #expect(harness.requests[0].request.config.fingerprint.serverRate == "1.25")
        let audio = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(audio.voices.map(\.fingerprint.serverRate) == ["1.25", "1.25"])
        await harness.answer(0, with: Responses.whole(Fixture.audio))
        // Back to 1×: no markup, and the voices are the 1× ones again.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 30, generation: 2, rate: 1)
        let normal = try #require(await harness.scheduler.chapterAudio(for: chapterZero))
        #expect(normal.voices.map(\.fingerprint) == [Configs.azureA.fingerprint, Configs.azureB.fingerprint])
        await harness.advance(by: 1)
        #expect(harness.requests.last?.request.config.serverRate == nil)
    }

    /// A demand with no book carries the speeds too (the coordinator's does): the roster
    /// asks at them, so the link names the voice at its speed and retention keeps that
    /// speed's audio as current. The flights of the speed the listener left are not
    /// superseded by a closed book.
    @Test func aDemandWithNoBookSetsTheSpeedsAndSupersedesNothing() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let noBook = ListeningDemand(
            bookID: nil, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0), activity: .idle,
            speeds: ["a": 1.5])
        await harness.scheduler.update(noBook)
        await harness.settle()
        let fast = ConfigRoster.voice(Configs.azureA, at: 1.5).fingerprint
        #expect(await harness.link().activeVoice == fast)
        #expect(await harness.scheduler.retentionFingerprints() == [fast])

        // A flight at 1.5× while a book plays; the book closes and the speed changes.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, speeds: ["a": 1.5])
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        var closed = noBook
        closed.speeds = ["a": 2]
        await harness.scheduler.update(closed)
        await harness.settle()
        #expect(await harness.link().activeVoice?.serverRate == "2.00")
        #expect(await harness.scheduler.flights.values.allSatisfy { !$0.classSlotYielded })
        // A book open again at the new speed supersedes it.
        await harness.listen(.paused, at: 0, speeds: ["a": 2])
        #expect(await harness.scheduler.flights.values.allSatisfy(\.classSlotYielded))
    }
}

/// design-2 §1.7: the pace at the speed. The rate-aware fingerprint's measured pace, else the
/// same voice's measured 1× pace ÷ the speed, else the seed ÷ the speed, kept within
/// 0.0125–1.6 s per character.
@Suite struct PaceAtTheSpeedTests {
    @Test func thePaceFallsBackThroughTheChain() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        let scheduler = harness.scheduler
        let normal = Configs.azureA.fingerprint
        let fast = ConfigRoster.voice(Configs.azureA, at: 2).fingerprint
        let slow = ConfigRoster.voice(Configs.azureA, at: 0.5).fingerprint
        // Nothing measured: the seed ÷ the speed.
        #expect(await scheduler.secondsPerCharacter(for: normal) == 0.2)
        #expect(await scheduler.secondsPerCharacter(for: fast) == 0.1)
        #expect(await scheduler.secondsPerCharacter(for: slow) == 0.4)
        #expect(await scheduler.measuredSecondsPerCharacter(of: fast) == nil)
        // The voice measured at 1×: its pace ÷ the speed for the other speeds.
        await scheduler.setMeasured(normal, seconds: 300 * 0.24 + 0.84, characters: 300, pieces: 1)
        #expect(abs((await scheduler.measuredSecondsPerCharacter(of: normal) ?? 0) - 0.24) < 1e-9)
        #expect(abs((await scheduler.measuredSecondsPerCharacter(of: fast) ?? 0) - 0.12) < 1e-9)
        #expect(abs(await scheduler.secondsPerCharacter(for: slow) - 0.48) < 1e-9)
        // Measured at the speed itself: that wins.
        await scheduler.setMeasured(fast, seconds: 400 * 0.11 + 0.84, characters: 400, pieces: 1)
        #expect(abs(await scheduler.secondsPerCharacter(for: fast) - 0.11) < 1e-9)
        // The clamp: 0.0125-1.6, which English at 4x and slow Chinese at 0.25x fit.
        let fastest = ConfigRoster.voice(Configs.azureB, at: 2).fingerprint
        let slowest = ConfigRoster.voice(Configs.azureB, at: 0.5).fingerprint
        await scheduler.setMeasured(Configs.azureB.fingerprint, seconds: 300 * 0.02 + 0.84, characters: 300, pieces: 1)
        #expect(await scheduler.secondsPerCharacter(for: fastest) == 0.0125)
        await scheduler.setMeasured(Configs.azureB.fingerprint, seconds: 300 * 0.9 + 0.84, characters: 300, pieces: 1)
        #expect(await scheduler.secondsPerCharacter(for: slowest) == 1.6)
        // The planning policy has that pace (the audio is already at the speed); the speed
        // itself only sizes the second piece after a seek (PLAN 6.2: 300 at 2x).
        let policy = await scheduler.policy(for: fast)
        #expect(policy.synthesisSpeed == 2)
        #expect(policy.secondPieceMaxCharacters == 300)
        #expect(await scheduler.policy(for: normal).secondPieceMaxCharacters == 150)
        #expect(abs(policy.secondsPerCharacter - 0.11) < 1e-9)
    }
}

/// design-2 §8.3: no new text while the configs' revision and the demand's differ, whichever
/// arrived first.
@Suite struct ConfigRevisionHoldTests {
    @Test(arguments: [true, false])
    func noTextIsPlannedUntilBothRevisionsMeet(configsFirst: Bool) async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let demand = ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 10),
            activity: .waitingForNetwork(since: harness.clock.now()), seekGeneration: 1,
            ramp: .start(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 10)), configRevision: 1)
        var edited = Configs.a
        edited.azure?.pitch = "+10%"
        if configsFirst {
            await harness.scheduler.setConfigs([edited], revision: 1)
            var before = demand
            before.configRevision = 0
            await harness.scheduler.update(before)
            await harness.settle()
            await harness.advance(by: 2)
            #expect(harness.requests.isEmpty)        // the demand still names revision 0
            await harness.scheduler.update(demand)
        } else {
            await harness.scheduler.update(demand)
            await harness.settle()
            await harness.advance(by: 2)
            #expect(harness.requests.isEmpty)        // the configs still name revision 0
            await harness.scheduler.setConfigs([edited], revision: 1)
        }
        await harness.settle()
        try #require(harness.requests.count == 1)
        // Planned with the new settings, from the anchor.
        #expect(harness.requests[0].request.config.azure?.pitch == "+10%")
        #expect(await harness.piece(of: 0)?.range.lowerBound == 10)
        // A later push without a revision keeps it: nothing is held.
        await harness.scheduler.setConfigs([edited])
        #expect(await harness.scheduler.configsRevision == 1)
    }
}

extension SynthesisScheduler {
    /// For tests: what complete pieces of a voice measured.
    func setMeasured(_ fingerprint: VoiceFingerprint, seconds: TimeInterval, characters: Int, pieces: Int) {
        measuredAudio[fingerprint] = MeasuredAudio(seconds: seconds, characters: characters, pieces: pieces)
    }
}
