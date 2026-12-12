import Foundation
import GRDB
import ListeningContracts

/// NovelHere's SQLite database (PLAN 11): the one object the app opens at launch and takes
/// every repository from.
///
/// Opened by the app target with a file in Application Support, and by tests in memory.
/// The file is part of device backups (books, positions, bookmarks, rules, configs without
/// keys); it holds no secret (`CloudConfigRepository`) and no audio.
///
/// The repositories are values that share this connection. Those that implement a contract
/// of `ListeningContracts` are synchronous, as the contracts are; the others are `async`.
/// Every method is one transaction.
///
/// What "durable" means for a file database: a change whose call has returned survives
/// the death of the process and a crash of the system, because the log is synced at every
/// commit (`synchronous = FULL`). It is not flushed through the drive's own cache at
/// every commit (`fullfsync` stays off: that flush would be paid at every sentence
/// boundary, where the playhead is written), so a power cut can lose the last commits.
/// The log is checksummed and checkpoints do flush through (`checkpoint_fullfsync`), so
/// what is lost is a whole number of the newest transactions. Callers are built for that:
/// a piece whose `.complete` row is lost is found again as a leftover by `AudioStore`,
/// and a lost usage write makes the meter read low by one request.
public final class StorageDatabase: Sendable {
    /// `BookCatalog`, and the book list for the UI.
    public let books: BookRepository
    /// `AudioPieceIndex`. `AudioStore` is its only caller.
    public let audioPieces: AudioPieceRepository
    /// `UsageStore` for every `UsageLedger`, and the usage meter for the UI.
    public let usage: UsageRepository
    /// `LinkMemoryStore`.
    public let linkMemory: LinkMemoryRepository
    /// `DiagnosticsSink`, and the log for the UI.
    public let diagnostics: DiagnosticsLog
    public let positions: PositionRepository
    public let bookmarks: BookmarkRepository
    public let cloudConfigs: CloudConfigRepository
    public let replacementRules: ReplacementRuleRepository
    /// The downloads for offline listening (design-3 §4.1).
    public let downloads: DownloadRepository
    public let settings: SettingsRepository

    let core: DatabaseCore

    /// How long a connection waits for a lock held by another connection to the file.
    static let busyTimeoutSeconds: TimeInterval = 2

    /// Opens (and if needed creates and migrates) the database file at `url`, in WAL mode
    /// with a pool of readers, so the UI reads while a write is running. The directory is
    /// created when missing. On iOS the database files get the protection "complete until
    /// first user authentication", so playback with the screen locked can read and write.
    ///
    /// - Parameters:
    ///   - dateSource: the wall clock for everything this module stamps.
    ///   - diagnosticsCapacity: rows the diagnostics log keeps.
    public convenience init(
        fileURL url: URL, dateSource: any DateSource = SystemDateSource(),
        diagnosticsCapacity: Int = DiagnosticsLog.defaultCapacity
    ) throws(StorageError) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw .file(code: (error as NSError).code)
        }
        let pool: DatabasePool
        do {
            var configuration = Configuration()
            configuration.label = "novelhere.storage"
            // Another connection to the file may be in the middle of a write (an instance
            // that is being let go and still writes its last diagnostics): wait for it
            // instead of failing with SQLITE_BUSY.
            configuration.busyMode = .timeout(Self.busyTimeoutSeconds)
            pool = try DatabasePool(path: url.path, configuration: configuration)
            // GRDB sets NORMAL for WAL, which does not sync the log at a commit: a crash of
            // the system could lose commits that had returned. FULL syncs it every time.
            // The flush through the drive's cache is asked for at checkpoints only (see
            // the type's comment); the system's SQLite has that on already, and it is set
            // here so that it does not depend on the build of SQLite.
            try pool.writeWithoutTransaction { db in
                try db.execute(sql: "PRAGMA synchronous = FULL; PRAGMA checkpoint_fullfsync = ON")
            }
        } catch {
            throw DatabaseCore.storageError(error)
        }
        try self.init(writer: pool, dateSource: dateSource, diagnosticsCapacity: diagnosticsCapacity)
        #if os(iOS)
        if let code = Self.protectFiles(ofDatabaseAt: url) {
            diagnostics.record(.storage(StorageDiagnostic(.writeFailed, code: code)))
        }
        #endif
    }

    /// A database in memory that is gone with the object: for tests and previews.
    public convenience init(
        inMemoryWith dateSource: any DateSource,
        diagnosticsCapacity: Int = DiagnosticsLog.defaultCapacity
    ) throws(StorageError) {
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue()
        } catch {
            throw DatabaseCore.storageError(error)
        }
        try self.init(writer: queue, dateSource: dateSource, diagnosticsCapacity: diagnosticsCapacity)
    }

    private init(
        writer: any DatabaseWriter, dateSource: any DateSource, diagnosticsCapacity: Int
    ) throws(StorageError) {
        let core = DatabaseCore(writer: writer, dateSource: dateSource)
        let stepsRun = try Self.migrate(core)
        self.core = core
        books = BookRepository(core: core)
        audioPieces = AudioPieceRepository(core: core)
        usage = UsageRepository(core: core)
        linkMemory = LinkMemoryRepository(core: core)
        diagnostics = DiagnosticsLog(core: core, capacity: diagnosticsCapacity)
        positions = PositionRepository(core: core)
        bookmarks = BookmarkRepository(core: core)
        cloudConfigs = CloudConfigRepository(core: core)
        replacementRules = ReplacementRuleRepository(core: core)
        downloads = DownloadRepository(core: core)
        settings = SettingsRepository(core: core)
        if stepsRun > 0 {
            diagnostics.record(.storage(StorageDiagnostic(.migrated, count: stepsRun)))
        }
    }

    /// Brings the schema up to date and returns how many steps ran. A file with steps this
    /// version does not know is left untouched.
    private static func migrate(_ core: DatabaseCore) throws(StorageError) -> Int {
        let migrator = Schema.migrator
        let (isNewer, before) = try core.read { db in
            (try migrator.hasBeenSuperseded(db), try migrator.appliedIdentifiers(db).count)
        }
        guard !isNewer else { throw .newerSchema }
        do {
            try migrator.migrate(core.writer)
        } catch {
            throw DatabaseCore.storageError(error)
        }
        return try core.read { try migrator.appliedIdentifiers($0).count } - before
    }

    #if os(iOS)
    /// Sets the protection class on the database file and its WAL companions, which stay
    /// in place for as long as the pool is open. Returns the error code of a failure.
    private static func protectFiles(ofDatabaseAt url: URL) -> Int? {
        var failure: Int?
        for suffix in ["", "-wal", "-shm"] {
            let path = url.path + suffix
            guard FileManager.default.fileExists(atPath: path) else { continue }
            do {
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: path)
            } catch {
                failure = (error as NSError).code
            }
        }
        return failure
    }
    #endif
}
