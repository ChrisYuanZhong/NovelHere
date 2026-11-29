import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import Storage

/// Regression tests from the adversarial review of Storage. Each one failed when it was
/// written and names the behaviour it expects; none of them is a statement about how the
/// fix has to look. What the fixes do in detail is tested in the suite of each repository.
@Suite struct ReviewRegressionTests {
    // MARK: - Secrets in configs that are saved but not understood (PLAN 5.2, 11)

    /// Config files with the made-up key of `CloudConfigTests` in places other than a
    /// header or a query parameter. PLAN 5.2 saves every imported config, also those of
    /// shapes v1 does not understand, and PLAN 11 stores "original JSON without secrets".
    static let secretPlaces: [(name: String, file: JSONValue)] = [
        ("a path segment of the URL", [
            "_ClassName": "JxdAdvCustomTTS", "_TTSConfigID": "c", "_TTSName": "n",
            "ttsHandles": [["url": .string("https://api.example.com/v1/\(CloudConfigTests.madeUpKey)/synthesize")]],
        ]),
        ("a body template under params", [
            "_ClassName": "JxdAdvCustomTTS", "_TTSConfigID": "c", "_TTSName": "n",
            "ttsHandles": [[
                "url": "https://api.example.com/v1/tts",
                "params": ["body": .string("{\"api_key\":\"\(CloudConfigTests.madeUpKey)\",\"text\":\"%@\"}")],
            ]],
        ]),
        ("a member named api_key outside headers and params", [
            "_ClassName": "JxdAdvCustomTTS", "_TTSConfigID": "c", "_TTSName": "n",
            "ttsHandles": [[
                "url": "https://api.example.com/v1/tts",
                "httpConfigs": ["body": ["api_key": .string(CloudConfigTests.madeUpKey)]],
            ]],
        ]),
        ("a member named apiKey at the top level", [
            "_ClassName": "JxdAdvCustomTTS", "_TTSConfigID": "c", "_TTSName": "n",
            "apiKey": .string(CloudConfigTests.madeUpKey),
        ]),
    ]

    /// Whatever the importer hands over, the row must not hold the key: the config is
    /// stored without it, or it is refused.
    @Test(arguments: secretPlaces.indices)
    func aKeyOutsideHeadersAndQueryStaysOutOfTheTable(_ place: Int) async throws {
        let (name, file) = Self.secretPlaces[place]
        let (database, _) = try makeDatabase()
        let imported = TTSConfigImporter.importConfig(from: file)
        let config = StoredCloudConfig(imported, keyFingerprint: imported.secrets.keyFingerprint)
        do {
            try await database.cloudConfigs.insert(config)
        } catch {
            return
        }
        let rows = try database.strings("SELECT id || ' ' || name || ' ' || json FROM ttsConfig")
        #expect(rows.allSatisfy { !($0 ?? "").contains(Sample.keyShapedText) }, "the key is stored in \(name)")
    }

    // MARK: - An edit must not undo the first success (PLAN 6.7 `configError`)

    /// The settings screen holds a copy of the config; the first request succeeds while it
    /// is open; the user saves an edit. `hasSucceededBefore` decides between `configError`
    /// (parked until a retry tap) and `degraded` (recovers by itself) for every later TLS
    /// failure or odd status, so it must stay set.
    @Test func anEditSavedFromAnOlderCopyDoesNotUndoTheFirstSuccess() async throws {
        let (database, _) = try makeDatabase()
        try await database.cloudConfigs.insert(CloudConfigTests.imported())
        var edited = try #require(try await database.cloudConfigs.config(id: "config-1"))
        try await database.cloudConfigs.markSucceeded(id: "config-1")
        edited.tier = .f0
        try await database.cloudConfigs.update(edited)

        let stored = try #require(try await database.cloudConfigs.config(id: "config-1"))
        #expect(stored.tier == .f0)
        #expect(stored.hasSucceededBefore)
    }

    // MARK: - UsageStore in full (PLAN 6.6)

    /// `UsageStore` describes the fingerprint as "a non-secret fingerprint of the
    /// subscription key (e.g. a hash)". A ledger keyed by a whole SHA-256 is within that
    /// contract and must keep its books; the ledger cannot report a refusal to anyone
    /// (it only sets `lastSaveFailed`), so nothing would survive a restart.
    @Test func aLedgerKeyedByAWholeHashKeepsItsBooks() async throws {
        let (database, dates) = try makeDatabase()
        let fingerprint = StableHash.sha256Hex("review: a made-up key")
        let ledger = UsageLedger(
            keyFingerprint: fingerprint, store: database.usage, clock: ManualTimeSource(), currentDate: { dates.now() })
        let request = await ledger.reserve(billable: 500)
        await ledger.markLost(request)

        #expect(await ledger.lastSaveFailed == false)
        let key = UsageRecordKey(keyFingerprint: fingerprint, period: .containing(dates.now(), resetDay: 1))
        #expect(try database.usage.loadTotals(for: key) == UsageTotals(lost: 500))
        #expect(try database.usage.loadLossRecord(keyFingerprint: fingerprint).map(\.counted) == [500])
    }

    // MARK: - A buffer setting written by another version of the app (PLAN 6.3)

    /// The buffer settings are one row. A version of the app that knows one member more
    /// (or one less) must still read the members that are there: falling back to the
    /// default of all four turns a 5 GB cap into 500 MB and "keep everything" into 15
    /// minutes, and the next retention pass then deletes audio that was paid for.
    @Test func aBufferSettingWithAMemberMissingKeepsTheOthers() async throws {
        let (database, _) = try makeDatabase()
        let mine = BufferSettings(aheadMinutes: 30, behind: .keepAll, sizeCapBytes: 5_000_000_000)
        try await database.settings.set(mine, for: ListeningSettings.buffer)
        try database.execute(
            "UPDATE settings SET value = json_remove(value, '$.resumeReserveSeconds') WHERE key = 'listening.buffer'")

        let read = try await database.settings.value(for: ListeningSettings.buffer)
        #expect(read.sizeCapBytes == 5_000_000_000)
        #expect(read.behind == .keepAll)
        #expect(read.aheadMinutes == 30)
    }
}
