@testable import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import TTSPlanning

/// What the index and the file system were asked to do, in order: "index.update",
/// "file.rename". A step that was made to fail is written with a trailing "!".
final class Journal: Sendable {
    private let lines = Mutex<[String]>([])

    var entries: [String] { lines.withLock { $0 } }

    func add(_ line: String) {
        lines.withLock { $0.append(line) }
    }

    /// The entries among `names`, in order.
    func only(_ names: String...) -> [String] {
        entries.filter(names.contains)
    }

    func count(_ name: String) -> Int {
        entries.count { $0 == name }
    }
}

/// An `AudioPieceIndex` that follows the contract to the letter, in memory. `update`
/// leaves `isPinned`, `lastPlayed`, `bookID` and `chapterIndex` as they are in the row.
/// Calls can be made to throw.
final class MemoryIndex: AudioPieceIndex {
    enum Call: String, Sendable {
        case insert, update, remove, record, records, summaries, chapterSummaries, voiceSummaries, summariesByID
        case setPinned, markPlayed
    }

    struct Refused: Error {}

    private struct State {
        var rows: [UUID: PieceRecord] = [:]
        var failing: Set<Call> = []
    }

    private let state = Mutex(State())
    private let journal: Journal

    init(journal: Journal) {
        self.journal = journal
    }

    // MARK: Test controls

    /// These calls throw until `heal`.
    func fail(_ calls: Call...) {
        state.withLock { $0.failing.formUnion(calls) }
    }

    func heal() {
        state.withLock { $0.failing = [] }
    }

    /// Every row, in the contract's order.
    var rows: [PieceRecord] { state.withLock { Self.sorted(Array($0.rows.values)) } }

    func row(_ id: UUID) -> PieceRecord? {
        state.withLock { $0.rows[id] }
    }

    /// Removes a row as the cascade of a deleted book does: without telling the store.
    func dropBehindTheStoresBack(_ id: UUID) {
        state.withLock { _ = $0.rows.removeValue(forKey: id) }
    }

    // MARK: AudioPieceIndex

    func insert(_ record: PieceRecord) throws {
        try run(.insert) { rows in
            guard rows[record.id] == nil else { throw Refused() }
            rows[record.id] = record
        }
    }

    func update(_ record: PieceRecord) throws {
        try run(.update) { rows in
            guard let existing = rows[record.id] else { throw Refused() }
            var replacement = record
            replacement.piece.isPinned = existing.piece.isPinned
            replacement.piece.lastPlayed = existing.piece.lastPlayed
            replacement.piece.bookID = existing.piece.bookID
            replacement.piece.chapterIndex = existing.piece.chapterIndex
            rows[record.id] = replacement
        }
    }

    func remove(ids: [UUID]) throws {
        try run(.remove) { rows in
            for id in ids { rows[id] = nil }
        }
    }

    func record(id: UUID) throws -> PieceRecord? {
        try run(.record) { $0[id] }
    }

    func records(bookID: String, chapterIndex: Int) throws -> [PieceRecord] {
        try run(.records) { rows in
            Self.sorted(rows.values.filter { $0.piece.bookID == bookID && $0.piece.chapterIndex == chapterIndex })
        }
    }

    func summaries(bookID: String?) throws -> [PieceSummary] {
        try run(.summaries) { rows in
            Self.sorted(rows.values.filter { bookID == nil || $0.piece.bookID == bookID }).map(\.summary)
        }
    }

    func summaries(bookID: String, chapterIndex: Int) throws -> [PieceSummary] {
        try run(.chapterSummaries) { rows in
            Self.sorted(rows.values.filter { $0.piece.bookID == bookID && $0.piece.chapterIndex == chapterIndex })
                .map(\.summary)
        }
    }

    func summaries(bookID: String, fingerprints: Set<VoiceFingerprint>) throws -> [PieceSummary] {
        try run(.voiceSummaries) { rows in
            Self.sorted(rows.values.filter { $0.piece.bookID == bookID && fingerprints.contains($0.piece.fingerprint) })
                .map(\.summary)
        }
    }

    func summaries(ids: [UUID]) throws -> [PieceSummary] {
        try run(.summariesByID) { rows in
            Self.sorted(Set(ids).compactMap { rows[$0] }).map(\.summary)
        }
    }

    func setPinned(_ isPinned: Bool, ids: [UUID]) throws {
        try run(.setPinned) { rows in
            for id in ids { rows[id]?.piece.isPinned = isPinned }
        }
    }

    func markPlayed(ids: [UUID], at date: Date) throws {
        try run(.markPlayed) { rows in
            for id in ids { rows[id]?.piece.lastPlayed = date }
        }
    }

