import Foundation
import ListeningContracts
import Storage
import Testing
import TTSConfig
@testable import Listening

/// The fact check through the facade (decision 87): Add Voice and the editor pass the
/// voice's key to Storage, which refuses a row that holds it, in the name, the id or a
/// string of the JSON (decoded, so an escaped key is found too). Nothing is looked for but
/// that key: voice and voice names with long runs of letters and digits save as they are.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct KeyInRowTests {
    /// A key a request header can carry, with a quote and a backslash, which the JSON text
    /// escapes. Made up.
    static let escapedKey = #"Made"Up\Key-0123456789"#

    static func setup(name: String = "Voice", key: String = AzureSetupTests.key) -> AzureVoiceSetup {
        AzureVoiceSetup(name: name, key: key, config: AzureSetupTests.draft())
    }

    /// Nothing was added: no row, no key, nothing pushed.
    static func expectNothingAdded(_ rig: ServicesRig, id: String) async throws {
        #expect(try await rig.database.cloudConfigs.all().isEmpty)
        #expect(rig.secrets.secrets(for: SecretReference(configID: id)) == nil)
        #expect(rig.secrets.references().isEmpty)
        #expect(rig.services.pushedConfigs?.contains { $0.id == id } != true)
    }

    @Test func addingAVoiceWhoseNameHoldsItsKeyIsRefusedAndTheKeyTakenBack() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
            try await rig.services.addAzureVoice(Self.setup(name: "晓晓 \(AzureSetupTests.key)"), id: "added")
        }
        try await Self.expectNothingAdded(rig, id: "added")
    }

    @Test func addingAVoiceWhoseIDHoldsItsKeyIsRefused() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        let id = "id-\(AzureSetupTests.key)"
        await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
            try await rig.services.addAzureVoice(Self.setup(), id: id)
        }
        try await Self.expectNothingAdded(rig, id: id)
    }

    /// The key in a string of the JSON only (a voice's display name), escaped in its text.
    @Test func addingAVoiceWhoseJSONHoldsItsKeyEscapedIsRefused() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        var setup = Self.setup(key: Self.escapedKey)
        setup.config.voiceChoices = [.init(name: setup.config.voice, display: "晓晓 \(Self.escapedKey)")]
        let json = setup.config.makeIReadNoteJSON(name: setup.name, id: "added")
        #expect(!String(decoding: json.serialized(), as: UTF8.self).contains(Self.escapedKey), "escaped in the text")
        await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
            try await rig.services.addAzureVoice(setup, id: "added")
        }
        try await Self.expectNothingAdded(rig, id: "added")
    }

    /// A mark joined to the key's last letter (a combining accent, a zero-width joiner, a
    /// variation selector) makes one `Character` of the two; the key is still found, through
    /// Add Voice and the editor.
    @Test func aMarkJoinedToTheKeyDoesNotHideIt() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
            try await rig.services.addAzureVoice(Self.setup(name: "晓晓 \(AzureSetupTests.key)\u{301}"), id: "added")
        }
        try await Self.expectNothingAdded(rig, id: "added")

        let id = try await rig.services.addAzureVoice(Self.setup())
        let before = try #require(await rig.database.cloudConfigs.config(id: id))
        for name in ["\(AzureSetupTests.key)\u{200D}x", "Narrator \(AzureSetupTests.key)\u{FE0F}"] {
            await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
                try await rig.services.updateAzureVoice(id: id, .name(name))
            }
        }
        #expect(try await rig.database.cloudConfigs.config(id: id) == before)
    }

    /// The editor reads the key from the Keychain and passes it on: a rename that types it
    /// in saves nothing.
    @Test func renamingAVoiceToItsKeyIsRefused() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addAzureVoice(Self.setup(key: Self.escapedKey))
        let before = try #require(await rig.database.cloudConfigs.config(id: id))
        for name in ["Narrator \(Self.escapedKey)", " \(Self.escapedKey) "] {
            await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
                try await rig.services.updateAzureVoice(id: id, .name(name))
            }
        }
        #expect(try await rig.database.cloudConfigs.config(id: id) == before)
        #expect(rig.services.configRevision == 0)
        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.escapedKey)
    }

    /// A row an earlier build imported is checked against its key the same way.
    @Test func renamingAnImportedRowToItsKeyIsRefused() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let before = try #require(await rig.database.cloudConfigs.config(id: TestContent.configID))
        await #expect(throws: ConfigSaveFailure.storage(.unredactedSecret)) {
            try await rig.services.updateAzureVoice(id: TestContent.configID, .name("测试 \(TestContent.placeholderKey)"))
        }
        #expect(try await rig.database.cloudConfigs.config(id: TestContent.configID) == before)
    }

    /// A Keychain that can't be read (before the first unlock) saves nothing: the editor
    /// cannot tell whether the name holds the key.
    @Test func anEditWithoutTheKeychainSavesNothing() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        let id = try await rig.services.addAzureVoice(Self.setup())
        let before = try #require(await rig.database.cloudConfigs.config(id: id))
        await rig.settle()

        let next = rig.relaunched()
        var environment = next.environment
        environment.secrets = UnavailableSecretStore()
        let services = try await HereBookServices.launch(environment)
        await #expect(throws: ConfigSaveFailure.secretUnreadable) {
            try await services.updateAzureVoice(id: id, .name("Narrator"))
        }
        #expect(try await services.database.cloudConfigs.config(id: id) == before)
        #expect(services.configRevision == 0)
    }

    /// Long runs of letters and digits are not keys: a multilingual voice and a name with a
    /// year save, through Add Voice and the editor.
    @Test func namesThatLookLikeKeysSave() async throws {
        let rig = try await AzureSetupTests.launched()
        defer { rig.removeFiles() }
        var setup = Self.setup(name: "Gina2024Multilingual")
        setup.config.voice = "en-US-JennyMultilingualV2Neural"
        setup.config.voiceChoices = [.init(name: "en-US-JennyMultilingualV2Neural", display: "Jenny Multilingual V2")]
        let id = try await rig.services.addAzureVoice(setup)
        var row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.name == "Gina2024Multilingual")
        #expect(StoredConfigShape(row).azure?.voice == "en-US-JennyMultilingualV2Neural")

        try await rig.services.updateAzureVoice(id: id, .name("Gina2024Multilingual en-US-JennyMultilingualV2Neural"))
        row = try #require(await rig.database.cloudConfigs.config(id: id))
        #expect(row.name == "Gina2024Multilingual en-US-JennyMultilingualV2Neural")
        #expect(row.storedJSON["_TTSName"]?.stringValue == row.name)
    }
}
