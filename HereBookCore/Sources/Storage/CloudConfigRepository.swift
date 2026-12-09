import Foundation
import GRDB
import ListeningContracts
import TTSConfig
import TTSControl

/// One cloud voice config as it is stored (PLAN 5.1-5.4, 11): the voice's settings as JSON
/// in the other app's format (`StoredConfigReader`, `AzureVoiceConfig.makeIReadNoteJSON`),
/// and what the user and the app have set on it since.
///
/// The key is not here. It is in the `SecretStore` under `secretReference`.
public struct StoredCloudConfig: Sendable, Equatable, Identifiable {
    /// A UUID for a voice added with Add Voice; for one an earlier build imported, the
    /// file's `_TTSConfigID` (or "hb-" and a hash of its JSON).
    public var id: String
    public var name: String
    /// The row's JSON: what `makeIReadNoteJSON` wrote, or the file an earlier build
    /// imported, kept as it was (decision 87) but for `{{HEREBOOK_SECRET}}` where its key
    /// was, which nothing reads.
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
    /// `FirstRequestSize.defaultCharacters`.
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
    /// The voice's own speed (requests-6 decision 49), within the voice's own range
    /// (`VoiceSpeeds.range(of:)`: 0.5–2, 0.25–4 for an OpenAI-compatible voice); nil = 1×. Set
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

    /// Where this config's secrets are.
    public var secretReference: SecretReference { SecretReference(configID: id) }
}

/// The `ttsConfig` table: the user-ordered list of cloud configs (PLAN 5.4). Called by
/// the facade's Add Voice, voice editor and settings, and by `Listening`, which reads the
/// list and marks a config's first success.
///
/// Keeping the key out of the table (the database goes into device backups, PLAN 11):
/// `insert` and `update` throw `StorageError.unredactedSecret` when the config's key, which
/// the caller passes as `knownSecrets`, is in the row: in the id, the name, or a string or
/// member name of the JSON (decoded, so no escaping hides it). A key shorter than
/// `shortestSearchedKey` is not looked for. That is a fact about the one key the caller
/// knows, not a search for anything shaped like a key (decision 87). They throw
/// `.invalidKeyFingerprint` when the fingerprint has the shape of a key.
public struct CloudConfigRepository: Sendable {
    let core: DatabaseCore

    /// Adds the config at the end of the list. Throws `StorageError.duplicate` when the
    /// id is taken.
    ///
    /// - Parameter knownSecrets: the config's Keychain item, which the caller stores or
    ///   has stored in the `SecretStore`. Its key is looked for in the row and not kept.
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
    /// - Parameters:
    ///   - knownSecrets: as for `insert`.
    ///   - setsKeyUsageResetDay: the config's `usageResetDay` is also written on every
    ///     other config with its key fingerprint (owner question 24: the usage is the key's,
    ///     counted from the first of its configs that sets a day, so its configs keep one),
    ///     in the same transaction, and only that column of them. Nothing more when the
    ///     config has no day or no key.
    public func update(
        _ config: StoredCloudConfig, knownSecrets: ConfigSecrets = ConfigSecrets(), setsKeyUsageResetDay: Bool = false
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
            if setsKeyUsageResetDay, let day = config.usageResetDay, let keyFingerprint = config.keyFingerprint {
                try db.execute(
                    sql: "UPDATE ttsConfig SET usageResetDay = ? WHERE keyFingerprint = ?", arguments: [day, keyFingerprint])
            }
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

    /// A key shorter than this is not looked for: it would be found in ordinary words.
    /// Azure's keys have 32 or 84 characters.
    static let shortestSearchedKey = 6

    /// The JSON text to store, after the checks that keep the key out of the table.
    private static func checkedJSON(
        of config: StoredCloudConfig, knownSecrets: ConfigSecrets
    ) throws(StorageError) -> String {
        if let key = knownSecrets.primary?.trimmingCharacters(in: .whitespacesAndNewlines),
           key.count >= shortestSearchedKey,
           holds(config.id, key) || holds(config.name, key) || contains(key, in: config.storedJSON) {
            throw .unredactedSecret
        }
        // The fingerprint is read back by the caller, so it is stored as it is, and only
        // one that could not be a key: `ConfigSecrets.keyFingerprint` is 16 hex digits.
        if let fingerprint = config.keyFingerprint, DiagnosticLabel(fingerprint) == nil {
            throw .invalidKeyFingerprint
        }
        return String(decoding: config.storedJSON.serialized(), as: UTF8.self)
    }

    /// `text` is in a string or a member name of `json`, at any depth.
    private static func contains(_ text: String, in json: JSONValue) -> Bool {
        switch json {
        case let .string(value): holds(value, text)
        case let .array(items): items.contains { contains(text, in: $0) }
        case let .object(members): members.contains { holds($0.key, text) || contains(text, in: $0.value) }
        case .null, .bool, .int, .double: false
        }
    }

    /// `text`'s bytes are in `value`'s. Not `String.contains`, which compares `Character`s:
    /// a mark joined to the key's last letter (a combining accent, a zero-width joiner, a
    /// variation selector, a skin-tone modifier) makes one `Character` of the two, and the
    /// key would not be found although every byte of it is stored.
    private static func holds(_ value: String, _ text: String) -> Bool {
        value.utf8.contains(text.utf8)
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
