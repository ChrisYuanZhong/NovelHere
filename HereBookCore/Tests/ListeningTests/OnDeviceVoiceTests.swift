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

    /// Offline from the start: waiting for the network (nothing sent, no check), the
    /// on-device voice after the grace, and the cloud voice again once the path returns: a
    /// check, one small piece ahead of the on-device voice, the switch at its first sentence.
    @Test func offlineThenTheGraceThenBackToTheCloud() async throws {
        let rig = ServicesRig(path: .noPath)
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        #expect(try await rig.services.coordinator.play() == .waitingForCloud)
        await rig.run(for: 3)
        #expect(rig.snapshot.state == .waitingForNetwork)
        #expect(rig.snapshot.link.state == .offline)
        #expect(rig.voices.renders.isEmpty)
        #expect(await rig.run(until: { rig.snapshot.state == .onDeviceVoice }, limit: 2))
        #expect(rig.clock.now() - 1_000 >= LocalVoiceGrace.default.seconds! - 0.25)
        await rig.run(for: 6)
        #expect(rig.cloud.requests.isEmpty)
        #expect(rig.cloud.checks.isEmpty)
        let local = try #require(rig.snapshot.sentence)

        await rig.report(.wifi)
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 20))
        let first = try #require(rig.cloud.requests.first)
        #expect(first.request.text.count <= RequestSize.smallPieceCharacters)
        #expect(rig.cloud.checks.first.map { $0.passed && $0.at <= first.at } == true)
        let cloud = try #require(rig.snapshot.sentence)
        #expect(SentencePosition(cloud) > SentencePosition(local))
        #expect(EndToEndTests.isInOrder(rig.highlights))
        #expect(rig.sentWithoutPath == [])
        #expect(rig.nowPlaying.infos.last?.isOnDeviceVoice == false)
    }
}
