import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
import TTSControl
@testable import Listening
@testable import ListeningScheduler

/// The config list through the facade (PLAN 5.4): edits, reorders and removals reach the
/// list and the scheduler.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ConfigListTests {
    /// PLAN 5.4: the list in the user's order with each config's state; edits, reorders and
    /// removals reach the scheduler.
    @Test func theListFollowsEditsAndTheSchedulersView() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let summaries = rig.services.configs()
        var iterator = summaries.makeAsyncIterator()
        #expect(await iterator.next() == [])

        try await rig.importConfig()
        try await rig.importConfig(id: "second", voice: "zh-CN-YunxiNeural")
        await rig.settle()
        var list = try #require(await Self.next(of: &iterator) { $0.count == 2 && $0.allSatisfy { $0.link != nil } })
        #expect(list.map(\.id) == [TestContent.configID, "second"])
        #expect(list[0].host == "westus.tts.speech.microsoft.com")
        #expect(list[1].voice == "zh-CN-YunxiNeural")
        #expect(list.allSatisfy { $0.hasKey && $0.isEnabled && $0.unsupportedReason == nil })
        #expect(list[0].requestSize == 300)

        try await rig.services.reorderConfigs(["second", TestContent.configID])
        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        #expect(await rig.services.scheduler.roster.all.map(\.id) == ["second", TestContent.configID])
        #expect(await rig.services.scheduler.roster.usable.map(\.id) == ["second"])
        // The stored list and the scheduler's view of it arrive on their own, in either order.
        list = try #require(await Self.next(of: &iterator) {
            $0.first?.id == "second" && $0.last?.isEnabled == false && $0.last?.link?.state == .unusable
        })
        #expect(list.map(\.id) == ["second", TestContent.configID])

        try await rig.services.removeConfig(id: "second")
        #expect(rig.secrets.secrets(for: SecretReference(configID: "second")) == nil)
        #expect(await rig.services.scheduler.roster.all.map(\.id) == [TestContent.configID])
        list = try #require(await Self.next(of: &iterator) { $0.count == 1 })
        #expect(list.map(\.id) == [TestContent.configID])
        await #expect(throws: StorageError.notFound) { try await rig.services.setConfigTier(.f0, id: "second") }
    }

    /// The first value of `iterator` that `condition` accepts (the stream may yield the
    /// steps on the way, or only the newest of them).
    static func next<Element: Sendable>(
        of iterator: inout AsyncStream<Element>.Iterator, where condition: (Element) -> Bool
    ) async -> Element? {
        for _ in 0..<50 {
            guard let value = await iterator.next(isolation: #isolation) else { return nil }
            if condition(value) { return value }
        }
        return nil
    }
}
