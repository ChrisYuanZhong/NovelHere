import CoreModel
import Foundation
import TTSPlanning

/// The downloads' state machine (design-3 §4.3, §5.1–5.4): a pure reducer the facade's
/// `DownloadRunner` drives. It holds every download's persisted state and queue order, and
/// the process's live values (the background task's state, whether NovelHere is in the
/// foreground, whether audio plays). `handle(_:)` changes them and returns the effects the
/// runner carries out, in order.
///
/// Rules it keeps:
/// - One download runs at a time: the active one first in queue order. The other active
///   ones are queued. Nothing preempts: Resume puts a download at the back, Download Next
///   right behind the running one.
/// - "Active" means running in this process: a launch turns every active download into
///   `paused(appClosed)`. Coming to the foreground continues `appClosed` and
///   `stoppedInBackground` downloads (the hybrid run rule), never `user`, `storage` or
///   `failed` ones. They run in the foreground; coming back asks for no background time.
/// - One background task serves the queue. It is submitted from the task state `none` only
///   as the direct result of a tap that starts or resumes a download (decision 115):
///   Download, Resume, Download Missing Parts, Continue with another voice, and Keep
///   Downloading in Background, offered under a download that runs only while NovelHere is
///   open (`offersBackgroundTime`). Apple: the submission "needs to occur as a
///   result of a person's action, such as tapping a button." Coming to the foreground, an
///   expiry and the card's Cancel never submit; a download they leave without a task gets
///   one at the next such tap.
/// - A stop in the background posts "Download paused" once: until a tap starts or resumes a
///   download or a task attaches, a download that ran only while NovelHere was open stops
///   quietly when NovelHere is left again (decision 115).
/// - Every stop is the ordered stop: begin a UIKit background task, raise the stop flag,
///   write the checkpoint and state, complete the attached task (or cancel a pending one)
///   when that applies, let responses in flight settle, end the UIKit task.
/// - Events that end the process's ability to run downloads (launch, expiry, the card's
///   Cancel, the background limits, the grace end) apply to every active download, queued
///   ones included, with the same reason.
/// - Events that don't apply (resume while active, pause while finished, an unknown id)
///   change nothing and return no effect.
public struct DownloadMachine: Sendable, Equatable {
    /// One download as the machine sees it.
    public struct Entry: Sendable, Equatable {
        public var id: DownloadID
        public var bookID: String
        public var state: DownloadState
        public var pauseReason: DownloadPauseReason?
        /// The wait that led to a background stop (`download.pauseDetail`).
        public var pauseDetail: DownloadWait?
        /// Queue order (`download.sortOrder`).
        public var sortOrder: Int
        /// Live: paused at the background grace end only because its pending task had not
        /// attached yet; a late attach continues it.
        public var awaitingTask: Bool
        /// Live: why the running download sends nothing now.
        public var wait: DownloadWait?

        public init(
            id: DownloadID, bookID: String, state: DownloadState, pauseReason: DownloadPauseReason? = nil,
            pauseDetail: DownloadWait? = nil, sortOrder: Int, awaitingTask: Bool = false, wait: DownloadWait? = nil
        ) {
            self.id = id
            self.bookID = bookID
            self.state = state
            self.pauseReason = state == .paused ? (pauseReason ?? .user) : nil
            self.pauseDetail = state == .paused ? pauseDetail : nil
            self.sortOrder = sortOrder
            self.awaitingTask = awaitingTask
            self.wait = wait
        }
    }

    /// The background task of the queue (design-3 §5.3).
    public enum TaskState: Sendable, Hashable {
        case none
        /// Submitted; the handler has not run yet.
        case pending(String)
        case attached
    }

    /// What an active download is doing, derived (never stored).
    public enum Activity: Sendable, Hashable {
        case running
        /// Another active download is first: "Waiting for another download".
        case queued
        /// The running download sends nothing now, for this reason.
        case waiting(DownloadWait)
    }

    /// The system card's title (design-3 §5.4); the runner words it.
    public enum TaskTitle: Sendable, Hashable {
        /// "Downloading “…”", with the progress as the subtitle.
        case downloading(DownloadID)
        /// "Download paused: open NovelHere", the reason as the subtitle.
        case pausedOpenNovelHere(DownloadShortReason?)
        /// "Downloading while you listen".
        case downloadingWhileListening
        /// "Downloaded “…”".
        case downloaded(DownloadID)
    }

