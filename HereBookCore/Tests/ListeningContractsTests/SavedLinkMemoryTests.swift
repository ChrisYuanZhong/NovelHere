import Foundation
import ListeningContracts
import Testing
import TTSControl

/// design-3 §6.4: the configs' 429 evidence is saved with the hosts' link memory.
@Suite struct SavedLinkMemoryTests {
    static let savedAt = Date(timeIntervalSince1970: 1_796_000_000)
    static let suspected = ConfigHealthMemory(
        configID: "a", consecutive429: 0, first429SecondsAgo: 900, last429SecondsAgo: 60, quotaState: .suspected,
        quotaEnteredSecondsAgo: 120)
    static let run = ConfigHealthMemory(configID: "b", consecutive429: 3, first429SecondsAgo: 200, last429SecondsAgo: 20)

    @Test func theConfigsRoundTrip() throws {
        let memory = SavedLinkMemory(
            savedAt: Self.savedAt, links: [LinkMemory(host: "westus.tts.speech.microsoft.com", lossLevel: 2)],
            configs: [Self.suspected, Self.run])
        #expect(try JSONDecoder().decode(SavedLinkMemory.self, from: JSONEncoder().encode(memory)) == memory)
        #expect(!memory.isEmpty)
        #expect(SavedLinkMemory(savedAt: Self.savedAt, links: []).isEmpty)
        #expect(!SavedLinkMemory(savedAt: Self.savedAt, links: [], configs: [Self.run]).isEmpty)
    }

    /// Saved by a build that knew no configs: read as none.
    @Test func anEarlierMemoryHasNoConfigs() throws {
        let earlier = SavedLinkMemory(savedAt: Self.savedAt, links: [LinkMemory(host: "h", lossLevel: 1)])
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(earlier)) as? [String: Any])
        object["configs"] = nil
        let decoded = try JSONDecoder().decode(SavedLinkMemory.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded == earlier)
        #expect(decoded.configs == [])
    }

    @Test func theConfigsAgeByTheWallClock() {
        let memory = SavedLinkMemory(savedAt: Self.savedAt, links: [], configs: [Self.suspected, Self.run])
        let later = memory.agedConfigs(to: Self.savedAt.addingTimeInterval(3_600))
        #expect(later.map(\.configID) == ["a", "b"])
        #expect(later.first?.quotaEnteredSecondsAgo == 3_720)
        #expect(later.last?.last429SecondsAgo == 3_620)
        // A day after its newest evidence (a 429 60 s and 20 s before the save), each is gone.
        #expect(memory.agedConfigs(to: Self.savedAt.addingTimeInterval(86_400 - 60)).map(\.configID) == ["a", "b"])
        #expect(memory.agedConfigs(to: Self.savedAt.addingTimeInterval(86_400 - 59)).map(\.configID) == ["b"])
        #expect(memory.agedConfigs(to: Self.savedAt.addingTimeInterval(86_400 - 19)) == [])
        // A wall clock set back: no time passed.
        #expect(memory.agedConfigs(to: Self.savedAt.addingTimeInterval(-600)) == [Self.suspected, Self.run])
    }

    /// A new usage month for the config's key gives its characters back: what began before
    /// it is dropped; a config whose month is unknown keeps its memory.
    @Test func aNewUsageMonthDropsIt() {
        let memory = SavedLinkMemory(savedAt: Self.savedAt, links: [], configs: [Self.suspected, Self.run])
        // "a" began 900 s before the save, "b" 200 s before.
        let monthStart = Self.savedAt.addingTimeInterval(-500)
        let aged = memory.agedConfigs(to: Self.savedAt.addingTimeInterval(60)) { id in id == "a" || id == "b" ? monthStart : nil }
        #expect(aged.map(\.configID) == ["b"])
        let unknown = memory.agedConfigs(to: Self.savedAt.addingTimeInterval(60)) { _ in nil }
        #expect(unknown.map(\.configID) == ["a", "b"])
    }
}
