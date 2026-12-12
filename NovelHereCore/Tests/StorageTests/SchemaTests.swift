import CoreModel
import Foundation
import GRDB
import ListeningContracts
import Testing
@testable import Storage

@Suite struct SchemaTests {
    static let tables = [
        "activeListening", "audioPiece", "book", "bookmark", "chapter", "configHealth", "diagnostic", "download", "downloadVoice",
        "linkMemory", "position", "replacementRule", "settings", "ttsConfig", "usage", "usageLoss",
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
        #expect(try raw.strings("SELECT identifier FROM grdb_migrations") == ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9"])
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
    /// will not run it again. The schema each step leaves behind is compared with the text
    /// it had when it was written (Fixtures/schema-<step>.sql). A change to the schema is a
    /// new step, with a fixture of its own.
    @Test(arguments: ["v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9"])
    func everySchemaStepIsFrozen(step: String) throws {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: step)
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
        let frozen = try String(contentsOf: fixtures.appendingPathComponent("schema-\(step).sql"), encoding: .utf8)
        let changed = zip(schema.split(separator: "\n"), frozen.split(separator: "\n")).first { $0 != $1 }
            .map { "now: \($0.0) / frozen: \($0.1)" }
        #expect(changed == nil, "the first line of step \(step) that differs from the frozen text")
        #expect(schema == frozen)
    }

