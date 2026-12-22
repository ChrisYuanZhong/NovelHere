import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import TTSConfig
import TTSPlanning

// Record assembly (design-3 §8, §9): a download's row, its stored audio and its live state
// as the list, the detail, 听书 and the library cell show it, with the record's note by
// Play First's order (requests-6 decision 51). The runner calls it on every change and
// publishes the result as `downloads()`.

/// The pure parts of record assembly.
enum DownloadRecords {
    /// What a record's voices and note are compared with now.
    struct Current: Sendable {
        /// The fingerprint playback would buy now, at that config's own speed (requests-6
        /// decision 49): the active config's, else the first usable one's; nil with none.
        var fingerprint: VoiceFingerprint?
        var playFirstOrder: PlayFirstOrder
        /// Each config by id: its voice settings now, and whether it is there and on.
        var configs: [String: (voice: CloudVoiceConfig, isAvailable: Bool)]
    }

    /// The record's note by Play First (design-3 §7.3's note; requests-6 decision 51): left
    /// out when the download's starting voice and speed are the current ones; "plays first"
    /// when Downloads ranks above Current.
    static func playbackNote(matchesCurrentSettings: Bool, order: PlayFirstOrder) -> DownloadRecord.PlaybackNote? {
        guard !matchesCurrentSettings else { return nil }
        return order.playsDownloadsFirst ? .playsFirst : .whenSettingsMatchOrCloudCannotPlay
    }

    /// The config's settings changed since the voice was frozen at `speed`: its fingerprint
    /// at that speed is not the frozen one ("Made with earlier settings of this voice").
    static func isEditedSince(_ voice: StoredDownloadVoice, now current: CloudVoiceConfig?, speed: Double) -> Bool {
        guard let current else { return false }
        return current.atSpeed(speed).fingerprint != voice.fingerprint
    }

    /// Why a finished download has holes: the text of its start chapter changed since it was
    /// made (a re-import), else parts are missing (kept on cancel before its end, or pieces a
    /// rules change made unusable); nil when nothing is missing.
    static func holes(
        state: DownloadState, doneCharacters: Int, totalCharacters: Int, startTextHash: String?, startChapterHash: String?
    ) -> DownloadRecord.Holes? {
        guard state == .finished, doneCharacters < totalCharacters else { return nil }
        if let startTextHash, let startChapterHash, startTextHash != startChapterHash { return .changed }
        return .missing
    }

    /// What the records of one book share, read once per assembly.
    struct Book: Sendable {
        var title = ""
        var language: String?
        /// The title, and the hash of the text, of each chapter a download starts or ends in,
        /// by index.
        var chapterTitles: [Int: String] = [:]
        var chapterHashes: [Int: String] = [:]
        /// The book's stored pieces of every fingerprint its downloads use.
        var pieces: [PieceSummary] = []
    }

    /// A held piece as `voiceSeconds` takes it.
    struct HeldPiece: Sendable {
        var fingerprint: VoiceFingerprint
        var start: TextPosition
        var duration: TimeInterval
    }

    /// Each voice's listening seconds, by its place in `voices`. Two voices may share a
    /// fingerprint (the same settings on another key): a piece counts once, for the last of
    /// them that took over at or before its start, or the first of them when none did.
    static func voiceSeconds(_ voices: [StoredDownloadVoice], pieces: [HeldPiece]) -> [TimeInterval] {
        var seconds = [TimeInterval](repeating: 0, count: voices.count)
        for piece in pieces {
            let owners = voices.indices.filter { voices[$0].fingerprint == piece.fingerprint }
            guard let owner = owners.last(where: { voices[$0].from <= piece.start }) ?? owners.first else { continue }
            seconds[owner] += piece.duration
        }
        return seconds
    }

