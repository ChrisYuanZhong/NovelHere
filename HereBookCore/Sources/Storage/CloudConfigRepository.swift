import Foundation
import GRDB
import ListeningContracts
import TTSConfig
import TTSControl

/// One cloud voice config as it is stored (PLAN 5.1-5.4, 11): the imported JSON without
/// its secrets, and what the user and the app have set on it since.
///
/// The secrets are not here. They are in the `SecretStore` under `secretReference`.
public struct StoredCloudConfig: Sendable, Equatable, Identifiable {
    /// `ImportedCloudConfig.id`.
    public var id: String
    public var name: String
    /// `ImportedCloudConfig.storedJSON`: the original object, every secret replaced by a
    /// placeholder of `SecretRedaction`.
    public var storedJSON: JSONValue
    public var isEnabled: Bool
    /// PLAN 5.3: whether a monthly quota exists; the user sets it.
    public var tier: ConfigTier
    /// The config has returned audio at least once (PLAN 6.7 `configError` is only for
    /// one that never has). `CloudConfigRepository.markSucceeded` is the only writer after
    /// the row exists: `insert` stores the value given, `update` leaves the row's alone.
    public var hasSucceededBefore: Bool
    /// "每次请求字数", since design-2 §2.1 "Later Requests" (后续请求), when the user set it;
    /// nil = the config's own default (PLAN 6.2).
    public var requestSize: Int?
    /// "First Request" (首次请求, design-2 §2.1) when the user set it; nil =
    /// `FirstRequestSize.defaultCharacters`. Kept when the config is imported again.
    public var firstRequestSize: Int?
    /// Nil = `ProviderLimitDefaults.requestsPerMinute`.
    public var requestsPerMinute: Int?
    /// Nil = `ProviderLimitDefaults.monthlyAllowance`.
    public var monthlyAllowance: Int?
    /// Day of the month (UTC) the usage period starts on; nil = the ledger's default.
    public var usageResetDay: Int?
    /// `ConfigSecrets.keyFingerprint` of the config's key, computed by the caller when it
    /// stores the key; nil without a key. Never the key.
    public var keyFingerprint: String?
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`; nil = 1×. Set
    /// in the voice editor and by the player's speed control while this voice is current.
    public var speed: Double?

    public init(
        id: String, name: String, storedJSON: JSONValue, isEnabled: Bool = true, tier: ConfigTier = .unknown,
        hasSucceededBefore: Bool = false, requestSize: Int? = nil, requestsPerMinute: Int? = nil,
        monthlyAllowance: Int? = nil, usageResetDay: Int? = nil, keyFingerprint: String? = nil,
        firstRequestSize: Int? = nil, speed: Double? = nil
    ) {
        self.speed = speed
        self.id = id
        self.name = name
        self.storedJSON = storedJSON
        self.isEnabled = isEnabled
        self.tier = tier
        self.hasSucceededBefore = hasSucceededBefore
        self.requestSize = requestSize
        self.firstRequestSize = firstRequestSize
        self.requestsPerMinute = requestsPerMinute
        self.monthlyAllowance = monthlyAllowance
        self.usageResetDay = usageResetDay
        self.keyFingerprint = keyFingerprint
    }

    /// The row of a config that was just imported. Its secrets go to the `SecretStore`;
    /// `keyFingerprint` is their `ConfigSecrets.keyFingerprint`.
    public init(_ imported: ImportedCloudConfig, keyFingerprint: String?) {
        self.init(id: imported.id, name: imported.name, storedJSON: imported.storedJSON, keyFingerprint: keyFingerprint)
    }

    /// Where this config's secrets are.
    public var secretReference: SecretReference { SecretReference(configID: id) }

    /// What stands in `name` and `storedJSON` where `removingSuspectedSecrets` took
    /// something out. Nothing can be put back in its place.
    public static let removedSecretMarker = SuspectedSecrets.marker

    /// This config without anything `CloudConfigRepository` would refuse it for: every
    /// value that looks like a secret outside the places `SecretRedaction` knows (a key in
    /// a URL path, in a body template, under a secret-looking name anywhere; the list is
    /// in `SuspectedSecrets`) is replaced by `removedSecretMarker`, and so is every
    /// occurrence of one of `knownSecrets`. Equal to `self` when there is nothing to take
    /// out, which is the case for a config of the Azure shape.
    ///
    /// The values are gone, not moved: an export of the result does not have them. Meant
    /// for a config that is saved although v1 cannot use it (PLAN 5.2), after telling the
    /// user. Works on what `TTSConfigImporter` returned; it does not do the importer's
    /// redaction, and it cannot help when the id itself holds a known secret.
    public func removingSuspectedSecrets(knownSecrets: ConfigSecrets = ConfigSecrets()) -> StoredCloudConfig {
        let known = SuspectedSecrets.texts(of: knownSecrets)
        var result = self
        result.name = SuspectedSecrets.removed(fromText: name, known: known)
        result.storedJSON = SuspectedSecrets.removed(from: storedJSON, known: known)
        // The id is an identifier by the format's definition, and it has the shape of a
        // key in real files (a ULID): where the document repeats it, it stays.
        if case var .object(members) = result.storedJSON, let original = storedJSON[Self.idMember],
           original.looseString?.trimmingCharacters(in: .whitespacesAndNewlines) == id {
            members[Self.idMember] = original
            result.storedJSON = .object(members)
        }
        return result
    }

    private static let idMember = "_TTSConfigID"
}

/// The `ttsConfig` table: the user-ordered list of cloud configs (PLAN 5.4). Called by
/// config import and the settings screens, and by `Listening`, which reads the list and
/// marks a config's first success.
///
/// Keeping keys out of the table: `insert` and `update` throw
/// `StorageError.unredactedSecret`
/// - when `SecretRedaction` still finds a secret in the JSON (the caller did not go
///   through the importer),
/// - when `SuspectedSecrets` finds one where the importer does not look (a config of a
///   shape v1 does not understand can keep its key anywhere), in the JSON or the name,
/// - when one of the `knownSecrets` the caller passes occurs in the id, the name or the
///   JSON.
/// A config refused for the second or third reason can be stored as
/// `StoredCloudConfig.removingSuspectedSecrets`. They throw `.invalidKeyFingerprint` when
/// the fingerprint has the shape of a key. All of this is a search by name and shape, not
/// a proof: see `SuspectedSecrets` for what it cannot find.
public struct CloudConfigRepository: Sendable {
    let core: DatabaseCore

    /// Adds the config at the end of the list. Throws `StorageError.duplicate` when the
    /// id is taken.
    ///
    /// - Parameter knownSecrets: the secrets the import took out of this config, which
    ///   the caller is putting in the `SecretStore`. They are searched for and not kept.
    public func insert(
        _ config: StoredCloudConfig, knownSecrets: ConfigSecrets = ConfigSecrets()
    ) async throws(StorageError) {
        let json = try Self.checkedJSON(of: config, knownSecrets: knownSecrets)
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO ttsConfig (id, sortOrder, name, json, isEnabled, tier, hasSucceededBefore,
                        requestSize, requestsPerMinute, monthlyAllowance, usageResetDay, keyFingerprint,
                        firstRequestSize, speed)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    config.id, try UserOrder.next(in: "ttsConfig", db), config.name, json, config.isEnabled,
                    config.tier.rawValue, config.hasSucceededBefore, config.requestSize, config.requestsPerMinute,
                    config.monthlyAllowance, config.usageResetDay, config.keyFingerprint, config.firstRequestSize,
                    config.speed,
                ])
        }
    }

    /// Replaces the config with the same id, except its place in the list and
    /// `hasSucceededBefore`, which stay as they are in the row: the copy a settings screen
    /// saves may be older than the config's first success. Throws `StorageError.notFound`
    /// when there is none.
    ///
    /// - Parameter knownSecrets: as for `insert`.
    public func update(
        _ config: StoredCloudConfig, knownSecrets: ConfigSecrets = ConfigSecrets()
    ) async throws(StorageError) {
        let json = try Self.checkedJSON(of: config, knownSecrets: knownSecrets)
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    UPDATE ttsConfig SET name = ?, json = ?, isEnabled = ?, tier = ?,
                        requestSize = ?, requestsPerMinute = ?, monthlyAllowance = ?, usageResetDay = ?,
                        keyFingerprint = ?, firstRequestSize = ?, speed = ?
                    WHERE id = ?
                    """,
                arguments: [
                    config.name, json, config.isEnabled, config.tier.rawValue,
                    config.requestSize, config.requestsPerMinute, config.monthlyAllowance, config.usageResetDay,
                    config.keyFingerprint, config.firstRequestSize, config.speed, config.id,
                ])
            guard db.changesCount == 1 else { throw StorageError.notFound }
        }
    }

    /// Removes the row. The caller removes the secrets from the `SecretStore`.
    public func remove(id: String) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM ttsConfig WHERE id = ?", arguments: [id])
        }
    }

    public func config(id: String) async throws(StorageError) -> StoredCloudConfig? {
        try await core.asyncRead { db in
            try Row.fetchOne(db, sql: "SELECT * FROM ttsConfig WHERE id = ?", arguments: [id]).map(Self.config)
        }
    }

    /// Every config in the user's order; the first is the primary one.
    public func all() async throws(StorageError) -> [StoredCloudConfig] {
        try await core.asyncRead(Self.fetchAll)
    }

    /// Sets the user's order: the configs named by `ids` first, in that order, the others
    /// after them as they were.
    public func reorder(_ ids: [String]) async throws(StorageError) {
        try await core.asyncWrite { try UserOrder.arrange(ids, in: "ttsConfig", $0) }
    }

    /// Records that the config returned audio. The only writer of the flag once the row
    /// exists, so it and an edit the user saves at the same moment cannot undo each other.
    public func markSucceeded(id: String) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "UPDATE ttsConfig SET hasSucceededBefore = 1 WHERE id = ?", arguments: [id])
        }
    }

    /// Sets the config's speed alone (requests-6 decision 49): a single-column write, so a
    /// speed the player or the lock screen set and an editor save at the same moment cannot
    /// undo each other. Nothing happens when there is no such config.
    public func setSpeed(_ speed: Double, id: String) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "UPDATE ttsConfig SET speed = ? WHERE id = ?", arguments: [speed, id])
        }
    }

    /// The list in the user's order: now and after every change to it.
    public func observe() -> AsyncStream<[StoredCloudConfig]> {
        core.observe(Self.fetchAll)
    }

    // MARK: - Rows

    /// The JSON text to store, after the checks that keep keys out of the table.
    private static func checkedJSON(
        of config: StoredCloudConfig, knownSecrets: ConfigSecrets
    ) throws(StorageError) -> String {
        guard SecretRedaction.redacted(config.storedJSON) == config.storedJSON,
              config.removingSuspectedSecrets(knownSecrets: knownSecrets) == config,
              !SuspectedSecrets.texts(of: knownSecrets).contains(where: { config.id.contains($0) }) else {
            throw .unredactedSecret
        }
        // The fingerprint is read back by the caller, so it is stored as it is, and only
        // one that could not be a key: `ConfigSecrets.keyFingerprint` is 16 hex digits.
        if let fingerprint = config.keyFingerprint, DiagnosticLabel(fingerprint) == nil {
            throw .invalidKeyFingerprint
        }
        return String(decoding: config.storedJSON.serialized(), as: UTF8.self)
    }

    private static func fetchAll(_ db: Database) throws -> [StoredCloudConfig] {
        try Row.fetchAll(db, sql: "SELECT * FROM ttsConfig ORDER BY sortOrder, rowid").map(config)
    }

    private static func config(_ row: Row) throws -> StoredCloudConfig {
        let text: String = row["json"]
        guard let tier = ConfigTier(rawValue: row["tier"]),
              let json = try? JSONValue.parse(Data(text.utf8)) else { throw StorageError.corruptRow }
        return StoredCloudConfig(
            id: row["id"], name: row["name"], storedJSON: json, isEnabled: row["isEnabled"], tier: tier,
            hasSucceededBefore: row["hasSucceededBefore"], requestSize: row["requestSize"],
            requestsPerMinute: row["requestsPerMinute"], monthlyAllowance: row["monthlyAllowance"],
            usageResetDay: row["usageResetDay"], keyFingerprint: row["keyFingerprint"],
            firstRequestSize: row["firstRequestSize"], speed: row["speed"])
    }
}
