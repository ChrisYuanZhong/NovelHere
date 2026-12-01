import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSPlanning
@testable import ListeningCoordinator

/// requests-6 decision 52, §3.3: a voice switch is decided by fingerprint when the
/// scheduler names the config it picked. A config with the same voice and speed (another
/// key, region or name) changes nothing heard: playback resumes mid-sentence, no notice,
/// no restart. Another voice restarts the sentence playing with it (the switch plays the
/// new voice) and posts its notice once the `.link` shows it.
@MainActor @Suite struct VoiceSwitchTests {
    /// The same voice as `Fixture.voice`, at the same speed: what a second config with the
    /// same Azure voice has.
    static let twin = Fixture.voice
    static let other = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "mp3-24k")

    static func link(_ configID: String, _ voice: VoiceFingerprint) -> LinkStatus {
        LinkStatus(activeConfigID: configID, activeVoice: voice, state: .healthy, outlook: .expected)
    }

    static func playing(atSeconds seconds: TimeInterval = 0.5) async throws -> (Harness, [PieceRecord]) {
        try await SpeedRestartTests.playing(atSeconds: seconds)
    }

    /// The chapter's audio once the scheduler moved to `voice` (with a download of the
    /// voice before covering everything, so a voice notice has something to say).
    static func audio(_ harness: Harness, voice: VoiceFingerprint, previous records: [PieceRecord]) async -> ChapterAudio {
        let chapter = await harness.chapter(0)
        let download = Fixture.download(
            chapter, pieces: records, fingerprint: Fixture.voice, voiceName: "Test", speed: 1)
        return Fixture.audio(chapter, revision: 5, fingerprint: voice, listsVoice: true, fallbacks: [download])
    }

    @Test func pausedASwitchToTheSameVoiceResumesWhereItPaused() async throws {
        let (harness, _) = try await Self.playing(atSeconds: Self.start(1) + 0.3)
        await harness.coordinator.pause()
        await harness.settle()
        let paused = harness.coordinator.playhead
        let item = harness.queue.first?.id
        await harness.coordinator.setVoicePreference(.nextCloud)
        await harness.setLink(Self.link("config-2", Self.twin))
        #expect(harness.coordinator.pendingVoiceChange != nil, "the same voice: nothing decided yet")
        harness.renderer.clearCalls()

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.first?.id == item)
        #expect(harness.coordinator.playhead == paused)
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune != true)
        #expect(harness.coordinator.snapshot.notice == nil)
        #expect(harness.coordinator.restartCount == 0)
        // The pending switch is forgotten at its deadline.
        await harness.advance(by: PlaybackCoordinator.voiceChangeWaitSeconds + 0.1)
        #expect(harness.coordinator.pendingVoiceChange == nil)
    }

    @Test func pausedASwitchToAnotherVoiceRestartsAtPlayAndNoticesAfterTheLink() async throws {
        let (harness, records) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.setVoicePreference(.nextCloud)
        #expect(harness.coordinator.snapshot.notice == nil, "nothing is said before the scheduler names the voice")
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other))
        #expect(harness.coordinator.pendingVoiceChange == nil)
        if case .downloadBypassed(.voice)? = harness.coordinator.snapshot.notice?.kind {} else {
            Issue.record("no voice notice after the link: \(String(describing: harness.coordinator.snapshot.notice))")
        }
        harness.renderer.clearCalls()

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0), cutDone: true))
        #expect(harness.coordinator.playedSecondsInSentence == 0)
    }

    @Test func playingASwitchToAnotherVoiceRestartsTheSentence() async throws {
        let (harness, records) = try await Self.playing(atSeconds: Self.start(1) + 0.3)
        await harness.coordinator.setVoicePreference(.nextCloud)
        #expect(harness.coordinator.restartCount == 0)
        harness.renderer.clearCalls()
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other))
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.coordinator.restartCount == 1)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1), cutDone: true))
    }

    @Test func playingASwitchToTheSameVoicePlaysOn() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let queued = harness.queue.map(\.id)
        harness.renderer.clearCalls()
        await harness.coordinator.setVoicePreference(.nextCloud)
        await harness.setLink(Self.link("config-2", Self.twin))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.map(\.id) == queued)
        #expect(harness.coordinator.restartCount == 0)
        #expect(harness.coordinator.snapshot.notice == nil)
    }

    /// A quota failover is no switch the listener asked for: the item playing finishes,
    /// what is queued follows the new audio, and nothing restarts.
    @Test func aFailoverToAnotherVoiceDoesNotRestart() async throws {
        let (harness, records) = try await Self.playing(atSeconds: 0.5)
        harness.renderer.clearCalls()
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.coordinator.restartCount == 0)
    }

    static func start(_ entry: Int) -> TimeInterval { SpeedRestartTests.start(entry) }
}
