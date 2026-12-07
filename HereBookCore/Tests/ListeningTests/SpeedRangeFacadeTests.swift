import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
@testable import Listening
@testable import ListeningScheduler

/// Each voice's speed within its provider's range, as the facade keeps and reads it: an
/// OpenAI-compatible voice 0.25x-4x (the API's `speed`), an Azure voice 0.5x-2x (its
/// prosody rate), the on-device voice 0.5x-2x.
@MainActor @Suite struct SpeedRangeFacadeTests {
    static let azure = AzureVoiceConfig(region: "westus", voice: "zh-CN-XiaoxiaoNeural")
    static let server = OpenAICompatibleVoiceConfig(baseURL: "http://tts.example:8000/v1", model: "tts-1", voice: "alloy")

    static func rows(speed: Double) -> [StoredCloudConfig] {
        [
            StoredCloudConfig(
                id: "a", name: "A", storedJSON: azure.makeIReadNoteJSON(name: "A", id: "a"), keyFingerprint: "fp-a",
                speed: speed),
            StoredCloudConfig(
                id: "o", name: "O", storedJSON: server.makeStoredJSON(name: "O", id: "o"), keyFingerprint: "fp-o",
                speed: speed),
        ]
    }

    /// The speeds the coordinator gets carry each config's range, and hold each speed to it.
    @Test func theSpeedsCarryEachConfigsRange() {
        let speeds = VoiceSpeeds.of(Self.rows(speed: 3), onDevice: 3)
        #expect(speeds.ranges == ["a": 0.5...2, "o": 0.25...4])
        #expect(speeds.speed(ofConfig: "a") == 2)
        #expect(speeds.speed(ofConfig: "o") == 3)
        #expect(speeds.onDevice == 2)
    }

    /// What stored audio counts as current at launch is what the roster asks for.
    @Test func theLaunchsFingerprintsAreTheRostersAtEveryRange() {
        for speed in [0.1, 0.25, 1, 3, 9] {
            let rows = Self.rows(speed: speed)
            let speeds = VoiceSpeeds.of(rows, onDevice: 1)
            let roster = ConfigRoster(rows.map { SchedulerConfig($0) }, speeds: speeds.cloud)
            #expect(HereBookServices.currentFingerprints(rows) == roster.fingerprints, "\(speed)")
        }
        let rows = Self.rows(speed: 3)
        #expect(Set(HereBookServices.currentFingerprints(rows).compactMap(\.serverRate)) == ["2.00", "3.00"])
    }

    /// The meters read the pace of the fingerprint the roster asks for: an Azure voice at 3x
    /// is asked 2x, an OpenAI-compatible one 3x.
    @Test func thePaceIsTheOneMeasuredAtTheSpeedAsked() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let scheduler = rig.services.scheduler
        let azure = CloudVoiceConfig.azure(Self.azure)
        let server = CloudVoiceConfig.openAICompatible(Self.server)
        await scheduler.recordMeasuredPace(azure.atSpeed(2).fingerprint, secondsPerCharacter: 0.1)
        await scheduler.recordMeasuredPace(server.atSpeed(3).fingerprint, secondsPerCharacter: 0.07)
        let azurePace = try #require(await UsageKey.pace(of: azure.atSpeed(1).fingerprint, rate: 3, scheduler: scheduler))
        #expect(abs(azurePace - 0.1) < 1e-9)
        let serverPace = try #require(await UsageKey.pace(of: server.atSpeed(1).fingerprint, rate: 3, scheduler: scheduler))
        #expect(abs(serverPace - 0.07) < 1e-9)
    }

    /// The editors save the speed within the voice's range.
    @Test func theEditorsSaveWithinTheVoicesRange() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let id = try await rig.services.addOpenAICompatibleVoice(
            OpenAICompatibleVoiceSetup(name: "Alloy", key: "", config: Self.server))
        await rig.settle()

        let fast = try await rig.services.saveOpenAICompatibleVoice(id: id, OpenAICompatibleVoiceChanges(speed: 3))
        #expect(fast.affectsAudio)
        #expect(try await rig.database.cloudConfigs.config(id: id)?.speed == 3)
        _ = try await rig.services.saveOpenAICompatibleVoice(id: id, OpenAICompatibleVoiceChanges(speed: 9))
        #expect(try await rig.database.cloudConfigs.config(id: id)?.speed == 4)

        _ = try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 3))
        #expect(try await rig.database.cloudConfigs.config(id: TestContent.configID)?.speed == 2)
    }
}

extension SynthesisScheduler {
    /// For tests: complete pieces of `fingerprint` measured at `secondsPerCharacter`.
    func recordMeasuredPace(_ fingerprint: VoiceFingerprint, secondsPerCharacter: Double) {
        measuredAudio[fingerprint] = MeasuredAudio(
            seconds: 1_000 * secondsPerCharacter, characters: 1_000, pieces: 0)
    }
}
