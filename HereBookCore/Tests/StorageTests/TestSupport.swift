import CoreModel
import Foundation
import GRDB
import ListeningContracts
import SQLite3
import Synchronization
import TTSPlanning
@testable import Storage

// MARK: - Databases

/// An in-memory database on a clock the test moves.
func makeDatabase(
    now: Date = Sample.now, diagnosticsCapacity: Int = DiagnosticsLog.defaultCapacity
) throws -> (database: StorageDatabase, dates: ManualDateSource) {
    let dates = ManualDateSource(now)
    return (try StorageDatabase(inMemoryWith: dates, diagnosticsCapacity: diagnosticsCapacity), dates)
}

/// A directory of its own for a test that needs a database file; removed with the object.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("hb-storage-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    /// In a directory that does not exist yet: opening has to create it.
    var databaseURL: URL { url.appendingPathComponent("Database/herebook.sqlite") }

    func open(now: Date = Sample.now) throws -> StorageDatabase {
        try open(dates: ManualDateSource(now))
    }

    func open(dates: ManualDateSource) throws -> StorageDatabase {
        try StorageDatabase(fileURL: databaseURL, dateSource: dates)
    }

    /// The log beside the database file, in bytes (0 when there is none).
    var logSize: Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: databaseURL.path + "-wal")
        return (attributes?[.size] as? Int) ?? 0
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

/// What a database is opened on. The app opens a file (a pool of connections in WAL
/// mode); most tests use one connection in memory. Behaviour that differs between the two
/// (reading during a write, observation) is tested on both.
enum Backing: CaseIterable, Sendable {
    case memory, file
}

/// Runs `body` on a fresh database of the given kind; a file is removed afterwards.
func withDatabase<Result>(
    _ backing: Backing, now: Date = Sample.now,
    _ body: (StorageDatabase, ManualDateSource) async throws -> Result
) async throws -> Result {
    let dates = ManualDateSource(now)
    switch backing {
    case .memory:
        return try await body(try StorageDatabase(inMemoryWith: dates), dates)
    case .file:
        let directory = try TemporaryDirectory()
        defer { withExtendedLifetime(directory) {} }
        return try await body(try directory.open(dates: dates), dates)
    }
}

extension StorageDatabase {
    /// Runs SQL behind the repositories' backs: to break a row, add a trigger, look at a column.
    func execute(_ sql: String) throws {
        try core.writer.write { try $0.execute(sql: sql) }
    }

    /// The first column of every row, as text.
    func strings(_ sql: String) throws -> [String?] {
        try core.writer.read { try String?.fetchAll($0, sql: sql) }
    }

    func rowCount(_ table: String) throws -> Int {
        try core.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM \(table)") ?? 0 }
    }
}

/// A second, independent connection to a database file through the system's SQLite: what
/// another process, or this one before it was killed, would be.
final class RawConnection {
    struct Failure: Error {
        var code: Int32
    }

    private var handle: OpaquePointer?

    init(_ url: URL) throws {
        let code = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil)
        guard code == SQLITE_OK else { throw Failure(code: code) }
        sqlite3_busy_timeout(handle, 2_000)
    }

    func execute(_ sql: String) throws {
        let code = sqlite3_exec(handle, sql, nil, nil, nil)
        guard code == SQLITE_OK else { throw Failure(code: code) }
    }

    /// The first column of every row, as text.
    func strings(_ sql: String) throws -> [String] {
        var statement: OpaquePointer?
        let code = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard code == SQLITE_OK else { throw Failure(code: code) }
        defer { sqlite3_finalize(statement) }
        var values: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            values.append(sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? "")
        }
        return values
    }

    /// Closing with a transaction open rolls it back, as the death of the process would.
    func close() {
        sqlite3_close(handle)
        handle = nil
    }

    deinit {
        sqlite3_close(handle)
    }
}

#if os(macOS)
/// Another process with a write transaction open on a database file: the system's
/// `sqlite3` tool, fed statements that it runs and never commits, until it is killed. What
/// the app is when iOS ends it in the middle of a write.
final class DyingWriter {
    struct NotReady: Error {}

    private let process = Process()
    private let input = Pipe()

    /// Returns once the tool has run `statements` inside a transaction it has not ended.
    /// Its page cache is kept tiny, so the uncommitted pages are in the log file by then.
    init(_ directory: TemporaryDirectory, statements: String) throws {
        let marker = directory.url.appendingPathComponent("ready-\(UUID().uuidString)")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [directory.databaseURL.path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let script = """
            .timeout 2000
            PRAGMA cache_size = 10;
            PRAGMA cache_spill = 10;
            BEGIN IMMEDIATE;
            \(statements)
            .once \(marker.path)
            SELECT 'ready';

            """
        try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
        for _ in 0..<1_000 where !FileManager.default.fileExists(atPath: marker.path) {
            Thread.sleep(forTimeInterval: 0.005)
        }
        guard FileManager.default.fileExists(atPath: marker.path), process.isRunning else {
            kill()
            throw NotReady()
        }
    }

    /// SIGKILL: no rollback, no close, nothing flushed. Returns when the process is gone.
    func kill() {
        if process.isRunning {
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }

    deinit {
        kill()
    }
}
#endif

/// Sits in a write transaction of the database's own writer, on a thread of its own, until
/// `release()`: while it does, nothing else can be written.
final class HeldWrite: Sendable {
    private let releaseSignal = DispatchSemaphore(value: 0)
    private let ended = DispatchSemaphore(value: 0)
    private let holding = Mutex(false)

    /// Returns once the transaction is open and `sql` has run in it, uncommitted.
    init(_ database: StorageDatabase, executing sql: String? = nil) {
        let entered = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            try? database.core.writer.write { db in
                if let sql { try db.execute(sql: sql) }
                holding.withLock { $0 = true }
                entered.signal()
                releaseSignal.wait()
                holding.withLock { $0 = false }
            }
            ended.signal()
        }
        thread.start()
        entered.wait()
    }

    var isHolding: Bool { holding.withLock { $0 } }

    /// Ends the transaction and returns when it is over.
    func release() {
        releaseSignal.signal()
        ended.wait()
    }
}

// MARK: - Sample values

enum Sample {
    /// 2026-05-09 06:13:20 UTC, with a fraction that does not survive a round trip through
    /// text or through seconds since 1970.
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000.123_456_7)

