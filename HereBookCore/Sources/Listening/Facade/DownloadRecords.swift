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
// Play First (FINAL v4). The runner calls it on every change and publishes the result as
// `downloads()`.

/// The pure parts of record assembly.
enum DownloadRecords {
    /// What a record's voices and note are compared with now.
    struct Current: Sendable {
        /// The fingerprint playback would buy now, at that config's own speed (requests-6
        /// decision 49): the active config's, else the first usable one's; nil with none.
        var fingerprint: VoiceFingerprint?
        var playFirstOrder: PlayFirstOrder
        /// Each config by id: its voice settings now, and whether it is there and on.
        var configs: [String: (azure: AzureVoiceConfig, isAvailable: Bool)]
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
    static func isEditedSince(_ voice: StoredDownloadVoice, now azure: AzureVoiceConfig?, speed: Double) -> Bool {
        guard let azure else { return false }
        return azure.atSpeed(speed).fingerprint != voice.fingerprint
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

    /// One record.
    static func record(
        _ row: StoredDownload, bookTitle: String, chapterTitles: [Int: String], startChapterHash: String?,
        pieces: [PieceSummary], machine: DownloadMachine, current: Current, continueCandidate: DownloadFailover.Candidate?
    ) -> DownloadRecord {
        let hold = row.hold
        var secondsByFingerprint: [VoiceFingerprint: TimeInterval] = [:]
        var seconds: TimeInterval = 0
        var bytes: Int64 = 0
        for piece in pieces where hold.holds(
            bookID: piece.bookID, chapterIndex: piece.chapterIndex, utf16Range: piece.utf16Range,
            fingerprint: piece.fingerprint) {
            seconds += piece.duration
            bytes += Int64(piece.byteCount)
            secondsByFingerprint[piece.fingerprint, default: 0] += piece.duration
        }
        let voices = row.voices.map { voice in
            let config = current.configs[voice.configID]
            return DownloadRecord.Voice(
                configID: voice.configID, displayName: voice.displayName, fingerprint: voice.fingerprint, from: voice.from,
                reason: voice.reason, listeningSeconds: secondsByFingerprint[voice.fingerprint] ?? 0,
                isEditedSince: isEditedSince(voice, now: config?.azure, speed: row.speed),
                isConfigAvailable: config?.isAvailable ?? false)
        }
        let matches = row.voices.first.map { $0.fingerprint == current.fingerprint } ?? false
        let isActive = row.state == .active
        return DownloadRecord(
            id: row.id, bookID: row.bookID, bookTitle: bookTitle, state: row.state, pauseReason: row.pauseReason,
            pauseDetail: row.pauseDetail.flatMap(DownloadWait.init(rawValue:)) ?? machine.entry(row.id)?.pauseDetail,
            activity: machine.activity(of: row.id), sortOrder: row.sortOrder, requestedSeconds: row.requestedSeconds,
            speed: row.speed, allowsCellular: row.allowsCellular, start: row.start, end: row.end,
            startChapterTitle: chapterTitles[row.start.chapterIndex] ?? "",
            endChapterTitle: chapterTitles[row.end.chapterIndex] ?? "", voices: voices,
            totalCharacters: row.totalCharacters, doneCharacters: row.doneCharacters,
            countedCharacters: row.countedCharacters, listeningSeconds: seconds, byteCount: bytes,
            holes: holes(
                state: row.state, doneCharacters: row.doneCharacters, totalCharacters: row.totalCharacters,
                startTextHash: row.startTextHash, startChapterHash: startChapterHash),
            matchesCurrentSettings: matches, createdAt: row.createdAt, finishedAt: row.finishedAt, taskState: machine.task,
            offersKeepDownloadingInBackground: isActive && machine.offersKeepDownloadingInBackground,
            continueCandidate: row.state == .finished ? nil : continueCandidate,
            playbackNote: playbackNote(matchesCurrentSettings: matches, order: current.playFirstOrder))
    }
}

extension HereBookServices {
    /// The records of `stored` with their live state from the runner's `machine`, in the
    /// rows' order.
    func makeDownloadRecords(_ stored: [StoredDownload], machine: DownloadMachine) async -> [DownloadRecord] {
        guard !stored.isEmpty else { return [] }
        let current = downloadRecordsCurrent()
        var outlines: [String: BookOutline?] = [:]
        var pieces: [String: [PieceSummary]] = [:]
        var records: [DownloadRecord] = []
        for row in stored {
            if outlines[row.bookID] == nil { outlines[row.bookID] = .some(try? await library.outline(bookID: row.bookID)) }
            let outline = outlines[row.bookID] ?? nil
            if pieces[row.bookID] == nil {
                let fingerprints = Set(stored.filter { $0.bookID == row.bookID }.flatMap { $0.voices.map(\.fingerprint) })
                pieces[row.bookID] = (try? await audioStore.storedPieces(bookID: row.bookID, fingerprints: fingerprints)) ?? []
            }
            let titles = Dictionary(
                (outline?.chapters ?? []).map { ($0.index, $0.title) }, uniquingKeysWith: { first, _ in first })
            let startHash = outline?.chapters.first { $0.index == row.start.chapterIndex }?.textHash
            records.append(DownloadRecords.record(
                row, bookTitle: outline?.metadata.title ?? "", chapterTitles: titles, startChapterHash: startHash,
                pieces: pieces[row.bookID] ?? [], machine: machine, current: current,
                continueCandidate: await continueCandidate(for: row, current: current)))
        }
        return records
    }

    /// The book bar of a download (design-3 §8.5): the gray book with the parts its voices
    /// stored in blue, and where listening is.
    func makeDownloadBar(_ download: StoredDownload) async -> DownloadBar {
        guard let outline = try? await library.outline(bookID: download.bookID) else { return .empty }
        let hold = download.hold
        let pieces = (try? await audioStore.storedPieces(bookID: download.bookID, fingerprints: hold.fingerprints)) ?? []
        let held = pieces.filter {
            hold.holds(bookID: $0.bookID, chapterIndex: $0.chapterIndex, utf16Range: $0.utf16Range, fingerprint: $0.fingerprint)
        }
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
        var configs: [String: (azure: AzureVoiceConfig, isAvailable: Bool)] = [:]
        for candidate in candidates {
            configs[candidate.configID] = (candidate.azure, candidate.isUsable)
        }
        return DownloadRecords.Current(
            fingerprint: playing.map {
                $0.azure.atSpeed(DownloadPace.speed(setting: configSpeed($0.configID), isFixedSpeed: !$0.azure.supportsProsody))
                    .fingerprint
            },
            playFirstOrder: settings.playFirstOrder, configs: configs)
    }

    /// "Continue with %@" (design-3 §6.6): when the voice an unfinished download uses now
    /// is gone or off, the first voice it could move to.
    private func continueCandidate(for row: StoredDownload, current: DownloadRecords.Current) async -> DownloadFailover.Candidate? {
        guard row.state != .finished, let last = row.voices.last, current.configs[last.configID]?.isAvailable != true else {
            return nil
        }
        return await downloadFailoverCandidates(
            bookID: row.bookID, jobSpeed: row.speed, failedConfigIDs: [last.configID],
            tried: Set(row.voices.map(\.configID))).first
    }
}
