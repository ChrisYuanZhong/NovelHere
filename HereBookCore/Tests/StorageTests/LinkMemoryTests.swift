import Foundation
import ListeningContracts
import Testing
import TTSControl
@testable import Storage

@Suite struct LinkMemoryTests {
    static let memory = SavedLinkMemory(
        savedAt: Sample.now,
        links: [
            LinkMemory(
                host: "westus.tts.speech.microsoft.com", lossLevel: 3, gateOpensInSeconds: 271.5, ceiling: 150,
                ceilingSecondsLeft: 412.25, ceilingHeldSecondsLeft: 90),
            LinkMemory(host: "eastasia.tts.speech.microsoft.com", lossLevel: 0),
        ])

    @Test func nothingSavedIsNil() throws {
        let (database, _) = try makeDatabase()
        #expect(try database.linkMemory.loadLinkMemory() == nil)
    }

    @Test func theMemoryOfEveryHostRoundTripsInOrder() throws {
        let (database, _) = try makeDatabase()
        try database.linkMemory.saveLinkMemory(Self.memory)
        #expect(try database.linkMemory.loadLinkMemory() == Self.memory)
    }

    @Test func savingReplacesTheWholeMemory() throws {
        let (database, _) = try makeDatabase()
        try database.linkMemory.saveLinkMemory(Self.memory)
        let later = SavedLinkMemory(
            savedAt: Sample.now.addingTimeInterval(60),
            links: [LinkMemory(host: "eastasia.tts.speech.microsoft.com", lossLevel: 1, gateOpensInSeconds: 15)])
        try database.linkMemory.saveLinkMemory(later)
        #expect(try database.linkMemory.loadLinkMemory() == later)

        // No host left to remember: nothing to restore.
        try database.linkMemory.saveLinkMemory(SavedLinkMemory(savedAt: Sample.now, links: []))
        #expect(try database.linkMemory.loadLinkMemory() == nil)
    }

