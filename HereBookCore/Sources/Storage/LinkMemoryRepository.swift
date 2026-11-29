import Foundation
import GRDB
import ListeningContracts
import TTSControl

/// The `linkMemory` table: `LinkMemoryStore` for `Listening` (PLAN 6.6, 6.7 rule 4).
///
/// One row per host, all written together. A memory saved with no host leaves no row and
/// reads back as nil: there is nothing to restore either way.
public struct LinkMemoryRepository: LinkMemoryStore {
    let core: DatabaseCore

    public func loadLinkMemory() throws(StorageError) -> SavedLinkMemory? {
        try core.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM linkMemory ORDER BY sortOrder")
            guard let first = rows.first else { return nil }
            let links = rows.map { row in
                LinkMemory(
                    host: row["host"], lossLevel: row["lossLevel"], gateOpensInSeconds: row["gateOpensInSeconds"],
                    ceiling: row["ceiling"], ceilingSecondsLeft: row["ceilingSecondsLeft"],
                    ceilingHeldSecondsLeft: row["ceilingHeldSecondsLeft"])
            }
            return SavedLinkMemory(savedAt: Date(stored: first["savedAt"]), links: links)
        }
    }

    /// Replaces the whole memory. Throws `StorageError.duplicate` when a host is listed
    /// twice; nothing is changed then.
    public func saveLinkMemory(_ memory: SavedLinkMemory) throws(StorageError) {
        try core.write { db in
            try db.execute(sql: "DELETE FROM linkMemory")
            let statement = try db.makeStatement(
                sql: """
                    INSERT INTO linkMemory (host, sortOrder, lossLevel, gateOpensInSeconds, ceiling,
                        ceilingSecondsLeft, ceilingHeldSecondsLeft, savedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """)
            for (order, link) in memory.links.enumerated() {
                try statement.execute(arguments: [
                    link.host, order, link.lossLevel, link.gateOpensInSeconds, link.ceiling,
                    link.ceilingSecondsLeft, link.ceilingHeldSecondsLeft, memory.savedAt.stored,
                ])
            }
        }
    }
}
