import CoreModel
import Foundation
import GRDB
import ListeningContracts
import TTSPlanning

/// The `audioPiece` table: `AudioPieceIndex` for `AudioStore` (PLAN 11).
///
/// A piece row references its book: `insert` throws `StorageError.unknownBook` for a book
/// without a row, and the rows of a deleted book are gone with it.
public struct AudioPieceRepository: AudioPieceIndex {
    let core: DatabaseCore

    /// Throws `StorageError.duplicate` when a row with the record's id exists.
    public func insert(_ record: PieceRecord) throws(StorageError) {
        let columns = try PieceColumns(record)
        try core.write { db in
            try db.execute(
                sql: """
                    INSERT INTO audioPiece (\(PieceColumns.replacedList), isPinned, lastPlayed, id)
                    VALUES (\(PieceColumns.replacedPlaceholders), ?, ?, ?)
                    """,
                arguments: StatementArguments(
                    columns.replaced + [record.piece.isPinned, record.piece.lastPlayed?.stored, record.id.uuidString]))
        }
    }

    /// Throws `StorageError.notFound` when no row has the record's id. `isPinned`,
    /// `lastPlayed`, `bookID` and `chapterIndex` are not among the columns written.
    public func update(_ record: PieceRecord) throws(StorageError) {
        let columns = try PieceColumns(record)
        try core.write { db in
            try db.execute(
                sql: "UPDATE audioPiece SET \(PieceColumns.updatedAssignments) WHERE id = ?",
                arguments: StatementArguments(columns.updated + [record.id.uuidString]))
            guard db.changesCount == 1 else { throw StorageError.notFound }
        }
    }

    public func remove(ids: [UUID]) throws(StorageError) {
        try forEach(ids, "DELETE FROM audioPiece WHERE id = ?") { [$0.uuidString] }
    }

