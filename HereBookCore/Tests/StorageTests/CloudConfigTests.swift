import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import Storage

@Suite struct CloudConfigTests {
    /// A made-up value in the place of a subscription key. Not a key.
    static let madeUpKey = "MADE_UP_KEY_" + Sample.keyShapedText

    /// A config file as a user would import it, the made-up key in its header.
    static func configFile(id: String = "config-1", key: String = madeUpKey) -> JSONValue {
        [
            "_ClassName": "JxdAdvCustomTTS",
            "_TTSConfigID": .string(id),
            "_TTSName": "晓晓",
            "maxWordCount": "700",
            "somethingUnknown": ["kept": true, "number": 12_345_678_901_234],
            "ttsHandles": [
                [
                    "url": "https://westus.tts.speech.microsoft.com/cognitiveservices/v1",
                    "parser": ["playData": "ResponseData"],
                    "params": [
                        "text": [
                            "<speak version=\"1.0\" xml:lang=\"zh-CN\"><voice name=\"zh-CN-XiaoxiaoNeural\">%@content&</voice></speak>",
                        ],
                    ],
                    "httpConfigs": [
                        "headers": [
                            "Content-Type": "application/ssml+xml",
                            "X-Microsoft-OutputFormat": "audio-24khz-48kbitrate-mono-mp3",
                            "ocp-apim-subscription-key": .string(key),
                        ],
                    ],
                ],
            ],
        ]
    }

    static func imported(id: String = "config-1") -> StoredCloudConfig {
        let config = TTSConfigImporter.importConfig(from: configFile(id: id))
        return StoredCloudConfig(config, keyFingerprint: config.secrets.keyFingerprint)
    }

    @Test func anImportedConfigRoundTrips() async throws {
        let (database, _) = try makeDatabase()
        var config = Self.imported()
        #expect(config.keyFingerprint?.count == 16)
        config.tier = .f0
        config.requestSize = 500
        config.firstRequestSize = 150
        config.requestsPerMinute = 20
        config.monthlyAllowance = 500_000
        config.usageResetDay = 15
        try await database.cloudConfigs.insert(config)

        let stored = try #require(try await database.cloudConfigs.config(id: "config-1"))
        #expect(stored == config)
        #expect(stored.firstRequestSize == 150)
        #expect(stored.name == "晓晓")
        #expect(stored.storedJSON["somethingUnknown"] == ["kept": true, "number": 12_345_678_901_234])
        #expect(stored.secretReference == SecretReference(configID: "config-1"))
        #expect(try await database.cloudConfigs.config(id: "other") == nil)
    }

    @Test func aNewConfigHasThePlansDefaults() {
        let config = Self.imported()
        #expect(config.isEnabled)
        #expect(config.tier == .unknown)
        #expect(!config.hasSucceededBefore)
        #expect(config.requestSize == nil)
        // design-2 §2.1: nil is the default first request size (100).
        #expect(config.firstRequestSize == nil)
        #expect(config.requestsPerMinute == nil)
        #expect(config.monthlyAllowance == nil)
        #expect(config.usageResetDay == nil)
    }

    @Test func aConfigWhoseJSONStillHoldsTheKeyIsRefused() async throws {
        let (database, _) = try makeDatabase()
        let unredacted = StoredCloudConfig(id: "config-1", name: "raw", storedJSON: Self.configFile())
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.insert(unredacted)
        }
        #expect(try database.rowCount("ttsConfig") == 0)

