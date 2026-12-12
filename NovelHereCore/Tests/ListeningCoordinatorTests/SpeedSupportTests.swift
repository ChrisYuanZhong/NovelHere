import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
@testable import ListeningCoordinator

/// What speeds the voice in use can make (design-2 §1.1), published in every snapshot: the
/// playing voice's, or with nothing playing the voice that would play next.
@MainActor @Suite struct SpeedSupportTests {
    static let fixedVoice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-Xiaoxiao:DragonLatestNeural", outputFormat: "mp3-24k")

    @Test func theRuleForCloudVoicesIsTheRequestsRule() {
        for name in ["zh-CN-XiaoxiaoMultilingualNeural", "en-US-Ava:MAI-Voice-1", "zh-CN-Xiaoxiao:DragonLatestNeural", "x"] {
            let fixed = SpeedSupport.cloudVoice(named: name) == .fixed
            #expect(fixed == !AzureVoiceConfig.supportsProsody(voice: name), "\(name)")
        }
    }

    @Test func whatAVoiceSpeaksAt() {
        #expect(SpeedSupport.fixed.speaks(at: 1.5) == 1)
        #expect(SpeedSupport.full.speaks(at: 1.333) == 1.35)
        #expect(SpeedSupport.onDevice(maximumRate: 1.8).speaks(at: 2) == 1.8)
        #expect(SpeedSupport.onDevice(maximumRate: 9) == .full)
        #expect(SpeedSupport.onDevice(maximumRate: .nan) == .full)
        #expect(SpeedSupport.onDevice(maximumRate: 0.2) == .adjustable(0.5...0.5))
    }

    /// An OpenAI-compatible voice makes the API's `speed`, 0.25x-4x; an Azure voice its
    /// prosody rate, 0.5x-2x; a server that doesn't take `speed` is Fixed Speed.
    @Test func eachCloudVoiceMakesItsProvidersRange() {
        let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")
        let support = SpeedSupport.cloudVoice(server.fingerprint)
        #expect(support == .adjustable(0.25...4))
        #expect(support.speaks(at: 3) == 3)
        #expect(support.speaks(at: 9) == 4)
        #expect(support.speaks(at: 0.1) == 0.25)
        let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
        #expect(SpeedSupport.cloudVoice(azure.fingerprint) == .full)
        #expect(SpeedSupport.cloudVoice(azure.fingerprint).speaks(at: 3) == 2)
        var fixed = server
        fixed.sendsSpeed = false
        #expect(SpeedSupport.cloudVoice(fixed.fingerprint) == .fixed)
    }

    @Test func anOpenAICompatibleVoiceInUseOffersItsRange() async throws {
        let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")
        let harness = Harness()
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: server.fingerprint, state: .healthy, outlook: .expected))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.25...4))
    }

    @Test func thePlayingCloudVoiceDecides() async throws {
        let harness = Harness()
        let chapter = await harness.chapter(0)
        let record = Fixture.piece(chapter, sentences: 0..<6, fingerprint: Self.fixedVoice)
        harness.pieces.add(record)
        harness.setAudio(Fixture.audio(chapter, stored: [record], fingerprint: Self.fixedVoice))
        // The link names a voice that can change speed; the item playing is Fixed Speed.
        await harness.start()
        _ = try await harness.openAndPlay()
        #expect(harness.coordinator.snapshot.speedSupport == .full)
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)
    }

    @Test func withNothingPlayingTheVoiceThatWouldPlayNextDecides() async throws {
        let harness = Harness()
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: Self.fixedVoice, state: .healthy, outlook: .expected))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)

        // No cloud audio can come: the on-device voice, up to its fastest speed.
        harness.voices.setMaximumRate(1.8)
        await harness.setLink(LinkStatus(outlook: .unavailable(.onDeviceVoiceChosen)))
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.5...1.8))
    }

    @Test func theOnDeviceVoiceSpeakingDecides() async throws {
        let harness = Harness()
        harness.voices.setMaximumRate(1.75)
        await harness.start(link: LinkStatus(outlook: .unavailable(.noUsableConfig)))
        let chapter = await harness.chapter(0)
        harness.setAudio(Fixture.audio(chapter, localOnly: [0..<6]))
        _ = try await harness.openAndPlay()
        await harness.play(item: 0)
        #expect(harness.coordinator.snapshot.speedSupport == .adjustable(0.5...1.75))
    }

    @Test func aFixedSpeedVoiceKeepsTheStoredSpeed() async throws {
        let harness = Harness(preferences: ListeningPreferences(speeds: .all(1.5)))
        await harness.start(link: LinkStatus(
            activeConfigID: Fixture.configID, activeVoice: Self.fixedVoice, state: .healthy, outlook: .expected))
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.settle()
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)
        #expect(harness.coordinator.snapshot.rate == 1.5)
    }

    #if DEBUG
    @Test func theDebugOverrideWinsUntilCleared() async throws {
        let harness = Harness()
        await harness.start()
        try await harness.coordinator.open(bookID: Fixture.bookID)
        await harness.coordinator.overrideSpeedSupport(.fixed)
        #expect(harness.coordinator.snapshot.speedSupport == .fixed)
        await harness.coordinator.overrideSpeedSupport(nil)
        #expect(harness.coordinator.snapshot.speedSupport == .full)
    }
    #endif
}
