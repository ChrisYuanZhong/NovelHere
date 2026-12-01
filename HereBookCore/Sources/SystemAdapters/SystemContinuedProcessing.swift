import Foundation
import Listening
import ListeningCoordinator
import Synchronization
#if os(iOS)
    import BackgroundTasks
    import OSLog
    import UIKit
#endif

// `BGContinuedProcessingTask` as `ContinuedProcessingRunning` (design-3 §5.3). The rules
// live in `ContinuedProcessingCore`, which has no system type in it, so the Mac tests drive
// it with a scripted scheduler (`ContinuedProcessingIdentifierTests`); on iOS
// `SystemContinuedProcessing` hands it `BGTaskScheduler` and `UIApplication`'s background
// tasks.

/// Why a submission was refused, as the core needs it.
enum ContinuedSubmitError: Error, Equatable {
    /// `BGTaskScheduler.Error.unavailable`: the simulator, or Background App Refresh off.
    case unavailable
    /// Anything else, for the log.
    case other(String)
}

/// A running task as the system hands it to the launch handler (`BGContinuedProcessingTask`).
protocol ContinuedTaskHandle: AnyObject, Sendable {
    func setExpirationHandler(_ handler: @escaping @Sendable () -> Void)
    func setProgress(completed: Int64, total: Int64)
    func updateTitle(_ title: String, subtitle: String)
    func setTaskCompleted(success: Bool)
}

/// `BGTaskScheduler` as the core uses it.
protocol ContinuedTaskScheduling: Sendable {
    /// `register(forTaskWithIdentifier:using:launchHandler:)`: false when Info.plist does not
    /// permit the identifier.
    func register(identifier: String, launchHandler: @escaping @Sendable (any ContinuedTaskHandle) -> Void) -> Bool
    /// `submitTaskRequest(_:)` of a `BGContinuedProcessingTaskRequest` with the `.queue`
    /// strategy.
    func submit(identifier: String, title: String, subtitle: String) async throws(ContinuedSubmitError)
    /// `cancel(taskRequestWithIdentifier:)`.
    func cancel(identifier: String)
}

/// The rules of the background driver (design-3 §5.3):
/// - each submission gets a new identifier `<bundle>.buffer.<UUID>`, registered just before
///   it is submitted, at most once per process (a second registration kills the app);
/// - `register` refusing the identifier is `.failed("not permitted")` and nothing is
///   submitted;
/// - the handler, synchronously and before anything else, sets the expiration handler, then
///   the progress, then calls `attached`;
/// - the expiration handler takes a UIKit background task, raises the stop flag and calls
///   `expired`, in that order, and arms a watchdog that completes the task unsuccessfully
///   2 s later unless it was finished first;
/// - `finish` is idempotent and `report` keeps `completed` from going back.
final class ContinuedProcessingCore: ContinuedProcessingRunning {
    /// Seconds after the expiration handler at which the watchdog completes the task.
    static let watchdogSeconds: TimeInterval = 2

    private let bundleID: String
    private let scheduler: any ContinuedTaskScheduling
    private let beginBackgroundTask: @Sendable () -> BackgroundTaskID?
    private let after: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
    private let makeID: @Sendable () -> UUID
    private let log: @Sendable (String) -> Void
    /// The identifiers registered in this process.
    private let registered = Mutex<Set<String>>([])

    init(
        bundleID: String, scheduler: any ContinuedTaskScheduling,
        beginBackgroundTask: @escaping @Sendable () -> BackgroundTaskID?,
        after: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = { delay, work in
            DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: work)
        },
        makeID: @escaping @Sendable () -> UUID = { UUID() }, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.bundleID = bundleID
        self.scheduler = scheduler
        self.beginBackgroundTask = beginBackgroundTask
        self.after = after
        self.makeID = makeID
        self.log = log
    }

    /// The identifier of a new submission: it matches `$(PRODUCT_BUNDLE_IDENTIFIER).buffer.*`
    /// in Info.plist's `BGTaskSchedulerPermittedIdentifiers`.
    func newIdentifier() -> String {
        "\(bundleID).buffer.\(makeID().uuidString)"
    }

    func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult {
        let identifier = newIdentifier()
        let isNew = registered.withLock { $0.insert(identifier).inserted }
        guard isNew else {
            log("continued task: identifier already registered")
            return .failed("already registered")
        }
        let permitted = scheduler.register(identifier: identifier) { [weak self] task in
            self?.launched(task, events: events)
        }
        guard permitted else {
            log("continued task: not permitted")
            return .failed("not permitted")
        }
        do throws(ContinuedSubmitError) {
            try await scheduler.submit(identifier: identifier, title: title, subtitle: subtitle)
            return .pending(identifier)
        } catch {
            switch error {
            case .unavailable:
                log("continued task: unavailable")
                return .unavailable
            case .other(let reason):
                log("continued task: failed \(reason)")
                return .failed(reason)
            }
        }
    }

    func cancelPending(_ identifier: String) {
        scheduler.cancel(identifier: identifier)
    }

    /// The launch handler, synchronously: the expiration handler first, then the progress,
    /// then `attached`.
    private func launched(_ task: any ContinuedTaskHandle, events: ContinuedTaskEvents) {
        let running = RunningContinuedTask(task)
        let begin = beginBackgroundTask
        let after = after
        task.setExpirationHandler {
            let bridge = begin()
            events.raiseStopFlag()
            events.expired(bridge)
            after(Self.watchdogSeconds) { running.finishByWatchdog() }
        }
        let progress = events.progressNow()
        running.report(completed: progress.completed, total: progress.total)
        events.attached(running)
    }
}

