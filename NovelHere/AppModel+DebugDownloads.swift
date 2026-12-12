#if DEBUG
    import AzureTTS
    import CoreModel
    import Foundation
    import Listening
    import ListeningContracts
    import ListeningCoordinator
    import ListeningScheduler
    import ListeningShared
    import OSLog
    import Storage
    import Synchronization
    import SystemAdapters
    import TTSControl
    import TTSPlanning
    import UserNotifications

    /// The download engine's harnesses (plan 7.3, design-3 §5.3, §9, §13). Debug builds only:
    /// none of it exists in a Release build. Logged under the category DebugDownloads, the
    /// runner itself under Downloads: ids, counts, states and seconds, never book text or a
    /// key.
    ///
    /// Read before the launch (`prepareBeforeLaunch`):
    /// - `-NHDownloadCapCharacters n`: every download's range ends at the first sentence end
    ///   at or after n TTS characters (the quota guard of simulator runs).
    /// - `-NHInjectDownloadFault 429:n`: the next n download requests settle as a synthetic
    ///   429 inside the scheduler; nothing is sent (device check D10).
    /// - `-NHFakeContinuedTask 1`: the background task is `DebugContinuedProcessing`, which
    ///   attaches after `-NHFakeContinuedTaskAttachDelay s` (default 1) and, with
    ///   `-NHFakeContinuedTaskExpiry s`, expires that many seconds after it attached.
    /// - `-NHFakePath state@s[,state@s…]`, state `offline`, `satellite` or `online`: the path
    ///   monitor reports no path, or a satellite-only one, from s seconds after the launch,
    ///   and the real path again from an `online` entry (C20: nothing touches the Mac's
    ///   network). Example: `offline@40,online@100`. While it is given, "no path" counts as
    ///   no path in the simulator too (`treatsNoPathAsDegraded` off), and while it says
    ///   offline or satellite every reachability check and text request fails as a device
    ///   with no path makes it fail, before anything is sent (`DebugOfflineCloud`): the
    ///   forced check a playback command earns can't reach the service through the Mac's
    ///   real network (review incident, 2026-12-01).
    ///
    /// Before the automation's play (`applyDebugPlayFirst`):
    /// - `-NHPlayFirst current|downloads|<order>`: saves Play First's order, and logs each
    ///   change of the playing source and of the notice.
    ///
    /// After the launch automation (`runDebugDownloads`):
    /// - `-NHDownloadHours h`: a download of the newest book, h hours, Wi-Fi only, no
    ///   notifications.
    /// - `-NHPostDownloadNotification downloaded|paused[@s]`: asks for notification
    ///   permission if it was never asked, then schedules that download notification as the
    ///   runner words its shape (`SystemDownloadNotifications.content(of:)`, the newest
    ///   download's identifier, else a made-up one) s seconds later (default 5), so it shows
    ///   with the app in the background and a tap can be tried (nothing else changes).
    enum DebugDownloads {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "DebugDownloads")
        private static var isPrepared = false

        static func prepareBeforeLaunch(_ defaults: UserDefaults) {
            guard !isPrepared else { return }
            isPrepared = true
            if let raw = defaults.string(forKey: "NHDownloadCapCharacters") {
                if let cap = Int(raw), cap > 0 {
                    NovelHereServices.downloadCapCharacters = cap
                    logger.info("Download cap: \(cap, privacy: .public) characters")
                } else {
                    logger.error("-NHDownloadCapCharacters wants a number of characters; ignored")
                }
            }
            if let raw = defaults.string(forKey: "NHInjectDownloadFault") {
                let parts = raw.split(separator: ":")
                if parts.count == 2, parts[0] == "429", let count = Int(parts[1]), count >= 0 {
                    SchedulerConfig.injectedDownloadFaults = count
                    logger.info("Injected download faults: 429 x \(count, privacy: .public)")
                } else {
                    logger.error("-NHInjectDownloadFault wants 429:<n>; ignored")
                }
            }
            var fakeTask: (attachDelay: Double, expiry: Double?)?
            if defaults.bool(forKey: "NHFakeContinuedTask") {
                let delay = defaults.string(forKey: "NHFakeContinuedTaskAttachDelay").flatMap(Double.init) ?? 1
                let expiry = defaults.string(forKey: "NHFakeContinuedTaskExpiry").flatMap(Double.init)
                fakeTask = (max(delay, 0), expiry.map { max($0, 0) })
                logger.info(
                    "Fake continued task: attach after \(max(delay, 0), privacy: .public) s, expiry \(expiry ?? -1, privacy: .public) s")
            }
            var schedule: [DebugPathMonitor.Entry]?
            if let raw = defaults.string(forKey: "NHFakePath") {
                if let entries = DebugPathMonitor.schedule(raw), !entries.isEmpty {
                    schedule = entries
                    logger.info("Fake path: \(raw, privacy: .public)")
                } else {
                    logger.error("-NHFakePath wants offline|satellite|online@seconds[,…]; ignored")
                }
            }
            guard fakeTask != nil || schedule != nil else { return }
            let launchedAt = ContinuousClock.now
            NovelHereServices.debugEnvironmentAdjustment = { environment in
                if let fakeTask {
                    environment.continuedProcessing = DebugContinuedProcessing(
                        attachDelay: fakeTask.attachDelay, expiry: fakeTask.expiry,
                        backgroundTasks: environment.backgroundTasks)
                }
                if let schedule {
                    let monitor = DebugPathMonitor(
                        inner: environment.pathMonitor, schedule: schedule, launchedAt: launchedAt)
                    environment.pathMonitor = monitor
                    // A fake "no path" must count as no path (RQ-scheduler-1): the simulator
                    // policy would treat it as unproven and keep checking.
                    environment.treatsNoPathAsDegraded = false
                    // And nothing may leave while it says so.
                    let inner = environment.cloud
                        ?? AzureSpeechClient(secrets: environment.secrets, clock: environment.clock)
                    environment.cloud = DebugOfflineCloud(inner: inner, clock: environment.clock) {
                        monitor.state(at: .now) != .online
                    }
                }
            }
        }
    }

    extension AppModel {
        /// The order `-NHPlayFirst` names: `current` is the default order, `downloads`
        /// Downloads, Current, Short-term Buffer, and a comma list such as
        /// `buffer,current,downloads` that order (requests-6 decision 51; a missing source
        /// goes after, in the default order). Nil for a word that is none of them.
        nonisolated static func debugPlayFirstOrder(_ raw: String) -> PlayFirstOrder? {
            if let legacy = PlayFirst(rawValue: raw) { return PlayFirstOrder(legacy: legacy) }
            let words = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let sources = words.compactMap(PlaybackSource.init(rawValue:))
            guard !sources.isEmpty, sources.count == words.count else { return nil }
            return PlayFirstOrder(sources)
        }

        /// `-NHPlayFirst`, before the automation's play: saves the order. In every launch
        /// with a download argument, a log line for each change of the playing source and of
        /// the notice (`NowPlayingSnapshot.source`, `.notice`), for the live run's Play First
        /// checks.
        func applyDebugPlayFirst(_ services: NovelHereServices) async {
            if let raw = defaults.string(forKey: "NHPlayFirst") {
                if let order = Self.debugPlayFirstOrder(raw) {
                    try? await services.update(ListeningSettings.playFirstOrder, to: order)
                    DebugDownloads.logger.info("Play First: \(order.rawValues.joined(separator: ","), privacy: .public)")
                } else {
                    DebugDownloads.logger.error("-NHPlayFirst wants current, downloads or a list of current, buffer, downloads; ignored")
                }
            }
            guard defaults.string(forKey: "NHPlayFirst") != nil || defaults.string(forKey: "NHDownloadHours") != nil
                || defaults.string(forKey: "NHFakePath") != nil else { return }
            Task {
                var source: PlayingSource?
                var notice: SourceNotice?
                for await snapshot in services.nowPlaying() {
                    if snapshot.source != source {
                        source = snapshot.source
                        DebugDownloads.logger.info("Source: \(String(describing: snapshot.source), privacy: .public)")
                    }
                    if snapshot.notice != notice {
                        notice = snapshot.notice
                        DebugDownloads.logger.info("Notice: \(String(describing: snapshot.notice?.kind), privacy: .public)")
                    }
                }
            }
        }

        /// `-NHDownloadHours h` and `-NHPostDownloadNotification`, after the rest of the
        /// launch automation.
        func runDebugDownloads(_ services: NovelHereServices) async {
            await postDebugDownloadNotification()
            guard let raw = defaults.string(forKey: "NHDownloadHours") else { return }
            guard let hours = Double(raw), hours > 0 else {
                DebugDownloads.logger.error("-NHDownloadHours wants hours; ignored")
                return
            }
            guard let newest = await services.currentBooks()?.first else {
                DebugDownloads.logger.error("DownloadHours: no book")
                return
            }
            switch await services.downloadPlan(bookID: newest.id) {
            case .ready(let plan):
                do throws(DownloadStartFailure) {
                    let id = try await services.startDownload(plan, hours: hours, allowsCellular: false, notify: false)
                    DebugDownloads.logger.info(
                        "DownloadHours: started \(id.rawValue, privacy: .public), \(hours, privacy: .public) h at \(plan.speed, privacy: .public)x, voice \(plan.voice.configID, privacy: .public)")
                } catch {
                    DebugDownloads.logger.error("DownloadHours: not started: \(String(describing: error), privacy: .public)")
                }
            case .unavailable(let reason):
                DebugDownloads.logger.error("DownloadHours: unavailable: \(String(describing: reason), privacy: .public)")
            }
        }

        /// `-NHPostDownloadNotification downloaded|paused[@s]`.
        private func postDebugDownloadNotification() async {
            guard let raw = defaults.string(forKey: "NHPostDownloadNotification") else { return }
            let parts = raw.split(separator: "@", maxSplits: 1).map(String.init)
            let delay = parts.count > 1 ? Double(parts[1]) : 5
            guard let kind = parts.first, ["downloaded", "paused"].contains(kind), let delay, delay > 0 else {
                DebugDownloads.logger.error("-NHPostDownloadNotification wants downloaded|paused[@seconds]; ignored")
                return
            }
            let center = UNUserNotificationCenter.current()
            if await center.notificationSettings().authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let notice: DownloadNotification
            if kind == "paused" {
                notice = DownloadNotification(
                    identifier: DownloadNotification.pausedIdentifier, title: "Download Paused",
                    body: "Debug: a paused download's notification.")
            } else {
                let id = downloads.records.first?.id.rawValue ?? "debug"
                notice = DownloadNotification(
                    identifier: DownloadNotification.downloadedIdentifier(id), title: "Downloaded",
                    body: "Debug: a finished download's notification.")
            }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            do {
                try await center.add(
                    UNNotificationRequest(
                        identifier: notice.identifier, content: SystemDownloadNotifications.content(of: notice),
                        trigger: trigger))
                DebugDownloads.logger.info(
                    "Notification \(kind, privacy: .public) scheduled in \(delay, privacy: .public) s")
            } catch {
                DebugDownloads.logger.error("Notification not scheduled: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: - The fake background task (design-3 §5.3, §13 check 9)

    /// Stands in for `BGContinuedProcessingTask`, which the simulator doesn't run: every
    /// request is pending, attaches after `attachDelay` seconds (setting its progress from
    /// `progressNow` first, as the real handler does), and expires `expiry` seconds after it
    /// attached: a UIKit background task is taken, the stop flag raised, then `expired` is
    /// called, and a 2 s watchdog finishes the task with failure if the runner hasn't.
    nonisolated final class DebugContinuedProcessing: ContinuedProcessingRunning {
        let attachDelay: Double
        let expiry: Double?
        let backgroundTasks: any BackgroundTaskRunning
        private let pending = Mutex<[String: Task<Void, Never>]>([:])

        init(attachDelay: Double, expiry: Double?, backgroundTasks: any BackgroundTaskRunning) {
            self.attachDelay = attachDelay
            self.expiry = expiry
            self.backgroundTasks = backgroundTasks
        }

        func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult {
            // `<bundle>.buffer.<UUID>`, as the real adapter names a submission.
            let bundleID = Bundle.main.bundleIdentifier ?? "com.chriszhong.NovelHere"
            let identifier = "\(bundleID).buffer.\(UUID().uuidString)"
            DebugDownloads.logger.info("FakeTask: submitted, pending (title \(title.count, privacy: .public) characters)")
            let delay = attachDelay
            let expiry = expiry
            let backgroundTasks = backgroundTasks
            // The simulator suspends an app in the background; iOS would keep (or wake) it for
            // the real task. A UIKit task from the submission to the finish stands in for
            // that, so the fake's timers fire in the background (within UIKit's ~30 s).
            let keepAlive = await backgroundTasks.begin(onExpiration: {})
            let attach = Task { [self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else {
                    if let keepAlive { await backgroundTasks.end(keepAlive) }
                    return
                }
                _ = self.pending.withLock { $0.removeValue(forKey: identifier) }
                let task = DebugContinuedTask(onFinish: {
                    if let keepAlive { Task { await backgroundTasks.end(keepAlive) } }
                })
                let progress = events.progressNow()
                task.report(completed: progress.completed, total: progress.total)
                DebugDownloads.logger.info("FakeTask: attached after \(delay, privacy: .public) s")
                events.attached(task)
                guard let expiry else { return }
                try? await Task.sleep(for: .seconds(expiry))
                guard !task.isFinished else { return }
                let bridge = await backgroundTasks.begin(onExpiration: {})
                events.raiseStopFlag()
                DebugDownloads.logger.info("FakeTask: expired \(expiry, privacy: .public) s after attaching")
                events.expired(bridge)
                try? await Task.sleep(for: .seconds(2))
                if !task.isFinished {
                    DebugDownloads.logger.info("FakeTask: watchdog finishes the task")
                    task.finish(success: false)
                }
            }
            pending.withLock { $0[identifier] = attach }
            return .pending(identifier)
        }

        func cancelPending(_ identifier: String) {
            let task = pending.withLock { $0.removeValue(forKey: identifier) }
            task?.cancel()
            DebugDownloads.logger.info("FakeTask: pending request canceled (\(task != nil, privacy: .public))")
        }
    }

    /// The attached fake task: logs what the runner reports, checks that progress never goes
    /// back, and ignores everything after `finish`.
    nonisolated final class DebugContinuedTask: ContinuedTask {
        private struct State {
            var completed: Int64 = -1
            var finished = false
        }

        private let state = Mutex(State())
        private let onFinish: @Sendable () -> Void

        init(onFinish: @escaping @Sendable () -> Void = {}) {
            self.onFinish = onFinish
        }

        var isFinished: Bool { state.withLock { $0.finished } }

        func report(completed: Int64, total: Int64) {
            let backward = state.withLock { state -> Bool in
                guard !state.finished else { return false }
                defer { state.completed = max(state.completed, completed) }
                return completed < state.completed
            }
            DebugDownloads.logger.info(
                "FakeTask: progress \(completed, privacy: .public) of \(total, privacy: .public)\(backward ? " BACKWARD" : "", privacy: .public)")
        }

        func update(title: String, subtitle: String) {
            guard !isFinished else { return }
            DebugDownloads.logger.info("FakeTask: title \(title, privacy: .public) | \(subtitle, privacy: .public)")
        }

        func finish(success: Bool) {
            let first = state.withLock { state -> Bool in
                defer { state.finished = true }
                return !state.finished
            }
            guard first else { return }
            DebugDownloads.logger.info("FakeTask: finished success \(success, privacy: .public)")
            onFinish()
        }
    }

    // MARK: - The fake path (C20)

    /// Wraps the real path monitor: from each entry's time after the launch it reports no
    /// path (`offline`), a satellite-only path (`satellite`), or the real path again
    /// (`online`). Every `reports()` call (the scheduler re-creates the monitor) follows the
    /// same schedule.
    nonisolated struct DebugPathMonitor: NetworkPathMonitoring {
        enum State: String, Sendable {
            case offline, satellite, online
        }

        struct Entry: Sendable {
            var state: State
            var at: Double
        }

        let inner: any NetworkPathMonitoring
        let schedule: [Entry]
        let launchedAt: ContinuousClock.Instant

        static func schedule(_ raw: String) -> [Entry]? {
            var entries: [Entry] = []
            for part in raw.split(separator: ",") {
                let pieces = part.split(separator: "@")
                guard pieces.count == 2, let state = State(rawValue: String(pieces[0]).lowercased()),
                      let at = Double(pieces[1]), at >= 0 else { return nil }
                entries.append(Entry(state: state, at: at))
            }
            return entries.sorted { $0.at < $1.at }
        }

        /// The state the schedule says now.
        func state(at instant: ContinuousClock.Instant) -> State {
            let elapsed = Double((instant - launchedAt) / .milliseconds(1)) / 1_000
            return schedule.last { $0.at <= elapsed }?.state ?? .online
        }

        static func report(for state: State) -> NetworkPathReport? {
            switch state {
            case .offline: NetworkPathReport(path: .none)
            case .satellite: NetworkPathReport(path: .none, isUltraConstrained: true)
            case .online: nil
            }
        }

        func reports() -> AsyncStream<NetworkPathReport> {
            let (stream, continuation) = AsyncStream.makeStream(of: NetworkPathReport.self)
            let shared = Mutex<(real: NetworkPathReport?, state: State)>((nil, state(at: .now)))
            let real = inner.reports()
            let forward = Task {
                for await report in real {
                    let current = shared.withLock { value -> State in
                        value.real = report
                        return value.state
                    }
                    if current == .online { continuation.yield(report) }
                }
                continuation.finish()
            }
            if let fake = Self.report(for: shared.withLock { $0.state }) { continuation.yield(fake) }
            let schedule = schedule
            let launchedAt = launchedAt
            let switches = Task {
                for entry in schedule {
                    let deadline = launchedAt + .milliseconds(Int(entry.at * 1_000))
                    guard deadline > .now else { continue }
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled else { return }
                    let real = shared.withLock { value -> NetworkPathReport? in
                        value.state = entry.state
                        return value.real
                    }
                    DebugDownloads.logger.info("FakePath: \(entry.state.rawValue, privacy: .public) at \(entry.at, privacy: .public) s")
                    if let fake = Self.report(for: entry.state) {
                        continuation.yield(fake)
                    } else if let real {
                        continuation.yield(real)
                    }
                }
            }
            continuation.onTermination = { _ in
                forward.cancel()
                switches.cancel()
            }
            return stream
        }
    }

    /// `-NHFakePath`'s cloud (DEBUG only): while the fake path says there is none
    /// (`isOffline`), a reachability check returns "no path" (-1009) and a text request
    /// finishes as never sent with -1009, as on a device with no path, and nothing reaches
    /// `inner`; otherwise everything goes to `inner`.
    nonisolated struct DebugOfflineCloud: CloudSpeechProvider, ReachabilityProbing {
        let inner: any CloudSpeechProvider & ReachabilityProbing
        let clock: any TimeSource
        let isOffline: @Sendable () -> Bool

        init(
            inner: any CloudSpeechProvider & ReachabilityProbing, clock: any TimeSource,
            isOffline: @escaping @Sendable () -> Bool
        ) {
            self.inner = inner
            self.clock = clock
            self.isOffline = isOffline
        }

        func synthesize(_ request: SynthesisRequest, to receiver: any SynthesisReceiver) {
            guard isOffline() else {
                inner.synthesize(request, to: receiver)
                return
            }
            receiver.receive(.finished(Self.noPathCompletion(at: clock.now())))
        }

        /// How a text request ends on a device with no path: never started, -1009.
        static func noPathCompletion(at now: TimeInterval) -> SynthesisCompletion {
            SynthesisCompletion(
                report: AttemptReport(urlErrorCode: -1009, requestStarted: false, bodyFullySent: false),
                timing: SynthesisTiming(startedAt: now, finishedAt: now))
        }

        func cancel(_ id: SynthesisRequestID) {
            inner.cancel(id)
        }

        func setPriority(_ priority: TransportPriority, of id: SynthesisRequestID) {
            inner.setPriority(priority, of: id)
        }

        func probe(_ request: ProbeRequest) async -> ProbeResult {
            guard isOffline() else { return await inner.probe(request) }
            return .failed(urlErrorCode: -1009)
        }
    }
#endif
