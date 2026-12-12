import Foundation
import GRDB
import TTSPlanning

/// The `replacementRule` table: the user's replacement dictionary in the order the rules
/// are applied (PLAN 6.10). Called by the rule editor and by `Listening`, which hands the
/// list to `TTSTextPipeline`.
///
/// A rule for one book is removed with that book.
public struct ReplacementRuleRepository: Sendable {
    let core: DatabaseCore

    /// Adds the rule at the end of the list, or replaces the rule with the same id in its
    /// place. Throws `StorageError.unknownBook` when the rule names a book without a row.
    public func save(_ rule: ReplacementRule) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(
                sql: """
                    INSERT INTO replacementRule (id, sortOrder, pattern, replacement, isRegex, scope, isEnabled, bookID)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (id) DO UPDATE SET
                        pattern = excluded.pattern, replacement = excluded.replacement, isRegex = excluded.isRegex,
                        scope = excluded.scope, isEnabled = excluded.isEnabled, bookID = excluded.bookID
                    """,
                arguments: [
                    rule.id.uuidString, try UserOrder.next(in: "replacementRule", db), rule.pattern, rule.replacement,
                    rule.isRegex, rule.scope.rawValue, rule.isEnabled, rule.bookID,
                ])
        }
    }

    public func remove(id: UUID) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM replacementRule WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// Every rule, in order.
    public func all() async throws(StorageError) -> [ReplacementRule] {
        try await core.asyncRead { try Self.fetch($0, bookID: nil) }
    }

    /// The rules that apply to one book, in order: the rules for every book and its own.
    public func rules(forBook bookID: String) async throws(StorageError) -> [ReplacementRule] {
        try await core.asyncRead { try Self.fetch($0, bookID: bookID) }
    }

    /// Sets the order: the rules named by `ids` first, in that order, the others after
    /// them as they were.
    public func reorder(_ ids: [UUID]) async throws(StorageError) {
        try await core.asyncWrite { try UserOrder.arrange(ids.map(\.uuidString), in: "replacementRule", $0) }
    }

    /// Every rule in order: now and after every change to the list.
    public func observe() -> AsyncStream<[ReplacementRule]> {
        core.observe { try Self.fetch($0, bookID: nil) }
    }

    /// Every rule, or with a book the rules that apply to it.
    private static func fetch(_ db: Database, bookID: String?) throws -> [ReplacementRule] {
        try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM replacementRule
                WHERE :bookID IS NULL OR bookID IS NULL OR bookID = :bookID
                ORDER BY sortOrder, rowid
                """,
            arguments: ["bookID": bookID]
        ).map { row in
            guard let scope = ReplacementRule.Scope(rawValue: row["scope"]) else { throw StorageError.corruptRow }
            return ReplacementRule(
                id: try UUID(stored: row["id"]), pattern: row["pattern"], replacement: row["replacement"],
                isRegex: row["isRegex"], scope: scope, isEnabled: row["isEnabled"], bookID: row["bookID"])
        }
    }
}