/// A running task as the runner holds it (`ContinuedTask`).
final class RunningContinuedTask: ContinuedTask {
    private struct State {
        var completed: Int64 = 0
        var isFinished = false
    }

    private let handle: any ContinuedTaskHandle
    private let state = Mutex(State())

    init(_ handle: any ContinuedTaskHandle) {
        self.handle = handle
    }

    func report(completed: Int64, total: Int64) {
        let values = state.withLock { state -> (Int64, Int64)? in
            guard !state.isFinished else { return nil }
            state.completed = max(state.completed, max(completed, 0))
            return (state.completed, max(total, state.completed))
        }
        guard let (completed, total) = values else { return }
        handle.setProgress(completed: completed, total: total)
    }

    func update(title: String, subtitle: String) {
        guard !state.withLock({ $0.isFinished }) else { return }
        handle.updateTitle(title, subtitle: subtitle)
    }

    func finish(success: Bool) {
        let first = state.withLock { state -> Bool in
            defer { state.isFinished = true }
            return !state.isFinished
        }
        if first { handle.setTaskCompleted(success: success) }
    }

    /// 2 s after the expiration handler, unless the runner finished it: unsuccessful.
    func finishByWatchdog() {
        finish(success: false)
    }

    var isFinished: Bool { state.withLock { $0.isFinished } }
}

#if os(iOS)
    /// The system's continued-processing driver (design-3 §5.3), made by `SystemEnvironment`.
    public struct SystemContinuedProcessing: ContinuedProcessingRunning {
        private let core: ContinuedProcessingCore

        public init(bundleID: String = Bundle.main.bundleIdentifier ?? "com.chrisyuanzhong.HereBook") {
            core = ContinuedProcessingCore(
                bundleID: bundleID, scheduler: BGTaskSchedulerAdapter(),
                beginBackgroundTask: { BGExpiryBackgroundTask.begin() },
                log: { message in Self.logger.notice("\(message, privacy: .public)") })
        }

        public func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult {
            await core.request(title: title, subtitle: subtitle, events: events)
        }

        public func cancelPending(_ identifier: String) {
            core.cancelPending(identifier)
        }

        private static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Downloads")
    }

    /// `BGTaskScheduler.shared`.
    private struct BGTaskSchedulerAdapter: ContinuedTaskScheduling {
        func register(identifier: String, launchHandler: @escaping @Sendable (any ContinuedTaskHandle) -> Void) -> Bool {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
                guard let task = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: true)
                    return
                }
                launchHandler(BGContinuedTaskHandle(task))
            }
        }

        func submit(identifier: String, title: String, subtitle: String) async throws(ContinuedSubmitError) {
            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
            request.strategy = .queue
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch let error as BGTaskScheduler.Error where error.code == .unavailable {
                throw .unavailable
            } catch {
                throw .other("\((error as NSError).domain) \((error as NSError).code)")
            }
        }

        func cancel(identifier: String) {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    /// A `BGContinuedProcessingTask` behind the core's protocol. The system's object is
    /// thread-safe for these calls.
    private final class BGContinuedTaskHandle: ContinuedTaskHandle, @unchecked Sendable {
        private let task: BGContinuedProcessingTask

        init(_ task: BGContinuedProcessingTask) {
            self.task = task
        }

        func setExpirationHandler(_ handler: @escaping @Sendable () -> Void) {
            task.expirationHandler = handler
        }

        func setProgress(completed: Int64, total: Int64) {
            task.progress.totalUnitCount = total
            task.progress.completedUnitCount = completed
        }

        func updateTitle(_ title: String, subtitle: String) {
            task.updateTitle(title, subtitle: subtitle)
        }

        func setTaskCompleted(success: Bool) {
            task.setTaskCompleted(success: success)
        }
    }

    /// The UIKit background task the expiration handler takes. The handler runs off the
    /// main thread; the task is begun on the main thread all the same (`begin` waits for
    /// it there, so a busy main thread delays the handler). It ends itself when it expires;
    /// the runner ends it after the ordered stop (`SystemBackgroundTasks.end`).
    enum BGExpiryBackgroundTask {
        /// The tasks begun here and not ended yet.
        @MainActor private static var open: Set<UIBackgroundTaskIdentifier> = []

        /// Synchronous, as the expiration handler needs it: on the main thread at once,
        /// from another thread through a synchronous hop to it.
        static func begin() -> BackgroundTaskID? {
            if Thread.isMainThread { return MainActor.assumeIsolated { beginOnMain() } }
            return DispatchQueue.main.sync { MainActor.assumeIsolated { beginOnMain() } }
        }

        /// Ends a task begun here (the runner's ordered stop, through
        /// `SystemBackgroundTasks.end`); false when it is not one of them.
        @MainActor
        static func end(_ identifier: UIBackgroundTaskIdentifier) -> Bool {
            guard open.remove(identifier) != nil else { return false }
            UIApplication.shared.endBackgroundTask(identifier)
            return true
        }

        @MainActor
        private static func beginOnMain() -> BackgroundTaskID? {
            let holder = ExpiringIdentifier()
            let identifier = UIApplication.shared.beginBackgroundTask(withName: "HereBook.download") {
                MainActor.assumeIsolated {
                    if let identifier = holder.identifier { _ = end(identifier) }
                }
            }
            guard identifier != .invalid else { return nil }
            holder.identifier = identifier
            open.insert(identifier)
            return BackgroundTaskID(rawValue: identifier.rawValue)
        }
    }

    /// The identifier the expiration handler ends; set once `beginBackgroundTask` returned.
    @MainActor
    private final class ExpiringIdentifier {
        var identifier: UIBackgroundTaskIdentifier?
    }
#endif
