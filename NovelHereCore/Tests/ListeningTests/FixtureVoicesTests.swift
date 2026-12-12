import Foundation
import ListeningContracts
import Storage
import Testing
import TTSConfig
@testable import Listening

/// `-NHAddAzureVoice` (decision 87): the voices of the local fixture file added with Add
/// Voice, once. The rig's config file stands in for the gitignored one: the same format,
/// with a placeholder key.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct FixtureVoicesTests {
    @Test func eachVoiceIsAddedOnceWithItsKeyAndTheFilesSize() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let file = try Data(contentsOf: TestContent.configFile)

        var result = await rig.services.addFixtureVoices(file)
        #expect(result == .init(added: 1, alreadyListed: 0, failures: []))
        let row = try #require(try await rig.database.cloudConfigs.all().first)
        #expect(row.name == "测试 Azure 晓晓")
        #expect(row.requestSize == 300)
        #expect(StoredConfigShape(row).azure?.voice == TestContent.configVoice)
        #expect(row.keyFingerprint == ConfigSecrets(primary: TestContent.placeholderKey).keyFingerprint)
        #expect(rig.secrets.secrets(for: row.secretReference)?.primary == TestContent.placeholderKey)
        #expect(!String(decoding: row.storedJSON.serialized(), as: UTF8.self).contains(TestContent.placeholderKey))

        // The next launch with the argument adds nothing.
        result = await rig.services.addFixtureVoices(file)
        #expect(result == .init(added: 0, alreadyListed: 1, failures: []))
        #expect(try await rig.database.cloudConfigs.all().count == 1)
    }

    /// A row an earlier build imported from the same file counts as listed; the same voice
    /// with another key does not.
    @Test func anImportedRowOfTheVoiceCountsAsListed() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let file = try Data(contentsOf: TestContent.configFile)
        #expect(await rig.services.addFixtureVoices(file) == .init(added: 0, alreadyListed: 1, failures: []))

        let otherKey = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.placeholderKey, with: "placeholder-other-key-for-novelhere")
        #expect(await rig.services.addFixtureVoices(Data(otherKey.utf8)) == .init(added: 1, alreadyListed: 0, failures: []))
        #expect(try await rig.database.cloudConfigs.all().count == 2)
    }

    /// The file's key is real: under `-NHVoiceListStub`, which saves the setup's voice with
    /// its made-up key turned off, the fixture's voice is added turned on.
    @Test func underTheStubTheVoiceIsAddedTurnedOn() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        rig.services.installOneOffStub(.ok(voices: ScriptedOneOff.voices))
        let file = try Data(contentsOf: TestContent.configFile)
        #expect(await rig.services.addFixtureVoices(file) == .init(added: 1, alreadyListed: 0, failures: []))
        #expect(try await rig.database.cloudConfigs.all().map(\.isEnabled) == [true])

        let setupVoice = try await rig.services.addAzureVoice(
            AzureVoiceSetup(name: "Stub", key: AzureSetupTests.key, config: AzureSetupTests.draft()))
        #expect(try await rig.database.cloudConfigs.config(id: setupVoice)?.isEnabled == false)
    }

    @Test func aFileWithoutVoicesAddsNothing() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(await rig.services.addFixtureVoices(Data("{not json".utf8)) == .init())
        #expect(try await rig.database.cloudConfigs.all().isEmpty)
    }
}
