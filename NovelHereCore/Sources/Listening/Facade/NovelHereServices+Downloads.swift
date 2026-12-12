import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Synchronization
import TTSPlanning

// Downloads for offline listening (design-3 §9; plan 7.3): the whole API the Download sheet,
// the Downloads list and detail, 听书, the library cell and Settings → Storage use. Every
// call writes the database, then tells the runner (`DownloadRunner`), which pushes to the
// scheduler, before it returns. The plan, the estimate and the records are worked out by
// the planner (`DownloadPlanner`, `DownloadRecords`).

/// Why a download could not start.
public enum DownloadStartFailure: Error, Sendable, Equatable {
    /// Nothing is left from the chosen start ("Nothing Left to Download").
    case nothingLeft
    /// The rows could not be written; nothing was started.
    case storage(StorageError)
}

extension NovelHereServices {
    // MARK: - The sheet

    /// What the Download sheet shows for `bookID` (design-3 §3), or why it has nothing to
    /// offer.
    public func downloadPlan(bookID: String) async -> DownloadPlanResult {
        // The active ones: a paused download is not in the queue, so the new one does not
        // wait for it.
        let ahead = await downloadRunner.current.queue.count
        return await makeDownloadPlan(
            bookID: bookID, downloadsAhead: ahead, background: await backgroundAvailability())
    }

    /// The estimate of `hours` (nil: the rest of the book) from `start` (nil: the plan's
    /// default): the fast path while the value moves, the exact one (`exact`) after it
    /// settles. Nil when nothing is left from that start. The free space is the plan's,
    /// read when the sheet opened.
    public func downloadEstimate(
        _ plan: DownloadPlan, start: DownloadPlan.Start.Kind? = nil, hours: Double?, exact: Bool
    ) async -> DownloadPlanEstimate? {
        await makeDownloadEstimate(
            plan, start: start ?? plan.defaultStart, hours: hours, exact: exact, freeBytes: plan.freeBytes)
    }

    /// Download (design-3 §3.7): fixes the range at a sentence end, writes the download with
    /// its starting voice frozen, and queues it; it starts at once when nothing else runs,
    /// and asks for background time (a tap). With `notify` the notifications are switched
    /// on, and permission is asked the first time.
    @discardableResult
    public func startDownload(
        _ plan: DownloadPlan, start: DownloadPlan.Start.Kind? = nil, hours: Double?, allowsCellular: Bool,
        notify: Bool = true
    ) async throws(DownloadStartFailure) -> DownloadID {
        let kind = start ?? plan.defaultStart
        guard let chosen = plan.start(kind) ?? plan.starts.first,
              let fixed = await makeDownloadRange(plan, start: chosen.kind, hours: hours, capCharacters: Self.downloadCap)
        else { throw .nothingLeft }
        let range = fixed.range
        guard range.start < range.end, range.ttsCharacters > 0 else { throw .nothingLeft }
        let requested = DownloadRange.effectiveSeconds(hours: hours, restOfBookSeconds: chosen.restOfBookSeconds)
        // A capped range (DEBUG) is never topped up to the asked-for time: the cap is the
        // quota guard of the simulator runs.
        let topsUp = hours != nil && Self.downloadCap == nil
        let row = StoredDownload(
            bookID: plan.bookID, requestedSeconds: topsUp ? requested : nil, speed: plan.speed,
            allowsCellular: allowsCellular, speaksChapterTitles: plan.book.speaksChapterTitles,
            skipsFrontMatter: plan.book.skipsFrontMatter, start: range.start, startTextHash: fixed.startTextHash,
            end: range.end, totalCharacters: range.ttsCharacters, countedRatio: plan.countedRatio)
        let voice = StoredDownloadVoice(
            configID: plan.voice.configID, displayName: plan.voice.displayName, synthesis: plan.voice.synthesis,
            fingerprint: plan.voice.fingerprint, from: range.start, reason: .start)
        await prepareNotifications(notify)
        let stored: StoredDownload
        do throws(StorageError) {
            stored = try await database.downloads.create(download: row, startingVoice: voice)
        } catch {
            throw .storage(error)
        }
        await downloadRunner.added(stored.id, bookID: stored.bookID)
        return stored.id
    }

