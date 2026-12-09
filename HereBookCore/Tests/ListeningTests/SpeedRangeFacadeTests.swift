import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
import TTSPlanning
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

    /// Owner question 20: the Download sheet times an Azure voice with Azure's figure, and
    /// an OpenAI-compatible voice with what its own server took, with no time ("–") until
    /// that was measured.
    @Test func theDownloadTimeOfAServerVoiceIsItsOwn() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        guard case .ready(let azurePlan) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("an Azure plan")
            return
        }
        #expect(azurePlan.synthesisTime == .azure)

        let id = try await rig.services.addOpenAICompatibleVoice(
            OpenAICompatibleVoiceSetup(name: "Alloy", key: "", config: Self.server))
        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        await rig.settle()
        guard case .ready(let unmeasured) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("a plan with the server's voice")
            return
        }
        #expect(unmeasured.voice.configID == id)
        #expect(unmeasured.synthesisTime == .unmeasured)
        let hours = 1_000 * unmeasured.pace.secondsPerCharacter / 3600
        let unknown = try #require(await rig.services.downloadEstimate(unmeasured, hours: hours, exact: false))
        #expect(unknown.figures.downloadSeconds == nil)

        await rig.services.scheduler.recordMeasuredSynthesis(configID: id, secondsPerCharacter: 0.5)
        guard case .ready(let measured) = await rig.services.downloadPlan(bookID: book.id) else {
            Issue.record("a plan with the server's voice")
            return
        }
        #expect(measured.synthesisTime == .measured(secondsPerCharacter: 0.5))
        let timed = try #require(await rig.services.downloadEstimate(measured, hours: hours, exact: false))
        let seconds = try #require(timed.figures.downloadSeconds)
        #expect(seconds == DownloadEstimate.downloadSeconds(
            requests: timed.figures.requests, requestSize: measured.requestSize, isAudioPlaying: false,
            maxStartsPerMinute: measured.maxStartsPerMinute, maxRequestsAtOnce: measured.maxRequestsAtOnce,
            synthesisTime: .measured(secondsPerCharacter: 0.5)))
        // Far slower than Azure's figure would say.
        #expect(seconds > DownloadEstimate.downloadSeconds(
            requests: timed.figures.requests, requestSize: measured.requestSize, isAudioPlaying: false,
            maxStartsPerMinute: measured.maxStartsPerMinute, maxRequestsAtOnce: measured.maxRequestsAtOnce))
    }
}

extension SynthesisScheduler {
    /// For tests: complete pieces of `fingerprint` measured at `secondsPerCharacter`.
    func recordMeasuredPace(_ fingerprint: VoiceFingerprint, secondsPerCharacter: Double) {
        measuredAudio[fingerprint] = MeasuredAudio(
            seconds: 1_000 * secondsPerCharacter, characters: 1_000, pieces: 0)
    }

    /// For tests: whole answers of `configID` that took `secondsPerCharacter`.
    func recordMeasuredSynthesis(configID: String, secondsPerCharacter: Double) {
        measuredSynthesis[configID] = MeasuredSynthesis(seconds: 1_000 * secondsPerCharacter, characters: 1_000)
    }
}