    /// What `submitTask` came to (`ContinuedRequestResult` in the adapter's words).
    public enum Submission: Sendable, Hashable {
        case pending(String)
        /// The simulator, or Background App Refresh off.
        case unavailable
        case failed
    }

    public enum Event: Sendable, Hashable {
        /// Download (tap): the rows of a new download were written; it joins the queue.
        case download(DownloadID, bookID: String)
        /// Pause (tap).
        case pause(DownloadID)
        /// Resume (tap).
        case resume(DownloadID)
        /// Keep Downloading in Background (tap), under a download that runs only while
        /// NovelHere is open: asks for background time for the queue, as Resume does.
        case keepDownloadingInBackground
        /// Download Next (tap).
        case downloadNext(DownloadID)
        /// Download Missing Parts (tap), on a finished download.
        case downloadMissingParts(DownloadID)
        /// Cancel Download… → Keep Downloaded Part (`keep`) or Delete Downloaded Part.
        case cancel(DownloadID, keep: Bool)
        /// Delete (swipe, detail, or Delete All).
        case delete(DownloadID)
        /// The book was deleted (its rows go by CASCADE).
        case bookDeleted(String)
        /// The process started (with entries read from the database).
        case launch
        /// The scene became active, the first launch into the foreground included.
        case foregroundEntered
        /// The app went to the background.
        case enteredBackground
        /// Audio started or stopped playing.
        case audioPlaying(Bool)
        /// At the coordinator's pause-grace end in the background (design-3 §5.2).
        case audioStoppedInBackground
        /// A pending task's 15 s grace ended, or, with no task, the grace before a stop.
        case backgroundGraceEnded
        /// The submission settled.
        case submission(Submission)
        /// The task's handler ran.
        case taskAttached
        /// The task expired, or the card's Cancel (the app can't tell them apart). Either
        /// way no new task is asked for until a tap (decision 115).
        case taskExpired
        /// In the background with a task attached and nothing playing: the soft limit
        /// (20 s without progress, nothing in flight) or the hard one (27 s).
        case backgroundLimit(DownloadWait?)
        /// In the background with a task attached and audio playing: 20 s without progress.
        case playingWithoutProgress
        /// A piece of the download was stored.
        case pieceStored(DownloadID)
        /// The range is covered: extend it (top-up) or finish.
        case rangeCovered(DownloadID, DownloadTopUp.Decision)
        /// The running download waits, or runs again (nil).
        case waitChanged(DownloadID, DownloadWait?)
        /// The runner moved it to another voice (quota, rejected, busy), or the person did
        /// with Continue with another voice (`manual`, a tap).
        case voiceSwitched(DownloadID, DownloadVoiceReason)
        /// The checkpoint could not be written twice: a full disk (`SQLITE_FULL`,
        /// `ENOSPC`) or another failure.
        case checkpointFailed(DownloadID, diskFull: Bool)
    }

    public enum Effect: Sendable, Hashable {
        // Persistence, each one transaction with synced commits.
        /// Write state, reason, detail, queue order and the checkpoint of these downloads.
        case write([DownloadID])
        /// The checkpoint of a stored piece: cursor, done and counted characters.
        case checkpoint(DownloadID)
        /// The new `downloadVoice` row, before any request with the new voice.
        case writeVoice(DownloadID)
        /// Top-up: the new end.
        case writeEnd(DownloadID)
        /// Cancel keeping the downloaded part, after responses settled: end := the end of
        /// the furthest stored piece of its fingerprints within the range
        /// (`DownloadMachine.keptEnd`), state finished.
        case writeKeptEnd(DownloadID)
        case deleteRows(DownloadID)
        /// Remove what `DownloadRelease.removable` names.
        case releaseAudio(DownloadID)
        // The scheduler.
        /// No new download request starts after this (`DownloadStopFlag`).
        case raiseStopFlag
        case clearStopFlag
        /// Push the running download's demand, or nil.
        case pushDemand
        /// Let responses in flight settle and be stored, within the UIKit task's time less 3 s.
        case settle
        // The background.
        case beginUIKitTask
        case endUIKitTask
        case submitTask
        case cancelPendingTask(String)
        /// `setTaskCompleted(success:)` on the attached task, with a last title.
        case completeTask(success: Bool, title: TaskTitle?)
        case updateTaskTitle(TaskTitle)
        case reportProgress
        /// Keep planning for up to 15 s of a UIKit task, waiting for the pending handler;
        /// `backgroundGraceEnded` follows unless it attaches.
        case startPendingGrace
        // Notifications (only while NovelHere isn't active).
        case notifyPaused(running: DownloadID, othersWaiting: Int)
        case notifyDownloaded(DownloadID)
        case removePausedNotification
        case removeDownloadedNotification(DownloadID)
    }

