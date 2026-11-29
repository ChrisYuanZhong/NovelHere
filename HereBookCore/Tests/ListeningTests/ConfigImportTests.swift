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

/// Config import and edits through the facade (PLAN 5.1-5.4): the key goes to the secret
/// store only, the rest to Storage redacted, and the scheduler hears of every change.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ConfigImportTests {
    /// PLAN 5.1: "Secrets live in the Keychain"; no key in the database, its file or its log.
    @Test func theKeyGoesToTheSecretStoreOnlyAndTheStoredJSONIsRedacted() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let preview = try rig.services.previewConfigImport(fileAt: TestContent.configFile)
        #expect(preview.candidates == [ConfigImportCandidate(
            id: TestContent.configID, name: "测试 Azure 晓晓", group: "测试",
            destinationHost: "westus.tts.speech.microsoft.com", voice: "zh-CN-XiaoxiaoNeural", unsupportedReason: nil,
            replacesExisting: false, hasKey: true)])
        // Nothing is saved by a preview.
        #expect(try await rig.database.cloudConfigs.all().isEmpty)
        #expect(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID)) == nil)

        #expect(try await rig.services.commitConfigImport(preview) == [TestContent.configID])
        let secrets = try #require(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID)))
        #expect(secrets.primary == TestContent.placeholderKey)
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        let json = String(decoding: row.storedJSON.serialized(), as: UTF8.self)
        #expect(!json.contains(TestContent.placeholderKey))
        #expect(json.contains(SecretRedaction.placeholder))
        #expect(row.keyFingerprint == secrets.keyFingerprint)

        await rig.settle()
        rig.services.database.diagnostics.flush()
        for suffix in ["", "-wal"] {
            let file = rig.directory.appendingPathComponent("HereBook.sqlite" + suffix)
            let bytes = (try? Data(contentsOf: file)) ?? Data()
            #expect(bytes.range(of: Data(TestContent.placeholderKey.utf8)) == nil)
        }
        // The scheduler has the config, with its key's fingerprint and never the key.
        let scheduled = await rig.services.scheduler.roster.all
        #expect(scheduled.map(\.id) == [TestContent.configID])
        #expect(scheduled.first?.keyFingerprint == secrets.keyFingerprint)
    }

    @Test func previewFailuresAreTyped() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        #expect(throws: ConfigImportFailure.invalidJSON) { try rig.services.previewConfigImport(json: Data("{".utf8)) }
        #expect(throws: ConfigImportFailure.notObjectOrArray) { try rig.services.previewConfigImport(json: Data("1".utf8)) }
        #expect(throws: ConfigImportFailure.noConfigs) { try rig.services.previewConfigImport(json: Data("[1]".utf8)) }
        #expect(throws: ConfigImportFailure.unreadableFile) {
            try rig.services.previewConfigImport(fileAt: rig.directory.appendingPathComponent("missing.json"))
        }
    }

    /// Importing the same config again is an edit: the file's JSON and key, the user's tier,
    /// size and order kept; a file without a key keeps the stored one.
    @Test func importingAgainReplacesTheConfigAndKeepsTheUsersSettings() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        try await rig.services.setConfigTier(.s0, id: TestContent.configID)
        try await rig.services.setConfigRequestSize(5_000, id: TestContent.configID)
        let fingerprint = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID)?.keyFingerprint)

        var withoutKey = try String(contentsOf: TestContent.configFile, encoding: .utf8)
        withoutKey = withoutKey.replacingOccurrences(of: TestContent.placeholderKey, with: "")
            .replacingOccurrences(of: "测试 Azure 晓晓", with: "改名")
        let preview = try rig.services.previewConfigImport(json: Data(withoutKey.utf8))
        #expect(preview.candidates.map(\.replacesExisting) == [true])
        #expect(preview.candidates.map(\.hasKey) == [false])
        try await rig.services.commitConfigImport(preview)

        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        #expect(row.name == "改名")
        #expect(row.tier == .s0)
        #expect(row.requestSize == RequestSize.range.upperBound)
        #expect(row.keyFingerprint == fingerprint)
        #expect(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.primary == TestContent.placeholderKey)
        let scheduled = try #require(await rig.services.scheduler.roster.all.first)
        #expect(scheduled.tier == .s0)
        #expect(scheduled.requestSize == RequestSize.range.upperBound)
    }

    /// A config Storage refuses because its key also stands where the importer does not
    /// look (here a note): typed, the key put back as it was (none), and saved without the
    /// value once the user agrees.
    @Test func aSuspectedSecretIsRefusedUntilTheUserAgreesToDropIt() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let password = "hunter-two-secret"
        var file = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.placeholderKey, with: password)
        file = file.replacingOccurrences(of: "\"maxWordCount\"", with: "\"_note\": \"key \(password)\", \"maxWordCount\"")
        let preview = try rig.services.previewConfigImport(json: Data(file.utf8))
        await #expect(throws: ConfigImportFailure.suspectedSecret(configID: TestContent.configID)) {
            try await rig.services.commitConfigImport(preview)
        }
        #expect(try await rig.database.cloudConfigs.all().isEmpty)
        #expect(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID)) == nil)

        #expect(try await rig.services.commitConfigImport(preview, removingSuspectedSecrets: true) == [TestContent.configID])
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        let stored = String(decoding: row.storedJSON.serialized(), as: UTF8.self)
        #expect(!stored.contains(password))
        #expect(stored.contains(StoredCloudConfig.removedSecretMarker))
        #expect(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.primary == password)
    }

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
        let second = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: "second")
            .replacingOccurrences(of: "XiaoxiaoNeural", with: "YunxiNeural")
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(second.utf8)))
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
