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

    /// A status naming `voice`; `answering`: computed under the harness's latest voice
    /// switch (the scheduler's answer to it), else under none.
    @MainActor static func link(_ configID: String, _ voice: VoiceFingerprint, answering harness: Harness? = nil) -> LinkStatus {
        LinkStatus(
            activeConfigID: configID, activeVoice: voice, state: .healthy, outlook: .expected,
            voiceSwitch: harness?.coordinator.voiceSwitch ?? 0)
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
        await harness.setLink(Self.link("config-2", Self.twin, answering: harness))
        #expect(harness.coordinator.pendingVoiceChange == nil, "the scheduler's answer decides: the same voice")
        harness.renderer.clearCalls()

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.first?.id == item)
        #expect(harness.coordinator.playhead == paused)
        #expect(harness.scheduler.lastDemand?.ramp?.isRetune != true)
        #expect(harness.coordinator.snapshot.notice == nil)
        #expect(harness.restarts == 0)
    }

    /// A status from before the switch (a quota failover the scheduler published first) is
    /// not the switch, however late the scheduler's answer comes: it decides alone.
    @Test func onlyTheSchedulersAnswerDecidesASwitch() async throws {
        let (harness, records) = try await Self.playing(atSeconds: Self.start(1) + 0.3)
        let third = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-YunyangNeural", outputFormat: "mp3-24k")
        await harness.coordinator.setVoicePreference(.nextCloud)
        harness.renderer.clearCalls()
        await harness.setLink(Self.link("config-3", third))
        #expect(harness.coordinator.pendingVoiceChange != nil)
        #expect(harness.restarts == 0)
        #expect(harness.coordinator.snapshot.notice == nil)
        // No deadline forgets the switch while the scheduler takes its time.
        await harness.advance(by: 10)
        #expect(harness.coordinator.pendingVoiceChange != nil)
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other, answering: harness))
        #expect(harness.coordinator.pendingVoiceChange == nil)
        #expect(harness.restarts == 1)
    }

    @Test func pausedASwitchToAnotherVoiceRestartsAtPlayAndNoticesAfterTheLink() async throws {
        let (harness, records) = try await Self.playing(atSeconds: 0.5)
        await harness.coordinator.pause()
        await harness.settle()
        await harness.coordinator.setVoicePreference(.nextCloud)
        #expect(harness.coordinator.snapshot.notice == nil, "nothing is said before the scheduler names the voice")
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other, answering: harness))
        #expect(harness.coordinator.pendingVoiceChange == nil)
        if case .downloadBypassed(.voice)? = harness.coordinator.snapshot.notice?.kind {} else {
            Issue.record("no voice notice after the link: \(String(describing: harness.coordinator.snapshot.notice))")
        }
        harness.renderer.clearCalls()

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 0)))
        #expect(harness.coordinator.playedSecondsInSentence == 0)
    }

    @Test func playingASwitchToAnotherVoiceRestartsTheSentence() async throws {
        let (harness, records) = try await Self.playing(atSeconds: Self.start(1) + 0.3)
        await harness.coordinator.setVoicePreference(.nextCloud)
        #expect(harness.restarts == 0)
        harness.renderer.clearCalls()
        harness.setAudio(await Self.audio(harness, voice: Self.other, previous: records))
        await harness.setLink(Self.link("config-2", Self.other, answering: harness))
        #expect(harness.renderer.calls.contains(.stop))
        #expect(harness.restarts == 1)
        #expect(harness.scheduler.lastDemand?.ramp == .retune(anchor: harness.sentence(0, 1)))
    }

    @Test func playingASwitchToTheSameVoicePlaysOn() async throws {
        let (harness, _) = try await Self.playing(atSeconds: 0.5)
        let queued = harness.queue.map(\.id)
        harness.renderer.clearCalls()
        await harness.coordinator.setVoicePreference(.nextCloud)
        await harness.setLink(Self.link("config-2", Self.twin, answering: harness))
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(harness.queue.map(\.id) == queued)
        #expect(harness.restarts == 0)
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
        #expect(harness.restarts == 0)
    }

    /// A lower config is current where a range was handed on to it (requests-6 §3.2): its
    /// audio there is no stale audio, so a pause and a play resume mid-sentence.
    @Test func pausedInARangeHandedOnToALowerVoicePlayResumesMidSentence() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let first = Fixture.piece(chapter, sentences: 0..<3)
        let lower = Fixture.piece(chapter, sentences: 3..<6, fingerprint: Self.other)
        harness.pieces.add(first)
        harness.pieces.add(lower)
        let sentences = chapter.sentences(speakingTitle: true)
        func coverage(_ voice: VoiceFingerprint, _ record: PieceRecord) -> CoverageMap {
            CoverageMap(chapterIndex: 0, fingerprint: voice, sentences: sentences, pieces: [record.piece])
        }
        harness.setAudio(ChapterAudio(
            chapter: ChapterKey(bookID: Fixture.bookID, chapterIndex: 0), sentences: sentences,
            voices: [
                VoiceCoverage(configID: Fixture.configID, fingerprint: Fixture.voice, coverage: coverage(Fixture.voice, first)),
                VoiceCoverage(configID: "config-2", fingerprint: Self.other, coverage: coverage(Self.other, lower), servesOnly: [3..<6]),
            ],
            arriving: [], localOnly: [], revision: 1))
        await harness.start()
        let start = TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[3].sentence.range.lowerBound)
        _ = try await harness.openAndPlay(at: .text(start))
        #expect(harness.queue.first?.cloudRun?.pieceID == lower.id)
        await harness.play(item: 0, atSeconds: Self.start(0) + 0.87)
        await harness.coordinator.pause()
        await harness.settle()
        #expect(!harness.coordinator.queueHoldsStaleAudio)
        harness.renderer.clearCalls()

        _ = try await harness.coordinator.play()
        await harness.settle()
        #expect(!harness.renderer.calls.contains(.stop))
        #expect(abs(harness.coordinator.playedSecondsInSentence - 0.87) < 0.001)
        #expect(harness.scheduler.lastDemand?.ramp == .start(anchor: harness.sentence(0, 3)))
    }

    static func start(_ entry: Int) -> TimeInterval { SpeedRestartTests.start(entry) }
}