    public private(set) var entries: [Entry]
    public private(set) var task: TaskState
    public private(set) var isForeground: Bool
    public private(set) var isAudioPlaying: Bool
    /// The last submission in this process returned `unavailable` or failed: downloads
    /// keep going only while NovelHere is open ("Keeps going while NovelHere is open."),
    /// until a later tap's submission goes through.
    public private(set) var backgroundUnavailable: Bool
    /// A tap's submission is out and has not settled yet.
    private var isSubmitting = false
    /// Live: a stop in the background posted the paused notification, and since then no tap
    /// has started or resumed a download and no task has attached. The downloads continue on
    /// every return without background time, so another stop when NovelHere is left would
    /// only say again what that notification said: it posts nothing (decision 115).
    private var pausedNoticePosted = false

    public init(
        entries: [Entry] = [], task: TaskState = .none, isForeground: Bool = false, isAudioPlaying: Bool = false,
        backgroundUnavailable: Bool = false
    ) {
        self.entries = entries
        self.task = task
        self.isForeground = isForeground
        self.isAudioPlaying = isAudioPlaying
        self.backgroundUnavailable = backgroundUnavailable
    }

    // MARK: Derived

    public func entry(_ id: DownloadID) -> Entry? {
        entries.first { $0.id == id }
    }

    /// Active downloads in queue order.
    public var queue: [Entry] {
        entries.filter { $0.state == .active }.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }

    /// The download that runs now: the first active one.
    public var running: DownloadID? { queue.first?.id }

    /// Keep Downloading in Background is offered (decision 115): a download runs with no
    /// background task, none is being asked for, and the last request was not refused (after
    /// a refusal only "Keeps going while NovelHere is open." shows).
    public var offersBackgroundTime: Bool {
        running != nil && task == .none && !isSubmitting && !backgroundUnavailable
    }

    public func activity(of id: DownloadID) -> Activity? {
        guard let entry = entry(id), entry.state == .active else { return nil }
        guard running == id else { return .queued }
        return entry.wait.map(Activity.waiting) ?? .running
    }

    /// The end a download kept on cancel gets: the end of the furthest stored piece of its
    /// fingerprints within `start..<end`, not the cursor, so nothing paid for loses its
    /// hold (C10). `start` when nothing is stored.
    public static func keptEnd(start: TextPosition, end: TextPosition, storedPieceEnds: [TextPosition]) -> TextPosition {
        storedPieceEnds.filter { $0 > start }.map { min($0, end) }.max() ?? start
    }

    // MARK: The reducer

