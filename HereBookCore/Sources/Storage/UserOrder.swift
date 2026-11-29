import GRDB

/// The `sortOrder` column of the tables whose rows the user arranges (`ttsConfig`,
/// `replacementRule`): rows are listed by it, a new row goes to the end.
enum UserOrder {
    /// The `sortOrder` of a row appended to `table`.
    static func next(in table: String, _ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder), -1) + 1 FROM \(table)") ?? 0
    }

    /// Puts the rows named by `ids` first, in that order; rows not named follow in the
    /// order they had. Ids without a row are ignored.
    static func arrange(_ ids: [String], in table: String, _ db: Database) throws {
        let current = try String.fetchAll(db, sql: "SELECT id FROM \(table) ORDER BY sortOrder, rowid")
        let existing = Set(current)
        var seen = Set<String>()
        let named = ids.filter { existing.contains($0) && seen.insert($0).inserted }
        let arranged = named + current.filter { !seen.contains($0) }
        let statement = try db.makeStatement(sql: "UPDATE \(table) SET sortOrder = ? WHERE id = ?")
        for (order, id) in arranged.enumerated() {
            try statement.execute(arguments: [order, id])
        }
    }
}
