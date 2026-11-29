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
}
