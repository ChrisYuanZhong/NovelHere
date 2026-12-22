import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Observation
import OSLog
import SwiftUI
import TTSPlanning

/// Every download as the screens show it (design-3 §8, §9): the records of
/// `services.downloads()` with their live state, the totals of Settings → Storage, and one
/// observable mark per book for the library's ring, so a progress tick re-renders one row.
///
/// Used by the library (the ring, the long-press items, Details), the Downloads list and
/// detail, 听书's Downloads section and Settings → Storage. Actions go to the facade; the
/// records that follow come back through the stream. Under `-NHDownloadStates 1` (DEBUG) it
/// shows fake records in every state instead, and its actions only change the fakes.
@Observable
final class DownloadsModel {
    /// One book's downloads on the shelf (the ring, its accessibility text).
    @Observable
    final class ShelfMark {
        fileprivate(set) var summary: DownloadShelfSummary?
    }

    /// Unfinished downloads in queue order, then finished ones, newest first.
    private(set) var records: [DownloadRecord] = []
    /// Settings → Storage's figures and the list header's total (a piece two downloads share
    /// counts once).
    private(set) var storage = StorageSummary()
    /// The last request for background time was refused (the simulator, or iOS said no):
    /// "Keeps going while NovelHere is open."
    private(set) var isBackgroundUnavailable = false
    /// The first records arrived.
    private(set) var isLoaded = false

    @ObservationIgnored private var marks: [String: ShelfMark] = [:]
    /// The records by book, read by `mark(for:)` without observing `records`, so a row of
    /// the shelf follows its own mark only.
    @ObservationIgnored private var byBook: [String: [DownloadRecord]] = [:]
    @ObservationIgnored private var services: NovelHereServices?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// The bars as last read, so that one shown again starts from its own, not from empty.
    /// Not observed: the bar's view holds what it shows.
    @ObservationIgnored private var bars: [DownloadID: DownloadBar] = [:]
    /// How many views on screen show the storage figures (`followStorage`). With none they
    /// are not read: a read goes through every stored piece of audio.
    @ObservationIgnored private(set) var storageFollowers = 0
    /// The storage figures are read again at most this often while records change.
    @ObservationIgnored private var storageRefresh: Task<Void, Never>?
    @ObservationIgnored private var storageNeedsRefresh = false
    @ObservationIgnored private var lastStorageRead: ContinuousClock.Instant?
    #if DEBUG
        /// `-NHDownloadStates 1`: the fakes stand in for the stream.
        @ObservationIgnored private(set) var isShowingFakes = false
    #endif

