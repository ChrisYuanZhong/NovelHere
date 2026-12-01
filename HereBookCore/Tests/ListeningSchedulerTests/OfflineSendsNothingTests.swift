import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import ListeningScheduler

// PLAN 6.7 rule 1 with requests-6's speed changes (review incident, 2026-12-01): while the
// path is offline nothing is sent. A playback command (a speed change, a voice switch)
// earns the one forced check that catches a stale report; with truly no path it fails
// before a packet leaves, and no text request follows, whatever the demand asks for.

@Suite struct OfflineSendsNothingTests {
    static func onDevice(at sentence: Int) -> ListeningActivity {
        .localVoice(LocalVoicePlayhead(
            sentence: SentencePosition(chapterIndex: 0, sentenceIndex: sentence), remainingSeconds: 3,
            secondsPerCharacter: 0.2))
    }

    @Test func speedChangesWhileOfflineSendNoText() async throws {
        let harness = try SchedulerHarness(path: .noPath)
        defer { harness.removeFiles() }
        harness.probe.answer { _ in .noPath }
        await harness.start([Configs.a, Configs.b])
        // The on-device voice speaks; the listener changes its speed, then the cloud
        // voice's, then switches the voice, each a playback command.
        await harness.listen(Self.onDevice(at: 0), at: 0, stayed: 30)
        await harness.trigger(.playbackCommand(startsPlayback: true))
        await harness.advance(by: 2)
        await harness.listen(Self.onDevice(at: 1), at: 1, stayed: 32)
        await harness.trigger(.playbackCommand(startsPlayback: false))
        await harness.advance(by: 2)
        await harness.listen(
            .waitingForNetwork(since: harness.clock.now()), at: 1, speeds: ["a": 1.5],
            ramp: .retune(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 1), cutDone: true))
        await harness.trigger(.playbackCommand(startsPlayback: false))
        await harness.advance(by: 2)
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 1, speeds: ["a": 1.5], voice: .nextCloud)
        await harness.trigger(.playbackCommand(startsPlayback: false))
        for _ in 0..<10 { await harness.advance(by: 1) }

        #expect(harness.requests.isEmpty, "no text request while the path is offline")
        #expect(harness.checks.allSatisfy { $0.result.check == .noPath }, "a forced check fails before it leaves")
        #expect(await harness.link().path == .offline)
    }
}
