import Foundation

// What the coordinator asks of the app (PLAN 6.9, 7). The audio session, Now Playing,
// remote commands and background tasks are UIKit / AVFAudio / MediaPlayer objects that
// belong to the app target; the coordinator reaches them only through these protocols, and
// tests through fakes that record the calls. The app creates its adapters at launch, not
// in a view, so they exist on a background launch with no window (PLAN 7).

public enum AudioSessionError: Error, Equatable, Sendable {
    /// `setCategory` or `setActive(true)` failed (`OSStatus` or the error's code).
    case activationFailed(code: Int)
}

/// The shared audio session.
///
/// Invariants:
/// - `activate` sets category `.playback`, mode `.spokenAudio` and makes the session active;
///   calling it while active does nothing.
/// - `deactivate` is called only on an explicit stop and on closing the book (PLAN 7: never
///   on a pause), and lets other apps resume.
/// - Neither traps; `activate` throws instead.
public protocol AudioSessionControlling: Sendable {
    func activate() async throws(AudioSessionError)
    func deactivate() async
}

/// What the lock screen, Control Center, AirPods and CarPlay show (PLAN 6.9 Now Playing).
public enum NowPlayingState: String, Sendable, Hashable, CaseIterable {
    case playing
    case paused
    /// Waiting for cloud audio (the iOS 27 NowPlaying framework has an explicit state for it).
    case buffering
    case stopped
}

/// One publication of Now Playing. Times are audio seconds at 1x of the current chapter;
/// with `rate` the system extrapolates the elapsed time between publications.
public struct NowPlayingInfo: Sendable, Equatable {
    public var bookID: String
    public var bookTitle: String
    public var author: String?
    public var chapterTitle: String
    public var chapterIndex: Int
    public var chapterCount: Int
    /// The book's stored cover (`BookLibrary.coverImageURL`); the adapter loads it once per
    /// book.
    public var coverImageURL: URL?
    public var elapsedSeconds: TimeInterval
    /// Estimated length of the chapter at 1x; nil when unknown.
    public var durationSeconds: TimeInterval?
    /// The speed while playing, 0 otherwise.
    public var rate: Double
    public var state: NowPlayingState
    /// The on-device voice is speaking: the app and Now Playing say so (PLAN 6.7 hand-off
    /// step 5; `SystemNowPlaying` shows the app's label for it).
    public var isOnDeviceVoice: Bool

    public init(
        bookID: String, bookTitle: String, author: String? = nil, chapterTitle: String, chapterIndex: Int,
        chapterCount: Int, coverImageURL: URL? = nil, elapsedSeconds: TimeInterval, durationSeconds: TimeInterval? = nil,
        rate: Double, state: NowPlayingState, isOnDeviceVoice: Bool = false
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.author = author
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.chapterCount = chapterCount
        self.coverImageURL = coverImageURL
        self.elapsedSeconds = elapsedSeconds
        self.durationSeconds = durationSeconds
        self.rate = rate
        self.state = state
        self.isOnDeviceVoice = isOnDeviceVoice
    }
}

/// Now Playing, first on `MPNowPlayingInfoCenter` (PLAN 6.9).
///
/// Invariants: `publish` replaces everything shown; `clear` is called only on an explicit
/// stop and on closing the book (PLAN 7: never on a pause).
public protocol NowPlayingPublishing: Sendable {
    func publish(_ info: NowPlayingInfo) async
    func clear() async
}

/// The remote commands HereBook handles (PLAN 6.9).
public enum RemoteCommandKind: String, Sendable, Hashable, CaseIterable {
    case play, pause, togglePlayPause, stop
    case nextTrack, previousTrack
    case skipForward, skipBackward
    case changePlaybackRate
}

/// Which commands are enabled and how they are presented.
public struct RemoteCommandConfiguration: Sendable, Equatable {
    public var enabled: Set<RemoteCommandKind>
    /// "skip ±15 s in true seconds" (PLAN 6.9): the coordinator sets the 后退 / 前进 step
    /// here when it is a time (PLAN 8) and leaves 15 s for a step in sentences, paragraphs
    /// or characters, which the system's skip buttons cannot show.
    public var skipIntervalSeconds: Double
    /// The speeds offered on the lock screen; by default the app's own steps, from the
    /// slowest to the fastest of `PlaybackRate.range` (0.5x–2x).
    public var supportedRates: [Double]

    public init(
        enabled: Set<RemoteCommandKind> = Set(RemoteCommandKind.allCases), skipIntervalSeconds: Double = 15,
        supportedRates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    ) {
        self.enabled = enabled
        self.skipIntervalSeconds = skipIntervalSeconds
        self.supportedRates = supportedRates
    }
}

/// `MPRemoteCommandCenter`. The app registers its handlers once at launch and forward
/// every command to `PlaybackCoordinator.handle(.remoteCommand(...))`; the coordinator only
/// says which are enabled.
///
/// Invariant: handlers are never removed, also not on pause (PLAN 7); `configure` changes
/// what is enabled and the intervals and rates shown.
public protocol RemoteCommandConfiguring: Sendable {
    func configure(_ configuration: RemoteCommandConfiguration) async
}

public struct BackgroundTaskID: Sendable, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
}

/// `UIApplication.beginBackgroundTask` (PLAN 7: one background task after a pause, for the
/// grace window).
///
/// Invariants: `begin` returns nil when the system grants none. The system calls the
/// expiration handler on the main thread shortly before it would end the app; the
/// coordinator ends the task from it at once. The coordinator ends every task it began
/// (PLAN 7: "never leak a background task").
public protocol BackgroundTaskRunning: Sendable {
    func begin(onExpiration: @escaping @Sendable () -> Void) async -> BackgroundTaskID?
    func end(_ task: BackgroundTaskID) async
}

// MARK: - Downloads (design-3 §5.3)
//
// The background driver of a download, the free-space and background-availability
// readings, and the local notifications. The app's `SystemAdapters` implement them
// (`SystemContinuedProcessing`, `SystemFreeSpace`, `SystemBackgroundAvailability`,
// `SystemDownloadNotifications`); the facade's `DownloadRunner` uses them; tests use fakes.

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

/// `BGContinuedProcessingTask` (iOS 26+), asked for only in response to a person's tap.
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
    /// A submission returned `unavailable` in this process for another reason (the
    /// simulator): "Keeps going while HereBook is open."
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

    /// Background App Refresh is off for HereBook: the download goes on only while
    /// HereBook is open.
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
/// opens HereBook on 听书.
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