    /// A database made by the first schema keeps its pieces through step v2; they have no
    /// speech start, and pieces stored after it keep theirs.
    @Test func theSpeechStartStepKeepsStoredPieces() throws {
        let directory = try TemporaryDirectory()
        let old = Sample.piece(state: .complete)
        do {
            try FileManager.default.createDirectory(
                at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file as a v1 build left it, with a piece written in v1's columns.
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v1")
            let columns = zip(PieceColumns.replacedNames, try PieceColumns(old).replaced).filter { $0.0 != "speechStart" }
            try queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO book (id, title, format, sourceFileName, toc, chapterCount, importedAt)
                        VALUES (?, 'T', 'txt', 'a.txt', '[]', 1, 0)
                        """,
                    arguments: [old.piece.bookID])
                try db.execute(
                    sql: """
                        INSERT INTO audioPiece (\(columns.map(\.0).joined(separator: ", ")), isPinned, lastPlayed, id)
                        VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")), 0, NULL, ?)
                        """,
                    arguments: StatementArguments(columns.map(\.1) + [old.id.uuidString]))
            }
        }
        let database = try directory.open()
        let read = try #require(try database.audioPieces.record(id: old.id))
        #expect(read.speechStart == nil)
        #expect(read.speechEnd == old.speechEnd)
        #expect(read.piece == old.piece)

        var new = Sample.piece(state: .complete)
        new.speechStart = 0.13
        try database.audioPieces.insert(new)
        #expect(try database.audioPieces.record(id: new.id)?.speechStart == 0.13)
        new.speechStart = 0.14
        try database.audioPieces.update(new)
        #expect(try database.audioPieces.record(id: new.id)?.speechStart == 0.14)
    }

    /// Step v5 (requests-6 decisions 49, 51): a database as build 6 left it, with the one
    /// speed 1.35× and Play First = Downloads, gives every config and the on-device voice
    /// 1.35× and the order Downloads, Current, Short-term Buffer. The old rows stay.
    @Test func stepV5GivesEveryVoiceTheSpeedAndMakesTheOrder() async throws {
        let (database, directory) = try Self.v4Database(settings: [
            ("listening.playbackRate", "1.35"), ("listening.playFirst", #""downloads""#),
        ])
        defer { _ = directory }
        #expect(try await database.cloudConfigs.config(id: "a")?.speed == 1.35)
        #expect(try await database.cloudConfigs.config(id: "b")?.speed == 1.35)
        #expect(try await database.settings.value(for: ListeningSettings.onDeviceSpeed) == 1.35)
        #expect(try await database.settings.value(for: ListeningSettings.playFirstOrder).sources == [.downloads, .current, .buffer])
        #expect(try await database.settings.value(for: ListeningSettings.playbackRate) == 1.35)
        #expect(try await database.settings.value(for: ListeningSettings.playFirst) == .downloads)
    }

    /// With no speed stored (1×, the old default) the configs stay at nil (1×) and the
    /// on-device speed gets no row; Play First = Current makes no order row.
    @Test func stepV5WithNothingStoredKeepsTheDefaults() async throws {
        let (database, directory) = try Self.v4Database(settings: [("listening.playFirst", #""current""#)])
        defer { _ = directory }
        #expect(try await database.cloudConfigs.config(id: "a")?.speed == nil)
        #expect(try await database.settings.value(for: ListeningSettings.onDeviceSpeed) == 1)
        #expect(try await database.settings.value(for: ListeningSettings.playFirstOrder) == .default)
        #expect(try database.strings("SELECT key FROM settings ORDER BY key") == ["listening.playFirst"])
        // A 1× stored the way build 6 wrote it ("1").
        let (one, oneDirectory) = try Self.v4Database(settings: [("listening.playbackRate", "1")])
        defer { _ = oneDirectory }
        #expect(try await one.cloudConfigs.config(id: "b")?.speed == 1)
    }

    /// Step v7 (decision 81): every `.unusable` row an earlier build wrote goes, once (a
    /// verdict of the removed silent-or-too-short check cannot be told from a 400 or 415);
    /// the other rows stay, and a verdict written after the step stays too.
    @Test func stepV7DeletesEveryUnusableRowOnce() throws {
        let directory = try TemporaryDirectory()
        let complete = Sample.piece(start: 0, state: .complete)
        let partial = Sample.piece(start: 30, state: .partial)
        let unusable = Sample.piece(start: 60, state: .unusable)
        do {
            try FileManager.default.createDirectory(
                at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            // A file as a v6 build left it.
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v6")
            try queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO book (id, title, format, sourceFileName, toc, chapterCount, importedAt)
                        VALUES (?, 'T', 'txt', 'a.txt', '[]', 1, 0)
                        """,
                    arguments: [complete.piece.bookID])
                for record in [complete, partial, unusable] {
                    try db.execute(
                        sql: """
                            INSERT INTO audioPiece (\(PieceColumns.replacedList), isPinned, lastPlayed, id)
                            VALUES (\(PieceColumns.replacedPlaceholders), 0, NULL, ?)
                            """,
                        arguments: StatementArguments(try PieceColumns(record).replaced + [record.id.uuidString]))
                }
            }
        }
        let later = Sample.piece(start: 90, state: .unusable)
        do {
            let database = try directory.open()
            #expect(try database.audioPieces.summaries(bookID: nil).map(\.id) == [complete.id, partial.id])
            try database.audioPieces.insert(later)
            database.diagnostics.flush()
        }
        let reopened = try directory.open()
        #expect(try reopened.audioPieces.summaries(bookID: nil).map(\.id) == [complete.id, partial.id, later.id])
    }

    /// Step v8 (decision 91): the active listening progress starts as the book whose
    /// listening position was saved last, which the launch reopened before the step; none
    /// with no listening position.
    @Test func stepV8MakesTheNewestListeningPositionTheActiveOne() throws {
        let cases: [(rows: [(String, Double)], active: [String])] = [
            ([("a", 10), ("b", 30), ("c", 20)], ["b"]), ([], []),
        ]
        for (rows, active) in cases {
            let queue = try DatabaseQueue()
            try Schema.migrator.migrate(queue, upTo: "v7")
            try queue.write { db in
                for id in ["a", "b", "c"] {
                    try db.execute(
                        sql: """
                            INSERT INTO book (id, title, format, sourceFileName, toc, chapterCount, importedAt)
                            VALUES (?, 'T', 'txt', 'a.txt', '[]', 1, 0)
                            """,
                        arguments: [id])
                }
                // A newer reading position does not count.
                try db.execute(
                    sql: """
                        INSERT INTO position (bookID, kind, chapterIndex, utf16Offset, chapterTextHash, updatedAt)
                        VALUES ('a', 'reading', 0, 0, 'h', 99)
                        """)
                for (id, updatedAt) in rows {
                    try db.execute(
                        sql: """
                            INSERT INTO position (bookID, kind, chapterIndex, utf16Offset, chapterTextHash, updatedAt)
                            VALUES (?, 'listening', 0, 0, 'h', ?)
                            """,
                        arguments: [id, updatedAt])
                }
            }
            try Schema.migrator.migrate(queue, upTo: "v8")
            #expect(try queue.read { try String.fetchAll($0, sql: "SELECT bookID FROM activeListening") } == active)
        }
    }

    /// A database migrated up to v4 with two configs and `settings`, then opened.
    static func v4Database(settings: [(String, String)]) throws -> (StorageDatabase, TemporaryDirectory) {
        let directory = try TemporaryDirectory()
        try FileManager.default.createDirectory(
            at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v4")
            try queue.write { db in
                for (index, id) in ["a", "b"].enumerated() {
                    try db.execute(
                        sql: """
                            INSERT INTO ttsConfig (id, sortOrder, name, json, isEnabled, tier, hasSucceededBefore)
                            VALUES (?, ?, ?, '{}', 1, 'f0', 0)
                            """,
                        arguments: [id, index, id])
                }
                for (key, value) in settings {
                    try db.execute(sql: "INSERT INTO settings (key, value) VALUES (?, ?)", arguments: [key, value])
                }
            }
        }
        return (try directory.open(), directory)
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
        // The first opening ran every step and said so; the second ran none.
        let migrations = try await database.diagnostics.page(limit: 10, kind: .storage)
        #expect(migrations.map(\.event) == [.storage(StorageDiagnostic(.migrated, count: 9))])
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
                fileURL: blocker.appendingPathComponent("Database/novelhere.sqlite"), dateSource: ManualDateSource(Sample.now))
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