    @Test func aSaveThatFailsHalfwayKeepsWhatWasSaved() throws {
        let (database, _) = try makeDatabase()
        try database.linkMemory.saveLinkMemory(Self.memory)
        let twice = SavedLinkMemory(
            savedAt: Sample.now.addingTimeInterval(60),
            links: [LinkMemory(host: "a.example", lossLevel: 1), LinkMemory(host: "a.example", lossLevel: 2)])
        #expect(throws: StorageError.duplicate) {
            try database.linkMemory.saveLinkMemory(twice)
        }
        #expect(try database.linkMemory.loadLinkMemory() == Self.memory)
    }

    @Test func aRelaunchAgesWhatWasStored() throws {
        let (database, dates) = try makeDatabase()
        try database.linkMemory.saveLinkMemory(Self.memory)
        dates.advance(by: 300)
        let aged = try #require(try database.linkMemory.loadLinkMemory()).aged(to: dates.now())
        #expect(aged[0].lossLevel == 3)
        #expect(aged[0].gateOpensInSeconds == nil)
        #expect(aged[0].ceiling == 150)
        #expect(aged[0].ceilingSecondsLeft == 112.25)
    }

    // MARK: - The configs' 429 evidence (design-3 §6.4)

    static let configs = [
        ConfigHealthMemory(
            configID: "config-a", consecutive429: 3, first429SecondsAgo: 600, last429SecondsAgo: 30,
            quotaState: .none),
        ConfigHealthMemory(
            configID: "config-b", consecutive429: 0, first429SecondsAgo: 1_800, last429SecondsAgo: 60,
            quotaState: .suspected, quotaEnteredSecondsAgo: 120),
        ConfigHealthMemory(configID: "config-c", consecutive429: 0, quotaState: .exhausted, quotaEnteredSecondsAgo: 7_200),
    ]

    @Test func theConfigsMemoryRoundTripsWithTheHosts() throws {
        let (database, _) = try makeDatabase()
        let memory = SavedLinkMemory(savedAt: Self.memory.savedAt, links: Self.memory.links, configs: Self.configs)
        try database.linkMemory.saveLinkMemory(memory)
        let read = try #require(try database.linkMemory.loadLinkMemory())
        #expect(read.links == memory.links)
        #expect(read.savedAt == memory.savedAt)
        #expect(read.configs.map(\.configID) == ["config-a", "config-b", "config-c"])
        #expect(read.configs.map(\.quotaState) == [.none, .suspected, .exhausted])
        #expect(read.configs.map(\.consecutive429) == [3, 0, 0])
        for (stored, original) in zip(read.configs, Self.configs) {
            #expect(Self.close(stored.first429SecondsAgo, original.first429SecondsAgo))
            #expect(Self.close(stored.last429SecondsAgo, original.last429SecondsAgo))
            #expect(Self.close(stored.quotaEnteredSecondsAgo, original.quotaEnteredSecondsAgo))
        }
        // The times are wall-clock dates in the rows.
        #expect(try database.strings("SELECT quotaState FROM configHealth ORDER BY rowid") == ["none", "suspected", "exhausted"])
        let enteredAt = try database.strings("SELECT quotaEnteredAt FROM configHealth WHERE configID = 'config-b'").first ?? nil
        #expect(enteredAt.flatMap(Double.init).map { abs($0 - (Sample.now.timeIntervalSinceReferenceDate - 120)) < 0.001 } == true)
    }

    /// Only configs remembered and no host: the memory is still there.
    @Test func aMemoryOfConfigsAloneIsKept() throws {
        let (database, dates) = try makeDatabase()
        let memory = SavedLinkMemory(savedAt: Sample.now, links: [], configs: [Self.configs[1]])
        try database.linkMemory.saveLinkMemory(memory)
        let read = try #require(try database.linkMemory.loadLinkMemory())
        #expect(read.links.isEmpty)
        #expect(read.configs.count == 1)
        #expect(read.savedAt == Sample.now)

        // A relaunch ten minutes later: the evidence is ten minutes older.
        dates.advance(by: 600)
        let aged = read.configs[0].aged(by: dates.now().timeIntervalSince(read.savedAt))
        #expect(Self.close(aged?.quotaEnteredSecondsAgo, 720))

        // Saving a memory without the config forgets it.
        try database.linkMemory.saveLinkMemory(SavedLinkMemory(savedAt: dates.now(), links: Self.memory.links))
        #expect(try database.linkMemory.loadLinkMemory()?.configs == [])
        try database.linkMemory.saveLinkMemory(SavedLinkMemory(savedAt: dates.now(), links: []))
        #expect(try database.linkMemory.loadLinkMemory() == nil)
    }

    @Test func aConfigListedTwiceKeepsWhatWasSaved() throws {
        let (database, _) = try makeDatabase()
        let memory = SavedLinkMemory(savedAt: Sample.now, links: Self.memory.links, configs: Self.configs)
        try database.linkMemory.saveLinkMemory(memory)
        let twice = SavedLinkMemory(savedAt: Sample.now, links: [], configs: [Self.configs[0], Self.configs[0]])
        #expect(throws: StorageError.duplicate) {
            try database.linkMemory.saveLinkMemory(twice)
        }
        #expect(try database.linkMemory.loadLinkMemory()?.configs.count == 3)
    }

    /// A quota state this version does not know is a broken row, not a guess.
    @Test func anUnknownQuotaStateFailsTheCheck() throws {
        let (database, _) = try makeDatabase()
        #expect(throws: (any Error).self) {
            try database.execute(
                "INSERT INTO configHealth (configID, consecutive429, quotaState, savedAt) VALUES ('x', 0, 'maybe', 0)")
        }
    }

    static func close(_ first: TimeInterval?, _ second: TimeInterval?) -> Bool {
        switch (first, second) {
        case (nil, nil): true
        case let (first?, second?): abs(first - second) < 0.001
        default: false
        }
    }
}
