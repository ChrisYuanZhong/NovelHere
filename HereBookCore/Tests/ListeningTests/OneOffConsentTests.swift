import AzureTTS
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import Listening

/// PLAN 10 for the calls outside the scheduler (design-2 §7.4 step 1): the voice list,
/// Refresh, Play Sample with a typed and a saved key, and the keyless "no such region"
/// check each refuse without consent before any request is built: the network sees
/// nothing, keyed or keyless. With consent each sends exactly what it is for; after the
/// consent is withdrawn, nothing again.
@MainActor @Suite(.serialized) struct OneOffConsentTests {
    static let typedKey = "0123456789abcdef0123456789abcdef"
    static let eastAsia = AzureRegionChoice.listed(AzureRegion.region(id: "eastasia")!)
    static let sampleConfig = AzureVoiceConfig(region: "eastasia", voice: "zh-CN-XiaoxiaoMultilingualNeural")

    /// Runs every one-off call once; returns what each threw (nil: it succeeded).
    static func everyCall(_ rig: ServicesRig) async -> [String: CloudCallFailure?] {
        let services = rig.services!
        var results: [String: CloudCallFailure?] = [:]
        func run(_ name: String, _ call: () async throws(CloudCallFailure) -> Void) async {
            rig.spaceOneOffCall()
            do throws(CloudCallFailure) {
                try await call()
                results[name] = .some(nil)
            } catch {
                results[name] = .some(error)
            }
        }
        await run("fetch") { () async throws(CloudCallFailure) in _ = try await services.fetchAzureVoices(region: eastAsia, key: typedKey) }
        await run("refresh") { () async throws(CloudCallFailure) in _ = try await services.refreshAzureVoices(configID: TestContent.configID) }
        await run("sample, typed key") { () async throws(CloudCallFailure) in
            _ = try await services.playSample(SampleRequest(config: sampleConfig, text: "你好。", key: .unsaved(typedKey)))
        }
        await run("sample, saved key") { () async throws(CloudCallFailure) in
            _ = try await services.playSample(
                SampleRequest(config: sampleConfig, text: "你好。", key: .config(id: TestContent.configID)))
        }
        await run("region check") { () async throws(CloudCallFailure) in
            _ = try await services.oneOffRegionCheck(host: AzureVoiceConfig.host(forRegion: "eastus"))
        }
        return results
    }

    @Test func withoutConsentNothingIsSentAtAll() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        try await rig.importConfig()
        let results = await Self.everyCall(rig)
        #expect(results.count == 5)
        for (name, result) in results {
            #expect(result == .some(.needsConsent), "\(name)")
        }
        // A typed region that would need the keyless check refuses as early.
        await #expect(throws: CloudCallFailure.needsConsent) {
            _ = try await rig.services.fetchAzureVoices(region: .other(id: "nosuchregion"), key: Self.typedKey)
        }
        #expect(rig.oneOff.sent.isEmpty)
        #expect(rig.services.oneOffRequestsSent == 0)
        #expect(rig.services.transientSecrets.transientCount == 0)
    }

    /// The stub answers after the consent check, not instead of it.
    @Test func theStubDoesNotSkipTheConsent() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        try await rig.importConfig()
        rig.services.installOneOffStub(.ok(voices: ScriptedOneOff.voices))
        for (name, result) in await Self.everyCall(rig) {
            #expect(result == .some(.needsConsent), "\(name)")
        }
        #expect(rig.oneOff.sent.isEmpty)
    }

    @Test func withConsentEachCallSendsOneRequestThenNoneAfterTheWithdrawal() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        try await rig.importConfig()
        try await rig.services.giveCloudConsent()

        let results = await Self.everyCall(rig)
        for (name, result) in results {
            #expect(result == .some(nil), "\(name)")
        }
        let kinds = rig.oneOff.sent.map(\.kind)
        #expect(kinds.count == 5)
        #expect(kinds.filter { if case .voiceList = $0 { true } else { false } }.count == 2)
        #expect(kinds.filter { if case .sample = $0 { true } else { false } }.count == 2)
        #expect(kinds.filter { if case .regionCheck = $0 { true } else { false } }.count == 1)
        // The typed key went only to its own request, the saved one to the others.
        #expect(rig.oneOff.sentKeys.filter { $0 == Self.typedKey }.count == 2)
        #expect(rig.oneOff.sentKeys.filter { $0 == TestContent.placeholderKey }.count == 2)
        #expect(rig.services.oneOffRequestsSent == 5)

        // A typed region that does not resolve: its voice list, then the keyless check.
        rig.oneOff.answerVoiceList(OneOffListAnswer(response: OneOffResponse(outcome: .neverSent(.dns), urlErrorCode: -1003)))
        rig.spaceOneOffCall()
        await #expect(throws: CloudCallFailure.noSuchRegion(regionID: "nosuchregion")) {
            _ = try await rig.services.fetchAzureVoices(region: .other(id: "nosuchregion"), key: Self.typedKey)
        }
        #expect(rig.oneOff.sent.count == 7)
        #expect(rig.oneOff.sent.last?.kind == .regionCheck(host: "eastus.tts.speech.microsoft.com"))

        try await rig.services.withdrawCloudConsent()
        for (name, result) in await Self.everyCall(rig) {
            #expect(result == .some(.needsConsent), "\(name)")
        }
        #expect(rig.oneOff.sent.count == 7)
        #expect(rig.services.transientSecrets.transientCount == 0)
    }
}