    /// Applies `event` and returns the effects to carry out, in order.
    public mutating func handle(_ event: Event) -> [Effect] {
        switch event {
        case .download(let id, let bookID):
            guard entry(id) == nil else { return [] }
            let wasRunning = running
            entries.append(Entry(id: id, bookID: bookID, state: .active, sortOrder: nextSortOrder))
            return start(wasRunning: wasRunning) + tapped()

        case .pause(let id):
            guard let entry = entry(id), entry.state == .active else { return [] }
            return stop([id], as: .user, detail: nil, endingTask: .ifNothingLeft(success: true), wantsNotification: false)

        case .resume(let id):
            guard let entry = entry(id), entry.state == .paused else { return [] }
            let wasRunning = running
            update(id) {
                $0.state = .active
                $0.pauseReason = nil
                $0.pauseDetail = nil
                $0.awaitingTask = false
            }
            let back = nextSortOrder
            update(id) { $0.sortOrder = back }
            return [.write([id]), .removePausedNotification] + start(wasRunning: wasRunning) + tapped()

        case .keepDownloadingInBackground:
            guard running != nil else { return [] }
            return tapped()

        case .downloadNext(let id):
            guard let running, running != id, let entry = entry(id), entry.state == .active,
                  let order = self.entry(running)?.sortOrder else { return [] }
            var changed: [DownloadID] = []
            for other in entries where other.id != id && other.sortOrder > order {
                update(other.id) { $0.sortOrder += 1 }
                changed.append(other.id)
            }
            update(id) { $0.sortOrder = order + 1 }
            return [.write([id] + changed)]

        case .downloadMissingParts(let id):
            guard let entry = entry(id), entry.state == .finished else { return [] }
            let wasRunning = running
            let back = nextSortOrder
            update(id) {
                $0.state = .active
                $0.sortOrder = back
            }
            return [.write([id])] + start(wasRunning: wasRunning) + tapped()

        case .cancel(let id, let keep):
            guard let entry = entry(id), entry.state != .finished else { return [] }
            if keep {
                if running == id {
                    var effects = orderedStop(write: .write([id]), task: taskEnding(.ifNothingLeft(success: true), stopping: [id]))
                    update(id) { $0.state = .finished; $0.pauseReason = nil; $0.pauseDetail = nil; $0.wait = nil }
                    effects.insert(.writeKeptEnd(id), at: effects.count - 1)
                    return effects + next()
                }
                update(id) { $0.state = .finished; $0.pauseReason = nil; $0.pauseDetail = nil; $0.wait = nil }
                return [.writeKeptEnd(id)] + taskIfNothingLeft()
            }
            return remove(id)

        case .delete(let id):
            guard entry(id) != nil else { return [] }
            return remove(id)

        case .bookDeleted(let bookID):
            let ids = entries.filter { $0.bookID == bookID }.map(\.id)
            return ids.flatMap { remove($0) }

        case .launch:
            task = .none
            isForeground = false
            isAudioPlaying = false
            isSubmitting = false
            pausedNoticePosted = false
            let active = queue.map(\.id)
            for id in active {
                update(id) {
                    $0.state = .paused
                    $0.pauseReason = .appClosed
                    $0.pauseDetail = nil
                    $0.awaitingTask = false
                    $0.wait = nil
                }
            }
            return active.isEmpty ? [] : [.write(active)]

        case .foregroundEntered:
            isForeground = true
            let continuing = entries
                .filter { $0.state == .paused && $0.pauseReason?.continuesOnOpen == true }
                .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
                .map(\.id)
            var effects: [Effect] = []
            if !continuing.isEmpty {
                let wasRunning = running
                for id in continuing {
                    update(id) {
                        $0.state = .active
                        $0.pauseReason = nil
                        $0.pauseDetail = nil
                        $0.awaitingTask = false
                    }
                }
                effects = [.write(continuing), .removePausedNotification] + start(wasRunning: wasRunning)
            }
            // They run while NovelHere is open. Coming back is not a tap: no background time
            // is asked for (decision 115).
            return effects

        case .enteredBackground:
            isForeground = false
            return leavingProcessDrivers()

        case .audioPlaying(let playing):
            isAudioPlaying = playing
            return []

        case .audioStoppedInBackground:
            isAudioPlaying = false
            guard !isForeground else { return [] }
            return leavingProcessDrivers()

        case .backgroundGraceEnded:
            guard !isForeground, !isAudioPlaying, task != .attached, running != nil else { return [] }
            let awaiting: Bool
            if case .pending = task { awaiting = true } else { awaiting = false }
            return stopAll(detail: nil, endingTask: .keep, awaitingTask: awaiting)

        case .submission(let result):
            isSubmitting = false
            switch result {
            case .pending(let identifier):
                backgroundUnavailable = false
                guard running != nil || entries.contains(where: \.awaitingTask) else {
                    return [.cancelPendingTask(identifier)]
                }
                task = .pending(identifier)
                return []
            case .unavailable, .failed:
                // Asked again at the next tap that starts or resumes a download.
                backgroundUnavailable = true
                return []
            }

        case .taskAttached:
            pausedNoticePosted = false
            if let running {
                task = .attached
                return [.updateTaskTitle(.downloading(running)), .reportProgress]
            }
            let awaiting = entries.filter { $0.awaitingTask }
                .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }.map(\.id)
            guard !awaiting.isEmpty else {
                task = .none
                return [.completeTask(success: true, title: nil)]
            }
            task = .attached
            for id in awaiting {
                update(id) {
                    $0.state = .active
                    $0.pauseReason = nil
                    $0.pauseDetail = nil
                    $0.awaitingTask = false
                }
            }
            // `start` pushes and sets the title, the task being attached now.
            return [.write(awaiting), .removePausedNotification] + start(wasRunning: nil) + [.reportProgress]

        case .taskExpired:
            guard task == .attached else { return [] }
            guard running != nil else {
                task = .none
                return [.completeTask(success: true, title: nil), .endUIKitTask]
            }
            if isForeground || isAudioPlaying {
                // The process stays alive: only detach. The adapter raised the stop flag and
                // took a UIKit task in the expiration handler; both are given back. No new
                // task is asked for until a tap (decision 115).
                task = .none
                return [.completeTask(success: false, title: nil), .clearStopFlag, .endUIKitTask]
            }
            return stopAll(detail: nil, endingTask: .always(success: false, title: nil), awaitingTask: false)

        case .backgroundLimit(let detail):
            guard task == .attached, !isForeground, !isAudioPlaying, running != nil else { return [] }
            return stopAll(
                detail: detail, endingTask: .always(success: false, title: .pausedOpenNovelHere(detail?.shortReason)),
                awaitingTask: false)

        case .playingWithoutProgress:
            guard task == .attached, !isForeground, isAudioPlaying, running != nil else { return [] }
            task = .none
            return [.completeTask(success: true, title: .downloadingWhileListening)]

        case .pieceStored(let id):
            guard entry(id)?.state == .active else { return [] }
            return task == .attached ? [.checkpoint(id), .reportProgress] : [.checkpoint(id)]

        case .rangeCovered(let id, let decision):
            guard entry(id)?.state == .active else { return [] }
            switch decision {
            case .extend:
                return [.writeEnd(id), .pushDemand]
            case .finish:
                update(id) {
                    $0.state = .finished
                    $0.wait = nil
                }
                var effects: [Effect] = [.write([id])]
                if let next = running {
                    effects += [.clearStopFlag, .pushDemand]
                    if task == .attached { effects.append(.updateTaskTitle(.downloading(next))) }
                } else {
                    effects.append(.pushDemand)
                    switch task {
                    case .attached:
                        effects.append(.completeTask(success: true, title: .downloaded(id)))
                        task = .none
                    case .pending(let identifier):
                        effects.append(.cancelPendingTask(identifier))
                        task = .none
                    case .none:
                        break
                    }
                }
                if !isForeground { effects.append(.notifyDownloaded(id)) }
                return effects
            }

        case .waitChanged(let id, let wait):
            guard entry(id)?.state == .active, entry(id)?.wait != wait else { return [] }
            update(id) { $0.wait = wait }
            return []

        case .voiceSwitched(let id, let reason):
            guard entry(id)?.state == .active else { return [] }
            // Continue with another voice is a tap that sets a waiting download going again.
            return [.writeVoice(id), .pushDemand] + (reason == .manual ? tapped() : [])

        case .checkpointFailed(let id, let diskFull):
            guard entry(id)?.state == .active else { return [] }
            return stop(
                [id], as: diskFull ? .storage : .failed, detail: nil, endingTask: .ifNothingLeft(success: false),
                wantsNotification: false)
        }
    }

    // MARK: Helpers

    private enum TaskEnding {
        /// Leave the task as it is (the grace end keeps a pending request).
        case keep
        /// Complete an attached task, or cancel a pending one, only when nothing stays active.
        case ifNothingLeft(success: Bool)
        /// Complete an attached task in any case.
        case always(success: Bool, title: TaskTitle?)
    }

    private var nextSortOrder: Int { (entries.map(\.sortOrder).max() ?? -1) + 1 }

    private mutating func update(_ id: DownloadID, _ change: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
    }

    /// After a download became active: push when the running download changed (clearing
    /// the stop flag first).
    private mutating func start(wasRunning: DownloadID?) -> [Effect] {
        guard let running, running != wasRunning else { return [] }
        var effects: [Effect] = [.clearStopFlag, .pushDemand]
        if task == .attached { effects.append(.updateTaskTitle(.downloading(running))) }
        return effects
    }

    /// A tap that starts or resumes a download, or Keep Downloading in Background (decision
    /// 115): the only way background time is asked for, from the task state `none`; a later
    /// stop in the background is told again.
    private mutating func tapped() -> [Effect] {
        pausedNoticePosted = false
        guard task == .none, !isSubmitting else { return [] }
        isSubmitting = true
        return [.submitTask]
    }

    /// The task part of a stop, given the downloads being stopped.
    private mutating func taskEnding(_ ending: TaskEnding, stopping: [DownloadID]) -> Effect? {
        switch ending {
        case .keep:
            return nil
        case .ifNothingLeft(let success):
            guard !queue.contains(where: { !stopping.contains($0.id) }) else { return nil }
            switch task {
            case .attached:
                task = .none
                return .completeTask(success: success, title: nil)
            case .pending(let identifier):
                task = .none
                return .cancelPendingTask(identifier)
            case .none:
                return nil
            }
        case .always(let success, let title):
            switch task {
            case .attached:
                task = .none
                return .completeTask(success: success, title: title)
            case .pending(let identifier):
                task = .none
                return .cancelPendingTask(identifier)
            case .none:
                return nil
            }
        }
    }

    /// beginUIKitTask, raiseStopFlag, write, [the task], settle, endUIKitTask.
    private mutating func orderedStop(write: Effect, task ending: Effect?) -> [Effect] {
        var effects: [Effect] = [.beginUIKitTask, .raiseStopFlag, write]
        if let ending { effects.append(ending) }
        effects += [.settle, .endUIKitTask]
        return effects
    }

    /// After a stop: the next download in the queue starts, or the scheduler hears that
    /// none runs.
    private mutating func next() -> [Effect] {
        guard let running else { return [.pushDemand] }
        var effects: [Effect] = [.clearStopFlag, .pushDemand]
        if task == .attached { effects.append(.updateTaskTitle(.downloading(running))) }
        return effects
    }

    /// Pauses `ids` (one tap, or a failed checkpoint) with an ordered stop when one of them
    /// runs; the next in the queue starts.
    private mutating func stop(
        _ ids: [DownloadID], as reason: DownloadPauseReason, detail: DownloadWait?, endingTask: TaskEnding,
        wantsNotification: Bool
    ) -> [Effect] {
        let wasRunning = running
        let ending = taskEnding(endingTask, stopping: ids)
        for id in ids {
            update(id) {
                $0.state = .paused
                $0.pauseReason = reason
                $0.pauseDetail = detail
                $0.awaitingTask = false
                $0.wait = nil
            }
        }
        guard let wasRunning, ids.contains(wasRunning) else {
            return [.write(ids)] + (ending.map { [$0] } ?? [])
        }
        return orderedStop(write: .write(ids), task: ending) + next()
    }

    /// Every active download pauses as stopped in the background (expiry, the card's
    /// Cancel, a background limit, the grace end, leaving with no task), with the paused
    /// notification while NovelHere isn't open, unless it was posted already and no tap and
    /// no attached task came since (`pausedNoticePosted`).
    private mutating func stopAll(detail: DownloadWait?, endingTask: TaskEnding, awaitingTask: Bool) -> [Effect] {
        let stopping = queue
        guard let first = stopping.first else { return [] }
        let notify = !isForeground && !pausedNoticePosted
        if notify { pausedNoticePosted = true }
        let ending = taskEnding(endingTask, stopping: stopping.map(\.id))
        for entry in stopping {
            update(entry.id) {
                $0.state = .paused
                $0.pauseReason = .stoppedInBackground
                $0.pauseDetail = detail
                $0.awaitingTask = awaitingTask
                $0.wait = nil
            }
        }
        var effects = orderedStop(write: .write(stopping.map(\.id)), task: ending) + [.pushDemand]
        if notify { effects.append(.notifyPaused(running: first.id, othersWaiting: stopping.count - 1)) }
        return effects
    }

    /// The app left the foreground, or audio stopped there: with no task attached and
    /// nothing playing, a pending task gets its 15 s grace, and no task means a stop now.
    private mutating func leavingProcessDrivers() -> [Effect] {
        guard !isForeground, !isAudioPlaying, running != nil else { return [] }
        switch task {
        case .attached:
            return []
        case .pending:
            return [.startPendingGrace]
        case .none:
            return stopAll(detail: nil, endingTask: .keep, awaitingTask: isSubmitting)
        }
    }

    /// Cancel deleting the downloaded part, Delete, or the book's deletion (whose rows go by
    /// CASCADE; deleting them again is harmless).
    private mutating func remove(_ id: DownloadID) -> [Effect] {
        guard entry(id) != nil else { return [] }
        let wasRunning = running
        let ending = taskEnding(.ifNothingLeft(success: true), stopping: [id])
        entries.removeAll { $0.id == id }
        if wasRunning == id {
            var effects = orderedStop(write: .deleteRows(id), task: ending)
            effects.insert(.releaseAudio(id), at: effects.count - 1)
            return effects + next() + [.removeDownloadedNotification(id)]
        }
        var effects: [Effect] = [.deleteRows(id)]
        if let ending { effects.append(ending) }
        return effects + [.releaseAudio(id), .removeDownloadedNotification(id)]
    }

    /// Cancel a pending request or complete an attached task when nothing stays active.
    private mutating func taskIfNothingLeft() -> [Effect] {
        taskEnding(.ifNothingLeft(success: true), stopping: []).map { [$0] } ?? []
    }
}
