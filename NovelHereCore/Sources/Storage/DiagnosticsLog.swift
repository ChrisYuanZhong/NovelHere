import Foundation
import GRDB
import ListeningContracts
import Synchronization
#if DEBUG
import os
#endif

/// One stored line of the diagnostics log.
public struct DiagnosticEntry: Sendable, Equatable, Identifiable {
    /// Grows with every recorded event and is never reused: a later event has a larger id.
    public let id: Int64
    /// The wall-clock time of the `record` call.
    public let date: Date
    public let event: DiagnosticEvent

    public init(id: Int64, date: Date, event: DiagnosticEvent) {
        self.id = id
        self.date = date
        self.event = event
    }
}

/// The `diagnostic` table (PLAN 12): the `DiagnosticsSink` of the app, and the log as the
/// diagnostics screen reads and exports it.
///
/// `record` only stamps the event and puts it in a queue; a background queue writes what
/// has gathered in one transaction, in call order, and deletes the oldest rows beyond
/// `capacity`. Everything that reads the log first waits for that queue, so a reader sees
/// every event recorded before it asked.
public final class DiagnosticsLog: DiagnosticsSink {
    public static let defaultCapacity = 5_000

    /// The most rows kept; recording one more deletes the oldest.
    public let capacity: Int

    private struct Waiting {
        var events: [(date: Date, event: DiagnosticEvent)] = []
        var isWriteScheduled = false
    }

    private let core: DatabaseCore
    private let waiting = Mutex(Waiting())
    private let writeQueue = DispatchQueue(label: "novelhere.storage.diagnostics", qos: .utility)

    init(core: DatabaseCore, capacity: Int) {
        self.core = core
        self.capacity = max(1, capacity)
    }

    // MARK: - DiagnosticsSink

    public func record(_ event: DiagnosticEvent) {
        #if DEBUG
        if case .startup(let stage) = event { Self.logStartup(stage) }
        #endif
        let schedule = waiting.withLock { waiting in
            waiting.events.append((core.dateSource.now(), event))
            defer { waiting.isWriteScheduled = true }
            return !waiting.isWriteScheduled
        }
        if schedule {
            writeQueue.async { self.writeWaiting() }
        }
    }

    #if DEBUG
    /// The startup trace in the system log as well (design-2 §2.4), for `simctl log stream`
    /// and `startup-trace.py`: DEBUG builds only, numbers and enums only (the payload holds
    /// nothing else), one line per stage.
    private static let startupLog = Logger(subsystem: "com.chriszhong.NovelHere", category: "Startup")

    static func startupLine(_ stage: StartupDiagnostic) -> String {
        let characters = stage.characters.map(String.init) ?? "-"
        let waited = stage.waitedFor.isEmpty ? "-" : stage.waitedFor.map(\.rawValue).joined(separator: ",")
        return "startup trace=\(stage.trace) kind=\(stage.kind.rawValue) stage=\(stage.stage.rawValue) "
            + "ms=\(stage.milliseconds) characters=\(characters) waited=\(waited)"
    }

    private static func logStartup(_ stage: StartupDiagnostic) {
        startupLog.notice("\(startupLine(stage), privacy: .public)")
    }
    #endif

    /// Returns when every event recorded before the call is in the database (or was
    /// dropped because the write failed). For the moments the process may be suspended or
    /// ended next; blocks the caller for the length of one small transaction.
    public func flush() {
        writeQueue.sync { writeWaiting() }
    }

    // MARK: - Reading

