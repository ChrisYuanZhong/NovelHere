import CoreModel
import Foundation
import ListeningContracts
import TTSPlanning

/// The audio pieces on disk, kept in step with the audio-piece index (PLAN 6.2, 6.3, 11).
///
/// One per process, made by the app with `Application Support/Audio` as its root (never a
/// directory the system may purge: everything here was counted against the user's quota).
/// Called by `Listening`: the scheduler opens a sink per response and settles it, the
/// coordinator asks for coverage and bytes, and the app runs `reconcile` at launch.
///
/// How the two stores stay in step:
/// - A response is written to `<piece>.mp3.partial` under a `.partial` row. Ending it is:
///   sync the file, rename it to `<piece>.mp3`, update the row to `.complete` in one
///   transaction. Only a `.complete` row is audio, so a process that dies between any two
///   of these steps leaves a leftover that `reconcile` hands back, never a half piece that
///   plays.
/// - A row is removed before its file. A file without a row is deleted by `reconcile`.
/// - The index is called from this actor only, one call at a time. No method of the actor
///   suspends, so each one is atomic toward the others.
///
/// Reads and appends do not pass through the actor (see `PieceFile`): playback never waits
/// behind a reconciliation or the removal of a book.
public actor AudioStore {
    /// A piece whose sink has not ended: a response that is arriving, or a leftover that
    /// was handed back and is not settled yet.
    struct OpenPiece {
        /// The `.partial` row as it was inserted.
        let record: PieceRecord
        let file: PieceFile
        /// The file is under its final name already: the rename is not repeated.
        var isRenamed: Bool
        let isLeftover: Bool

        /// Where the bytes are now, relative to the root.
        var currentName: String {
            isRenamed ? record.fileName : AudioLayout.partialName(record.fileName)
        }
    }

    private struct WeakFile {
        weak var file: PieceFile?
    }

    let rootPath: String
    let index: any AudioPieceIndex
    let diagnostics: any DiagnosticsSink
    let dates: any DateSource
    let files: PosixFiles

    var open: [UUID: OpenPiece] = [:]
    /// The files of stored pieces that somebody may still be reading, so that removing a
    /// piece reaches its readers. Weak: a file nobody reads closes itself.
    private var readers: [UUID: WeakFile] = [:]
    private var isRootPrepared = false

    /// - Parameters:
    ///   - root: the directory all audio lives under; created when missing.
    ///   - dates: stamps `createdAt` and `lastPlayed`.
    public init(root: URL, index: any AudioPieceIndex, diagnostics: any DiagnosticsSink, dates: any DateSource) {
        self.init(root: root, index: index, diagnostics: diagnostics, dates: dates, files: PosixFiles())
    }

    /// For tests: `files` can make any file system step fail.
    init(
        root: URL, index: any AudioPieceIndex, diagnostics: any DiagnosticsSink, dates: any DateSource,
        files: PosixFiles
    ) {
        rootPath = root.standardizedFileURL.path
        self.index = index
        self.diagnostics = diagnostics
        self.dates = dates
        self.files = files
    }

    // MARK: - Writing

    /// Opens the sink of a response that has started to arrive.
    ///
    /// `planned` is the piece as planned: book, chapter, range, sentences, voice, and
    /// `isPinned` when a buffering job asked for it. Its `createdAt` is replaced by this
    /// store's clock; duration, offsets and byte count start at nothing. Throws
    /// `PieceWriteError.index` when the index refuses the row (also for an id it already
    /// has) and `.io` when the file cannot be made; neither leaves a row behind.
    public func openSink(for planned: StoredPiece) throws(PieceWriteError) -> any PieceSink {
        var piece = planned
        piece.createdAt = dates.now()
        piece.duration = 0
        piece.sentenceOffsets = nil
        piece.byteCount = 0
        let record = PieceRecord(piece: piece, fileName: AudioLayout.fileName(for: piece), state: .partial)
        do {
            try prepareRoot()
            try files.makeDirectories(path(AudioLayout.directory(of: record.fileName)))
        } catch {
            note(.writeFailed, code: error.code)
            throw .io(code: error.code)
        }
        do {
            try index.insert(record)
        } catch {
            note(.writeFailed)
            throw .index
        }
        let descriptor: Int32
        do {
            descriptor = try files.create(path(AudioLayout.partialName(record.fileName)))
        } catch {
            // Without this the row stays `.partial` with no file, which `reconcile` removes.
            try? index.remove(ids: [piece.id])
            note(.writeFailed, code: error.code)
            throw .io(code: error.code)
        }
        let file = makeFile(descriptor: descriptor, length: 0, hasEnded: false)
        open[piece.id] = OpenPiece(record: record, file: file, isRenamed: false, isLeftover: false)
        return StoreSink(pieceID: piece.id, file: file, store: self)
    }

    // MARK: - Reading

    /// The bytes of a piece: the growing file of one that is arriving, the file of a stored
    /// one. Every caller for the same piece reads the same file.
    ///
    /// Throws `PieceReadError.removed` when no audio is stored under the id, and `.io` when
    /// the file cannot be opened although its row says it is there. In the second case the
    /// index is reconciled with the files before the call returns (PLAN 11), which removes
    /// the row if the file is in fact gone; the call then reports `removed`.
    public func bytes(for pieceID: UUID) throws(PieceReadError) -> any PieceByteSource {
        if let piece = open[pieceID] { return piece.file }
        if let file = readers[pieceID]?.file { return file }
        readers = readers.filter { $0.value.file != nil }

        let record: PieceRecord?
        do {
            record = try index.record(id: pieceID)
        } catch {
            throw .io(code: EIO)
        }
        guard let record, record.state == .complete, AudioLayout.isInsideRoot(record.fileName) else {
            throw .removed
        }
        do throws(FileFailure) {
            let descriptor = try files.open(path(record.fileName), writable: false)
            do throws(FileFailure) {
                // A file of another size is not the audio the row describes.
                guard try files.size(of: descriptor) == record.piece.byteCount else { throw FileFailure(code: EIO) }
            } catch {
                close(descriptor)
                throw error
            }
            let file = makeFile(descriptor: descriptor, length: record.piece.byteCount, hasEnded: true)
            readers[pieceID] = WeakFile(file: file)
            return file
        } catch {
            readFailed(error.code)
            throw rowExists(pieceID) == false ? .removed : .io(code: error.code)
        }
    }

    /// A read failed: note it and reconcile the index with the files (PLAN 11). Called by
    /// `bytes(for:)` and, through `PieceFile`, by a reader whose read failed.
    func readFailed(_ code: Int32) {
        note(.readFailed, code: code)
        _ = try? reconcile()
    }

    // MARK: - Shared by the extensions

    /// Whether the index has a row for the id; nil when it could not say.
    func rowExists(_ pieceID: UUID) -> Bool? {
        do {
            return try index.record(id: pieceID) != nil
        } catch {
            return nil
        }
    }

    func path(_ fileName: String) -> String {
        fileName.isEmpty ? rootPath : rootPath + "/" + fileName
    }

    func note(_ event: StorageDiagnostic.Event, count: Int = 1, bytes: Int64 = 0, code: Int32? = nil) {
        diagnostics.record(.storage(StorageDiagnostic(event, count: count, bytes: bytes, code: code.map(Int.init))))
    }

    /// Notes pieces that were discarded, when there were any; returns them.
    @discardableResult
    func noteDiscarded(_ removed: StoredAudioAmount) -> StoredAudioAmount {
        if !removed.pieceIDs.isEmpty {
            note(.pieceDiscarded, count: removed.pieceIDs.count, bytes: removed.byteCount)
        }
        return removed
    }

    func makeFile(descriptor: Int32, length: Int, hasEnded: Bool) -> PieceFile {
        PieceFile(
            descriptor: descriptor, length: length, hasEnded: hasEnded, files: files, diagnostics: diagnostics,
            onReadFailure: { [weak self] code in await self?.readFailed(code) })
    }

    /// Creates the root, keeps it out of backups and, on iOS, readable while the device is
    /// locked after its first unlock (PLAN 11), so that playback goes on with the screen
    /// off. Files and directories made below it inherit the protection.
    ///
    /// The backup exclusion is set at the first call of every process, whether or not the
    /// root existed: `reconcile` runs at every launch, so the flag is applied again at every
    /// launch. Some file operations (a restore, a move of the container) reset it, and
    /// downloads are large (design-3 §7.6, research3-apple 5.2).
    func prepareRoot() throws(FileFailure) {
        guard !isRootPrepared else { return }
        try files.makeDirectories(rootPath)
        excludeRootFromBackup()
        #if os(iOS)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: rootPath)
        #endif
        isRootPrepared = true
    }

    private func excludeRootFromBackup() {
        var url = URL(fileURLWithPath: rootPath, isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        // Playback does not depend on it, and the next launch applies it again; the log
        // says why the audio went into a backup.
        do {
            try url.setResourceValues(values)
        } catch {
            note(.writeFailed, code: Int32(truncatingIfNeeded: (error as NSError).code))
        }
    }

    /// A sink's piece has become a stored piece: its readers keep their file.
    func keepForReaders(_ file: PieceFile, of pieceID: UUID) {
        readers[pieceID] = WeakFile(file: file)
    }

    /// Tells the readers of a stored piece that it is gone.
    func dismissReaders(of pieceID: UUID) {
        readers.removeValue(forKey: pieceID)?.file?.remove()
    }

    /// Removes pieces that are not being written: their rows in one transaction, then
    /// their files (PLAN 11). A piece whose sink has not ended is skipped: its file is only
    /// ever removed through its sink or with its book. Returns the audio that went; rows
    /// without audio (`.unusable`) go without being counted.
    func removeStored(_ rows: [PieceSummary]) throws(AudioStoreError) -> StoredAudioAmount {
        let rows = rows.filter { open[$0.id] == nil }
        guard !rows.isEmpty else { return .nothing }
        do {
            try index.remove(ids: rows.map(\.id))
        } catch {
            throw .index
        }
        var removed = StoredAudioAmount()
        for row in rows {
            dismissReaders(of: row.id)
            guard row.state != .unusable, AudioLayout.isInsideRoot(row.fileName) else { continue }
            // A file that cannot be deleted now is one without a row: `reconcile` deletes it.
            try? files.unlink(path(row.fileName))
            try? files.unlink(path(AudioLayout.partialName(row.fileName)))
            guard row.state == .complete else { continue }
            removed.pieceIDs.append(row.id)
            removed.byteCount += Int64(row.byteCount)
            removed.seconds += row.duration
        }
        return removed
    }
}