    private func run<Result: Sendable>(_ call: Call, _ body: (inout [UUID: PieceRecord]) throws -> Result) throws -> Result {
        try state.withLock { state in
            guard !state.failing.contains(call) else {
                journal.add("index.\(call.rawValue)!")
                throw Refused()
            }
            journal.add("index.\(call.rawValue)")
            return try body(&state.rows)
        }
    }

    private static func sorted(_ rows: [PieceRecord]) -> [PieceRecord] {
        rows.sorted { first, second in
            let (a, b) = (first.piece, second.piece)
            return (a.bookID, a.chapterIndex, a.utf16Range.lowerBound, a.createdAt, a.id.uuidString)
                < (b.bookID, b.chapterIndex, b.utf16Range.lowerBound, b.createdAt, b.id.uuidString)
        }
    }
}

extension AudioStore {
    /// One voice's `storedAudio(...).coverage`.
    func coverage(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) throws(AudioStoreError) -> CoverageMap {
        try voiceAudio(bookID: bookID, chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences).coverage
    }

    /// One voice's `storedAudio(...).excluded`.
    func excludedSentenceRanges(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) throws(AudioStoreError) -> [Range<Int>] {
        try voiceAudio(bookID: bookID, chapterIndex: chapterIndex, fingerprint: fingerprint, sentences: sentences).excluded
    }

    private func voiceAudio(
        bookID: String, chapterIndex: Int, fingerprint: VoiceFingerprint, sentences: [TTSSentence]
    ) throws(AudioStoreError) -> StoredVoiceAudio {
        let stored = try storedAudio(
            bookID: bookID, chapterIndex: chapterIndex, fingerprints: [fingerprint], sentences: sentences)
        guard let audio = stored[fingerprint] else { preconditionFailure("storedAudio left out a fingerprint asked for") }
        return audio
    }
}

/// Makes file system steps fail with an `errno`, and writes every step to the journal.
final class Faults: Sendable {
    private let failing = Mutex<[PosixFiles.Step: Int32]>([:])
    private let journal: Journal

    init(journal: Journal) {
        self.journal = journal
    }

    func fail(_ step: PosixFiles.Step, code: Int32) {
        failing.withLock { $0[step] = code }
    }

    func clear() {
        failing.withLock { $0 = [:] }
    }

    var files: PosixFiles {
        PosixFiles(fault: { step in
            let code = self.failing.withLock { $0[step] }
            self.journal.add("file.\(step)" + (code == nil ? "" : "!"))
            return code
        })
    }
}

/// One audio root in a temporary directory with an index, a clock and diagnostics that
/// outlive the stores made over them: `store()` twice is "the app was killed and launched
/// again".
final class Fixture: Sendable {
    let base: URL
    let root: URL
    let journal = Journal()
    let index: MemoryIndex
    let faults: Faults
    let diagnostics = InMemoryDiagnostics()
    let dates = ManualDateSource(Date(timeIntervalSince1970: 1_800_000_000))

    init() {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("hb-audiostore-tests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        root = base.appendingPathComponent("Audio", isDirectory: true)
        index = MemoryIndex(journal: journal)
        faults = Faults(journal: journal)
    }

    deinit {
        // Directories a test made unreadable must not survive it.
        try? FileManager.default.removeItem(at: base)
    }

    func store() -> AudioStore {
        AudioStore(root: root, index: index, diagnostics: diagnostics, dates: dates, files: faults.files)
    }

    func url(_ fileName: String) -> URL {
        root.appendingPathComponent(fileName)
    }

    /// Every regular file under the root, as paths relative to it, sorted.
    var fileNames: [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
        var names: [String] = []
        for case let name as String in enumerator {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url(name).path, isDirectory: &isDirectory), !isDirectory.boolValue {
                names.append(name)
            }
        }
        return names.sorted()
    }

    /// `PieceRecord.fileName` of a row; a name no file has when there is no row.
    func fileName(of pieceID: UUID) -> String {
        index.row(pieceID)?.fileName ?? "<no row>"
    }

    func contents(_ fileName: String) -> Data? {
        try? Data(contentsOf: url(fileName))
    }

    func exists(_ fileName: String) -> Bool {
        FileManager.default.fileExists(atPath: url(fileName).path)
    }

    /// Puts a file where the store did not: an orphan, or damage.
    func plant(_ fileName: String, _ data: Data) throws {
        try FileManager.default.createDirectory(at: url(fileName).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url(fileName))
    }

    /// The storage diagnostics recorded so far.
    var storageEvents: [StorageDiagnostic] {
        diagnostics.events.compactMap {
            if case .storage(let event) = $0 { event } else { nil }
        }
    }

