import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
@testable import ListeningScheduler

// PLAN 5.4 and 6.7 "When the buffer does run out": the online list is walked only for
// reasons that belong to a config, and the listener's own choice of voice.

@Suite struct FallbackTests {
    /// A 429 with a short buffer moves playback to the second config; the first is probed
    /// with a real small piece when its wait is over and, once it answers, is used again.
    @Test func aRateLimitWithAShortBufferMovesDownTheListAndBack() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        let sim = ListeningSimulation(harness: harness, rate: 1.5)
        sim.answer = { index, _, _ in index == 0 ? .status(429) : .whole }
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 20)
        #expect(sim.sent.first?.configID == "a")
        #expect(sim.sent.dropFirst().first?.configID == "b")
        #expect(await harness.link().configs.first?.state == .rateLimited)
        #expect(await harness.link().activeConfigID == "b")

        await sim.run(until: start + 90)
        let probe = sim.sent.dropFirst().first { $0.configID == "a" }
        #expect(probe != nil)
        #expect((probe?.characters ?? .max) <= 80)
        #expect((probe?.time ?? 0) >= start + 30)            // the 30 s floor after a 429
        #expect(await harness.link().activeConfigID == "a")
        // While the higher config was only rate-limited, the lower one bought pieces of at
        // most 300 characters.
        #expect(sim.sent.filter { $0.configID == "b" }.allSatisfy { $0.characters <= 300 })
        #expect(sim.violations.isEmpty, "\(sim.violations)")
    }

    /// A rate-limit wait is weighed against the audio stored ahead of where the listener is
    /// now: after a seek while paused into text with nothing stored, at once, not against
    /// what was stored ahead of the old place (audit scheduler-6).
    @Test func aSeekWhilePausedWeighsTheRateLimitAtTheNewPlace() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let sim = ListeningSimulation(harness: harness)
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 90)
        try #require(await sim.bufferedSeconds() > 60)
        // The next request is answered 429: a wait of about 30 s, shorter than the buffer.
        sim.answer = { _, _, _ in .status(429) }
        for _ in 0..<120 where await harness.link().state != .rateLimited { await sim.run(for: 1) }
        var link = await harness.link()
        try #require(link.state == .rateLimited)
        let wait = try #require(link.configs.first?.retryInSeconds)
        try #require(await sim.bufferedSeconds() > wait)
        #expect(!link.rateLimitOutlastsBuffer)

        // Paused, then a seek to the last chapter, where nothing is stored.
        await harness.listen(.paused, at: 0, chapter: 3, generation: sim.generation + 1)
        link = await harness.link()
        #expect(link.state == .rateLimited)
        #expect(link.rateLimitOutlastsBuffer)
        #expect(await sim.bufferedSeconds() < 1)
    }

    /// A 401 on a text request is `authFailed`: the list is walked, and the config is not
    /// asked again until it is edited or the retry tap.
    @Test func aRejectedKeyMovesToTheNextConfigForGood() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        let sim = ListeningSimulation(harness: harness)
        sim.answer = { index, _, _ in index == 0 ? .status(401) : .whole }
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 120)
        #expect(sim.sent.first?.configID == "a")
        #expect(sim.sent.count > 3)
        #expect(sim.sent.dropFirst().allSatisfy { $0.configID == "b" })
        let link = await harness.link()
        #expect(link.configs.map(\.state) == [.authFailed, .healthy])
        #expect(link.activeConfigID == "b")
        #expect(link.outlook == .expected)
    }

    /// Network trouble never walks the list: a dead link keeps playback on the first config.
    @Test func networkTroubleDoesNotMoveToTheNextConfig() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        let sim = ListeningSimulation(harness: harness)
        sim.answer = { _, _, _ in .noAnswer }
        let start = sim.now
        await sim.press()
        await sim.run(until: start + 120, step: 1)
        #expect(!sim.sent.isEmpty)
        #expect(sim.sent.allSatisfy { $0.configID == "a" })
        #expect(await harness.link().activeConfigID == "a")
        #expect(harness.checks.allSatisfy { harness.configID(forHost: $0.request.session.host) == "a" })
    }
}

@Suite struct VoicePreferenceTests {
    /// `VoicePreference.onDevice`: no cloud request for playback; everything is the
    /// on-device voice's.
    @Test func theOnDeviceVoiceChosenMeansNoCloudRequest() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        await harness.listen(.localVoice(LocalVoicePlayhead(
            sentence: SentencePosition(chapterIndex: 0, sentenceIndex: 0), remainingSeconds: 5, secondsPerCharacter: 0.2)),
            at: 0, voice: .onDevice)
        await harness.advance(by: 30)
        #expect(harness.requests.isEmpty)
        #expect(harness.checks.isEmpty)
        let link = await harness.link()
        #expect(link.outlook == .unavailable(.onDeviceVoiceChosen))
        #expect(link.activeConfigID == nil)
        let audio = try #require(await harness.scheduler.chapterAudio(for: ChapterKey(bookID: TestBook.id, chapterIndex: 0)))
        #expect(audio.voices.isEmpty)
        #expect(audio.localOnly == [0..<audio.sentences.count])
    }

    /// `VoicePreference.nextCloud`: one step down from the config in use, held.
    @Test func theNextCloudVoiceIsOneStepDownAndHeld() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([Configs.a, Configs.b])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        #expect(await harness.link().activeConfigID == "a")
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, voice: .nextCloud)
        await harness.advance(by: 1)
        #expect(await harness.link().activeConfigID == "b")
        #expect(harness.requests.allSatisfy { harness.configID(forHost: $0.request.session.host) == "b" })
        #expect(!harness.requests.isEmpty)
    }

    /// With no config the outlook says so (PLAN 6.11 "first run without a cloud config").
    @Test func noConfigMeansNoCloudAudio() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([])
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0)
        await harness.advance(by: 5)
        #expect(harness.requests.isEmpty)
        #expect(await harness.link().outlook == .unavailable(.noConfig))
        let unusable = SchedulerConfig(id: "x", azure: nil, keyFingerprint: nil)
        let keyless = SchedulerConfig(id: "y", azure: Configs.azureA, keyFingerprint: nil)
        await harness.scheduler.setConfigs([unusable, keyless])
        let link = await harness.link()
        #expect(link.outlook == .unavailable(.noUsableConfig))
        #expect(link.configs.map(\.state) == [.unusable, .missingKey])
    }
}
