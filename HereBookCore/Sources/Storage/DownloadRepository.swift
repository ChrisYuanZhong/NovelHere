import CoreModel
import Foundation
import GRDB
import TTSConfig
import TTSPlanning

/// One download for offline listening (design-3 §4.1), as stored: text `start..<end` of one
/// book at one speed, and the voices that make it (`voices`, the starting one first).
///
/// The audio is not listed here: it is the book's `audioPiece` rows whose fingerprint is
/// one of the voices' and whose range overlaps the download's (`hold`).
public struct StoredDownload: Sendable, Equatable, Identifiable {
    public var id: DownloadID
    public var bookID: String
    /// The queue: unfinished downloads run in this order. Resume moves one to the back,
    /// Download Next to just behind the running one.
    public var sortOrder: Int
    public var state: DownloadState
    /// Set while `state` is `paused`.
    public var pauseReason: DownloadPauseReason?
    /// The wait that led to a background stop (`ListeningShared.DownloadWait.rawValue`).
    public var pauseDetail: String?
    /// The listening time asked for; nil for the rest of the book.
    public var requestedSeconds: TimeInterval?
    /// The quantized synthesis speed (1 for a voice that cannot change speed).
    public var speed: Double
    public var allowsCellular: Bool
    /// Frozen when the download is made: they decide which sentences it buys.
    public var speaksChapterTitles: Bool
    public var skipsFrontMatter: Bool
    /// The first character of the range.
    public var start: TextPosition
    /// `ChapterRecord.textHash` of the start's chapter when the download was made: a
    /// re-import that changed that chapter's text moves the start to the chapter's top
    /// (`BookRepository.replaceContents`).
    public var startTextHash: String?
    /// One past the last character (exclusive).
    public var end: TextPosition
    /// How far the download has come: the checkpoint after each stored piece.
    public var cursor: TextPosition
    /// TTS characters of the range.
    public var totalCharacters: Int
    /// Of those, the ones covered so far (a cache of coverage).
    public var doneCharacters: Int
    /// Counted characters per TTS character, for the dialogs.
    public var countedRatio: Double
    /// What this download's requests reserved, in counted characters.
    public var countedCharacters: Int
    /// How many times the end was extended to keep the promise in time (at most 2).
    public var topUps: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var finishedAt: Date?
    /// Position order: the starting voice, then each voice it moved to.
    public var voices: [StoredDownloadVoice]

    public init(
        id: DownloadID = DownloadID(), bookID: String, sortOrder: Int = 0, state: DownloadState = .active,
        pauseReason: DownloadPauseReason? = nil, pauseDetail: String? = nil, requestedSeconds: TimeInterval?,
        speed: Double, allowsCellular: Bool, speaksChapterTitles: Bool, skipsFrontMatter: Bool,
        start: TextPosition, startTextHash: String?, end: TextPosition, cursor: TextPosition? = nil,
        totalCharacters: Int, doneCharacters: Int = 0, countedRatio: Double, countedCharacters: Int = 0,
        topUps: Int = 0, createdAt: Date = Date(timeIntervalSinceReferenceDate: 0),
        updatedAt: Date = Date(timeIntervalSinceReferenceDate: 0), finishedAt: Date? = nil,
        voices: [StoredDownloadVoice] = []
    ) {
        self.id = id
        self.bookID = bookID
        self.sortOrder = sortOrder
        self.state = state
        self.pauseReason = pauseReason
        self.pauseDetail = pauseDetail
        self.requestedSeconds = requestedSeconds
        self.speed = speed
        self.allowsCellular = allowsCellular
        self.speaksChapterTitles = speaksChapterTitles
        self.skipsFrontMatter = skipsFrontMatter
        self.start = start
        self.startTextHash = startTextHash
        self.end = end
        self.cursor = cursor ?? start
        self.totalCharacters = totalCharacters
        self.doneCharacters = doneCharacters
        self.countedRatio = countedRatio
        self.countedCharacters = countedCharacters
        self.topUps = topUps
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.finishedAt = finishedAt
        self.voices = voices
    }

    /// The audio this download holds (design-3 §7.1): its voices' frozen fingerprints over
    /// its range.
    public var hold: DownloadHold {
        DownloadHold(bookID: bookID, fingerprints: Set(voices.map(\.fingerprint)), start: start, end: end)
    }
}