    private static let storageInterval = Duration.seconds(2)
    private static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "Downloads")

    init() {}

    deinit {
        for task in tasks { task.cancel() }
        storageRefresh?.cancel()
    }

    // MARK: - Starting

    /// Follows `services.downloads()` for the life of the app. Called once after the launch.
    func start(_ services: NovelHereServices) {
        guard self.services == nil else { return }
        self.services = services
        #if DEBUG
            if DownloadsDebug.showsStates {
                // The fakes belong to the newest book, once there is one, so its ring shows.
                // `-NHFakeContinuedTask 0` makes background time unavailable, as in the
                // Simulator (RQ-P2); `-NHFakeContinuedTask none` makes the active ones run
                // only while NovelHere is open, with Keep Downloading in Background.
                isShowingFakes = true
                isBackgroundUnavailable = DownloadsDebug.backgroundTaskUnavailable
                tasks.append(
                    Task { [weak self] in
                        for await books in services.books() {
                            guard let newest = books.first else { continue }
                            guard let self else { return }
                            apply(DownloadsDebug.fakeRecords(bookID: newest.id, title: newest.metadata.title))
                            storage = DownloadsDebug.fakeStorage(records)
                            DownloadsDebug.logger.info("Fake downloads shown: \(self.records.count, privacy: .public)")
                            return
                        }
                    })
                return
            }
        #endif
        tasks.append(
            Task { [weak self] in
                for await records in services.downloads() {
                    guard let self else { return }
                    apply(records)
                    scheduleStorageRefresh()
                    await refreshBackgroundAvailability()
                }
            })
    }

    // MARK: - Reading

    var unfinished: [DownloadRecord] { records.filter(\.isUnfinished) }

    /// "Keeps going while NovelHere is open." under a list of `records`: one of them runs with
    /// no background task (continued on open, or its task ended; decision 115), or the last
    /// request for background time was refused and one of them is unfinished.
    func keepsGoingOnlyWhileOpen(_ records: [DownloadRecord]) -> Bool {
        records.contains(where: \.runsOnlyWhileOpen) || (isBackgroundUnavailable && records.contains(where: \.isUnfinished))
    }

    /// Keep Downloading in Background shows under a list of `records` (decision 115): one of
    /// them runs with no background task, none is being asked for, and the last request was
    /// not refused.
    func offersBackgroundTime(_ records: [DownloadRecord]) -> Bool {
        records.contains(where: \.offersBackgroundTime)
    }

    /// The downloads of one book (nil: all), in the list's order.
    func records(bookID: String?) -> [DownloadRecord] {
        guard let bookID else { return records }
        return records.filter { $0.bookID == bookID }
    }

    func record(_ id: DownloadID) -> DownloadRecord? {
        records.first { $0.id == id }
    }

    func hasDownloads(bookID: String) -> Bool {
        records.contains { $0.bookID == bookID }
    }

    /// The book's unfinished download that Pause or Resume in its long-press menu acts on:
    /// the running one, else the first paused one (design-3 §2).
    func pausableDownload(bookID: String) -> DownloadRecord? {
        let book = records.filter { $0.bookID == bookID && $0.isUnfinished }
        return book.first { $0.state == .active } ?? book.first { $0.state == .paused }
    }

    /// Distinct bytes of every held piece: the list header, 听书's All Downloads and
    /// Settings → Storage's Downloads row.
    var totalBytes: Int64 { storage.downloads.byteCount }

    /// Sum of the records' own sizes, for the "Delete All…" confirmation of one book.
    func bytes(of records: [DownloadRecord]) -> Int64 {
        records.reduce(0) { $0 + $1.byteCount }
    }

    /// The book's mark for its row on the shelf.
    func mark(for bookID: String) -> ShelfMark {
        if let mark = marks[bookID] { return mark }
        let mark = ShelfMark()
        mark.summary = DownloadShelfSummary(byBook[bookID] ?? [])
        marks[bookID] = mark
        return mark
    }

    /// The download's bar as last read, if it was.
    func lastBar(of id: DownloadID) -> DownloadBar? {
        bars[id]
    }

    /// Keeps a bar just read, unless its download went meanwhile.
    func keep(_ bar: DownloadBar, of id: DownloadID) {
        guard record(id) != nil else { return }
        bars[id] = bar
    }

    // MARK: - Actions

    func pause(_ id: DownloadID) {
        act(id) { await $0.pauseDownload(id) }
    }

    func resume(_ id: DownloadID) {
        act(id) { await $0.resumeDownload(id) }
    }

    func downloadNext(_ id: DownloadID) {
        act(id) { await $0.downloadNext(id) }
    }

    func downloadMissingParts(_ id: DownloadID) {
        act(id) { await $0.downloadMissingParts(id) }
    }

    /// Keep Downloading in Background (a tap, decision 115): asks iOS for background time for
    /// the queue, as Resume does.
    func keepDownloadingInBackground() {
        guard let services else { return }
        #if DEBUG
            if isShowingFakes {
                apply(DownloadsDebug.keptInBackground(records))
                return
            }
        #endif
        Task { await services.keepDownloadingInBackground() }
    }

    /// Cancel Download…: Keep Downloaded Part (`keepingAudio`) or Delete Downloaded Part.
    func cancel(_ id: DownloadID, keepingAudio: Bool) {
        #if DEBUG
            if isShowingFakes {
                apply(DownloadsDebug.canceled(id, keepingAudio: keepingAudio, in: records))
                return
            }
        #endif
        act(id) { await $0.cancelDownload(id, keepingAudio: keepingAudio) }
    }

    func delete(_ id: DownloadID) {
        #if DEBUG
            if isShowingFakes {
                apply(records.filter { $0.id != id })
                return
            }
        #endif
        act(id) { await $0.deleteDownload(id) }
    }

    /// Delete All… of one book.
    func deleteAll(bookID: String) {
        guard let services else { return }
        #if DEBUG
            if isShowingFakes {
                apply(records.filter { $0.bookID != bookID })
                return
            }
        #endif
        Task {
            await services.deleteDownloads(bookID: bookID)
            scheduleStorageRefresh()
        }
    }

    /// "Continue with %@" (design-3 §6.6): the download goes on with that voice.
    func continueDownload(_ id: DownloadID, with configID: String) {
        act(id) { services in
            if await !services.continueDownload(id, with: configID) {
                Self.logger.error("Continue with another voice failed for \(id.rawValue, privacy: .public)")
            }
        }
    }

    /// Keeps the storage figures current for a view that shows them, until its task is
    /// canceled: reads them now, then as the records change.
    func followStorage() async {
        let (untilCanceled, continuation) = AsyncStream.makeStream(of: Void.self)
        storageFollowers += 1
        defer {
            storageFollowers -= 1
            continuation.finish()
        }
        scheduleStorageRefresh()
        for await _ in untilCanceled {}
    }

    /// Reads the storage figures again now (after a Delete… in Settings → Storage).
    func refreshStorage() async {
        guard let services else { return }
        #if DEBUG
            if isShowingFakes { return }
        #endif
        lastStorageRead = .now
        storage = await services.storageSummary()
    }

    // MARK: - Internals

    /// Whether the last request for background time was refused. Read at every change of the
    /// records, whatever is on screen: it is cheap.
    private func refreshBackgroundAvailability() async {
        guard let services else { return }
        let isUnavailable = await services.backgroundAvailability().isTaskUnavailable
        if isBackgroundUnavailable != isUnavailable { isBackgroundUnavailable = isUnavailable }
    }

    private func act(_ id: DownloadID, _ action: @escaping @MainActor (NovelHereServices) async -> Void) {
        guard let services else { return }
        #if DEBUG
            if isShowingFakes {
                apply(DownloadsDebug.acted(on: id, in: records))
                return
            }
        #endif
        Task {
            await action(services)
            scheduleStorageRefresh()
        }
    }

    /// Takes the stream's records (or the fakes'); not private for the tests.
    func apply(_ records: [DownloadRecord]) {
        if self.records != records { self.records = records }
        isLoaded = true
        var byBook: [String: [DownloadRecord]] = [:]
        for record in records { byBook[record.bookID, default: []].append(record) }
        self.byBook = byBook
        if !bars.isEmpty {
            let ids = Set(records.map(\.id))
            bars = bars.filter { ids.contains($0.key) }
        }
        for (bookID, mark) in marks {
            let summary = DownloadShelfSummary(byBook[bookID] ?? [])
            if mark.summary != summary { mark.summary = summary }
        }
    }

    /// Reads the storage figures while a view shows them, at most every 2 s while the
    /// records change.
    private func scheduleStorageRefresh() {
        guard services != nil, storageFollowers > 0 else { return }
        storageNeedsRefresh = true
        guard storageRefresh == nil else { return }
        storageRefresh = Task { [weak self] in
            while let self, self.storageNeedsRefresh, !Task.isCancelled {
                if let last = self.lastStorageRead {
                    let wait = Self.storageInterval - (ContinuousClock.now - last)
                    if wait > .zero { try? await Task.sleep(for: wait) }
                }
                // After the wait, so that what changed during it is in this read; the views
                // may have gone meanwhile, and the next one to come asks again.
                self.storageNeedsRefresh = false
                if self.storageFollowers > 0 { await self.refreshStorage() }
            }
            self?.storageRefresh = nil
        }
    }
}

