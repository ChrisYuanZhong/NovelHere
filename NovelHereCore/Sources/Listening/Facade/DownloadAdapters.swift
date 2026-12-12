import Foundation
import ListeningCoordinator

// What the download runner asks of the app (design-3 §5.3): the background driver of a
// download, the free-space and background-availability readings, and the local
// notifications. The app's `SystemAdapters` implement them (`SystemContinuedProcessing`,
// `SystemFreeSpace`, `SystemBackgroundAvailability`, `SystemDownloadNotifications`);
// `DownloadRunner` uses them; tests use fakes.

/// What a background task submission came to.
public enum ContinuedRequestResult: Sendable, Hashable {
    /// Submitted: the identifier of the request, pending until its handler runs.
    case pending(String)
    /// `BGTaskScheduler.Error.unavailable`: the simulator, or Background App Refresh off.
    /// Remembered for the process.
    case unavailable
    /// Anything else, with a reason for the log ("not permitted" when `register` refused
    /// the identifier).
    case failed(String)
}

/// A `BGContinuedProcessingTask` that is running, as the runner holds it.
public protocol ContinuedTask: AnyObject, Sendable {
    /// Progress in characters. The adapter keeps `completed` monotonic.
    func report(completed: Int64, total: Int64)
    func update(title: String, subtitle: String)
    /// `setTaskCompleted(success:)`. Idempotent: the adapter's 2 s watchdog may call it first.
    func finish(success: Bool)
}

/// Callbacks the adapter calls from the system's queues. They only forward into the runner.
public struct ContinuedTaskEvents: Sendable {
    /// The handler ran: the adapter has set the expiration handler and the progress, in
    /// that order, before calling this.
    public var attached: @Sendable (any ContinuedTask) -> Void
    /// Raises the scheduler's stop flag (`ListeningShared.DownloadStopFlag`), so no new
    /// download request starts even before the runner's actor hop. Lock-protected and
    /// synchronous: the adapter calls it inside the expiration handler, after taking a UIKit
    /// background task and before `expired`.
    public var raiseStopFlag: @Sendable () -> Void
    /// The task expired or the card's Cancel was tapped. Called after the adapter itself
    /// has (1) taken a UIKit background task, handed over as `bridge`, and (2) called
    /// `raiseStopFlag`, both synchronously inside the expiration handler.
    public var expired: @Sendable (_ bridge: BackgroundTaskID?) -> Void
    /// The latest progress, read synchronously in the launch handler.
    public var progressNow: @Sendable () -> (completed: Int64, total: Int64)

    public init(
        attached: @escaping @Sendable (any ContinuedTask) -> Void,
        raiseStopFlag: @escaping @Sendable () -> Void,
        expired: @escaping @Sendable (_ bridge: BackgroundTaskID?) -> Void,
        progressNow: @escaping @Sendable () -> (completed: Int64, total: Int64)
    ) {
        self.attached = attached
        self.raiseStopFlag = raiseStopFlag
        self.expired = expired
        self.progressNow = progressNow
    }
}

/// `BGContinuedProcessingTask` (iOS 26+), requested only as the direct result of a tap that
/// starts or resumes a download (Download, Resume, Download Missing Parts, Continue with
/// another voice, Keep Downloading in Background; decision 115), never by a return to the
/// app or after an expiry.
///
/// Invariants:
/// - Each submission gets a new identifier `<bundle>.buffer.<UUID>`, registered just before
///   it is submitted, at most once per process.
/// - The handler sets the task's expiration handler and progress synchronously, then calls
///   `events.attached`.
/// - `request` returns once the submission settled; it never waits for the handler.
public protocol ContinuedProcessingRunning: Sendable {
    func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult
    /// `BGTaskScheduler.cancel(taskRequestWithIdentifier:)` for a request still pending.
    func cancelPending(_ identifier: String)
}

/// `volumeAvailableCapacityForImportantUsage` of the Application Support volume (a
/// required-reason API: `PrivacyInfo.xcprivacy`, E174.1 and 85F4.1).
public protocol FreeSpaceReading: Sendable {
    /// Bytes; nil when the volume can't be read.
    func availableForImportantUsage() -> Int64?
}