    func events(_ kind: StorageDiagnostic.Event) -> [StorageDiagnostic] {
        storageEvents.filter { $0.event == kind }
    }
}

// MARK: - Pieces

/// Book ids as their directories are named: UUIDs in lower case.
let bookA = "6f1c2a3e-0b5d-4c7a-9e21-3d4f5a6b7c81"
let bookB = "0a9b8c7d-6e5f-4a3b-8c2d-1e0f9a8b7c6d"

let voice = VoiceFingerprint(
    serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")
let otherVoice = VoiceFingerprint(
    serviceFamily: "azure", voice: "zh-CN-YunxiNeural", outputFormat: "audio-24khz-48kbitrate-mono-mp3")

/// Hand-made sentences of 10 UTF-16 units each, in one paragraph. A sentence in `rewritten`
/// speaks another text, as after a replacement-rule edit.
func makeSentences(_ count: Int, rewritten: Set<Int> = []) -> [TTSSentence] {
    (0..<count).map { index in
        TTSSentence(
            sentence: Sentence(range: index * 10..<index * 10 + 10, paragraphIndex: 0),
            ttsText: rewritten.contains(index) ? "Rewritten sentence \(index)." : "Sentence number \(index).",
            characterCount: 10)
    }
}

/// The piece a planner would hand to `openSink` for `sentences[range]`.
func plannedPiece(
    _ sentences: [TTSSentence], _ range: Range<Int>, book: String = bookA, chapter: Int = 0,
    voice fingerprint: VoiceFingerprint = voice, isPinned: Bool = false
) -> StoredPiece {
    let spoken = sentences[range].filter { !$0.isSkipped }
    return StoredPiece(
        bookID: book, chapterIndex: chapter,
        utf16Range: sentences[range.lowerBound].sentence.range.lowerBound..<sentences[range.upperBound - 1].sentence.range.upperBound,
        sentences: spoken.map { StoredPiece.SentenceEntry(utf16Range: $0.sentence.range, hash: $0.hash!) },
        fingerprint: fingerprint, duration: 0, byteCount: 0, isPinned: isPinned,
        createdAt: Date(timeIntervalSince1970: 0))
}

/// Bytes that stand for audio; the store never looks inside.
func audio(_ byteCount: Int, seed: Int = 0) -> Data {
    Data((0..<byteCount).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ seed) })
}

/// A timing with one high-confidence offset per sentence, evenly spaced.
func timing(_ seconds: TimeInterval, sentences count: Int) -> PieceTiming {
    PieceTiming(
        duration: seconds,
        sentenceOffsets: (0..<count).map {
            StoredPiece.SentenceOffset(time: seconds * Double($0) / Double(max(count, 1)), confidence: 0.9)
        },
        speechStart: 0.13, speechEnd: seconds - 0.5, speechLevelDBFS: -21)
}

/// The salvage that keeps the first `kept` sentences of a planned piece.
func salvage(_ planned: StoredPiece, keeping kept: Int, byteCount: Int, seconds: TimeInterval) -> SalvagedAudio {
    let sentences = Array(planned.sentences.prefix(kept))
    let range = planned.utf16Range.lowerBound..<(sentences.last?.utf16Range.upperBound ?? planned.utf16Range.lowerBound)
    return SalvagedAudio(
        utf16Range: range, sentences: sentences, byteCount: byteCount, timing: timing(seconds, sentences: kept))
}

/// Writes a whole response and finishes it.
@discardableResult
func storeComplete(
    _ store: AudioStore, _ planned: StoredPiece, bytes: Data = audio(1_440), seconds: TimeInterval = 10
) async throws -> StoredPiece {
    let sink = try await store.openSink(for: planned)
    try await sink.append(bytes)
    return try await sink.finish(timing(seconds, sentences: planned.sentences.count))
}

/// Reads a source to its end, in small reads.
func readAll(_ source: any PieceByteSource, from start: Int = 0, chunk: Int = 500) async throws -> Data {
    var data = Data()
    while true {
        let more = try await source.read(at: start + data.count, maxLength: chunk)
        if more.isEmpty { return data }
        data.append(more)
    }
}

// MARK: - Waiting for other tasks

/// Polls `condition` until it holds, for at most about two seconds.
func eventually(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return await condition()
}

/// Set once from another task.
final class Flag: Sendable {
    private let value = Mutex(false)

    var isSet: Bool { value.withLock { $0 } }

    func set() {
        value.withLock { $0 = true }
    }
}

/// Long enough for a task that is going to return to have returned; used only to show that
/// one did not.
func settle() async {
    try? await Task.sleep(for: .milliseconds(60))
}