    /// One record.
    static func record(
        _ row: StoredDownload, bookTitle: String, chapterTitles: [Int: String], startChapterHash: String?,
        pieces: [PieceSummary], machine: DownloadMachine, current: Current, continueCandidate: DownloadFailover.Candidate?
    ) -> DownloadRecord {
        let held = row.hold.held(in: pieces)
        let seconds = voiceSeconds(row.voices, pieces: held.pieces.map {
            HeldPiece(
                fingerprint: $0.fingerprint, start: TextPosition(chapterIndex: $0.chapterIndex, utf16Offset: $0.utf16Range.lowerBound),
                duration: $0.duration)
        })
        let voices = row.voices.indices.map { index in
            let voice = row.voices[index]
            let config = current.configs[voice.configID]
            return DownloadRecord.Voice(
                configID: voice.configID, displayName: voice.displayName, fingerprint: voice.fingerprint, from: voice.from,
                reason: voice.reason, listeningSeconds: seconds[index],
                isEditedSince: isEditedSince(voice, now: config?.voice, speed: row.speed),
                isConfigAvailable: config?.isAvailable ?? false)
        }
        let matches = row.voices.first.map { $0.fingerprint == current.fingerprint } ?? false
        return DownloadRecord(
            id: row.id, bookID: row.bookID, bookTitle: bookTitle, state: row.state, pauseReason: row.pauseReason,
            pauseDetail: row.pauseDetail.flatMap(DownloadWait.init(rawValue:)) ?? machine.entry(row.id)?.pauseDetail,
            activity: machine.activity(of: row.id), sortOrder: row.sortOrder, requestedSeconds: row.requestedSeconds,
            speed: row.speed, allowsCellular: row.allowsCellular, start: row.start, end: row.end,
            startChapterTitle: chapterTitles[row.start.chapterIndex] ?? "",
            endChapterTitle: chapterTitles[row.end.chapterIndex] ?? "", voices: voices,
            totalCharacters: row.totalCharacters, doneCharacters: row.doneCharacters,
            countedCharacters: row.countedCharacters, listeningSeconds: held.seconds, byteCount: held.bytes,
            holes: holes(
                state: row.state, doneCharacters: row.doneCharacters, totalCharacters: row.totalCharacters,
                startTextHash: row.startTextHash, startChapterHash: startChapterHash),
            matchesCurrentSettings: matches, createdAt: row.createdAt, finishedAt: row.finishedAt, taskState: machine.task,
            offersBackgroundTime: row.state == .active && machine.offersBackgroundTime,
            continueCandidate: row.state == .finished ? nil : continueCandidate,
            playbackNote: playbackNote(matchesCurrentSettings: matches, order: current.playFirstOrder))
    }
}

extension NovelHereServices {
    /// The records of `stored` with their live state from the runner's `machine`, in the
    /// rows' order. Each book's outline and stored pieces are read once; the records are
    /// put together off the main actor.
    func makeDownloadRecords(_ stored: [StoredDownload], machine: DownloadMachine) async -> [DownloadRecord] {
        guard !stored.isEmpty else { return [] }
        let current = downloadRecordsCurrent()
        var books: [String: DownloadRecords.Book] = [:]
        for bookID in Set(stored.map(\.bookID)) {
            let rows = stored.filter { $0.bookID == bookID }
            books[bookID] = await recordBook(
                bookID, chapters: Set(rows.flatMap { [$0.start.chapterIndex, $0.end.chapterIndex] }),
                fingerprints: Set(rows.flatMap { $0.voices.map(\.fingerprint) }))
        }
        let candidates = stored.map { continueCandidate(for: $0, language: books[$0.bookID]?.language, current: current) }
        return await Self.records(stored, books: books, candidates: candidates, machine: machine, current: current)
    }