extension View {
    /// Reads the storage figures (`DownloadsModel.storage`) while this view, which shows them,
    /// is on screen and the app is not in the background.
    func followsStorageFigures() -> some View {
        modifier(StorageFiguresFollowing())
    }
}

private struct StorageFiguresFollowing: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: scenePhase == .background) {
            guard scenePhase != .background else { return }
            await model.downloads.followStorage()
        }
    }
}

/// What the library's ring shows for one book (design-3 §8.1): the first unfinished download
/// in queue order, else a finished one.
struct DownloadShelfSummary: Equatable {
    enum Kind: Equatable {
        case downloading
        case waiting
        case paused
        case finished
    }

    var kind: Kind
    /// Covered share of the download's range, 0...1.
    var fraction: Double

    init?(_ records: [DownloadRecord]) {
        if let unfinished = records.first(where: \.isUnfinished) {
            fraction = unfinished.doneFraction
            switch unfinished.state {
            case .paused:
                kind = .paused
            case .active:
                switch unfinished.activity {
                case .running, nil: kind = .downloading
                case .queued, .waiting: kind = .waiting
                }
            case .finished:
                kind = .finished
            }
        } else if !records.isEmpty {
            kind = .finished
            fraction = 1
        } else {
            return nil
        }
    }

    /// Whole percent for the accessibility text, never 100 before it finished.
    var percent: Int {
        let value = Int((fraction * 100).rounded(.down))
        return kind == .finished ? 100 : min(max(value, 0), 99)
    }
}