    /// The sheet's "Notify Me" (design-3 §5.7): saved as the setting; permission is asked
    /// at the first Download with it on.
    private func prepareNotifications(_ notify: Bool) async {
        if (try? await database.settings.value(for: ListeningSettings.downloadNotifications)) != notify {
            try? await update(ListeningSettings.downloadNotifications, to: notify)
        }
        guard notify, await environment.notifier.authorization() == .notDetermined else { return }
        _ = await environment.notifier.requestAuthorization()
    }

    // MARK: - Running, pausing, the queue

    public func pauseDownload(_ id: DownloadID) async {
        await downloadRunner.handle(.pause(id))
    }

    /// Resume: to the back of the queue; asks for background time (a tap).
    public func resumeDownload(_ id: DownloadID) async {
        await downloadRunner.handle(.resume(id))
    }

    /// Keep Downloading in Background (decision 115), under a download that runs only while
    /// NovelHere is open (`DownloadRecord.offersBackgroundTime`): asks for background time for
    /// the queue (a tap), as Resume does.
    public func keepDownloadingInBackground() async {
        await downloadRunner.handle(.keepDownloadingInBackground)
    }

    /// A finished download with holes (changed or kept with missing parts) buys them; asks
    /// for background time (a tap).
    public func downloadMissingParts(_ id: DownloadID) async {
        await downloadRunner.handle(.downloadMissingParts(id))
    }

    /// Download Next: right behind the running download, which is not preempted.
    public func downloadNext(_ id: DownloadID) async {
        await downloadRunner.handle(.downloadNext(id))
    }

    /// "Continue with %@" (design-3 §6.6): the download goes on with that config's voice,
    /// frozen at its speed (reason `manual`); an active download asks for background time
    /// (a tap). False when the config is gone, off or can't be used, or the download is gone.
    @discardableResult
    public func continueDownload(_ id: DownloadID, with configID: String) async -> Bool {
        await downloadRunner.continueDownload(id, with: configID)
    }

    // MARK: - Cancel and delete (design-3 §7.5)

    /// Cancel Download…: Keep Downloaded Part (`keepingAudio`: the range ends after the
    /// furthest stored piece once responses settled; it finishes, with missing parts if any)
    /// or Delete Downloaded Part.
    public func cancelDownload(_ id: DownloadID, keepingAudio: Bool) async {
        await downloadRunner.handle(.cancel(id, keep: keepingAudio))
    }

    /// Delete: the rows go, then what only this download held (not pinned, not reserved
    /// for listening). Responses still arriving settle as ordinary audio.
    public func deleteDownload(_ id: DownloadID) async {
        await downloadRunner.handle(.delete(id))
    }

    /// Delete All… of a book's downloads.
    public func deleteDownloads(bookID: String) async {
        let ids = await downloadRunner.current.entries.filter { $0.bookID == bookID }.map(\.id)
        for id in ids {
            await downloadRunner.handle(.delete(id))
        }
    }

    // MARK: - What the screens show