    public func record(id: UUID) throws(StorageError) -> PieceRecord? {
        try core.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM audioPiece WHERE id = ?", arguments: [id.uuidString])
                .map(PieceColumns.record)
        }
    }

    public func records(bookID: String, chapterIndex: Int) throws(StorageError) -> [PieceRecord] {
        try core.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT * FROM audioPiece WHERE bookID = ? AND chapterIndex = ? ORDER BY \(PieceColumns.order)",
                arguments: [bookID, chapterIndex]
            ).map(PieceColumns.record)
        }
    }

    /// Reads neither `sentences` nor `sentenceOffsets`.
    public func summaries(bookID: String?) throws(StorageError) -> [PieceSummary] {
        try core.read { db in
            let rows = if let bookID {
                try Row.fetchAll(
                    db,
                    sql: "SELECT \(PieceColumns.summaryList) FROM audioPiece WHERE bookID = ? ORDER BY \(PieceColumns.order)",
                    arguments: [bookID])
            } else {
                try Row.fetchAll(
                    db, sql: "SELECT \(PieceColumns.summaryList) FROM audioPiece ORDER BY \(PieceColumns.order)")
            }
            return try rows.map(PieceColumns.summary)
        }
    }

    /// The rows of one book made with one of `fingerprints` (every state), without
    /// sentences and offsets, in the index's order: a download's audio is the complete
    /// ones of its voices' fingerprints over its range (design-3 §7.1). Empty for no
    /// fingerprint.
    public func summaries(bookID: String, fingerprints: Set<VoiceFingerprint>) throws(StorageError) -> [PieceSummary] {
        guard !fingerprints.isEmpty else { return [] }
        let match = """
            (voiceFamily = ? AND voiceName = ? AND voiceStyle IS ? AND voicePitch IS ? AND voiceFormat = ? \
            AND voiceRate IS ?)
            """
        let ordered = fingerprints.sorted { $0.stableString < $1.stableString }
        var values: [DatabaseValue] = [bookID.databaseValue]
        for fingerprint in ordered {
            values += [
                fingerprint.serviceFamily.databaseValue, fingerprint.voice.databaseValue,
                fingerprint.style.databaseValue, fingerprint.pitch.databaseValue,
                fingerprint.outputFormat.databaseValue, fingerprint.serverRate.databaseValue,
            ]
        }
        let arguments = StatementArguments(values)
        let condition = Array(repeating: match, count: ordered.count).joined(separator: " OR ")
        return try core.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(PieceColumns.summaryList) FROM audioPiece WHERE bookID = ? AND (\(condition))
                    ORDER BY \(PieceColumns.order)
                    """,
                arguments: arguments
            ).map(PieceColumns.summary)
        }
    }

    /// What the stored audio takes, by kind (design-3 §7.6): the complete pieces any
    /// download holds (`isHeld`), those Keep Everything pinned that no download holds, and
    /// the rest. Each piece counts once, however many downloads hold it. Every kind is in
    /// the result, `.zero` when there is none.
    public func storedAudioTotals(
        isHeld: (PieceSummary) -> Bool
    ) throws(StorageError) -> [StoredAudioKind: StoredAudioTotal] {
        var totals = Dictionary(uniqueKeysWithValues: StoredAudioKind.allCases.map { ($0, StoredAudioTotal.zero) })
        for piece in try summaries(bookID: nil) where piece.state == .complete {
            let kind: StoredAudioKind = isHeld(piece) ? .downloads : (piece.isPinned ? .kept : .other)
            totals[kind, default: .zero].pieceCount += 1
            totals[kind, default: .zero].byteCount += Int64(piece.byteCount)
            totals[kind, default: .zero].seconds += piece.duration
        }
        return totals
    }

    /// `storedAudioTotals(isHeld:)` with the downloads' holds.
    public func storedAudioTotals(holds: [DownloadHold]) throws(StorageError) -> [StoredAudioKind: StoredAudioTotal] {
        try storedAudioTotals { piece in
            holds.contains {
                $0.holds(
                    bookID: piece.bookID, chapterIndex: piece.chapterIndex, utf16Range: piece.utf16Range,
                    fingerprint: piece.fingerprint)
            }
        }
    }

    public func setPinned(_ isPinned: Bool, ids: [UUID]) throws(StorageError) {
        try forEach(ids, "UPDATE audioPiece SET isPinned = ? WHERE id = ?") { [isPinned, $0.uuidString] }
    }

    public func markPlayed(ids: [UUID], at date: Date) throws(StorageError) {
        try forEach(ids, "UPDATE audioPiece SET lastPlayed = ? WHERE id = ?") { [date.stored, $0.uuidString] }
    }

    /// Runs one statement per id, all in one transaction.
    private func forEach(
        _ ids: [UUID], _ sql: String, arguments: (UUID) -> StatementArguments
    ) throws(StorageError) {
        guard !ids.isEmpty else { return }
        try core.write { db in
            let statement = try db.makeStatement(sql: sql)
            for id in ids {
                try statement.execute(arguments: arguments(id))
            }
        }
    }
}

/// A `PieceRecord` as the columns of `audioPiece`, in both directions.
struct PieceColumns {
    /// Every column `AudioPieceIndex.update` replaces: all but the id and the two columns
    /// with a writer of their own (`isPinned`, `lastPlayed`).
    static let replacedNames = [
        "bookID", "chapterIndex", "rangeStart", "rangeEnd", "voiceFamily", "voiceName", "voiceStyle",
        "voicePitch", "voiceFormat", "voiceRate", "duration", "byteCount", "createdAt", "fileName", "state",
        "speechStart", "speechEnd", "speechLevelDBFS", "sentences", "sentenceOffsets",
    ]
    static let replacedList = replacedNames.joined(separator: ", ")
    static let replacedPlaceholders = replacedNames.map { _ in "?" }.joined(separator: ", ")
    /// The columns `update` writes: `replacedNames` without the book and chapter, which only
    /// `insert` and a re-import's chapter move write.
    static let keptByUpdate: Set<String> = ["bookID", "chapterIndex"]
    static let updatedAssignments = replacedNames.filter { !keptByUpdate.contains($0) }
        .map { "\($0) = ?" }.joined(separator: ", ")

    /// What a `PieceSummary` is made of: everything except the two sentence columns.
    static let summaryList = """
        id, bookID, chapterIndex, rangeStart, rangeEnd, voiceFamily, voiceName, voiceStyle, voicePitch, \
        voiceFormat, voiceRate, duration, byteCount, isPinned, createdAt, lastPlayed, fileName, state
        """

    /// The order of `AudioPieceIndex`: book, chapter, start of the range, creation; the id
    /// makes it total.
    static let order = "bookID, chapterIndex, rangeStart, createdAt, id"

    /// Values for `replacedNames`, in that order.
    let replaced: [(any DatabaseValueConvertible)?]

    /// Values for `updatedAssignments`, in that order.
    var updated: [(any DatabaseValueConvertible)?] {
        zip(Self.replacedNames, replaced).filter { !Self.keptByUpdate.contains($0.0) }.map(\.1)
    }

    init(_ record: PieceRecord) throws(StorageError) {
        let piece = record.piece
        var offsets: String?
        if let sentenceOffsets = piece.sentenceOffsets {
            offsets = try StoredJSON.text(StoredOffsets(sentenceOffsets))
        }
        replaced = [
            piece.bookID, piece.chapterIndex, piece.utf16Range.lowerBound, piece.utf16Range.upperBound,
            piece.fingerprint.serviceFamily, piece.fingerprint.voice, piece.fingerprint.style,
            piece.fingerprint.pitch, piece.fingerprint.outputFormat, piece.fingerprint.serverRate,
            piece.duration, piece.byteCount, piece.createdAt.stored, record.fileName, record.state.rawValue,
            record.speechStart, record.speechEnd, record.speechLevelDBFS,
            try StoredJSON.text(StoredSentences(piece.sentences)), offsets,
        ]
    }

    static func summary(_ row: Row) throws -> PieceSummary {
        let start: Int = row["rangeStart"]
        let end: Int = row["rangeEnd"]
        guard start <= end, let state = PieceState(rawValue: row["state"]) else { throw StorageError.corruptRow }
        let lastPlayed: Double? = row["lastPlayed"]
        return PieceSummary(
            id: try UUID(stored: row["id"]), bookID: row["bookID"], chapterIndex: row["chapterIndex"],
            utf16Range: start..<end,
            fingerprint: VoiceFingerprint(
                serviceFamily: row["voiceFamily"], voice: row["voiceName"], style: row["voiceStyle"],
                pitch: row["voicePitch"], outputFormat: row["voiceFormat"], serverRate: row["voiceRate"]),
            duration: row["duration"], byteCount: row["byteCount"], isPinned: row["isPinned"],
            createdAt: Date(stored: row["createdAt"]), lastPlayed: lastPlayed.map(Date.init(stored:)),
            fileName: row["fileName"], state: state)
    }

    static func record(_ row: Row) throws -> PieceRecord {
        let summary = try summary(row)
        let offsets: String? = row["sentenceOffsets"]
        let piece = StoredPiece(
            id: summary.id, bookID: summary.bookID, chapterIndex: summary.chapterIndex,
            utf16Range: summary.utf16Range,
            sentences: try StoredJSON.value(StoredSentences.self, from: row["sentences"]).entries,
            fingerprint: summary.fingerprint, duration: summary.duration,
            sentenceOffsets: try offsets.map { try StoredJSON.value(StoredOffsets.self, from: $0).offsets },
            byteCount: summary.byteCount, isPinned: summary.isPinned, createdAt: summary.createdAt,
            lastPlayed: summary.lastPlayed)
        return PieceRecord(
            piece: piece, fileName: summary.fileName, state: summary.state,
            speechStart: row["speechStart"], speechEnd: row["speechEnd"], speechLevelDBFS: row["speechLevelDBFS"])
    }
}

/// The `sentences` column: `[[start, end, "hash"], ...]`. The format is this module's own,
/// so a change to `StoredPiece`'s coding cannot make stored rows unreadable.
struct StoredSentences: Codable {
    var entries: [StoredPiece.SentenceEntry]

    init(_ entries: [StoredPiece.SentenceEntry]) {
        self.entries = entries
    }

    init(from decoder: any Decoder) throws {
        var list = try decoder.unkeyedContainer()
        entries = []
        while !list.isAtEnd {
            var item = try list.nestedUnkeyedContainer()
            let start = try item.decode(Int.self)
            let end = try item.decode(Int.self)
            guard start <= end, let hash = SentenceHash(hex: try item.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: item, debugDescription: "not a sentence entry")
            }
            entries.append(StoredPiece.SentenceEntry(utf16Range: start..<end, hash: hash))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var list = encoder.unkeyedContainer()
        for entry in entries {
            var item = list.nestedUnkeyedContainer()
            try item.encode(entry.utf16Range.lowerBound)
            try item.encode(entry.utf16Range.upperBound)
            try item.encode(entry.hash.hex)
        }
    }
}

/// The `sentenceOffsets` column: `[[time, confidence], ...]`.
struct StoredOffsets: Codable {
    var offsets: [StoredPiece.SentenceOffset]

    init(_ offsets: [StoredPiece.SentenceOffset]) {
        self.offsets = offsets
    }

    init(from decoder: any Decoder) throws {
        var list = try decoder.unkeyedContainer()
        offsets = []
        while !list.isAtEnd {
            var item = try list.nestedUnkeyedContainer()
            offsets.append(StoredPiece.SentenceOffset(
                time: try item.decode(Double.self), confidence: try item.decode(Double.self)))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var list = encoder.unkeyedContainer()
        for offset in offsets {
            var item = list.nestedUnkeyedContainer()
            try item.encode(offset.time)
            try item.encode(offset.confidence)
        }
    }
}