/// One voice of a download (`downloadVoice`): who made the audio from `from` on, with the
/// synthesis settings frozen when it took over. Every request of this voice uses exactly
/// `synthesis`, so `fingerprint` is what its audio carries.
public struct StoredDownloadVoice: Sendable, Equatable {
    /// 0 for the starting voice; set by the repository.
    public var position: Int
    /// The config that supplies the key, host, limiter, ledger and health. It may be gone
    /// since; the download keeps its rows.
    public var configID: String
    /// Shown even after the config is gone.
    public var displayName: String
    /// The frozen settings, with `serverRate` set for the download's speed. No key: an
    /// `AzureVoiceConfig` has none.
    public var synthesis: AzureVoiceConfig
    /// The fingerprint of `synthesis`, as `audioPiece` stores it.
    public var fingerprint: VoiceFingerprint
    /// Where it took over.
    public var from: TextPosition
    public var reason: DownloadVoiceReason

    public init(
        position: Int = 0, configID: String, displayName: String, synthesis: AzureVoiceConfig,
        fingerprint: VoiceFingerprint? = nil, from: TextPosition, reason: DownloadVoiceReason
    ) {
        self.position = position
        self.configID = configID
        self.displayName = displayName
        self.synthesis = synthesis
        self.fingerprint = fingerprint ?? synthesis.fingerprint
        self.from = from
        self.reason = reason
    }
}

/// The `download` and `downloadVoice` tables (design-3 §4.1): the downloads for offline
/// listening and their voices. Called by the facade's download runner and the Downloads
/// screens.
///
/// Every method is one transaction, and a commit that returned survives a kill
/// (`StorageDatabase`: the log is synced at every commit). A book's downloads are removed
/// with the book (ON DELETE CASCADE), their voices with them.
///
/// Order of `all()`, `downloads(bookID:)` and `observe()`: the unfinished downloads in queue
/// order (`sortOrder`), then the finished ones, newest first.
public struct DownloadRepository: Sendable {
    let core: DatabaseCore

    // MARK: - Writing

