import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
import TTSControl
@testable import Listening

/// Owner question 24: a voice's Advanced page sets the day its key's usage month starts and
/// calibrates this month's count to the provider's figure (校准用量).
@MainActor @Suite struct UsageSettingsFacadeTests {
    /// The day saved from one voice's editor is the key's: every voice on the key shows it,
    /// and the meter's month starts on it.
    @Test func theResetDayIsSavedForEveryVoiceOnTheKey() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var meters = rig.services.usage().makeAsyncIterator()
        var configs = rig.services.configs().makeAsyncIterator()
        try await rig.importConfig()
        try await rig.importConfig(id: "same-key")
        let before = try #require(await ConfigListTests.next(of: &configs) { $0.count == 2 })
        #expect(before.map(\.usageResetDay) == [1, 1])

        let saved = try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(usageResetDay: 15))
        #expect(!saved.affectsAudio)
        #expect(try await rig.database.cloudConfigs.all().map(\.usageResetDay) == [15, 15])
        let after = try #require(await ConfigListTests.next(of: &configs) { $0.map(\.usageResetDay) == [15, 15] })
        #expect(after.count == 2)
        let meter = try #require(await ConfigListTests.next(of: &meters) {
            $0.first?.period == UsagePeriod.containing(rig.dates.now(), resetDay: 15)
        }?.first)
        #expect(meter.configIDs == [TestContent.configID, "same-key"])

        // A day out of range is held to 1...28.
        _ = try await rig.services.saveAzureVoice(id: "same-key", AzureVoiceChanges(usageResetDay: 31))
        #expect(try await rig.database.cloudConfigs.all().map(\.usageResetDay) == [28, 28])
    }

    /// Calibrate Usage sets the key's count this month to the figure typed: the meter of
    /// every voice on the key shows it.
    @Test func calibratingSetsTheKeysUsageThisMonth() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        var meters = rig.services.usage().makeAsyncIterator()
        try await rig.importConfig()
        try await rig.importConfig(id: "same-key")
        _ = try #require(await ConfigListTests.next(of: &meters) { $0.first?.configIDs.count == 2 })

        #expect(await rig.services.calibrateUsage(configID: "same-key", used: 123_456))
        let meter = try #require(await ConfigListTests.next(of: &meters) { $0.first?.totals.committed == 123_456 }?.first)
        #expect(meter.totals == UsageTotals(committed: 123_456))
        #expect(meter.configIDs.contains(TestContent.configID))
        #expect(await rig.services.calibrateUsage(configID: "gone", used: 5) == false)
    }
}