/// What may keep a download from running in the background, read up front so the sheet
/// says so before it starts (design-3 §3.5).
public struct BackgroundAvailability: Sendable, Hashable {
    /// `UIApplication.backgroundRefreshStatus`.
    public enum Refresh: String, Sendable, Hashable, CaseIterable {
        case available, denied, restricted
    }

    public var refresh: Refresh
    /// `ProcessInfo.isLowPowerModeEnabled`.
    public var isLowPowerModeEnabled: Bool
    /// The current path is constrained (Low Data Mode).
    public var isLowDataMode: Bool
    /// The last request for background time was refused (the simulator, or iOS said no):
    /// "Keeps going while NovelHere is open."
    public var isTaskUnavailable: Bool

    public init(
        refresh: Refresh = .available, isLowPowerModeEnabled: Bool = false, isLowDataMode: Bool = false,
        isTaskUnavailable: Bool = false
    ) {
        self.refresh = refresh
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.isLowDataMode = isLowDataMode
        self.isTaskUnavailable = isTaskUnavailable
    }

    /// Background App Refresh is off for NovelHere: the download goes on only while
    /// NovelHere is open.
    public var isRefreshOff: Bool { refresh != .available }
}

/// Low Power Mode and Background App Refresh, with their change notifications.
public protocol BackgroundAvailabilityReading: Sendable {
    /// Read on the main actor (`UIApplication.backgroundRefreshStatus`).
    func current() async -> BackgroundAvailability
}

/// `UNUserNotificationCenter`'s authorization, as the runner needs it.
public enum NotificationAuthorization: String, Sendable, Hashable, CaseIterable {
    case notDetermined, denied, authorized, provisional, ephemeral

    /// Notifications can be shown.
    public var allowsNotifications: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral: true
        case .notDetermined, .denied: false
        }
    }
}

/// A local notification of a download (design-3 §5.7), worded by the runner. Tapping it
/// opens NovelHere on 听书's Downloads list (decision 99).
public struct DownloadNotification: Sendable, Hashable {
    /// The one identifier of the paused notification: a newer one replaces it.
    public static let pausedIdentifier = "download.paused"

    /// The identifier of a download's "Downloaded" notification.
    public static func downloadedIdentifier(_ downloadID: String) -> String { "download.finished.\(downloadID)" }

    /// `pausedIdentifier`, or `downloadedIdentifier(id)`: the same identifier replaces.
    public var identifier: String
    public var title: String
    public var body: String

    public init(identifier: String, title: String, body: String) {
        self.identifier = identifier
        self.title = title
        self.body = body
    }
}

/// Local notifications only (a free team can sign them), at the default interruption level.
public protocol DownloadNotifying: Sendable {
    func authorization() async -> NotificationAuthorization
    /// Asks for `.alert` and `.sound`; true when granted.
    func requestAuthorization() async -> Bool
    /// Replaces a notification with the same identifier.
    func post(_ notice: DownloadNotification) async
    func remove(identifier: String) async
}

// MARK: - Adapters with nothing behind them
//
// The defaults of `NovelHereServices.Environment` for the download adapters (design-3 §5.3):
// tests and any environment that brings none get a process with no background task, no
// known free space, background time available, and no notifications.

/// No background task: every request is `unavailable`, as in the simulator.
public struct NoContinuedProcessing: ContinuedProcessingRunning {
    public init() {}

    public func request(title: String, subtitle: String, events: ContinuedTaskEvents) async -> ContinuedRequestResult {
        .unavailable
    }

    public func cancelPending(_ identifier: String) {}
}

/// Free space that can't be read: nothing waits for it.
public struct UnknownFreeSpace: FreeSpaceReading {
    public init() {}

    public func availableForImportantUsage() -> Int64? { nil }
}

/// The same availability every time (by default: refresh available, no Low Power Mode).
public struct FixedBackgroundAvailability: BackgroundAvailabilityReading {
    public var availability: BackgroundAvailability

    public init(_ availability: BackgroundAvailability = BackgroundAvailability()) {
        self.availability = availability
    }

    public func current() async -> BackgroundAvailability { availability }
}

/// Posts nothing; authorization is `denied`.
public struct NoDownloadNotifications: DownloadNotifying {
    public init() {}

    public func authorization() async -> NotificationAuthorization { .denied }

    public func requestAuthorization() async -> Bool { false }

    public func post(_ notice: DownloadNotification) async {}

    public func remove(identifier: String) async {}
}
