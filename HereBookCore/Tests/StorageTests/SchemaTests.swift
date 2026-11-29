import Foundation
import GRDB
import ListeningContracts
import Testing
@testable import Storage

@Suite struct SchemaTests {
    static let tables = [
        "audioPiece", "book", "bookmark", "chapter", "diagnostic", "linkMemory", "offlineJob", "position",
        "replacementRule", "settings", "ttsConfig", "usage", "usageLoss",
    ]

    @Test func migratingAnEmptyFileCreatesEveryTableOfThePlan() throws {
        let directory = try TemporaryDirectory()
        let database = try directory.open()
        database.diagnostics.flush()

        let raw = try RawConnection(directory.databaseURL)
        let tables = try raw.strings(
            """
            SELECT name FROM sqlite_master
            WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations' ORDER BY name
            """)
        #expect(tables == Self.tables)
        #expect(try raw.strings("SELECT identifier FROM grdb_migrations") == ["v1"])
        #expect(try raw.strings("SELECT name FROM sqlite_master WHERE type = 'index' AND name = 'audioPiece_place'").count == 1)
    }

    @Test func theDirectoryOfTheFileIsCreated() throws {
        let directory = try TemporaryDirectory()
        #expect(!FileManager.default.fileExists(atPath: directory.databaseURL.deletingLastPathComponent().path))
        _ = try directory.open()
        #expect(FileManager.default.fileExists(atPath: directory.databaseURL.path))
    }

    /// What `StorageDatabase` promises about a commit that has returned: the log is synced
    /// at every commit (FULL), the flush through the drive's cache is asked for at
    /// checkpoints only. The writer is the connection that commits and checkpoints.
    @Test func aFileDatabaseIsInWALModeAndSyncsTheLogAtEveryCommit() throws {
        let directory = try TemporaryDirectory()
        let database = try directory.open()
        #expect(try database.strings("PRAGMA journal_mode") == ["wal"])
        let (synchronous, fullfsync, checkpointFullfsync) = try database.core.writer.writeWithoutTransaction { db in
            (try Int.fetchOne(db, sql: "PRAGMA synchronous"), try Int.fetchOne(db, sql: "PRAGMA fullfsync"),
             try Int.fetchOne(db, sql: "PRAGMA checkpoint_fullfsync"))
        }
        // 2 = FULL.
        #expect(synchronous == 2)
        #expect(fullfsync == 0)
        #expect(checkpointFullfsync == 1)
        #expect(try database.strings("PRAGMA foreign_keys") == ["1"])
    }

    /// A step that is written is never edited: a database in the field has run it and
    /// will not run it again. The schema that step "v1" leaves behind is compared with
    /// the text it had when it was written (Fixtures/schema-v1.sql). A change to the
    /// schema is a new step, with a fixture of its own.
    @Test func theFirstSchemaStepIsFrozen() throws {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: "v1")
        let statements = try queue.read { db in
            try String.fetchAll(
                db,
                sql: """
                    SELECT sql FROM sqlite_master
                    WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'
                    ORDER BY tbl_name, type DESC, name
                    """)
        }
        let schema = statements.map { $0 + ";" }.joined(separator: "\n\n") + "\n"

        let fixtures = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let frozen = try String(contentsOf: fixtures.appendingPathComponent("schema-v1.sql"), encoding: .utf8)
        let changed = zip(schema.split(separator: "\n"), frozen.split(separator: "\n")).first { $0 != $1 }
            .map { "now: \($0.0) / frozen: \($0.1)" }
        #expect(changed == nil, "the first line of step v1 that differs from the frozen text")
        #expect(schema == frozen)
    }

    @Test func openingAgainRunsNoStepTwiceAndKeepsTheRows() async throws {
        let directory = try TemporaryDirectory()
        let sample = Sample.book()
        do {
            let database = try directory.open()
            try database.books.insert(sample.book, chapters: sample.chapters)
            database.diagnostics.flush()
        }
        let database = try directory.open()
        #expect(try database.books.book(id: sample.book.id) == sample.book)
        #expect(try database.books.chapters(bookID: sample.book.id) == sample.chapters)
        // The first opening ran one step and said so; the second ran none.
        let migrations = try await database.diagnostics.page(limit: 10, kind: .storage)
        #expect(migrations.map(\.event) == [.storage(StorageDiagnostic(.migrated, count: 1))])
    }

    @Test func aFileWithStepsOfALaterVersionIsNotOpened() throws {
        let directory = try TemporaryDirectory()
        do {
            let database = try directory.open()
            try database.execute("INSERT INTO grdb_migrations (identifier) VALUES ('v999')")
        }
        #expect(throws: StorageError.newerSchema) { try directory.open() }
    }

    @Test func aFileThatIsNotADatabaseGivesACodeAndNoMessage() throws {
        let directory = try TemporaryDirectory()
        try FileManager.default.createDirectory(
            at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 8_192).write(to: directory.databaseURL)
        // SQLITE_NOTADB.
        #expect(throws: StorageError.database(code: 26)) { try directory.open() }
    }

    @Test func aDirectoryThatCannotBeMadeIsAFileError() throws {
        let directory = try TemporaryDirectory()
        let blocker = directory.url.appendingPathComponent("blocker")
        try Data("in the way".utf8).write(to: blocker)
        #expect {
            try StorageDatabase(
                fileURL: blocker.appendingPathComponent("Database/herebook.sqlite"), dateSource: ManualDateSource(Sample.now))
        } throws: { error in
            if case StorageError.file = error { true } else { false }
        }
    }

    @Test func everyTableIsStrictAndReportsItsChanges() throws {
        let (database, _) = try makeDatabase()
        let definitions = try database.strings(
            "SELECT sql FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'")
            .compactMap { $0 }
        #expect(definitions.count == Self.tables.count)
        for definition in definitions {
            #expect(definition.hasSuffix(") STRICT"))
            // SQLite reports no change of a WITHOUT ROWID table, so it could not be observed.
            #expect(!definition.uppercased().contains("WITHOUT ROWID"))
        }
        // STRICT: a value of the wrong type is an error, not a silent conversion.
        #expect(throws: (any Error).self) {
            try database.execute("INSERT INTO settings (key, value) VALUES ('k', x'0102')")
        }
        #expect(throws: (any Error).self) {
            try database.execute("INSERT INTO usage (keyFingerprint, period, committed, lost, pending) VALUES ('k', 'p', 'many', 0, 0)")
        }
    }
}
