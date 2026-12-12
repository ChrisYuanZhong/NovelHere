import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
@testable import ListeningCoordinator

/// Every speed command is held to the range of the voice it sets (`VoiceSpeeds.range(of:)`):
/// an OpenAI-compatible voice makes 0.25x-4x (the API's `speed`), an Azure voice and the
/// on-device voice 0.5x-2x. The slider, Siri, the lock screen and Set Speed all come in
/// through `setRate`.
@MainActor @Suite struct SpeedRangeTests {
    static let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")

    /// Plays the fixture chapter's stored pieces of `fingerprint` from item 0, the config's
    /// own speed and range in `preferences`.
    static func playing(
        _ fingerprint: VoiceFingerprint, preferences: ListeningPreferences = ListeningPreferences()
    ) async throws -> Harness {
        let harness = Harness(preferences: preferences)
        let chapter = await harness.chapter(0)
        let records = [0..<3, 3..<6].map { Fixture.piece(chapter, sentences: $0, fingerprint: fingerprint) }
        for record in records { harness.pieces.add(record) }
        harness.setAudio(Fixture.audio(chapter, stored: records, fingerprint: fingerprint))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: fingerprint, state: .healthy, outlook: .expected))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0, atSeconds: 0.5)
        return harness
    }

    @Test func anAzureVoiceIsHeldToTwoX() async throws {
        let harness = try await Self.playing(Fixture.voice)
        await harness.coordinator.setRate(3)
        await harness.settle()
        #expect(harness.coordinator.snapshot.rate == 2)
        #expect(harness.coordinator.snapshot.speeds.speed(ofConfig: Fixture.configID) == 2)
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 2)
        // Already at 2x: 3x again changes nothing.
        let restarts = harness.restarts
        await harness.coordinator.setRate(3)
        await harness.settle()
        #expect(harness.restarts == restarts)
        // The on-device voice and another config with no range of its own: 2x too.
        await harness.coordinator.setRate(3, for: .onDevice)
        await harness.coordinator.setRate(3, for: .cloud(configID: "other"))
        await harness.settle()
        #expect(harness.coordinator.snapshot.speeds.onDevice == 2)
        #expect(harness.coordinator.snapshot.speeds.speed(ofConfig: "other") == 2)
    }

    @Test func anOpenAICompatibleVoiceGoesFromAQuarterToFourX() async throws {
        let preferences = ListeningPreferences(speeds: VoiceSpeeds(ranges: [Fixture.configID: 0.25...4]))
        let harness = try await Self.playing(Self.server.fingerprint, preferences: preferences)
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.25...4))
        await harness.coordinator.setRate(3)
        await harness.settle()
        #expect(harness.restarts == 1)
        #expect(harness.coordinator.snapshot.rate == 3)
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 3)
        await harness.coordinator.setRate(9)
        await harness.settle()
        #expect(harness.coordinator.snapshot.rate == 4)
        await harness.coordinator.setRate(0.1)
        await harness.settle()
        #expect(harness.coordinator.snapshot.rate == 0.25)
        #expect(harness.scheduler.lastDemand?.speeds[Fixture.configID] == 0.25)
        // The on-device voice stays within 0.5x-2x.
        await harness.coordinator.setRate(3, for: .onDevice)
        await harness.settle()
        #expect(harness.coordinator.snapshot.speeds.onDevice == 2)
    }

    /// The speed shown and its range are the same config's: an Azure piece still playing
    /// after the OpenAI-compatible voice became the one in use (a failover back, a reorder)
    /// doesn't hold that voice's 3x to Azure's 2x.
    @Test func theRangeIsTheVoiceWhoseSpeedIsShown() async throws {
        let preferences = ListeningPreferences(
            speeds: VoiceSpeeds(cloud: ["server": 3], ranges: ["server": 0.25...4]))
        let harness = try await Self.playing(Fixture.voice, preferences: preferences)
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.5...2))
        await harness.setLink(LinkStatus(
            activeConfigID: "server", activeVoice: Self.server.fingerprint, state: .healthy, outlook: .expected))
        await harness.settle()
        #expect(harness.coordinator.snapshot.rate == 3)
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.25...4))
        // With no voice named for it yet, the range is still that config's.
        await harness.setLink(LinkStatus(activeConfigID: "server", state: .healthy, outlook: .expected))
        await harness.settle()
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.25...4))
    }
}
