import Foundation
import GRDB

/// The name of a setting, the type of its value and what it is while the user has not
/// set it. Keys are constants defined where the setting is used (`ListeningSettings` for
/// the listening pipeline, the app for its own).
public struct SettingKey<Value: Sendable & Equatable>: Sendable {
    /// The row's key. Never reused for another meaning or another type.
    public let name: String
    public let defaultValue: Value

    /// The row's text for a value.
    let encode: @Sendable (Value) throws(StorageError) -> String
    /// Nil when the row's text is not a value of this setting.
    let decode: @Sendable (String) -> Value?

    /// A setting that is one value: a number, a flag, a string, an enum with raw values,
    /// or an optional of one. A stored value that cannot be read as `Value` gives the
    /// default (a setting whose type changed between versions starts over).
    ///
    /// Not for a struct: its synthesized decoding fails as a whole when one member is
    /// missing, so the version of the app that adds a member would read every user's
    /// setting as the default of all of them. Give a struct a stored form.
    public init(_ name: String, default defaultValue: Value) where Value: Codable {
        self.init(name, default: defaultValue, stored: { $0 }, value: { $0 })
    }

    /// A setting with several members, kept in a stored form of its own, so that the
    /// row's shape is decided here and not by the coding of a type another module owns.
    ///
    /// `Stored` decides what happens to a row written by another version of the app: make
    /// every member optional and decode each one by itself, and `value` fills what is
    /// missing or unreadable with that member's default. A row that is not `Stored` at
    /// all gives the default.
    public init<Stored: Codable & SendableMetatype>(
        _ name: String, default defaultValue: Value,
        stored: @escaping @Sendable (Value) -> Stored, value: @escaping @Sendable (Stored) -> Value
    ) {
        self.name = name
        self.defaultValue = defaultValue
        encode = { (settingValue: Value) throws(StorageError) -> String in
            try StoredJSON.text(stored(settingValue))
        }
        decode = { text in (try? StoredJSON.value(Stored.self, from: text)).map(value) }
    }
}

/// The `settings` table: typed values by key. Called by the settings screens and by
/// whatever a setting steers.
public struct SettingsRepository: Sendable {
    let core: DatabaseCore

    /// The stored value, or the key's default when none is stored or the stored one
    /// cannot be read by the key (see `SettingKey`).
    public func value<Value>(for key: SettingKey<Value>) async throws(StorageError) -> Value {
        try await core.asyncRead { try Self.fetch(key, $0) }
    }

    public func set<Value>(_ value: Value, for key: SettingKey<Value>) async throws(StorageError) {
        let text = try key.encode(value)
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO settings (key, value) VALUES (?, ?)
                    ON CONFLICT (key) DO UPDATE SET value = excluded.value
                    """,
                arguments: [key.name, text])
        }
    }

    /// Forgets the stored value: the setting is at its default again.
    public func reset<Value>(_ key: SettingKey<Value>) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [key.name])
        }
    }

    /// The setting's value: now and whenever it changes.
    public func observe<Value>(_ key: SettingKey<Value>) -> AsyncStream<Value> {
        core.observe { try Self.fetch(key, $0) }
    }

    private static func fetch<Value>(_ key: SettingKey<Value>, _ db: Database) throws -> Value {
        guard let text = try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key.name]),
              let value = key.decode(text) else { return key.defaultValue }
        return value
    }
}