    /// Adds the download at the back of the queue with its starting voice (position 0,
    /// reason `start`), in one transaction, stamped with the database's `DateSource`.
    /// `sortOrder`, the dates and `voices` of `download` are not read. Returns what is
    /// stored.
    ///
    /// Throws `StorageError.unknownBook` for a book with no row, `.duplicate` for an id that
    /// is taken, `.invalidValue` for a range that ends before it starts or a number that is
    /// not finite, `.unredactedSecret` when the voice's settings hold something that looks
    /// like a secret.
    @discardableResult
    public func create(
        download: StoredDownload, startingVoice: StoredDownloadVoice
    ) async throws(StorageError) -> StoredDownload {
        var voice = startingVoice
        voice.position = 0
        voice.reason = .start
        let synthesis = try Self.checkedSynthesis(voice.synthesis)
        try Self.validate(download)
        let now = core.dateSource.now()
        var stored = download
        stored.createdAt = now
        stored.updatedAt = now
        stored.voices = [voice]
        if stored.state != .finished { stored.finishedAt = nil }
        let row = stored
        let startingVoice = voice
        return try await core.asyncWrite { db in
            var created = row
            created.sortOrder = try Self.backOfQueue(db)
            try db.execute(
                sql: """
                    INSERT INTO download (id, bookID, sortOrder, state, pauseReason, pauseDetail, requestedSeconds,
                        speed, allowsCellular, speaksChapterTitles, skipsFrontMatter, startChapter, startOffset,
                        startTextHash, endChapter, endOffset, cursorChapter, cursorOffset, totalCharacters,
                        doneCharacters, countedRatio, countedCharacters, topUps, createdAt, updatedAt, finishedAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    created.id.rawValue, created.bookID, created.sortOrder, created.state.rawValue,
                    created.pauseReason?.rawValue, created.pauseDetail, created.requestedSeconds, created.speed,
                    created.allowsCellular, created.speaksChapterTitles, created.skipsFrontMatter,
                    created.start.chapterIndex, created.start.utf16Offset, created.startTextHash,
                    created.end.chapterIndex, created.end.utf16Offset, created.cursor.chapterIndex,
                    created.cursor.utf16Offset, created.totalCharacters, created.doneCharacters, created.countedRatio,
                    created.countedCharacters, created.topUps, created.createdAt.stored, created.updatedAt.stored,
                    created.finishedAt?.stored,
                ])
            try Self.insert(startingVoice, synthesis: synthesis, into: created.id, db)
            return created
        }
    }

    /// The checkpoint after a stored piece (design-3 §4.4 rule 3): the cursor, the covered
    /// characters, and the counted characters the piece's request reserved added. Throws
    /// `StorageError.notFound` when the download has no row.
    public func checkpoint(
        id: DownloadID, cursor: TextPosition, doneCharacters: Int, countedDelta: Int
    ) async throws(StorageError) {
        try await update(
            id, "cursorChapter = ?, cursorOffset = ?, doneCharacters = ?, countedCharacters = countedCharacters + ?",
            [cursor.chapterIndex, cursor.utf16Offset, doneCharacters, countedDelta])
    }

    /// Adds a voice the download moved to, after the others (design-3 §6.5). Written before
    /// any request with the new voice (design-3 §4.4 rule 2). Returns it with its position.
    /// Throws `StorageError.notFound` when the download has no row, `.unredactedSecret` as
    /// `create` does.
    @discardableResult
    public func addVoice(_ voice: StoredDownloadVoice, to id: DownloadID) async throws(StorageError) -> StoredDownloadVoice {
        let synthesis = try Self.checkedSynthesis(voice.synthesis)
        let now = core.dateSource.now()
        return try await core.asyncWrite { db in
            guard try Self.exists(id, db) else { throw StorageError.notFound }
            var added = voice
            added.position = try Int.fetchOne(
                db, sql: "SELECT COALESCE(MAX(position) + 1, 0) FROM downloadVoice WHERE downloadID = ?",
                arguments: [id.rawValue]) ?? 0
            try Self.insert(added, synthesis: synthesis, into: id, db)
            try db.execute(sql: "UPDATE download SET updatedAt = ? WHERE id = ?", arguments: [now.stored, id.rawValue])
            return added
        }
    }

    /// Sets the state: a pause reason and its detail only while `paused` (nil otherwise),
    /// and `finishedAt` when it becomes `finished` (cleared when it leaves it). Throws
    /// `StorageError.notFound` when the download has no row.
    public func setState(
        id: DownloadID, state: DownloadState, reason: DownloadPauseReason? = nil, detail: String? = nil
    ) async throws(StorageError) {
        let isPaused = state == .paused
        let finishedAt: Double? = state == .finished ? core.dateSource.now().stored : nil
        try await update(
            id,
            """
            state = ?, pauseReason = ?, pauseDetail = ?,
                finishedAt = CASE WHEN ? = 'finished' THEN COALESCE(finishedAt, ?) ELSE NULL END
            """,
            [state.rawValue, isPaused ? reason?.rawValue : nil, isPaused ? detail : nil, state.rawValue, finishedAt])
    }

    /// Moves the end: a top-up extending the range (`isTopUp`, counted in `topUps`), or
    /// the end of the furthest stored piece when the person keeps what is downloaded
    /// (design-3 §7.5). Throws `StorageError.notFound` when the download has no row,
    /// `.invalidValue` for an end before the start.
    public func setEnd(
        id: DownloadID, end: TextPosition, totalCharacters: Int, isTopUp: Bool
    ) async throws(StorageError) {
        let now = core.dateSource.now()
        try await core.asyncWrite { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT startChapter, startOffset FROM download WHERE id = ?", arguments: [id.rawValue]) else {
                throw StorageError.notFound
            }
            let start = TextPosition(chapterIndex: row["startChapter"], utf16Offset: row["startOffset"])
            guard start <= end else { throw StorageError.invalidValue }
            try db.execute(
                sql: """
                    UPDATE download SET endChapter = ?, endOffset = ?, totalCharacters = ?, topUps = topUps + ?,
                        updatedAt = ?
                    WHERE id = ?
                    """,
                arguments: [end.chapterIndex, end.utf16Offset, totalCharacters, isTopUp ? 1 : 0, now.stored, id.rawValue])
        }
    }

    /// Resume: the download goes to the back of the queue (no preemption). Throws
    /// `StorageError.notFound` when it has no row.
    public func moveToBack(id: DownloadID) async throws(StorageError) {
        let now = core.dateSource.now()
        try await core.asyncWrite { db in
            guard try Self.exists(id, db) else { throw StorageError.notFound }
            try db.execute(
                sql: "UPDATE download SET sortOrder = ?, updatedAt = ? WHERE id = ?",
                arguments: [try Self.backOfQueue(db), now.stored, id.rawValue])
        }
    }

    /// Download Next: the download goes just behind `running` (the download running now,
    /// which is not preempted), or to the front of the queue when nothing runs. The queue
    /// is numbered again from 0. Throws `StorageError.notFound` when it has no row.
    public func moveNext(id: DownloadID, after running: DownloadID?) async throws(StorageError) {
        let now = core.dateSource.now()
        try await core.asyncWrite { db in
            guard try Self.exists(id, db) else { throw StorageError.notFound }
            var order = try String.fetchAll(db, sql: "SELECT id FROM download ORDER BY sortOrder, rowid")
            order.removeAll { $0 == id.rawValue }
            let place = running.flatMap { running in order.firstIndex(of: running.rawValue).map { $0 + 1 } } ?? 0
            order.insert(id.rawValue, at: place)
            let statement = try db.makeStatement(sql: "UPDATE download SET sortOrder = ? WHERE id = ?")
            for (index, rowID) in order.enumerated() {
                try statement.execute(arguments: [index, rowID])
            }
            try db.execute(sql: "UPDATE download SET updatedAt = ? WHERE id = ?", arguments: [now.stored, id.rawValue])
        }
    }

    /// Every active download becomes paused with `reason` (the launch: `appClosed`, before
    /// the scheduler hears of any download; design-3 §4.3). Returns their ids in queue
    /// order.
    @discardableResult
    public func pauseActive(reason: DownloadPauseReason, detail: String? = nil) async throws(StorageError) -> [DownloadID] {
        let now = core.dateSource.now()
        return try await core.asyncWrite { db in
            let ids = try String.fetchAll(
                db, sql: "SELECT id FROM download WHERE state = 'active' ORDER BY sortOrder, rowid")
            try db.execute(
                sql: """
                    UPDATE download SET state = 'paused', pauseReason = ?, pauseDetail = ?, updatedAt = ?
                    WHERE state = 'active'
                    """,
                arguments: [reason.rawValue, detail, now.stored])
            return ids.map(DownloadID.init(rawValue:))
        }
    }

    /// Removes the download and its voices. One that is not there is not an error.
    public func remove(id: DownloadID) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM download WHERE id = ?", arguments: [id.rawValue])
        }
    }

    /// Removes every download of the book and their voices.
    public func removeAll(bookID: String) async throws(StorageError) {
        try await core.asyncWrite { db in
            try db.execute(sql: "DELETE FROM download WHERE bookID = ?", arguments: [bookID])
        }
    }

    // MARK: - Reading

    public func download(id: DownloadID) async throws(StorageError) -> StoredDownload? {
        try await core.asyncRead { db in
            try Self.fetch(db, sql: "SELECT * FROM download WHERE id = ?", arguments: [id.rawValue]).first
        }
    }

    /// One book's downloads, in the order of the type's comment.
    public func downloads(bookID: String) async throws(StorageError) -> [StoredDownload] {
        try await core.asyncRead { db in
            try Self.fetch(db, sql: "SELECT * FROM download WHERE bookID = ? \(Self.order)", arguments: [bookID])
        }
    }

    /// Every download, in the order of the type's comment.
    public func all() async throws(StorageError) -> [StoredDownload] {
        try await core.asyncRead(Self.fetchAll)
    }

    /// Every download's hold, read at launch before retention runs (design-3 §5.5).
    public func holds() async throws(StorageError) -> [DownloadHold] {
        try await all().map(\.hold)
    }

    /// Every download: now and after every change to a download or a voice.
    public func observe() -> AsyncStream<[StoredDownload]> {
        core.observe(Self.fetchAll)
    }

    // MARK: - Rows

    /// Unfinished first in queue order, then finished, newest first.
    private static let order = """
        ORDER BY state = 'finished', CASE WHEN state = 'finished' THEN 0 ELSE sortOrder END,
            finishedAt DESC, rowid
        """

    private static func fetchAll(_ db: Database) throws -> [StoredDownload] {
        try fetch(db, sql: "SELECT * FROM download \(order)", arguments: [])
    }

    private static func fetch(_ db: Database, sql: String, arguments: StatementArguments) throws -> [StoredDownload] {
        let rows = try Row.fetchAll(db, sql: sql, arguments: arguments)
        guard !rows.isEmpty else { return [] }
        let ids = rows.map { $0["id"] as String }
        let voiceRows = try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM downloadVoice WHERE downloadID IN (\(ids.map { _ in "?" }.joined(separator: ", ")))
                ORDER BY downloadID, position
                """,
            arguments: StatementArguments(ids))
        let voices = Dictionary(grouping: try voiceRows.map { (id: $0["downloadID"] as String, voice: try voice($0)) }) {
            $0.id
        }
        return try rows.map { row in
            var download = try download(row)
            download.voices = voices[download.id.rawValue]?.map(\.voice) ?? []
            return download
        }
    }

    private static func download(_ row: Row) throws -> StoredDownload {
        guard let state = DownloadState(rawValue: row["state"]) else { throw StorageError.corruptRow }
        let pauseReason: String? = row["pauseReason"]
        let finishedAt: Double? = row["finishedAt"]
        return StoredDownload(
            id: DownloadID(rawValue: row["id"]), bookID: row["bookID"], sortOrder: row["sortOrder"], state: state,
            pauseReason: try pauseReason.map { raw in
                guard let reason = DownloadPauseReason(rawValue: raw) else { throw StorageError.corruptRow }
                return reason
            },
            pauseDetail: row["pauseDetail"], requestedSeconds: row["requestedSeconds"], speed: row["speed"],
            allowsCellular: row["allowsCellular"], speaksChapterTitles: row["speaksChapterTitles"],
            skipsFrontMatter: row["skipsFrontMatter"],
            start: TextPosition(chapterIndex: row["startChapter"], utf16Offset: row["startOffset"]),
            startTextHash: row["startTextHash"],
            end: TextPosition(chapterIndex: row["endChapter"], utf16Offset: row["endOffset"]),
            cursor: TextPosition(chapterIndex: row["cursorChapter"], utf16Offset: row["cursorOffset"]),
            totalCharacters: row["totalCharacters"], doneCharacters: row["doneCharacters"],
            countedRatio: row["countedRatio"], countedCharacters: row["countedCharacters"], topUps: row["topUps"],
            createdAt: Date(stored: row["createdAt"]), updatedAt: Date(stored: row["updatedAt"]),
            finishedAt: finishedAt.map(Date.init(stored:)))
    }

    private static func voice(_ row: Row) throws -> StoredDownloadVoice {
        guard let reason = DownloadVoiceReason(rawValue: row["reason"]) else { throw StorageError.corruptRow }
        let format: String? = row["voiceFormat"]
        guard let format else { throw StorageError.corruptRow }
        return StoredDownloadVoice(
            position: row["position"], configID: row["configID"], displayName: row["displayName"],
            synthesis: try StoredJSON.value(AzureVoiceConfig.self, from: row["synthesis"]),
            fingerprint: VoiceFingerprint(
                serviceFamily: row["voiceFamily"], voice: row["voiceName"], style: row["voiceStyle"],
                pitch: row["voicePitch"], outputFormat: format, serverRate: row["voiceRate"]),
            from: TextPosition(chapterIndex: row["fromChapter"], utf16Offset: row["fromOffset"]), reason: reason)
    }

    private static func insert(_ voice: StoredDownloadVoice, synthesis: String, into id: DownloadID, _ db: Database) throws {
        try db.execute(
            sql: """
                INSERT INTO downloadVoice (downloadID, position, configID, displayName, synthesis, voiceFamily,
                    voiceName, voiceStyle, voicePitch, voiceFormat, voiceRate, fromChapter, fromOffset, reason)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                id.rawValue, voice.position, voice.configID, voice.displayName, synthesis,
                voice.fingerprint.serviceFamily, voice.fingerprint.voice, voice.fingerprint.style,
                voice.fingerprint.pitch, voice.fingerprint.outputFormat, voice.fingerprint.serverRate,
                voice.from.chapterIndex, voice.from.utf16Offset, voice.reason.rawValue,
            ])
    }

    /// One UPDATE of `assignments` and `updatedAt`. Throws `StorageError.notFound` when the
    /// download has no row.
    private func update(
        _ id: DownloadID, _ assignments: String, _ values: [(any DatabaseValueConvertible)?]
    ) async throws(StorageError) {
        let now = core.dateSource.now()
        let databaseValues = (values + [now.stored, id.rawValue]).map { $0?.databaseValue ?? .null }
        try await core.asyncWrite { db in
            try db.execute(
                sql: "UPDATE download SET \(assignments), updatedAt = ? WHERE id = ?",
                arguments: StatementArguments(databaseValues))
            guard db.changesCount == 1 else { throw StorageError.notFound }
        }
    }

    private static func exists(_ id: DownloadID, _ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM download WHERE id = ?)", arguments: [id.rawValue]) ?? false
    }

    private static func backOfQueue(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder) + 1, 0) FROM download") ?? 0
    }

    private static func validate(_ download: StoredDownload) throws(StorageError) {
        guard download.start <= download.end, download.speed.isFinite, download.countedRatio.isFinite,
              download.requestedSeconds?.isFinite ?? true else { throw .invalidValue }
    }

    /// The frozen settings as JSON (sorted keys), refused when they hold something that
    /// looks like a secret (`SuspectedSecrets`): a download's row must never hold a key.
    static func checkedSynthesis(_ synthesis: AzureVoiceConfig) throws(StorageError) -> String {
        let text = try StoredJSON.text(synthesis)
        guard let json = try? JSONValue.parse(Data(text.utf8)),
              SuspectedSecrets.removed(from: json, known: []) == json else { throw .unredactedSecret }
        return text
    }
}
