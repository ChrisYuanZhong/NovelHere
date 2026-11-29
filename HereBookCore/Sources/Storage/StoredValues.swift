import Foundation

/// How values that are not numbers or plain text are kept in a column.
enum StoredJSON {
    /// Deterministic JSON text (sorted keys), so equal values give equal rows.
    static func text<Value: Encodable>(_ value: Value) throws(StorageError) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { throw .invalidValue }
        return String(decoding: data, as: UTF8.self)
    }

    static func value<Value: Decodable>(_ type: Value.Type, from text: String) throws(StorageError) -> Value {
        guard let value = try? JSONDecoder().decode(type, from: Data(text.utf8)) else { throw .corruptRow }
        return value
    }
}

/// A date column holds seconds since the reference date (1 January 2001, UTC), which is
/// what `Date` itself holds: a date read back is equal to the one written, to the last
/// bit. In the sqlite3 shell: `datetime(column + 978307200, 'unixepoch')`.
extension Date {
    var stored: Double { timeIntervalSinceReferenceDate }

    init(stored: Double) {
        self.init(timeIntervalSinceReferenceDate: stored)
    }
}

extension UUID {
    /// Nil-checked decoding of a UUID column.
    init(stored text: String) throws(StorageError) {
        guard let id = UUID(uuidString: text) else { throw .corruptRow }
        self = id
    }
}
