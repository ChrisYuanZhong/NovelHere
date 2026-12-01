import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// A speed change or an audio-affecting voice edit restarts the current sentence
/// (requests-6 decisions 49, 50; the lazy cut of design-2 §1.4 is gone): while playing, the
/// audio stops at once and the sentence the playhead is in starts again from its beginning
/// with the new settings, with the ladder 20 → first → later; audio already stored with
/// the new settings plays at once; nothing is deleted. Paused, the next play restarts the
/// paused sentence (by fingerprint). Another voice's speed changes nothing audible.
@MainActor @Suite struct SpeedRestartTests {
    /// Sentence starts of the fixture pieces: 0.13 s, then every 2 s.
    static func start(_ entry: Int) -> TimeInterval { 0.13 + Double(entry) * 2 }

    /// Plays the fixture chapter's stored pieces at 1x from item 0 at `seconds`.
    static func playing(
        paragraphs: [Int] = [3, 3], pieces: [Range<Int>] = [0..<3, 3..<6], atSeconds seconds: TimeInterval = 0.5,
        fingerprint: VoiceFingerprint = Fixture.voice
    ) async throws -> (Harness, [PieceRecord]) {
        let harness = Harness(chapters: [Fixture.chapter(0, paragraphs: paragraphs)])
        let chapter = await harness.chapter(0)
        let records = pieces.map { Fixture.piece(chapter, sentences: $0, fingerprint: fingerprint) }
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, fingerprint: fingerprint))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: fingerprint, state: .healthy, outlook: .expected))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: seconds)
        return (harness, records)
    }

    /// What the scheduler answers once it asks at 1.5x (it re-rosters inside `update`):
    /// `stored` of the new speed, set before the command so the restart reads it.
    @discardableResult
    static func fastAudio(_ harness: Harness, stored: [Range<Int>] = [], revision: UInt64 = 2) async -> [PieceRecord] {
        let chapter = await harness.chapter(0)
        let records = stored.map { Fixture.piece(chapter, sentences: $0, fingerprint: Fixture.fastVoice) }
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, revision: revision, fingerprint: Fixture.fastVoice, listsVoice: true))
        return records
    }

    static func stops(_ calls: [ScriptedRenderer.Call]) -> Bool {
        calls.contains(.stop)
    }

    // MARK: - The release while playing

    @Test func aReleaseStopsAtOnceAndRestartsTheSentenceWithTheLadder() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let generation = harness.scheduler.lastDemand?.seekGeneration
        await Self.fastAudio(harness)
        harness.renderer.clearCalls()

        await harness.coordinator.setRate(1.5)
        await harness.settle()

        #expect(Self.stops(harness.renderer.calls), "the audio stops at once")
        #expect(harness.restarts == 1)
        let demand = try #require(harness.scheduler.lastDemand)
        #expect(demand.speeds[Fixture.configID] == 1.5)
        #expect(demand.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
        #expect(demand.seekGeneration == generation)
        #expect(harness.coordinator.playhead == harness.sentence(0, 0))
        #expect(harness.coordinator.playedSecondsInSentence == 0)
        // Nothing of the new speed is stored yet: it waits for the 20-character piece.
        #expect(harness.queue.isEmpty)
        #expect(harness.playbackEvents.filter { $0 == .rateChanged }.count == 1)
        #expect(harness.coordinator.snapshot.rate == 1.5)
        #expect(harness.coordinator.snapshot.speedVoice == .cloud(configID: Fixture.configID))
        #expect(harness.coordinator.snapshot.speeds.speed(ofConfig: Fixture.configID) == 1.5)
        let stages = harness.startupStages.filter { $0.kind == .retune }
        #expect(stages.map(\.stage).prefix(2) == [.commandReceived, .retuneAnchored])
        #expect(demand.trace?.kind == .retune)
    }

    @Test func theSentenceRestartedIsTheOnePlaying() async throws {
        let (harness, _) = try await Self.playing(atSeconds: Self.start(1) + 0.4)
        await Self.fastAudio(harness)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: true))
        #expect(harness.coordinator.playhead == harness.sentence(0, 1))
    }

    @Test func storedAudioAtTheNewSpeedPlaysWithNoWait() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let fast = await Self.fastAudio(harness, stored: [0..<3, 3..<6])
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.queue.first?.cloudRun?.pieceID == fast[0].id)
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 0)
        #expect(!harness.playbackEvents.contains(.waitingForNetwork))
        // The new audio starting closes the restart's trace.
        await harness.play(item: 0)
        #expect(harness.startupStages.last { $0.kind == .retune }?.stage == .retuneCut)
    }

    /// Back to the speed before: its audio, kept, plays again (nothing was deleted).
    @Test func settingBackToTheOldSpeedReusesItsAudio() async throws {
        let (harness, records) = try await Self.playing(atSeconds: 0.5)
        let chapter = await harness.chapter(0)
        await Self.fastAudio(harness)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.queue.isEmpty)

        harness.setAudio(Fixture.audio(chapter, stored: records, revision: 3))
        harness.renderer.clearCalls()
        await harness.coordinator.setRate(1)
        await harness.settle()
        #expect(harness.restarts == 2)
        #expect(harness.queue.first?.cloudRun?.pieceID == records[0].id)
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 0)
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 1)
    }

    @Test func aFixedSpeedVoiceDoesNotRestart() async throws {
        let fixed = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-Xiaoxiao:DragonLatestNeural", outputFormat: "mp3-24k")
        let (harness, _) = try await Self.playing(atSeconds: 0.5, fingerprint: fixed)
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)
        harness.renderer.clearCalls()
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(!Self.stops(harness.renderer.calls))
        #expect(harness.restarts == 0)
        #expect(harness.coordinator.snapshot.rate == 1.5)
        #expect(harness.nowPlaying.infos.last?.rate == 1)
    }

    /// Another voice's speed (the popover opened on it, then the voice changed) changes
    /// what that voice is asked at, and nothing heard.
    @Test func anotherVoicesSpeedChangesNothingAudible() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        harness.renderer.clearCalls()
        await harness.coordinator.setRate(1.5, for: .cloud(configID: "config-2"))
        await harness.settle()
        #expect(!Self.stops(harness.renderer.calls))
        #expect(harness.restarts == 0)
        #expect(harness.scheduler.lastDemand?.speeds["config-2"] == 1.5)
        #expect(harness.coordinator.snapshot.rate == 1)
        #expect(harness.queue.count == 2)
    }

    @Test func aSeekOrAStopEndsTheRestartLadder() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await Self.fastAudio(harness, stored: [0..<3, 3..<6])
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune == true)
        try await harness.coordinator.seek(SeekRequest(amount: 1, unit: .sentence, direction: .forward))
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp?.kind == .seek)
        #expect(harness.coordinator.lastRestart == nil)
        await harness.coordinator.stop()
        await harness.settle()
        #expect(harness.scheduler.lastDemand?.ramp == nil)
    }

    // MARK: - Paused, and the on-device voice

    @Test func aChangeWhilePausedRestartsThePausedSentenceAtTheNextPlay() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.pause()
        await harness.settle()
        harness.renderer.clearCalls()
        await Self.fastAudio(harness)
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        #expect(!Self.stops(harness.renderer.calls))
        #expect(harness.restarts == 0)

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(Self.stops(harness.renderer.calls))
        #expect(harness.coordinator.playedSecondsInSentence == 0)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
    }

    @Test func aChangeDuringAnInterruptionRestartsTheSentenceWhenItResumes() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.handle(.interruptionBegan)
        await harness.settle()
        await Self.fastAudio(harness, stored: [0..<3])
        await harness.coordinator.setRate(1.5)
        await harness.settle()
        harness.renderer.clearCalls()
        await harness.coordinator.handle(.interruptionEnded(shouldResume: true))
        await harness.settle()
        #expect(Self.stops(harness.renderer.calls))
        #expect(harness.queue.first?.cloudRun?.layout.fingerprint == Fixture.fastVoice)
        #expect(harness.queue.first?.cloudRun?.plan.sentences.first == 0)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
    }

    /// The on-device voice's own speed (decision 49): its sentence starts again at once at
    /// the new rate.
    @Test func anOnDeviceSentenceRestartsAtTheNewRate() async throws {
        let harness = Harness()
        await harness.start(link: LinkStatus(outlook: .unavailable(.noUsableConfig)))
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        #expect(try await harness.openAndPlay() == .onDeviceVoice)
        await harness.waitUntil { harness.queue.count >= 1 }
        await harness.settle()
        await harness.play(item: 0, atSeconds: 0.2)
        await harness.settle()
        #expect(harness.coordinator.snapshot.speedVoice == .onDevice)
        #expect(harness.voices.rates.allSatisfy { $0 == 1 })
        harness.renderer.clearCalls()

        await harness.coordinator.setRate(1.5)
        await harness.settle()
        await harness.waitUntil { !harness.queue.isEmpty }
        await harness.settle()
        #expect(Self.stops(harness.renderer.calls))
        #expect(harness.restarts == 1)
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune != true, "no cloud ladder for the on-device voice")
        #expect(!harness.playbackEvents.contains(.waitingForNetwork), "nothing waits for the cloud")
        #expect(harness.voices.rates.last == 1.5)
        #expect(harness.coordinator.snapshot.speeds.onDevice == 1.5)
        #expect(harness.queue.allSatisfy { item in
            if case .local(let local) = item.content { return local.rate == 1.5 && local.position.sentenceIndex >= 0 }
            return true
        })
        if case .local(let first) = harness.queue.first?.content {
            #expect(first.position == harness.sentence(0, 0))
        } else {
            Issue.record("the on-device sentence was not queued again")
        }
    }

    /// The on-device voice has taken over from the cloud voice (its audio ran out, the
    /// grace passed). A speed change then is the on-device voice's: its sentence restarts
    /// at the new rate, and the hand-off goes on. Nothing turns back to the cloud for it: no
    /// wait for the network, no cloud ladder (review incident: with the path offline the
    /// reset hand-off sent the scheduler a waiting demand, and it asked the cloud).
    @Test func aSpeedChangeWhileHandedOffKeepsTheHandOff() async throws {
        let harness = try await HandOffTests.runOut()
        await harness.setLink(Fixture.offline)
        await harness.advance(to: 104)
        await harness.waitUntil { harness.queue.first?.isLocal == true }
        await harness.settle()
        await harness.play(item: 0, atSeconds: 0.2)
        try #require(harness.coordinator.isHandedOff)
        #expect(harness.coordinator.snapshot.speedVoice == .onDevice)
        let waitsBefore = harness.playbackEvents.filter { $0 == .waitingForNetwork }.count
        harness.renderer.clearCalls()

        await harness.coordinator.setRate(1.5)
        await harness.settle()
        await harness.waitUntil { !harness.queue.isEmpty }
        await harness.settle()
        #expect(harness.restarts == 1)
        #expect(Self.stops(harness.renderer.calls))
        #expect(harness.coordinator.isHandedOff, "the hand-off goes on")
        #expect(harness.playbackEvents.filter { $0 == .waitingForNetwork }.count == waitsBefore)
        #expect(harness.scheduler.lastDemand?.activity.isWaitingForNetwork != true)
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune != true)
        #expect(harness.queue.first?.isLocal == true)
        #expect(harness.voices.rates.last == 1.5)
        // The cloud voice's own speed is untouched.
        #expect(harness.coordinator.preferences.speeds.speed(ofConfig: Fixture.configID) == 1)
    }

    // MARK: - Voice edits (design-2 §8.3, requests-6 §5.6)

    @Test func anEditOfThePlayingVoiceRestartsAndCarriesTheRevision() async throws {
        let (harness, _) = try await Self.playing(atSeconds: Self.start(1) + 0.2)
        harness.renderer.clearCalls()
        await harness.coordinator.retune(.voiceEdit(configID: Fixture.configID, revision: 3, previousFingerprint: Fixture.voice))
        await harness.settle()
        #expect(Self.stops(harness.renderer.calls))
        #expect(harness.scheduler.lastDemand?.configRevision == 3)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: true))

        // Told twice for one change (the speeds' push and the edit): one restart.
        await harness.coordinator.retune(.voiceEdit(configID: Fixture.configID, revision: 3, previousFingerprint: Fixture.voice))
        await harness.settle()
        #expect(harness.restarts == 1)
    }

    /// Decision 52: the voice playing is matched by fingerprint, so an edit of another
    /// config with the same voice and speed is an edit of the voice playing.
    @Test func anEditOfATwinConfigRestartsToo() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.retune(.voiceEdit(configID: "config-twin", revision: 1, previousFingerprint: Fixture.voice))
        await harness.settle()
        #expect(harness.restarts == 1)
    }

    @Test func anEditOfAnotherVoiceOnlyNotesTheRevision() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let other = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3-24k")
        await harness.coordinator.retune(.voiceEdit(configID: "config-2", revision: 1, previousFingerprint: other))
        await harness.settle()
        #expect(harness.restarts == 0)
        #expect(harness.scheduler.lastDemand?.configRevision == 1)
        #expect(harness.scheduler.lastDemand?.ramp?.kind == .start)
    }

    // MARK: - What the scheduler is told

    /// The demands sent by `command`, and how many of them were the same as the one before
    /// (but for the time stayed): every demand costs the scheduler a planning pass.
    static func demands(
        _ harness: Harness, by command: () async -> Void
    ) async -> (count: Int, repeats: Int) {
        let before = harness.scheduler.demands.count
        await command()
        await harness.settle()
        let all = harness.scheduler.demands.map(\.ignoringStayedTime)
        let repeats = (max(before, 1)..<all.count).filter { all[$0] == all[$0 - 1] }.count
        return (all.count - before, repeats)
    }

    @Test func aSpeedCommitTellsTheSchedulerNothingTwice() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        await Self.fastAudio(harness, stored: [0..<3, 3..<6])
        let sent = await Self.demands(harness) { await harness.coordinator.setRate(1.5) }
        #expect(harness.restarts == 1)
        #expect(harness.queue.first?.cloudRun?.layout.fingerprint == Fixture.fastVoice)
        #expect(sent.count == 2, "the new speed, then the restarted sentence")
        #expect(sent.repeats == 0)
    }

    @Test func anEditOfThePlayingVoiceTellsTheSchedulerNothingTwice() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let sent = await Self.demands(harness) {
            await harness.coordinator.retune(.voiceEdit(configID: Fixture.configID, revision: 3, previousFingerprint: Fixture.voice))
        }
        #expect(harness.restarts == 1)
        #expect(sent.count == 2, "the new revision, then the restarted sentence")
        #expect(sent.repeats == 0)
    }

    @Test func choosingTheOnDeviceVoiceTellsTheSchedulerNothingTwice() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let sent = await Self.demands(harness) { await harness.coordinator.setVoicePreference(.onDevice) }
        #expect(harness.restarts == 1)
        #expect(sent.repeats == 0)
    }
}
