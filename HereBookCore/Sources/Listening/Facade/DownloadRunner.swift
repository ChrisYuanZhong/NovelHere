import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import OSLog
import Storage
import Synchronization
import TTSConfig
import TTSPlanning

/// The downloads' runner (design-3 §4.3–4.4, §5.1–5.7, §6.5, §7.5; plan 7.3). It owns the
/// state machine (`DownloadMachine`, a pure reducer) and carries out what it says: the
/// database writes, the scheduler's demand and holds, the ordered stop, the background
/// task and its progress, the background limits, and the notifications. It follows the
/// scheduler's `DownloadEvent`s, the downloads table, the scene's lifecycle and whether
/// audio plays, and publishes the records the screens show.
///
/// Every event is handled to its end before the next one starts (`serially`), in the
/// order it came. The tail of an ordered stop (responses in flight settle, then the kept
/// end and the audio release, then the UIKit task ends) runs after the responses have
/// settled, without holding up the events after it.
actor DownloadRunner {
    /// What the runner asks of the facade: book titles, the next voice, the top-up and the
    /// records, worked out by the planner (`DownloadPlanner`, `DownloadRecords`) over the
    /// facade's state.
    struct Hooks: Sendable {
        /// The book's title for the card and the notifications.
        var bookTitle: @Sendable (_ bookID: String) async -> String
        /// The next voice after `failedConfigID` failed for `reason` (quota, rejected,
        /// busy), frozen at the download's speed, from its current hole; nil when none is
        /// left (design-3 §6.5).
        var nextVoice: @Sendable (_ download: StoredDownload, _ failedConfigID: String, _ reason: DownloadVoiceReason) async
            -> StoredDownloadVoice?
        /// The config's voice frozen at the download's speed, for "Continue with %@"; nil
        /// when it is gone, off, or not usable.
        var frozenVoice: @Sendable (_ download: StoredDownload, _ configID: String) async -> StoredDownloadVoice?
        /// Top-up (design-3 §4.2): the new end and total when the covered range falls short
        /// of the requested time, nil to finish.
        var topUp: @Sendable (_ download: StoredDownload, _ storedSeconds: TimeInterval) async
            -> (end: TextPosition, totalCharacters: Int)?
        /// What retention spares whatever happens: each book's resume reserve and the
        /// playing book's wanted ahead window (`BufferPolicy.reservedPieces`).
        var reserved: @Sendable (_ pieces: [StoredPiece]) async -> Set<StoredPiece.ID>
        /// The records the screens show.
        var records: @Sendable (_ rows: [StoredDownload], _ machine: DownloadMachine) async -> [DownloadRecord]
        /// The text of the download's range its fingerprints already hold, and the range's
        /// own text, in UTF-16 units: where a new download's count starts.
        var heldText: @Sendable (_ download: StoredDownload) async -> (heldUnits: Int, rangeUnits: Int) = { _ in (0, 0) }
        /// Stored audio of the book was removed here (a deleted download's part): what the
        /// scheduler read of it is forgotten (`SynthesisScheduler.storedAudioRemoved`).
        var audioRemoved: @Sendable (_ bookID: String) async -> Void = { _ in }
    }

    struct Dependencies: Sendable {
        var store: any DownloadStoring
        var scheduler: any SynthesisScheduling
        var audioStore: AudioStore
        var continuedProcessing: any ContinuedProcessingRunning
        var backgroundTasks: any BackgroundTaskRunning
        var notifier: any DownloadNotifying
        var stopFlag: DownloadStopFlag
        var clock: any ListeningClock
        var hooks: Hooks
    }

    /// The task's progress counts thousandths of a character, so a request in flight moves
    /// it on every tick however slowly its server works (decision 97).
    static let progressUnitsPerCharacter: Int64 = 1_000

    /// The limits of design-3 §5.4, in seconds without reported progress. A request in flight
    /// reports progress on every tick (`DownloadProgress`'s waited share), so a slow server
    /// never runs into them (decision 97): they stop a download that sends nothing.
    enum Limits {
        /// The pending task's grace after leaving the app (§5.2).
        static let pendingGrace: TimeInterval = 15
        /// Background, task attached, nothing playing, nothing in flight: the scheduler's
        /// soft limit, after which a rate-limited download moves to another key.
        static let soft = DownloadTuning.backgroundSoftLimitSeconds
        /// Background, task attached, nothing playing, even with a request in flight whose
        /// progress could not be reported.
        static let hard: TimeInterval = 27
        /// Background, task attached, audio playing: end the task as "Downloading while you
        /// listen".
        static let whileListening: TimeInterval = 20
        /// How long the tail of an ordered stop waits for responses in flight: the UIKit
        /// task's ~30 s less 3 s.
        static let settle: TimeInterval = 27
        /// While the tail waits, how often it asks the scheduler whether responses are still
        /// in flight (`waitForResponses(until:)`).
        static let settlePoll: TimeInterval = 0.25
        /// Progress while bytes arrive, and the title at most this often otherwise.
        static let progressTick: TimeInterval = 2
        static let titleTick: TimeInterval = 10
    }

    private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "Downloads")

    private var dependencies: Dependencies
    private var wording: any DownloadWording = PlainDownloadWording()
    private var notificationsOn = true

    private(set) var machine: DownloadMachine
    /// The rows as last read, in the repository's order.
    private(set) var rows: [StoredDownload] = []
    /// False while the rows have never been read: the launch could not read them, so the
    /// machine is empty until a read works (`takeRows`).
    private var hasRows: Bool
    /// Whether audio playing keeps the process alive, as the coordinator last said.
    private var isAudioAlive = false
    /// The sources (holds, voices) last pushed to the scheduler.
    private var pushedSources: [DownloadSource]?
    /// Each download voice's frozen settings as the JSON the scheduler is handed, by
    /// download and position: a voice never changes once written, so it is encoded once.
    private var frozenVoices: [DownloadID: [Int: String]] = [:]
    /// The demand last pushed (nil: none runs).
    private var pushedDemand: DownloadDemand??
    private var isInBackground = true

    // The background task.
    private var task: (any ContinuedTask)?
    /// A UIKit task the adapter took in the expiration handler (`ContinuedTaskEvents.expired`).
    private var bridge: BackgroundTaskID?
    /// The UIKit task held through a pending task's grace.
    private var graceTask: BackgroundTaskID?
    private var graceDeadline: TimeInterval?
    private var progress = DownloadProgress(unitsPerCharacter: DownloadRunner.progressUnitsPerCharacter)
    /// Characters the active downloads stored since the task's progress began.
    private var storedSinceJoin = 0
    private var lastProgressAt: TimeInterval = 0
    private var lastTitleAt: TimeInterval = 0
    /// The latest reported progress, which the adapter reads synchronously in the launch handler.
    private nonisolated let progressNow = ReportedProgress()

    // Handed from an event to the effect that writes it.
    private var lastStored: [DownloadID: (cursor: TextPosition?, characters: Int, counted: Int)] = [:]
    private var pendingVoice: [DownloadID: StoredDownloadVoice] = [:]
    private var pendingEnd: [DownloadID: (end: TextPosition, totalCharacters: Int)] = [:]
    /// Rows deleted by `deleteRows`, and the audio to remove once responses settled.
    private var removedRows: [DownloadID: StoredDownload] = [:]
    private var pendingRelease: [DownloadID: [StoredPiece.ID]] = [:]

    // Serial handling.
    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var timer: Task<Void, Never>?
    private var followers: [Task<Void, Never>] = []
    private var publisher: Task<Void, Never>?
    private var publishAgain = false
    /// The rows and the machine the latest assembly was made from: a change of the table
    /// that only echoes the runner's own write (each stored piece's checkpoint) assembles
    /// nothing again.
    private var assembledFrom: (rows: [StoredDownload], machine: DownloadMachine)?
    /// Assemblies of the records so far (tests).
    private(set) var assemblies = 0
    private let records = StreamBroadcaster<[DownloadRecord]>(replay: .latest, buffering: .newest)
    /// Tails of ordered stops still waiting for responses to settle (tests wait for them).
    private(set) var pendingTails = 0

    /// - Parameter rows: the downloads table as the launch read it (every active download
    ///   written paused before); nil when it could not be read.
    init(_ dependencies: Dependencies, rows: [StoredDownload]?, notificationsOn: Bool = true) {
        self.dependencies = dependencies
        self.rows = rows ?? []
        hasRows = rows != nil
        self.notificationsOn = notificationsOn
        machine = DownloadMachine(entries: self.rows.map(Self.entry))
    }

    static func entry(_ row: StoredDownload) -> DownloadMachine.Entry {
        DownloadMachine.Entry(
            id: row.id, bookID: row.bookID, state: row.state, pauseReason: row.pauseReason,
            pauseDetail: row.pauseDetail.flatMap(DownloadWait.init(rawValue:)), sortOrder: row.sortOrder)
    }

    // MARK: - Start

    /// Follows the scheduler's download events, the downloads table (`rowChanges`, which a
    /// read failure does not end: `StorageWatch.lasting`) and whether playback keeps the
    /// process alive, and handles the launch: every active download is paused(appClosed),
    /// written again here in case the launch's own write failed.
    func start(keepAlive: AsyncStream<PlaybackKeepAlive>, rowChanges: AsyncStream<[StoredDownload]>) async {
        await serially {
            if hasRows {
                await perform(machine.handle(.launch), for: .launch)
            } else {
                await takeRows()
            }
            await pushSources()
        }
        let events = await dependencies.scheduler.downloadEvents()
        followers = [
            Task { [weak self] in
                for await event in events { await self?.schedulerEvent(event) }
            },
            Task { [weak self] in
                for await _ in rowChanges { await self?.reconcile() }
            },
            Task { [weak self] in
                var alive = false
                for await value in keepAlive {
                    let now = value != .none
                    guard now != alive else { continue }
                    alive = now
                    await self?.keepAliveChanged(now)
                }
            },
        ]
        publish()
    }

    /// Whether audio playing keeps the process alive changed. The pause-grace end (or a
    /// stop) while in the background stops a download that nothing else keeps running
    /// (design-3 §5.2).
    private func keepAliveChanged(_ alive: Bool) async {
        await serially {
            isAudioAlive = alive
            await apply(alive ? .audioPlaying(true) : .audioStoppedInBackground)
        }
    }

    /// The rows the launch could not read, read now: the machine starts from them as at a
    /// launch, then takes the scene and the audio as they are. Nothing when the read fails
    /// again (the next change of the table tries once more).
    private func takeRows() async {
        guard let fresh = try? await dependencies.store.all() else { return }
        rows = fresh
        hasRows = true
        machine = DownloadMachine(entries: rows.map(Self.entry))
        await perform(machine.handle(.launch), for: .launch)
        if !isInBackground { await apply(.foregroundEntered) }
        if isAudioAlive { await apply(.audioPlaying(true)) }
        await pushDemand()
        Self.logger.info("rows read after the launch: \(fresh.count, privacy: .public)")
    }

    func stop() {
        for follower in followers { follower.cancel() }
        followers = []
        timer?.cancel()
        timer = nil
    }

    /// Tests: a store that refuses writes (design-3 §4.4 rule 6).
    func useStore(_ store: any DownloadStoring) {
        dependencies.store = store
    }

    func setWording(_ wording: any DownloadWording) {
        self.wording = wording
    }

    func setNotifications(_ on: Bool) {
        notificationsOn = on
    }

    /// What the records compare with changed (the voices, their speeds, Play First): they
    /// are assembled again.
    func refreshRecords() {
        publish()
    }

    func recordStream() -> AsyncStream<[DownloadRecord]> {
        records.subscribe()
    }

    /// The machine's live state, for the API.
    var current: DownloadMachine { machine }

    /// Whether the download notifications are on (the setting), for tests.
    var notificationsEnabled: Bool { notificationsOn }

    // MARK: - Events

    /// One event of the machine, handled to its end.
    func handle(_ event: DownloadMachine.Event) async {
        await serially { await apply(event) }
    }

    /// A download whose rows were just written joins the queue.
    func added(_ id: DownloadID, bookID: String) async {
        await serially {
            await refreshRows()
            await countHeld(id)
            await apply(.download(id, bookID: bookID))
        }
    }

    /// The scene became active (the first launch into the foreground included).
    func enteredForeground() async {
        await serially {
            isInBackground = false
            await endGraceTask()
            await apply(.foregroundEntered)
            await pushDemand()
        }
    }

    func enteredBackground() async {
        await serially {
            isInBackground = true
            await apply(.enteredBackground)
            await pushDemand()
        }
    }

    /// "Continue with %@" (design-3 §6.6): the person moves the download to another voice
    /// (reason `manual`).
    func continueDownload(_ id: DownloadID, with configID: String) async -> Bool {
        await serially {
            guard let row = row(id), let voice = await dependencies.hooks.frozenVoice(row, configID) else { return false }
            var manual = voice
            manual.reason = .manual
            manual.from = row.cursor
            if machine.entry(id)?.state == .active {
                pendingVoice[id] = manual
                await apply(.voiceSwitched(id, .manual))
            } else {
                let store = dependencies.store
                let written = await writeOnce("voice", of: id) { () async throws(StorageError) in
                    _ = try await store.addVoice(manual, to: id)
                }
                await refreshRows()
                return written
            }
            return true
        }
    }

    private func schedulerEvent(_ event: DownloadEvent) async {
        await serially {
            switch event {
            case .stored(let id, let cursor, let characters, let counted, let bytes, let seconds):
                Self.logger.info(
                    "stored \(id.rawValue, privacy: .public) characters \(characters, privacy: .public) counted \(counted, privacy: .public) bytes \(bytes, privacy: .public) seconds \(seconds, format: .fixed(precision: 1), privacy: .public)")
                lastStored[id] = (cursor, characters, counted)
                if machine.entry(id)?.state == .active {
                    storedSinceJoin += characters
                    lastProgressAt = dependencies.clock.now()
                    await apply(.pieceStored(id))
                } else if row(id) != nil {
                    // A response that settled after its download paused: its checkpoint all the same.
                    await checkpoint(id)
                }
            case .covered(let id):
                await covered(id)
            case .waiting(let id, let wait, _):
                Self.logger.info("waiting \(id.rawValue, privacy: .public) \(wait.rawValue, privacy: .public)")
                await apply(.waitChanged(id, wait))
            case .running(let id):
                await apply(.waitChanged(id, nil))
            case .needsVoice(let id, let configID, let reason):
                await needsVoice(id, failedConfigID: configID, reason: reason)
            }
        }
    }

    /// The range is covered: a top-up or the end (design-3 §4.2).
    private func covered(_ id: DownloadID) async {
        guard machine.entry(id)?.state == .active, let current = row(id),
              let row = await countCovered(current) else { return }
        let seconds = await held(by: row).seconds
        if let extended = await dependencies.hooks.topUp(row, seconds), extended.end > row.end {
            pendingEnd[id] = extended
            Self.logger.info("top-up \(id.rawValue, privacy: .public) to \(extended.totalCharacters, privacy: .public) characters")
            await apply(.rangeCovered(id, .extend(characters: max(extended.totalCharacters - row.totalCharacters, 1))))
        } else {
            Self.logger.info("finished \(id.rawValue, privacy: .public)")
            await apply(.rangeCovered(id, .finish))
        }
    }

    /// The download's voice can't go on: the next voice, written before any request with
    /// it, or a wait when none is left (design-3 §6.5).
    private func needsVoice(_ id: DownloadID, failedConfigID: String, reason: DownloadVoiceReason) async {
        guard machine.entry(id)?.state == .active, let row = row(id) else { return }
        if let voice = await dependencies.hooks.nextVoice(row, failedConfigID, reason) {
            var next = voice
            next.reason = reason
            pendingVoice[id] = next
            Self.logger.info("voice switched \(id.rawValue, privacy: .public) reason \(reason.rawValue, privacy: .public)")
            await apply(.voiceSwitched(id, reason))
        } else {
            let wait: DownloadWait = switch reason {
            case .quota: .quota
            case .busy: .rateLimited
            case .rejected, .start, .manual: .rejected
            }
            await apply(.waitChanged(id, wait))
        }
    }

    /// The downloads table changed: rows that went without the runner (a book deleted, its
    /// downloads with it by CASCADE) leave the machine, each by itself (a running one with
    /// the ordered stop; its audio went with the book); holds and records follow.
    private func reconcile() async {
        await serially {
            guard hasRows else {
                await takeRows()
                await pushSources()
                publish()
                return
            }
            await refreshRows()
            let present = Set(rows.map(\.id))
            for gone in machine.entries where !present.contains(gone.id) {
                await apply(.delete(gone.id))
            }
            await pushSources()
            if let assembledFrom, assembledFrom.rows == rows, assembledFrom.machine == machine { return }
            publish()
        }
    }

    // MARK: - Carrying out

    /// Hands `event` to the machine and carries out its effects.
    private func apply(_ event: DownloadMachine.Event) async {
        let wasRunning = machine.running
        let effects = machine.handle(event)
        if !effects.isEmpty {
            let states = machine.entries.map { entry in
                "\(entry.id.rawValue.prefix(8)):\(entry.state.rawValue)\(entry.pauseReason.map { "(\($0.rawValue))" } ?? "")"
            }.joined(separator: " ")
            Self.logger.info(
                "event \(String(describing: event), privacy: .public) → \(effects.count, privacy: .public) effects; task \(String(describing: self.machine.task), privacy: .public); \(states, privacy: .public)")
        }
        await perform(effects, for: event)
        if machine.running != wasRunning { await pushDemand() }
        armTimer()
        publish()
    }

    private func perform(_ effects: [DownloadMachine.Effect], for event: DownloadMachine.Event) async {
        var uikitTask: BackgroundTaskID?
        var tail: [DownloadMachine.Effect] = []
        var inTail = false
        for effect in effects {
            if effect == .settle {
                inTail = true
                continue
            }
            if inTail {
                if effect == .endUIKitTask {
                    inTail = false
                    scheduleTail(tail, uikitTask: uikitTask)
                    tail = []
                    uikitTask = nil
                } else {
                    tail.append(effect)
                }
                continue
            }
            switch effect {
            case .beginUIKitTask:
                if let bridge {
                    uikitTask = bridge
                    self.bridge = nil
                } else {
                    uikitTask = await beginUIKitTask()
                }
            case .endUIKitTask:
                if let id = uikitTask ?? bridge {
                    await dependencies.backgroundTasks.end(id)
                }
                uikitTask = nil
                bridge = nil
            default:
                await perform(effect, for: event)
            }
        }
        if inTail { scheduleTail(tail, uikitTask: uikitTask) }
    }

    private func perform(_ effect: DownloadMachine.Effect, for event: DownloadMachine.Event) async {
        let store = dependencies.store
        switch effect {
        case .write(let ids):
            switch event {
            case .resume(let id), .downloadMissingParts(let id):
                await writeOnce("queue place", of: id) { () async throws(StorageError) in try await store.moveToBack(id: id) }
            case .downloadNext(let id):
                let running = machine.running
                await writeOnce("queue place", of: id) { () async throws(StorageError) in
                    try await store.moveNext(id: id, after: running)
                }
            default:
                break
            }
            for id in ids {
                guard let entry = machine.entry(id) else { continue }
                let detail = entry.pauseDetail?.rawValue
                await writeOnce("state", of: id) { () async throws(StorageError) in
                    try await store.setState(id: id, state: entry.state, reason: entry.pauseReason, detail: detail)
                }
            }
            await refreshRows()
        case .checkpoint(let id):
            await checkpoint(id)
        case .writeVoice(let id):
            guard let voice = pendingVoice.removeValue(forKey: id) else { return }
            await writeOnce("voice", of: id) { () async throws(StorageError) in
                _ = try await store.addVoice(voice, to: id)
            }
            await refreshRows()
        case .writeEnd(let id):
            guard let extended = pendingEnd.removeValue(forKey: id) else { return }
            // A failure pauses the download (rule 6): with its old end it has nothing to do.
            await writeOnce("end", of: id) { () async throws(StorageError) in
                try await store.setEnd(id: id, end: extended.end, totalCharacters: extended.totalCharacters, isTopUp: true)
            }
            await refreshRows()
        case .writeKeptEnd(let id):
            await writeKeptEnd(id)
        case .deleteRows(let id):
            if let row = row(id) {
                removedRows[id] = row
                pendingRelease[id] = await removable(row)
            }
            await writeOnce("removal", of: id) { () async throws(StorageError) in try await store.remove(id: id) }
            await refreshRows()
            await pushSources()
        case .releaseAudio(let id):
            // Decided again now, among what the delete found: a download started since may
            // hold some of it, and listening may have reserved it.
            let row = removedRows.removeValue(forKey: id)
            guard let candidates = pendingRelease.removeValue(forKey: id), !candidates.isEmpty, let row else { return }
            await refreshRows()
            let still = Set(await removable(row))
            let ids = candidates.filter(still.contains)
            guard !ids.isEmpty else { return }
            let removed = try? await dependencies.audioStore.remove(ids: ids)
            Self.logger.info("released \(removed?.pieceIDs.count ?? 0, privacy: .public) pieces of \(id.rawValue, privacy: .public)")
            // Also after a failure: some of it may be gone.
            await dependencies.hooks.audioRemoved(row.bookID)
        case .raiseStopFlag:
            dependencies.stopFlag.raise()
        case .clearStopFlag:
            dependencies.stopFlag.clear()
        case .pushDemand:
            await pushDemand()
        case .settle, .beginUIKitTask, .endUIKitTask:
            break
        case .submitTask:
            await submitTask()
        case .cancelPendingTask(let identifier):
            dependencies.continuedProcessing.cancelPending(identifier)
            Self.logger.info("task request canceled")
        case .completeTask(let success, let title):
            if let task {
                if let title {
                    let words = await wording(of: title)
                    task.update(title: words.title, subtitle: words.subtitle)
                }
                task.finish(success: success)
                Self.logger.info("task completed success \(success, privacy: .public)")
            }
            task = nil
            await pushDemand()
        case .updateTaskTitle(let title):
            guard let task else { return }
            let words = await wording(of: title)
            task.update(title: words.title, subtitle: words.subtitle)
            lastTitleAt = dependencies.clock.now()
        case .reportProgress:
            reportProgress(inFlight: await dependencies.scheduler.downloadInFlightProgress())
        case .startPendingGrace:
            if graceTask == nil { graceTask = await beginUIKitTask() }
            graceDeadline = dependencies.clock.now() + Limits.pendingGrace
        case .notifyPaused(let running, let othersWaiting):
            await notifyPaused(running, othersWaiting: othersWaiting)
        case .notifyDownloaded(let id):
            await notifyDownloaded(id)
        case .removePausedNotification:
            await dependencies.notifier.remove(identifier: DownloadNotification.pausedIdentifier)
        case .removeDownloadedNotification(let id):
            await dependencies.notifier.remove(identifier: DownloadNotification.downloadedIdentifier(id.rawValue))
        }
    }

    /// The tail of an ordered stop (design-3 §5.4 steps 5 and 6): once the responses in
    /// flight settled (or the UIKit task's time less 3 s passed), the kept end and the audio
    /// release, then the UIKit task ends.
    private func scheduleTail(_ effects: [DownloadMachine.Effect], uikitTask: BackgroundTaskID?) {
        pendingTails += 1
        let deadline = dependencies.clock.now() + Limits.settle
        Task { [weak self] in
            await self?.waitForResponses(until: deadline)
            await self?.runTail(effects, uikitTask: uikitTask)
        }
    }

    private func waitForResponses(until deadline: TimeInterval) async {
        let clock = dependencies.clock
        while !(await dependencies.scheduler.downloadInFlightProgress().isEmpty) {
            let now = clock.now()
            guard now < deadline else { return }
            do {
                try await clock.sleep(until: min(now + Limits.settlePoll, deadline))
            } catch {
                return
            }
        }
    }

    private func runTail(_ effects: [DownloadMachine.Effect], uikitTask: BackgroundTaskID?) async {
        await serially {
            for effect in effects {
                await perform(effect, for: .launch)
            }
            if let uikitTask { await dependencies.backgroundTasks.end(uikitTask) }
            pendingTails -= 1
            publish()
        }
    }

    // MARK: - Writing

    /// The checkpoint of the last stored piece: cursor, covered and counted characters
    /// (design-3 §4.4 rule 3). A failure pauses the download (rule 6).
    private func checkpoint(_ id: DownloadID) async {
        guard let stored = lastStored.removeValue(forKey: id), let row = row(id) else { return }
        // Below the whole until the range is covered (`countCovered`): a count that started
        // from an estimate of what was held may reach it sooner.
        let done = min(row.doneCharacters + stored.characters, max(row.totalCharacters - 1, row.doneCharacters))
        let store = dependencies.store
        await writeOnce("checkpoint", of: id) { () async throws(StorageError) in
            try await store.checkpoint(
                id: id, cursor: stored.cursor ?? row.cursor, doneCharacters: done, countedDelta: stored.counted)
        }
        await refreshRows()
    }

    /// A new download starts from what its fingerprints already hold in its range
    /// (playback's ahead buffer, an earlier download): the pass skips that text, so the
    /// download's own pieces alone would never count it. An estimate, at the range's own
    /// characters per text unit, kept below the whole.
    private func countHeld(_ id: DownloadID) async {
        guard let row = row(id), row.doneCharacters == 0 else { return }
        let text = await dependencies.hooks.heldText(row)
        let held = Self.heldCharacters(
            totalCharacters: row.totalCharacters, heldUnits: text.heldUnits, rangeUnits: text.rangeUnits)
        guard held > 0 else { return }
        let store = dependencies.store
        await writeOnce("held count", of: id) { () async throws(StorageError) in
            try await store.checkpoint(id: id, cursor: row.cursor, doneCharacters: held, countedDelta: 0)
        }
        await refreshRows()
    }

    /// The characters of a range of `totalCharacters` whose text is `heldUnits` of
    /// `rangeUnits` already held; never the whole, which only a covered range reaches.
    static func heldCharacters(totalCharacters: Int, heldUnits: Int, rangeUnits: Int) -> Int {
        guard totalCharacters > 1, heldUnits > 0, rangeUnits > 0 else { return 0 }
        let share = min(Double(heldUnits) / Double(rangeUnits), 1)
        return min(Int((Double(totalCharacters) * share).rounded()), totalCharacters - 1)
    }

    /// Every sentence of the range is settled: all of it is done, whoever bought its audio
    /// (this download, playback's ahead buffer or buying while it ran, an earlier download).
    /// The cursor goes to the end, as the scheduler's does once everything is stored. The
    /// row as written; nil when the write failed, which paused the download.
    private func countCovered(_ row: StoredDownload) async -> StoredDownload? {
        let store = dependencies.store
        let written = await writeOnce("covered count", of: row.id) { () async throws(StorageError) in
            try await store.checkpoint(id: row.id, cursor: row.end, doneCharacters: row.totalCharacters, countedDelta: 0)
        }
        await refreshRows()
        guard written else { return nil }
        return self.row(row.id) ?? row
    }

    /// Cancel keeping the downloaded part (design-3 §7.5): the end goes after the furthest
    /// stored piece of its fingerprints within the range, after responses settled.
    private func writeKeptEnd(_ id: DownloadID) async {
        guard let row = row(id) else { return }
        let ends = await held(by: row).pieces.map {
            TextPosition(chapterIndex: $0.chapterIndex, utf16Offset: $0.utf16Range.upperBound)
        }
        let end = DownloadMachine.keptEnd(start: row.start, end: row.end, storedPieceEnds: ends)
        let store = dependencies.store
        await writeOnce("kept end", of: id) { () async throws(StorageError) in
            try await store.setEnd(id: id, end: end, totalCharacters: row.doneCharacters, isTopUp: false)
        }
        await writeOnce("state", of: id) { () async throws(StorageError) in try await store.setState(id: id, state: .finished) }
        await refreshRows()
        await pushSources()
    }

    /// What deleting `row` removes now (design-3 §7.5): pieces it holds that no other
    /// download holds, not pinned, not reserved for listening. Pieces stored later by
    /// responses still in flight are ordinary audio.
    private func removable(_ row: StoredDownload) async -> [StoredPiece.ID] {
        guard let pieces = try? await dependencies.audioStore.retentionPieces(bookID: row.bookID) else { return [] }
        let others = rows.filter { $0.id != row.id }.map(\.hold)
        let reserved = await dependencies.hooks.reserved(pieces)
        return DownloadRelease.removable(row.hold, others: others, pieces: pieces, reserved: reserved)
    }

    /// Runs a write of the downloads table once (design-3 §4.4 rule 6, owner question 29):
    /// nothing is tried again. A failure is logged and pauses the download when it runs
    /// (`checkpointFailed`: "Paused: couldn't save progress", or "not enough storage" for a
    /// full disk), so it stays paused until Resume. Returns whether the write succeeded.
    @discardableResult
    private func writeOnce(
        _ what: String, of id: DownloadID, _ write: () async throws(StorageError) -> Void
    ) async -> Bool {
        do throws(StorageError) {
            try await write()
            return true
        } catch {
            let diskFull = Self.isDiskFull(error)
            Self.logger.error(
                "\(what, privacy: .public) not written for \(id.rawValue, privacy: .public): \(String(describing: error), privacy: .public)")
            let wasRunning = machine.running
            await perform(machine.handle(.checkpointFailed(id, diskFull: diskFull)), for: .checkpointFailed(id, diskFull: diskFull))
            if machine.running != wasRunning { await pushDemand() }
            return false
        }
    }

    /// `SQLITE_FULL` (13) or `ENOSPC`.
    static func isDiskFull(_ error: StorageError) -> Bool {
        switch error {
        case .database(let code): code == 13
        case .file(let code): code == Int(ENOSPC)
        default: false
        }
    }

    private func refreshRows() async {
        if let fresh = try? await dependencies.store.all() { rows = fresh }
    }

    private func row(_ id: DownloadID) -> StoredDownload? {
        rows.first { $0.id == id }
    }

    // MARK: - The scheduler

    /// The running download's demand, or nil; only when it changed.
    private func pushDemand() async {
        let demand = machine.running.flatMap { row($0) }.flatMap(demand(of:))
        guard pushedDemand != .some(demand) else { return }
        pushedDemand = .some(demand)
        await dependencies.scheduler.setDownload(demand)
    }

    private func demand(of row: StoredDownload) -> DownloadDemand? {
        guard let voice = row.voices.last else { return nil }
        return DownloadDemand(
            id: row.id, bookID: row.bookID, start: row.start, end: row.end, cursor: row.cursor,
            speaksChapterTitles: row.speaksChapterTitles, skipsFrontMatter: row.skipsFrontMatter,
            voice: Self.downloadVoice(voice, synthesis: frozenJSON(voice, of: row.id)), speed: row.speed, fingerprints: row.hold.fingerprints, allowsCellular: row.allowsCellular,
            isTaskAttached: task != nil, isInBackground: isInBackground)
    }

    /// Every download's hold, voices and date (`setDownloadSources`): retention exempts what
    /// they hold, and playback may hear them (Play First).
    private func pushSources() async {
        let present = Set(rows.map(\.id))
        frozenVoices = frozenVoices.filter { present.contains($0.key) }
        let sources = rows.map { row in Self.source(row) { frozenJSON($0, of: row.id) } }
        guard sources != pushedSources else { return }
        pushedSources = sources
        await dependencies.scheduler.setDownloadSources(sources)
    }

    /// `row` as the scheduler takes it, each voice's frozen settings as `synthesis` gives
    /// them in JSON.
    static func source(
        _ row: StoredDownload, synthesis: (StoredDownloadVoice) -> String = frozenJSON
    ) -> DownloadSource {
        DownloadSource(
            id: row.id, hold: row.hold, voices: row.voices.map { downloadVoice($0, synthesis: synthesis($0)) },
            madeAt: row.createdAt)
    }

    static func downloadVoice(_ voice: StoredDownloadVoice, synthesis: String) -> DownloadVoice {
        DownloadVoice(
            configID: voice.configID, displayName: voice.displayName, synthesis: synthesis, fingerprint: voice.fingerprint,
            from: voice.from, reason: voice.reason)
    }

    /// A voice's frozen settings as JSON, keys sorted.
    static func frozenJSON(_ voice: StoredDownloadVoice) -> String {
        (try? JSONEncoder.sortedKeys.encode(voice.synthesis)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }

    /// `frozenJSON(voice)`, encoded the first time only.
    private func frozenJSON(_ voice: StoredDownloadVoice, of id: DownloadID) -> String {
        if let known = frozenVoices[id]?[voice.position] { return known }
        let json = Self.frozenJSON(voice)
        frozenVoices[id, default: [:]][voice.position] = json
        return json
    }

    // MARK: - The background task

    private func beginUIKitTask() async -> BackgroundTaskID? {
        await dependencies.backgroundTasks.begin(onExpiration: { [weak self] in
            Task { await self?.uikitTaskExpired() }
        })
    }

    /// iOS is about to end the app: nothing more can be waited for.
    private func uikitTaskExpired() async {
        if let graceTask {
            self.graceTask = nil
            await dependencies.backgroundTasks.end(graceTask)
        }
    }

    private func endGraceTask() async {
        graceDeadline = nil
        if let graceTask {
            self.graceTask = nil
            await dependencies.backgroundTasks.end(graceTask)
        }
    }

    private func submitTask() async {
        guard let running = machine.running, let row = row(running) else {
            await perform(machine.handle(.submission(.failed)), for: .submission(.failed))
            return
        }
        let words = await wording(of: .downloading(row.id))
        let progressNow = progressNow
        // A new task's progress starts at zero, as `taskAttached` starts counting again: the
        // launch handler reads this before it attaches, and an earlier task's last report
        // would hold the new ring still.
        progressNow.value = (0, 0)
        let events = ContinuedTaskEvents(
            attached: { [weak self] task in Task { await self?.taskAttached(task) } },
            raiseStopFlag: { [stopFlag = dependencies.stopFlag] in stopFlag.raise() },
            expired: { [weak self] bridge in Task { await self?.taskExpired(bridge: bridge) } },
            progressNow: { progressNow.value })
        let result = await dependencies.continuedProcessing.request(title: words.title, subtitle: words.subtitle, events: events)
        let submission: DownloadMachine.Submission
        switch result {
        case .pending(let identifier):
            submission = .pending(identifier)
            Self.logger.info("task requested: pending")
        case .unavailable:
            submission = .unavailable
            Self.logger.info("task requested: unavailable")
        case .failed(let reason):
            submission = .failed
            Self.logger.error("task requested: failed \(reason, privacy: .public)")
        }
        await perform(machine.handle(.submission(submission)), for: .submission(submission))
    }

    private func taskAttached(_ attached: any ContinuedTask) async {
        await serially {
            task = attached
            progress = DownloadProgress(unitsPerCharacter: Self.progressUnitsPerCharacter)
            storedSinceJoin = 0
            lastProgressAt = dependencies.clock.now()
            await endGraceTask()
            Self.logger.info("task attached")
            // With nothing to run the machine finishes it at once (`.completeTask`).
            await perform(machine.handle(.taskAttached), for: .taskAttached)
            await pushDemand()
            armTimer()
            publish()
        }
    }

    private func taskExpired(bridge: BackgroundTaskID?) async {
        await serially {
            self.bridge = bridge
            Self.logger.info("task expired")
            await apply(.taskExpired)
            if task != nil, machine.task == .none {
                task = nil
            }
            await pushDemand()
        }
    }

    /// The ring (design-3 §5.4): stored since the task began plus the arriving share, over
    /// that plus the holes; never backward. With a request of an active download in flight
    /// it moves on each time (`keepsMoving`), which counts as progress for the limits.
    private func reportProgress(inFlight: [DownloadInFlight]) {
        let active = Set(machine.queue.map(\.id))
        let holes = rows.filter { active.contains($0.id) }.reduce(0) { $0 + max($1.totalCharacters - $1.doneCharacters, 0) }
        let flying = inFlight.filter { active.contains($0.downloadID) }
        let before = progress.reportedCompleted
        let reported = progress.update(
            storedCharacters: storedSinceJoin, holeCharacters: holes, inFlight: flying, keepsMoving: !flying.isEmpty)
        if reported.completed > before { lastProgressAt = dependencies.clock.now() }
        progressNow.value = reported
        task?.report(completed: reported.completed, total: reported.total)
        Self.logger.info("progress \(reported.completed, privacy: .public) of \(reported.total, privacy: .public)")
    }

    private func wording(of title: DownloadMachine.TaskTitle) async -> (title: String, subtitle: String) {
        switch title {
        case .downloading(let id):
            guard let row = row(id) else { return (wording.downloadingTitle(book: ""), "") }
            let book = await dependencies.hooks.bookTitle(row.bookID)
            let times = await listeningTimes(row)
            return (
                wording.downloadingTitle(book: book),
                wording.progressSubtitle(done: times.done, total: times.total, othersWaiting: max(machine.queue.count - 1, 0)))
        case .pausedOpenHereBook(let reason):
            return (wording.pausedTitle(), wording.shortReason(reason))
        case .downloadingWhileListening:
            return (wording.downloadingWhileListeningTitle(), "")
        case .downloaded(let id):
            guard let row = row(id) else { return (wording.downloadedTitle(book: ""), "") }
            let book = await dependencies.hooks.bookTitle(row.bookID)
            let stored = await held(by: row)
            return (wording.downloadedTitle(book: book), wording.downloadedSubtitle(duration: stored.seconds, bytes: stored.bytes))
        }
    }

    /// Listening seconds stored, and of the whole range at the pace they had (the request
    /// when nothing is stored yet). The whole is nil for the rest of the book with nothing
    /// stored yet (owner question 21): the card and the notification say it has not started
    /// downloading instead of "0 min of 0 min".
    private func listeningTimes(_ row: StoredDownload) async -> (done: TimeInterval, total: TimeInterval?) {
        let stored = await held(by: row)
        let total: TimeInterval
        if row.doneCharacters > 0, stored.seconds > 0 {
            total = stored.seconds * Double(max(row.totalCharacters, row.doneCharacters)) / Double(row.doneCharacters)
        } else if let requested = row.requestedSeconds, requested > 0 {
            total = requested
        } else if stored.seconds > 0 {
            total = stored.seconds
        } else {
            return (0, nil)
        }
        return (stored.seconds, max(total, stored.seconds))
    }

    /// The stored pieces `row`'s hold holds now.
    private func held(by row: StoredDownload) async -> HeldAudio {
        let pieces = (try? await dependencies.audioStore.storedPieces(bookID: row.bookID, fingerprints: row.hold.fingerprints)) ?? []
        return row.hold.held(in: pieces)
    }

    // MARK: - Notifications (design-3 §5.7)

    private func notifyPaused(_ running: DownloadID, othersWaiting: Int) async {
        guard notificationsOn, let row = row(running),
              await dependencies.notifier.authorization().allowsNotifications else { return }
        let book = await dependencies.hooks.bookTitle(row.bookID)
        let times = await listeningTimes(row)
        let words = wording.pausedNotification(book: book, done: times.done, total: times.total, othersWaiting: othersWaiting)
        await dependencies.notifier.post(
            DownloadNotification(identifier: DownloadNotification.pausedIdentifier, title: words.title, body: words.body))
        Self.logger.info("notification: paused")
    }

    private func notifyDownloaded(_ id: DownloadID) async {
        guard notificationsOn, let row = row(id),
              await dependencies.notifier.authorization().allowsNotifications else { return }
        let book = await dependencies.hooks.bookTitle(row.bookID)
        let stored = await held(by: row)
        let words = wording.downloadedNotification(book: book, duration: stored.seconds, bytes: stored.bytes)
        await dependencies.notifier.post(
            DownloadNotification(
                identifier: DownloadNotification.downloadedIdentifier(id.rawValue), title: words.title, body: words.body))
        Self.logger.info("notification: downloaded")
    }

    // MARK: - Timers (design-3 §5.2, §5.4)

    /// The next moment something is due: the pending task's grace end, a background limit,
    /// the end of the task while listening, or a progress tick.
    private func nextDeadline() -> TimeInterval? {
        var deadlines: [TimeInterval] = []
        if let graceDeadline, !machine.isForeground { deadlines.append(graceDeadline) }
        if machine.task == .attached, machine.running != nil {
            let now = dependencies.clock.now()
            if !machine.isForeground {
                if machine.isAudioPlaying {
                    deadlines.append(lastProgressAt + Limits.whileListening)
                } else if now < lastProgressAt + Limits.soft {
                    deadlines.append(lastProgressAt + Limits.soft)
                } else {
                    // Past the soft limit with a request in flight: the hard one.
                    deadlines.append(lastProgressAt + Limits.hard)
                }
            }
            deadlines.append(now + Limits.progressTick)
        }
        return deadlines.min()
    }

    private func armTimer() {
        timer?.cancel()
        guard let deadline = nextDeadline() else {
            timer = nil
            return
        }
        let clock = dependencies.clock
        timer = Task { [weak self] in
            do {
                try await clock.sleep(until: deadline)
            } catch {
                return
            }
            await self?.tick()
        }
    }

    private func tick() async {
        await serially {
            let now = dependencies.clock.now()
            if let graceDeadline, now >= graceDeadline {
                self.graceDeadline = nil
                await apply(.backgroundGraceEnded)
                await endGraceTask()
                await pushDemand()
            }
            if machine.task == .attached, machine.running != nil {
                let inFlight = await dependencies.scheduler.downloadInFlightProgress()
                let active = Set(machine.queue.map(\.id))
                let flying = inFlight.contains { active.contains($0.downloadID) }
                let quiet = now - lastProgressAt
                if !machine.isForeground, machine.isAudioPlaying, quiet >= Limits.whileListening {
                    await apply(.playingWithoutProgress)
                    task = nil
                    await pushDemand()
                } else if !machine.isForeground, !machine.isAudioPlaying,
                          quiet >= Limits.hard || (quiet >= Limits.soft && !flying) {
                    let detail = machine.running.flatMap { machine.entry($0)?.wait }
                    Self.logger.info("background limit after \(quiet, format: .fixed(precision: 1), privacy: .public) s")
                    await apply(.backgroundLimit(detail))
                    task = nil
                    await pushDemand()
                } else {
                    if flying { reportProgress(inFlight: inFlight) }
                    if now - lastTitleAt >= Limits.titleTick, let running = machine.running, let task {
                        let words = await wording(of: .downloading(running))
                        task.update(title: words.title, subtitle: words.subtitle)
                        lastTitleAt = now
                    }
                }
            }
            armTimer()
        }
    }

    // MARK: - Records

    /// Assembles and publishes the records; a change while assembling publishes again.
    private func publish() {
        guard publisher == nil else {
            publishAgain = true
            return
        }
        publisher = Task { [weak self] in
            await self?.publishLoop()
        }
    }

    private func publishLoop() async {
        repeat {
            publishAgain = false
            assembledFrom = (rows, machine)
            assemblies += 1
            let records = await dependencies.hooks.records(rows, machine)
            self.records.yield(records)
        } while publishAgain
        publisher = nil
    }

    // MARK: - Serial

    /// Runs `body` after every earlier call's body has finished.
    private func serially<T: Sendable>(_ body: () async -> T) async -> T {
        if isBusy {
            // Handed over by the call before, in the order the calls came.
            await withCheckedContinuation { waiting.append($0) }
        } else {
            isBusy = true
        }
        let result = await body()
        if waiting.isEmpty {
            isBusy = false
        } else {
            waiting.removeFirst().resume()
        }
        return result
    }

    /// Waits until no event is being handled (tests).
    func idle() async {
        await serially {}
        while publisher != nil {
            await Task.yield()
        }
    }
}

/// The progress last reported to the task, behind a lock.
final class ReportedProgress: Sendable {
    private let state = Mutex<(completed: Int64, total: Int64)>((0, 0))

    var value: (completed: Int64, total: Int64) {
        get { state.withLock { $0 } }
        set { state.withLock { $0 = newValue } }
    }
}

extension JSONEncoder {
    /// Keys sorted, so the frozen voice's JSON is the same for the same settings.
    static let sortedKeys: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}