    static let voice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")
    static let otherVoice = VoiceFingerprint(
        serviceFamily: "azure", voice: "zh-CN-YunxiNeural", style: "chat", pitch: "+2st",
        outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: "1.2")

    /// A book with `chapterCount` short chapters of made-up text, back to back in its text file.
    static func book(
        id: String = "book-1", chapterCount: Int = 3, importedAt: Date = now
    ) -> (book: BookRecord, chapters: [ChapterRecord]) {
        var chapters: [ChapterRecord] = []
        var offset = 0
        for index in 0..<chapterCount {
            let content = ChapterContent(
                title: "第\(index + 1)章",
                text: "第\(index + 1)章\n雨停了，山路上没有人。\n他把灯点亮，又走了一段。",
                styleRuns: [ChapterContent.StyleRun(range: 0..<3, kind: .heading(level: 2))],
                attachments: index == 0
                    ? [ChapterContent.Attachment(utf16Offset: 4, resourceName: "images/cover.jpg", altText: "cover")]
                    : [],
                isFrontMatter: index == 0)
            let chapter = ChapterRecord(bookID: id, index: index, content: content, byteOffset: offset)
            offset = chapter.textByteRange.upperBound
            chapters.append(chapter)
        }
        let book = BookRecord(
            id: id,
            metadata: BookMetadata(title: "山路 \(id)", author: "佚名", language: "zh-CN", identifier: "urn:test:\(id)"),
            format: .epub, sourceFileName: "source.epub",
            toc: (0..<chapterCount).map { TOCEntry(title: "第\($0 + 1)章", level: min($0, 1), chapterIndex: $0) },
            chapterCount: chapterCount, importedAt: importedAt)
        return (book, chapters)
    }

    /// A piece of two sentences starting at `start`, as planned (`.partial`) unless said otherwise.
    static func piece(
        id: UUID = UUID(), bookID: String = "book-1", chapter: Int = 0, start: Int = 0,
        state: PieceState = .partial, voice: VoiceFingerprint = voice, createdAt: Date = now,
        isPinned: Bool = false, lastPlayed: Date? = nil
    ) -> PieceRecord {
        let sentences = [
            StoredPiece.SentenceEntry(utf16Range: start..<start + 11, hash: SentenceHash(ttsText: "雨停了，山路上没有人。")),
            StoredPiece.SentenceEntry(utf16Range: start + 12..<start + 24, hash: SentenceHash(ttsText: "他把灯点亮，又走了一段。")),
        ]
        let planned = PieceRecord(
            piece: StoredPiece(
                id: id, bookID: bookID, chapterIndex: chapter, utf16Range: start..<start + 24, sentences: sentences,
                fingerprint: voice, duration: 0, byteCount: 0, isPinned: isPinned, createdAt: createdAt,
                lastPlayed: lastPlayed),
            fileName: "\(bookID)/\(chapter)/\(id.uuidString).mp3", state: .partial)
        switch state {
        case .partial: return planned
        case .complete: return planned.completed(timing: timing, byteCount: 28_944)
        case .unusable: return planned.markedUnusable()
        }
    }

    static let timing = PieceTiming(
        duration: 4.824,
        sentenceOffsets: [
            StoredPiece.SentenceOffset(time: 0, confidence: 1),
            StoredPiece.SentenceOffset(time: 2.137_5, confidence: 0.25),
        ],
        speechStart: 0.13, speechEnd: 4.18, speechLevelDBFS: -23.456_789)

    /// A made-up value with the shape of a subscription key (32 hex digits). Not a key.
    static let keyShapedText = String(repeating: "0a1b2c3d", count: 4)
}

// MARK: - Waiting

/// Polls `condition` until it holds, for at most about two seconds.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Collects what an observation stream delivers, from the moment it is made.
final class Observed<Value: Sendable>: Sendable {
    private final class Values: Sendable {
        let list = Mutex<[Value]>([])
    }

    private let values = Values()
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<Value>) {
        let values = values
        task = Task {
            for await value in stream {
                values.list.withLock { $0.append(value) }
            }
        }
    }

    var all: [Value] { values.list.withLock { $0 } }
    var last: Value? { values.list.withLock { $0.last } }

    /// True once the newest delivered value satisfies `matches`.
    func settles(_ matches: @escaping @Sendable (Value) -> Bool) async -> Bool {
        await eventually { self.last.map(matches) ?? false }
    }

    deinit {
        task.cancel()
    }
}

/// Set once from another task.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool { value.withLock { $0 } }

    func set() {
        value.withLock { $0 = true }
    }
}
