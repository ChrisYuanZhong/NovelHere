import CoreModel
import Foundation
import GRDB
import TTSControl

/// The `usage` and `usageLoss` tables: `UsageStore` for every `UsageLedger` (PLAN 6.6),
/// and the current figures for the usage meter.
///
/// The arithmetic (periods, reservations, what a killed process left pending) is the
/// ledger's; this type stores what the ledger hands it and gives it back.
///
/// A key fingerprint is whatever names the key for the ledger; in the app that is
/// `ConfigSecrets.keyFingerprint`. The tables hold a digest of it (`storedName`), never the
/// string itself: every fingerprint the contract allows is accepted, a whole hash as well
/// as a short one, and a caller that passes the key itself by mistake still puts no key in
/// the database. A ledger cannot report a refused save to anyone, so nothing is refused.
public struct UsageRepository: UsageStore {
    let core: DatabaseCore

    // MARK: - UsageStore

    public func loadTotals(for key: UsageRecordKey) throws(StorageError) -> UsageTotals? {
        let name = Self.storedName(of: key.keyFingerprint)
        return try core.read { try Self.fetchTotals($0, name: name, period: key.period) }
    }

    public func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) throws(StorageError) {
        let name = Self.storedName(of: key.keyFingerprint)
        try core.write { db in
            try db.execute(
                sql: """
                    INSERT INTO usage (keyFingerprint, period, committed, lost, pending) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT (keyFingerprint, period) DO UPDATE SET
                        committed = excluded.committed, lost = excluded.lost, pending = excluded.pending
                    """,
                arguments: [name, key.period.id, totals.committed, totals.lost, totals.pending])
        }
    }

    public func loadLossRecord(keyFingerprint: String) throws(StorageError) -> [RecordedLoss] {
        let name = Self.storedName(of: keyFingerprint)
        return try core.read { db in
            try Row.fetchAll(
                db, sql: "SELECT date, counted FROM usageLoss WHERE keyFingerprint = ? ORDER BY id",
                arguments: [name]
            ).map { RecordedLoss(date: Date(stored: $0["date"]), counted: $0["counted"]) }
        }
    }

    /// Replaces the key's whole record, in one transaction.
    public func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) throws(StorageError) {
        let name = Self.storedName(of: keyFingerprint)
        try core.write { db in
            try db.execute(sql: "DELETE FROM usageLoss WHERE keyFingerprint = ?", arguments: [name])
            let statement = try db.makeStatement(
                sql: "INSERT INTO usageLoss (keyFingerprint, date, counted) VALUES (?, ?, ?)")
            for loss in losses {
                try statement.execute(arguments: [name, loss.date.stored, loss.counted])
            }
        }
    }

    // MARK: - Observation

    /// The stored totals of the period that contains "now" on the database's `DateSource`,
    /// for a key whose month starts on `resetDay` (UTC): now and after every change to the
    /// usage table. All zero while the period has no record. The period is worked out
    /// again at every change, so the first request of a new month moves the stream on.
    ///
    /// A ledger writes every change through, so this is what `UsageLedger.totals()`
    /// returns, without asking the ledger.
    public func observeCurrentTotals(keyFingerprint: String, resetDay: Int) -> AsyncStream<UsageTotals> {
        let dateSource = core.dateSource
        let name = Self.storedName(of: keyFingerprint)
        return core.observe { db in
            // Every period of the key is read, so the observed region does not depend on
            // which period is the current one.
            let rows = try Row.fetchAll(
                db, sql: "SELECT period, committed, lost, pending FROM usage WHERE keyFingerprint = ?",
                arguments: [name])
            let current = UsagePeriod.containing(dateSource.now(), resetDay: resetDay).id
            return rows.first { ($0["period"] as String) == current }.map(Self.totals) ?? UsageTotals()
        }
    }

    // MARK: - Rows

    /// What the `keyFingerprint` column of both tables holds for a caller's fingerprint:
    /// 16 hex digits of a SHA-256 over a fixed prefix and the fingerprint. The same
    /// fingerprint always gives the same name, and the name says nothing about it.
    static func storedName(of keyFingerprint: String) -> String {
        String(StableHash.sha256Hex("novelhere.usage-key.v1\n" + keyFingerprint).prefix(16))
    }

    private static func fetchTotals(_ db: Database, name: String, period: UsagePeriod) throws -> UsageTotals? {
        try Row.fetchOne(
            db, sql: "SELECT committed, lost, pending FROM usage WHERE keyFingerprint = ? AND period = ?",
            arguments: [name, period.id]
        ).map(totals)
    }

    private static func totals(_ row: Row) -> UsageTotals {
        UsageTotals(committed: row["committed"], lost: row["lost"], pending: row["pending"])
    }
}