    /// Every download with its live state: unfinished in queue order, then finished, newest
    /// first. Now and after every change.
    public func downloads() -> AsyncStream<[DownloadRecord]> {
        let runner = downloadRunner
        let (stream, continuation) = AsyncStream.makeStream(of: [DownloadRecord].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await records in await runner.recordStream() { continuation.yield(records) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The book bar of one download (design-3 §8.5).
    public func downloadBar(_ id: DownloadID) async -> DownloadBar {
        guard let row = try? await database.downloads.download(id: id) else { return .empty }
        return await makeDownloadBar(row)
    }

    /// Free space on the audio's volume; nil when unknown. Read off the main actor: the
    /// system's read takes tens of milliseconds.
    public func freeSpace() async -> Int64? {
        await Self.freeSpace(of: environment.freeSpace)
    }

    @concurrent
    nonisolated static func freeSpace(of reader: any FreeSpaceReading) async -> Int64? {
        reader.availableForImportantUsage()
    }

    /// Low Power Mode, Background App Refresh, Low Data Mode, and whether the last request
    /// for background time was refused.
    public func backgroundAvailability() async -> BackgroundAvailability {
        var availability = await environment.backgroundAvailability.current()
        if await downloadRunner.current.backgroundUnavailable { availability.isTaskUnavailable = true }
        return availability
    }

    // MARK: - Settings → Storage (design-3 §7.6)

    /// All of NovelHere's audio by kind: what downloads hold (a piece two share counts once),
    /// what Keep Everything pinned, and everything else.
    public func storageSummary() async -> StorageSummary {
        let rows = (try? await database.downloads.all()) ?? []
        let totals = (try? await audioStore.storedAudioTotals(holds: rows.map(\.hold))) ?? [:]
        return StorageSummary(
            downloads: totals[.downloads] ?? .zero, kept: totals[.kept] ?? .zero, other: totals[.other] ?? .zero,
            downloadCount: rows.count, freeBytes: await freeSpace())
    }

    /// Delete… of kept or other stored audio. Holds are always respected; each book's resume
    /// reserve and the playing book's wanted ahead window stay (kept pieces there lose their
    /// pin). `.downloads` removes nothing here: each download is deleted from the list.
    public func deleteStoredAudio(_ kind: StoredAudioKind) async throws(AudioStoreError) {
        guard kind != .downloads else { return }
        let holds: [DownloadHold]
        do throws(StorageError) {
            holds = try await database.downloads.all().map(\.hold)
        } catch {
            // Without the holds nothing can be known safe to delete: nothing was deleted,
            // which the person is told.
            throw .index
        }
        let pieces = try await audioStore.retentionPieces()
        let reserved = await reservedPieces(pieces)
        let release = StorageRelease.removable(kind: kind, pieces: pieces, holds: holds, reserved: reserved)
        if !release.unpin.isEmpty { try await audioStore.setPinned(false, ids: release.unpin) }
        if !release.remove.isEmpty {
            _ = try await audioStore.remove(ids: release.remove)
            // What the scheduler read of the stored audio is forgotten (requests-6 §5.9).
            await scheduler.storedAudioRemoved(bookID: nil)
        }
    }

    /// The app's words for the background task's card and the notifications.
    public func setDownloadWording(_ wording: any DownloadWording) async {
        await downloadRunner.setWording(wording)
    }

    // MARK: - The runner's hooks

    /// What the runner asks of the facade, through a weak link (the runner is made with the
    /// facade, before it exists).
    static func downloadHooks(_ link: FacadeLink) -> DownloadRunner.Hooks {
        DownloadRunner.Hooks(
            bookTitle: { bookID in await link.services?.downloadBookTitle(bookID) ?? "" },
            nextVoice: { download, failed, reason in
                await link.services?.nextDownloadVoice(download, failedConfigID: failed, reason: reason)
            },
            frozenVoice: { download, configID in await link.services?.frozenVoice(download, configID: configID) },
            topUp: { download, seconds in await link.services?.downloadTopUp(download, storedSeconds: seconds) },
            reserved: { pieces in await link.services?.reservedPieces(pieces) ?? Set(pieces.map(\.id)) },
            records: { rows, machine in await link.services?.makeDownloadRecords(rows, machine: machine) ?? [] },
            heldText: { download in await link.services?.downloadHeldText(download) ?? (0, 0) },
            audioRemoved: { bookID in await link.services?.scheduler.storedAudioRemoved(bookID: bookID) })
    }

    /// The text of `download`'s range its fingerprints already hold, and the range's own
    /// text, in UTF-16 units: where a new download's count starts (`DownloadRunner`).
    func downloadHeldText(_ download: StoredDownload) async -> (heldUnits: Int, rangeUnits: Int) {
        let hold = download.hold
        guard let pieces = try? await audioStore.storedPieces(bookID: download.bookID, fingerprints: hold.fingerprints),
              !pieces.isEmpty,
              let outline = try? await library.outline(bookID: download.bookID) else { return (0, 0) }
        var lengths: [Int: Int] = [:]
        for chapter in outline.chapters { lengths[chapter.index] = chapter.utf16Length }
        return DownloadPlanner.heldText(pieces, in: hold, chapterLengths: lengths)
    }

    func downloadBookTitle(_ bookID: String) async -> String {
        await Self.bookTitle(bookID, books: database.books)
    }

    @concurrent
    nonisolated static func bookTitle(_ bookID: String, books: BookRepository) async -> String {
        ((try? books.book(id: bookID)) ?? nil)?.metadata.title ?? ""
    }

    /// The next voice in the user's order after `failedConfigID` (design-3 §6.5), frozen at
    /// the download's speed from its cursor.
    func nextDownloadVoice(
        _ download: StoredDownload, failedConfigID: String, reason: DownloadVoiceReason
    ) async -> StoredDownloadVoice? {
        let candidates = await downloadFailoverCandidates(
            bookID: download.bookID, jobSpeed: download.speed, failedConfigIDs: [failedConfigID],
            tried: Set(download.voices.map(\.configID)))
        for candidate in candidates {
            guard let voice = await frozenDownloadVoice(configID: candidate.configID, speed: download.speed) else {
                continue
            }
            return StoredDownloadVoice(
                configID: voice.configID, displayName: voice.displayName, synthesis: voice.synthesis,
                fingerprint: voice.fingerprint, from: download.cursor, reason: reason)
        }
        return nil
    }

    func frozenVoice(_ download: StoredDownload, configID: String) async -> StoredDownloadVoice? {
        guard let voice = await frozenDownloadVoice(configID: configID, speed: download.speed) else { return nil }
        return StoredDownloadVoice(
            configID: voice.configID, displayName: voice.displayName, synthesis: voice.synthesis,
            fingerprint: voice.fingerprint, from: download.cursor, reason: .manual)
    }

    /// Top-up (design-3 §4.2): under 98% of the requested time stored, not at the book's
    /// end, at most two steps: the end moves on by the shortfall at the pace the pieces had.
    /// The decision is asked as if text were left after the end: the walk that moves the end
    /// (`extendedDownloadEnd`) stops at the book's end and finds nothing when none is left.
    func downloadTopUp(_ download: StoredDownload, storedSeconds: TimeInterval) async
        -> (end: TextPosition, totalCharacters: Int)? {
        let decision = DownloadTopUp.decision(
            requestedSeconds: download.requestedSeconds, storedSeconds: storedSeconds,
            storedCharacters: download.doneCharacters, topUps: download.topUps, reachesEndOfBook: false,
            restCharacters: Int.max)
        guard case .extend(let characters) = decision,
              let extended = await extendedDownloadEnd(download, byCharacters: characters),
              extended.end > download.end else { return nil }
        return (extended.end, extended.totalCharacters)
    }

    /// Each recent book's resume reserve and the playing book's wanted ahead window: what a
    /// delete leaves as ordinary audio (`BufferPolicy.reservedPieces`). By the launch's
    /// policy (`launchRetentionPolicy`), so with the seed's pace, not a measured one.
    func reservedPieces(_ pieces: [StoredPiece]) async -> Set<StoredPiece.ID> {
        let settings = pushedSettings ?? ListeningSettingsValues()
        let recent = (try? await database.positions.recent(.listening, limit: Self.resumeReserveBooks)) ?? []
        return Self.launchRetentionPolicy(settings, configs: storedConfigs).reservedPieces(
            pieces, resumePositions: Self.resumePositions(recent), playingBookID: coordinator.snapshot.book?.bookID,
            currentFingerprints: Self.currentFingerprints(storedConfigs))
    }

    #if DEBUG
        /// `-NHDownloadCapCharacters n` (plan 7.3): every download's range ends at the first
        /// sentence end at or after n TTS characters, to protect the quota in simulator runs.
        public static var downloadCapCharacters: Int? {
            get { DownloadDebug.cap.withLock { $0 } }
            set { DownloadDebug.cap.withLock { $0 = newValue.map { max($0, 1) } } }
        }

        static var downloadCap: Int? { downloadCapCharacters }
    #else
        static var downloadCap: Int? { nil }
    #endif
}

#if DEBUG
    enum DownloadDebug {
        static let cap = Mutex<Int?>(nil)
    }
#endif

/// A weak reference to the facade, for the runner's hooks (made before the facade exists).
@MainActor
final class FacadeLink {
    weak var services: NovelHereServices?
}