    /// Only the chapters the records name are looked up: this runs on the main actor after
    /// every stored piece, and a web novel has thousands.
    private func recordBook(
        _ bookID: String, chapters: Set<Int>, fingerprints: Set<VoiceFingerprint>
    ) async -> DownloadRecords.Book {
        var book = DownloadRecords.Book()
        if let outline = try? await library.outline(bookID: bookID) {
            book.title = outline.metadata.title
            book.language = outline.metadata.language
            // `BookOutline.chapters` holds chapter n at n.
            for index in chapters where outline.chapters.indices.contains(index) {
                book.chapterTitles[index] = outline.chapters[index].title
                book.chapterHashes[index] = outline.chapters[index].textHash
            }
        }
        book.pieces = (try? await audioStore.storedPieces(bookID: bookID, fingerprints: fingerprints)) ?? []
        return book
    }

    @concurrent
    private nonisolated static func records(
        _ stored: [StoredDownload], books: [String: DownloadRecords.Book], candidates: [DownloadFailover.Candidate?],
        machine: DownloadMachine, current: DownloadRecords.Current
    ) async -> [DownloadRecord] {
        zip(stored, candidates).map { row, candidate in
            let book = books[row.bookID] ?? DownloadRecords.Book()
            return DownloadRecords.record(
                row, bookTitle: book.title, chapterTitles: book.chapterTitles,
                startChapterHash: book.chapterHashes[row.start.chapterIndex], pieces: book.pieces, machine: machine,
                current: current, continueCandidate: candidate)
        }
    }

    /// The book bar of a download (design-3 §8.5): the gray book with the parts its voices
    /// stored in blue, and where listening is.
    func makeDownloadBar(_ download: StoredDownload) async -> DownloadBar {
        guard let outline = try? await library.outline(bookID: download.bookID) else { return .empty }
        let hold = download.hold
        let pieces = (try? await audioStore.storedPieces(bookID: download.bookID, fingerprints: hold.fingerprints)) ?? []
        let held = hold.held(in: pieces).pieces
        let listening = try? await database.positions.position(bookID: download.bookID, kind: .listening)
        return DownloadBar.make(
            chapters: outline.chapters.map { DownloadBar.Chapter(index: $0.index, utf16Length: $0.utf16Length) },
            pieces: held.map { DownloadBar.Piece(chapterIndex: $0.chapterIndex, utf16Range: $0.utf16Range) },
            position: listening?.position)
    }

    /// What the records compare with now: the voice playback would buy at its own speed,
    /// Play First, and every config's settings.
    private func downloadRecordsCurrent() -> DownloadRecords.Current {
        let settings = pushedSettings ?? ListeningSettingsValues()
        let candidates = downloadVoiceCandidates()
        let active = coordinator.snapshot.link.activeConfigID
        let playing = candidates.first { $0.configID == active && $0.isUsable } ?? candidates.first(where: \.isUsable)
        var configs: [String: (voice: CloudVoiceConfig, isAvailable: Bool)] = [:]
        for candidate in candidates {
            configs[candidate.configID] = (candidate.voice, candidate.isUsable)
        }
        return DownloadRecords.Current(
            fingerprint: playing.map {
                $0.voice.atSpeed(DownloadPace.speed(
                    setting: configSpeed($0.configID), isFixedSpeed: !$0.voice.supportsSpeed, range: $0.voice.speedRange))
                    .fingerprint
            },
            playFirstOrder: settings.playFirstOrder, configs: configs)
    }

    /// "Continue with %@" (design-3 §6.6): when the voice an unfinished download uses now
    /// is gone or off, the first voice it could move to.
    private func continueCandidate(
        for row: StoredDownload, language: String?, current: DownloadRecords.Current
    ) -> DownloadFailover.Candidate? {
        guard row.state != .finished, let last = row.voices.last, current.configs[last.configID]?.isAvailable != true else {
            return nil
        }
        // Gone or off is not a failed key: other voices on its key may take over (the
        // download's own voices are not offered again: `tried`).
        return downloadFailoverCandidates(
            bookLanguage: language, jobSpeed: row.speed, failedConfigIDs: [],
            tried: Set(row.voices.map(\.configID))).first
    }
}
