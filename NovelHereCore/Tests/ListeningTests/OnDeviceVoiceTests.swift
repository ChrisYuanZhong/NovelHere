import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
@testable import Listening

/// The on-device voice through the facade (PLAN 6.7 "When the buffer does run out", 6.8,
/// 6.11 "First run without a cloud config").
@MainActor @Suite(.serialized) struct OnDeviceVoiceTests {
    /// No config: the on-device voice speaks at once, without the grace, and nothing is
    /// sent or checked.
    @Test func withoutAConfigTheOnDeviceVoiceSpeaksAtOnce() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(try await rig.services.coordinator.play() == .onDeviceVoice)
        await rig.run(for: 1)
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(rig.snapshot.link.outlook == .unavailable(.noConfig))
        await rig.run(for: 8)
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(rig.voices.renders.count >= 2)
        #expect((rig.highlights.last?.sentenceIndex ?? 0) >= 1)
        #expect(EndToEndTests.isInOrder(rig.highlights))
        #expect(rig.cloud.requests.isEmpty)
        #expect(rig.cloud.checks.isEmpty)
        #expect(rig.nowPlaying.infos.last?.isOnDeviceVoice == true)
    }

    /// Offline from the start: the cloud can't be reached, so the on-device voice reads at
    /// once, with no wait (decision 84; no text, only the checks the open and the Play force
    /// even when the report says no path, PLAN 6.7 rule 1, which iOS refuses with truly no
    /// path), and the cloud voice again once the path returns: a check, one small piece
    /// ahead of the on-device voice, the switch at its first sentence.
    @Test func offlineThenTheOnDeviceVoiceAtOnceThenBackToTheCloud() async throws {
        let rig = ServicesRig(path: .noPath)
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        // With truly no path iOS refuses the check a Play forces before a packet leaves.
        rig.cloud.setChecksPass(false)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(try await rig.services.coordinator.play() == .onDeviceVoice)
        #expect(rig.snapshot.state == .onDeviceVoice)
        #expect(rig.snapshot.link.state == .offline)
        #expect(rig.clock.now() == 1_000)
        await rig.run(for: 1)
        #expect(!rig.voices.renders.isEmpty)
        #expect(!rig.states.contains(.waitingForNetwork))
        await rig.run(for: 8)
        #expect(rig.cloud.requests.isEmpty)
        // A Play is not debounced (design-2 §2.6 F1): its forced check goes out at once.
        // The open is a playback command too: one forced check each, the Play's also after
        // the monitor it re-creates reports no path again.
        #expect(rig.cloud.checks.count == 2, "\(rig.cloud.checks)")
        // The Play's goes once the monitor it re-creates has reported, or its report wait
        // (`SchedulerTuning.pathReportWaitSeconds`) is over.
        #expect(rig.cloud.checks.first?.at == 1_000)
        #expect(rig.cloud.checks.allSatisfy { $0.at <= 1_001 && !$0.passed }, "\(rig.cloud.checks)")
        let local = try #require(rig.snapshot.sentence)

        rig.cloud.setChecksPass(true)
        await rig.report(.wifi)
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 20))
        let first = try #require(rig.cloud.requests.first)
        #expect(first.request.text.count <= RequestSize.smallPieceCharacters)
        #expect(rig.cloud.checks.first(where: \.passed).map { $0.at <= first.at } == true)
        let cloud = try #require(rig.snapshot.sentence)
        #expect(SentencePosition(cloud) > SentencePosition(local))
        #expect(EndToEndTests.isInOrder(rig.highlights))
        #expect(rig.sentWithoutPath.filter { $0.hasPrefix("request") } == [])
        #expect(rig.sentWithoutPath.count <= 2)
        #expect(rig.nowPlaying.infos.last?.isOnDeviceVoice == false)
    }

    /// A sentence the on-device voice is still rendering when Play returns is queued before
    /// the first step renders (`ServicesRig.step`), and that step plays it: no step renders
    /// while a command's render is under way, so none reports a stall no device has (the
    /// rare waiting state of `offlineThenTheOnDeviceVoiceAtOnceThenBackToTheCloud`, when the
    /// render queued its item between the step's look at the renderer and its render). The
    /// delay only makes the render outlast the Play every time; the step waits for the
    /// render however long it takes.
    @Test func theRenderAPlayLeftRunningIsTheFirstStepsAudio() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let book = try await rig.importBook()
        rig.voices.renderDelay = .milliseconds(100)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(try await rig.services.coordinator.play() == .onDeviceVoice)
        await rig.step(0.25)
        #expect(rig.states == [.onDeviceVoice])
        #expect(await rig.renderer.snapshot().items.first?.hasStarted == true)
    }

    /// A check that failed before a Play (here the reader's warm-up check) does not send the
    /// Play to the on-device voice: the Play has the link checked again (decision 84), and
    /// with the link back the cloud voice reads first. The on-device voice reads as soon as
    /// a Play's own check fails; a later Play, after a pause long enough to let go of what
    /// was queued, waits for the cloud voice again.
    @Test func aCheckThatFailedBeforeAPlayLeavesThePlayToItsOwnCheck() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        rig.cloud.setChecksPass(false)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.services.prepareToPlay(bookID: book.id)
        await rig.settle()
        #expect(rig.cloud.checks.count == 1)
        #expect(!rig.snapshot.link.cloudCanPlay())

        // A Play while the link is still dead: the on-device voice as soon as its check fails.
        #expect(try await rig.services.coordinator.play() != .cloudAudio)
        await rig.run(for: 1)
        #expect(rig.cloud.checks.count >= 2)
        #expect(rig.snapshot.state == .onDeviceVoice)
        // Paused inside the chapter, long enough for what was queued to be let go.
        await rig.run(for: 5)
        #expect(rig.snapshot.state == .onDeviceVoice)
        await rig.services.coordinator.pause()
        await rig.run(for: 30)

        // The link is back: the next Play waits for the cloud voice, which reads first.
        rig.cloud.setChecksPass(true)
        let renders = rig.voices.renders.count
        #expect(try await rig.services.coordinator.play() == .waitingForCloud)
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 5))
        #expect(rig.voices.renders.count == renders)
        #expect(!rig.states.suffix(20).contains(.onDeviceVoice))
    }
}