        // Nor can an edit put it back.
        try await database.cloudConfigs.insert(Self.imported())
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.cloudConfigs.update(unredacted)
        }
        #expect(try await database.cloudConfigs.config(id: "config-1") == Self.imported())
        #expect(try database.strings("SELECT json FROM ttsConfig").allSatisfy { !($0 ?? "").contains(Self.madeUpKey) })
    }

    @Test func aKeyInPlaceOfTheFingerprintIsRefused() async throws {
        let (database, _) = try makeDatabase()
        var config = Self.imported()
        config.keyFingerprint = Sample.keyShapedText
        await #expect(throws: StorageError.invalidKeyFingerprint) {
            try await database.cloudConfigs.insert(config)
        }
        try await database.cloudConfigs.insert(Self.imported())
        await #expect(throws: StorageError.invalidKeyFingerprint) {
            try await database.cloudConfigs.update(config)
        }
        #expect(try database.strings("SELECT keyFingerprint FROM ttsConfig") == [Self.imported().keyFingerprint])
    }

    @Test func theKeyOfAnImportedConfigIsNowhereInTheDatabaseFile() async throws {
        let directory = try TemporaryDirectory()
        do {
            let database = try directory.open()
            try await database.cloudConfigs.insert(Self.imported())
            var edited = Self.imported()
            edited.name = "edited"
            try await database.cloudConfigs.update(edited)
            database.diagnostics.flush()
        }
        let folder = directory.databaseURL.deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(!files.isEmpty)
        for file in files {
            let bytes = try Data(contentsOf: file)
            #expect(bytes.range(of: Data(Self.madeUpKey.utf8)) == nil)
            #expect(bytes.range(of: Data(Sample.keyShapedText.utf8)) == nil)
        }
        // The placeholder is what stands in its place.
        let raw = try RawConnection(directory.databaseURL)
        #expect(try raw.strings("SELECT json FROM ttsConfig").allSatisfy { $0.contains(SecretRedaction.placeholder) })
    }

    @Test func configsAreKeptInTheUsersOrder() async throws {
        let (database, _) = try makeDatabase()
        for id in ["a", "b", "c", "d"] {
            try await database.cloudConfigs.insert(Self.imported(id: id))
        }
        #expect(try await database.cloudConfigs.all().map(\.id) == ["a", "b", "c", "d"])

        // Named ones first, the rest as they were; unknown and repeated ids are ignored.
        try await database.cloudConfigs.reorder(["c", "nope", "a", "c"])
        #expect(try await database.cloudConfigs.all().map(\.id) == ["c", "a", "b", "d"])

        // An edit keeps the place, a removal closes the gap, a new one goes last.
        var edited = Self.imported(id: "a")
        edited.isEnabled = false
        edited.tier = .s0
        try await database.cloudConfigs.update(edited)
        try await database.cloudConfigs.remove(id: "b")
        try await database.cloudConfigs.insert(Self.imported(id: "e"))
        let all = try await database.cloudConfigs.all()
        #expect(all.map(\.id) == ["c", "a", "d", "e"])
        #expect(all[1] == edited)
    }

    @Test func insertingAnIdTwiceAndUpdatingAMissingOneThrow() async throws {
        let (database, _) = try makeDatabase()
        try await database.cloudConfigs.insert(Self.imported())
        await #expect(throws: StorageError.duplicate) {
            try await database.cloudConfigs.insert(Self.imported())
        }
        await #expect(throws: StorageError.notFound) {
            try await database.cloudConfigs.update(Self.imported(id: "missing"))
        }
        #expect(try await database.cloudConfigs.all().map(\.id) == ["config-1"])
    }

    @Test func aFirstSuccessIsRecordedWithoutTouchingTheRest() async throws {
        let (database, _) = try makeDatabase()
        var config = Self.imported()
        config.tier = .f0
        try await database.cloudConfigs.insert(config)
        try await database.cloudConfigs.markSucceeded(id: "config-1")
        try await database.cloudConfigs.markSucceeded(id: "missing")
        config.hasSucceededBefore = true
        #expect(try await database.cloudConfigs.all() == [config])
    }

    /// `markSucceeded` is the flag's only writer once the row exists: neither a copy read
    /// before the first success nor one that says "never" can take it back, and an edit
    /// cannot set it either.
    @Test func anEditNeitherClearsNorSetsTheFirstSuccess() async throws {
        let (database, _) = try makeDatabase()
        try await database.cloudConfigs.insert(Self.imported(id: "worked"))
        try await database.cloudConfigs.insert(Self.imported(id: "never"))
        try await database.cloudConfigs.markSucceeded(id: "worked")

        var olderCopy = Self.imported(id: "worked")
        olderCopy.requestSize = 500
        try await database.cloudConfigs.update(olderCopy)
        var claims = Self.imported(id: "never")
        claims.hasSucceededBefore = true
        claims.requestSize = 600
        try await database.cloudConfigs.update(claims)

        let stored = try await database.cloudConfigs.all()
        #expect(stored.map(\.requestSize) == [500, 600])
        #expect(stored.map(\.hasSucceededBefore) == [true, false])

        // A row that is put in with the flag set keeps it: restoring a config, for example.
        var restored = Self.imported(id: "restored")
        restored.hasSucceededBefore = true
        try await database.cloudConfigs.insert(restored)
        #expect(try await database.cloudConfigs.config(id: "restored")?.hasSucceededBefore == true)
    }

    /// design-2 §2.1: the first request size is written by `update` and read back; the
    /// later size of a config imported with `maxWordCount` 700 and no size of the user's
    /// stays nil (the file's 700 is used, not the new default of 1,000).
    @Test func theFirstRequestSizeIsStoredBesideTheLaterSize() async throws {
        let (database, _) = try makeDatabase()
        try await database.cloudConfigs.insert(Self.imported())
        var stored = try #require(try await database.cloudConfigs.config(id: "config-1"))
        #expect(stored.firstRequestSize == nil)
        #expect(stored.requestSize == nil)
        #expect(stored.storedJSON["maxWordCount"] == "700")
        #expect(try database.strings("SELECT IFNULL(firstRequestSize, 'NULL') FROM ttsConfig") == ["NULL"])

        stored.firstRequestSize = 60
        try await database.cloudConfigs.update(stored)
        #expect(try await database.cloudConfigs.config(id: "config-1")?.firstRequestSize == 60)
        #expect(try database.strings("SELECT firstRequestSize FROM ttsConfig") == ["60"])

        stored.firstRequestSize = nil
        try await database.cloudConfigs.update(stored)
        #expect(try await database.cloudConfigs.config(id: "config-1")?.firstRequestSize == nil)
        #expect(RequestSize.defaultCharacters == 1000)
        #expect(FirstRequestSize.defaultCharacters == 100)
    }

    /// requests-6 decision 49: each config's own speed round-trips through `insert` and
    /// `update` (nil = 1×), and `setSpeed` writes that column alone, so an editor save made
    /// from a row read before it keeps its own fields and a later `setSpeed` wins.
    @Test func theSpeedIsStoredPerConfigAndSetAlone() async throws {
        let (database, _) = try makeDatabase()
        var first = Self.imported()
        first.speed = 1.35
        try await database.cloudConfigs.insert(first)
        try await database.cloudConfigs.insert(Self.imported(id: "config-2"))
        #expect(try await database.cloudConfigs.config(id: "config-1")?.speed == 1.35)
        #expect(try await database.cloudConfigs.config(id: "config-2")?.speed == nil)

        var stored = try #require(try await database.cloudConfigs.config(id: "config-2"))
        try await database.cloudConfigs.setSpeed(1.5, id: "config-2")
        #expect(try await database.cloudConfigs.config(id: "config-2")?.speed == 1.5)
        #expect(try await database.cloudConfigs.config(id: "config-1")?.speed == 1.35)
        // An edit from the row read before carries its own speed (nil); the next player
        // speed is written by itself again.
        stored.name = "Renamed"
        try await database.cloudConfigs.update(stored)
        #expect(try await database.cloudConfigs.config(id: "config-2")?.speed == nil)
        #expect(try await database.cloudConfigs.config(id: "config-2")?.name == "Renamed")
        try await database.cloudConfigs.setSpeed(0.8, id: "config-2")
        let after = try #require(try await database.cloudConfigs.config(id: "config-2"))
        #expect(after.speed == 0.8 && after.name == "Renamed")
        // No such config: nothing happens.
        try await database.cloudConfigs.setSpeed(2, id: "gone")
        #expect(try await database.cloudConfigs.all().count == 2)
    }

    @Test(arguments: ConfigTier.allCases)
    func everyTierCanBeStored(_ tier: ConfigTier) async throws {
        let (database, _) = try makeDatabase()
        var config = Self.imported()
        config.tier = tier
        try await database.cloudConfigs.insert(config)
        #expect(try await database.cloudConfigs.config(id: "config-1")?.tier == tier)
    }
}
