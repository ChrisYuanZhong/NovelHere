import Foundation
import GRDB
import ListeningContracts
import TTSControl

/// The `linkMemory` and `configHealth` tables: `LinkMemoryStore` for `Listening` (PLAN 6.6,
/// 6.7 rule 4; design-3 §6.4).
///
/// One row per host and one per config, all written together at `savedAt`. The configs'
/// times are kept as wall-clock dates, so a relaunch ages them by the time that passed
/// (`SavedLinkMemory.agedConfigs`). A memory saved with no host and no config leaves no row
/// and reads back as nil: there is nothing to restore either way.
public struct LinkMemoryRepository: LinkMemoryStore {
    let core: DatabaseCore

    public func loadLinkMemory() throws(StorageError) -> SavedLinkMemory? {
        try core.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM linkMemory ORDER BY sortOrder")
            let configRows = try Row.fetchAll(db, sql: "SELECT * FROM configHealth ORDER BY rowid")
            guard let first = rows.first ?? configRows.first else { return nil }
            let savedAt = Date(stored: first["savedAt"])
            let links = rows.map { row in
                LinkMemory(
                    host: row["host"], lossLevel: row["lossLevel"], gateOpensInSeconds: row["gateOpensInSeconds"],
                    ceiling: row["ceiling"], ceilingSecondsLeft: row["ceilingSecondsLeft"],
                    ceilingHeldSecondsLeft: row["ceilingHeldSecondsLeft"])
            }
            let configs = try configRows.map { row in
                guard let state = ConfigHealthMemory.QuotaState(rawValue: row["quotaState"]) else {
                    throw StorageError.corruptRow
                }
                func date(_ column: String) -> Date? {
                    (row[column] as Double?).map(Date.init(stored:))
                }
                return ConfigHealthMemory(
                    configID: row["configID"], consecutive429: row["consecutive429"], first429At: date("first429At"),
                    last429At: date("last429At"), quotaState: state, quotaEnteredAt: date("quotaEnteredAt"),
                    takenAt: savedAt)
            }
            return SavedLinkMemory(savedAt: savedAt, links: links, configs: configs)
        }
    }

    /// Replaces the whole memory, hosts and configs. Throws `StorageError.duplicate` when a
    /// host or a config is listed twice; nothing is changed then.
    public func saveLinkMemory(_ memory: SavedLinkMemory) throws(StorageError) {
        try core.write { db in
            try db.execute(sql: "DELETE FROM linkMemory")
            try db.execute(sql: "DELETE FROM configHealth")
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
            let configStatement = try db.makeStatement(
                sql: """
                    INSERT INTO configHealth (configID, consecutive429, first429At, last429At, quotaState,
                        quotaEnteredAt, savedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """)
            for config in memory.configs {
                let dates = config.dates(takenAt: memory.savedAt)
                try configStatement.execute(arguments: [
                    config.configID, config.consecutive429, dates.first429At?.stored, dates.last429At?.stored,
                    config.quotaState.rawValue, dates.quotaEnteredAt?.stored, memory.savedAt.stored,
                ])
            }
        }
    }
}