    /// Entries newest first: the first page with `before` nil, the next with the id of the
    /// last entry of the page before. Optionally one kind only.
    public func page(
        before id: Int64? = nil, limit: Int, kind: DiagnosticEvent.Kind? = nil
    ) async throws(StorageError) -> [DiagnosticEntry] {
        await written()
        return try await core.asyncRead { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT id, date, kind, payload FROM diagnostic
                    WHERE (:before IS NULL OR id < :before) AND (:kind IS NULL OR kind = :kind)
                    ORDER BY id DESC LIMIT :limit
                    """,
                arguments: ["before": id, "kind": kind?.rawValue, "limit": max(0, limit)])
            // A payload written by a later version of the app may not decode: skipped.
            return rows.compactMap { row in
                guard let kind = DiagnosticEvent.Kind(rawValue: row["kind"]),
                      let event = try? StoredDiagnostic.event(kind: kind, payload: row["payload"]) else { return nil }
                return DiagnosticEntry(id: row["id"], date: Date(stored: row["date"]), event: event)
            }
        }
    }

    public func count() async throws(StorageError) -> Int {
        await written()
        return try await core.asyncRead(Self.fetchCount)
    }

    /// Empties the log. Ids keep growing afterward.
    public func removeAll() async throws(StorageError) {
        await written()
        try await core.asyncWrite { try $0.execute(sql: "DELETE FROM diagnostic") }
    }

    /// The whole log as text, oldest first, one line per event: the time in UTC
    /// (ISO 8601 with milliseconds), the kind, and the payload as JSON. The payloads hold
    /// numbers, flags, closed enums and `DiagnosticLabel`s only (see `DiagnosticEvent`).
    public func exportLines() async throws(StorageError) -> [String] {
        await written()
        return try await core.asyncRead { db in
            let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            return try Row.fetchAll(db, sql: "SELECT date, kind, payload FROM diagnostic ORDER BY id").map { row in
                let kind: String = row["kind"]
                let payload: String = row["payload"]
                return "\(Date(stored: row["date"]).formatted(style)) \(kind) \(payload)"
            }
        }
    }

    /// The number of stored entries: now and after every write to the log.
    public func observeCount() -> AsyncStream<Int> {
        core.observe(Self.fetchCount)
    }

    // MARK: - Writing

    /// As `flush`, without blocking the calling thread.
    private func written() async {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                self.writeWaiting()
                continuation.resume()
            }
        }
    }

    /// Runs on `writeQueue` only. A failure drops the events it took: a diagnostic that
    /// cannot be written is not worth an error anywhere.
    private func writeWaiting() {
        let events = waiting.withLock { waiting in
            defer { waiting = Waiting() }
            return waiting.events
        }
        // An event that cannot be encoded (a number that is not finite) is left out alone.
        let rows = events.compactMap { date, event in
            (try? StoredDiagnostic.payload(of: event)).map { (date: date, kind: event.kind, payload: $0) }
        }
        guard !rows.isEmpty else { return }
        let capacity = capacity
        try? core.write { db in
            let statement = try db.makeStatement(sql: "INSERT INTO diagnostic (date, kind, payload) VALUES (?, ?, ?)")
            for row in rows {
                try statement.execute(arguments: [row.date.stored, row.kind.rawValue, row.payload])
            }
            // Ids are consecutive from the oldest kept row to the newest.
            try db.execute(
                sql: "DELETE FROM diagnostic WHERE id <= (SELECT MAX(id) FROM diagnostic) - ?", arguments: [capacity])
        }
    }

    private static func fetchCount(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM diagnostic") ?? 0
    }
}

/// The `payload` column: the JSON of the event's payload alone; the `kind` column says
/// which payload it is.
enum StoredDiagnostic {
    static func payload(of event: DiagnosticEvent) throws(StorageError) -> String {
        switch event {
        case .request(let payload): try StoredJSON.text(payload)
        case .check(let payload): try StoredJSON.text(payload)
        case .cloudState(let payload): try StoredJSON.text(payload)
        case .networkPath(let payload): try StoredJSON.text(payload)
        case .lifecycle(let payload): try StoredJSON.text(payload)
        case .playback(let payload): try StoredJSON.text(payload)
        case .storage(let payload): try StoredJSON.text(payload)
        case .startup(let payload): try StoredJSON.text(payload)
        case .intent(let payload): try StoredJSON.text(payload)
        case .font(let payload): try StoredJSON.text(payload)
        }
    }

    static func event(kind: DiagnosticEvent.Kind, payload: String) throws(StorageError) -> DiagnosticEvent {
        switch kind {
        case .request: .request(try StoredJSON.value(RequestDiagnostic.self, from: payload))
        case .check: .check(try StoredJSON.value(CheckDiagnostic.self, from: payload))
        case .cloudState: .cloudState(try StoredJSON.value(CloudStateDiagnostic.self, from: payload))
        case .networkPath: .networkPath(try StoredJSON.value(PathDiagnostic.self, from: payload))
        case .lifecycle: .lifecycle(try StoredJSON.value(LifecycleDiagnostic.self, from: payload))
        case .playback: .playback(try StoredJSON.value(PlaybackDiagnostic.self, from: payload))
        case .storage: .storage(try StoredJSON.value(StorageDiagnostic.self, from: payload))
        case .startup: .startup(try StoredJSON.value(StartupDiagnostic.self, from: payload))
        case .intent: .intent(try StoredJSON.value(IntentDiagnostic.self, from: payload))
        case .font: .font(try StoredJSON.value(FontDiagnostic.self, from: payload))
        }
    }
}
