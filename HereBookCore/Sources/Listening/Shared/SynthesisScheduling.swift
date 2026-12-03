import Foundation
import TTSPlanning

/// How much cloud audio lies ahead of the playhead, for the buffer bar (PLAN 10: played /
/// buffered / target) and the coordinator's view of the buffer. Listening seconds at the
/// current speed (`AheadPlanner.Levels`, `BufferPolicy`).
public struct BufferLevel: Sendable, Equatable {
    /// Contiguous stored audio from the playhead on, ranges handed to the on-device voice
    /// counted with their estimated length (`AheadPlanner.Levels.storedAheadSeconds`).
    public var storedAheadSeconds: TimeInterval
    /// Stored plus requested and still arriving (`plannedAheadSeconds`). Audio still arriving
    /// is not playable until its whole answer is stored (decision 83).
    public var plannedAheadSeconds: TimeInterval
    /// What the scheduler fills to now: grows with the time stayed after a seek, up to the
    /// setting (`BufferPolicy.wantedAheadSeconds`).
    public var targetAheadSeconds: TimeInterval
    /// The "向前缓冲" setting at the current speed (`BufferPolicy.aheadTargetSeconds`).
    public var settingAheadSeconds: TimeInterval

    public init(
        storedAheadSeconds: TimeInterval = 0, plannedAheadSeconds: TimeInterval = 0,
        targetAheadSeconds: TimeInterval = 0, settingAheadSeconds: TimeInterval = 0
    ) {
        self.storedAheadSeconds = storedAheadSeconds
        self.plannedAheadSeconds = plannedAheadSeconds
        self.targetAheadSeconds = targetAheadSeconds
        self.settingAheadSeconds = settingAheadSeconds
    }

    public static let empty = BufferLevel()
}

/// What the scheduler tells its readers. Pushed; the coordinator never polls.
public enum SchedulerEvent: Sendable {
    /// The playable audio of a chapter changed (`ChapterAudio`).
    case audio(ChapterAudio)
    /// The buffer ahead of the playhead changed by at least a second, or its target did.
    case buffer(BufferLevel)
    /// The cloud side changed: config in use, a state, the outlook.
    case link(LinkStatus)
}

/// Events that make the scheduler look at the link again (PLAN 6.7 rules 1, 2 and 4: a
/// trigger starts a check, never a text request, and may grant the one early attempt).
public enum SchedulerTrigger: Sendable, Hashable {
    /// Any playback command: play, resume, skip, seek, from the app, the lock screen,
    /// headphones or Siri (`CloudGate.playbackCommand`). Re-creates the path monitor when
    /// it starts or resumes playback.
    case playbackCommand(startsPlayback: Bool)
    /// The retry tap (`CloudGate.userRetry`).
    case retryTap
    /// The app returned to the foreground (`CloudGate.foreground`); re-creates the monitor.
    case enteredForeground
    /// The app was resumed after suspension (`CloudGate.resumedFromSuspension`); re-creates
    /// the monitor.
    case resumedFromSuspension
    /// Protected data became available (the first unlock): a config held because its
    /// secrets could not be read is tried again.
    case protectedDataAvailable
    /// F2 of design-2 §2.6: the reader opened a book, or 听书 or the full player shows one,
    /// and the listener may press Play soon. When the next audio would come from a cloud
    /// config (one is usable and not refused the on-device voice, and nothing of its voice
    /// is stored at the demand's playhead), the scheduler runs the keyless check a Play
    /// would owe now (`CloudGate.prepareToPlay`): free, no key and no text, and it warms
    /// the connection the text requests after it reuse. It is not a playback command:
    /// the check's validity, the early attempt and the path monitor are unchanged.
    case prepareToPlay
}

/// The scheduler as the coordinator sees it. The only way the two talk: values in, values
/// out, no shared mutable state.
///
/// Implemented by `ListeningScheduler.SynthesisScheduler` and by scripted fakes in the
/// coordinator's tests. Called by `ListeningCoordinator.PlaybackCoordinator` and by the
/// facade.
///
/// Invariants:
/// - `update` and `trigger` return without waiting for any network work.
/// - `events()` returns a new stream on every call. The stream first gets the latest
///   `.link` and `.buffer` values, then every event after the call returned, none
///   dropped (unbounded buffering). It ends only when its reader stops.
/// - `chapterAudio(for:)` answers from what is stored at the moment of the call (it may
///   read `AudioStore`; decision 83: a response still arriving is not in it); nil when the
///   book or chapter is unknown. A chapter
///   the scheduler is not planning in still gets an answer.
/// - `forgetBook` is called before a book's audio and rows are deleted: no new request is
///   planned for it; responses still arriving for it are received to their end and settle
///   with whatever the store then allows (PLAN 6.7 rule 5). The book is planned again only
///   after a later `update` names it.
public protocol SynthesisScheduling: Sendable {
    func update(_ demand: ListeningDemand) async
    func trigger(_ trigger: SchedulerTrigger) async
    func events() async -> AsyncStream<SchedulerEvent>
    func chapterAudio(for chapter: ChapterKey) async -> ChapterAudio?
    func forgetBook(_ bookID: String) async

    // Downloads (design-3 §6.1, C14). Called by the facade's download runner through its
    // in-order queue; the coordinator never calls them. No-op defaults below, so a scheduler
    // without downloads (and every scripted fake) conforms unchanged.

    /// The running download, or nil when none runs. Planned after playback's passes; a
    /// download never evicts playback's chapters.
    func setDownload(_ demand: DownloadDemand?) async
    /// The holds of every download, on every change: retention exempts what they hold.
    func setDownloadHolds(_ holds: [DownloadHold]) async
    /// Every download, on every change, with what `ChapterAudio.fallbacks` names (ids,
    /// voice names, when made): its holds replace those of `setDownloadHolds`, and under
    /// Play First = Downloads the text they cover is not bought. The default sends the
    /// holds only.
    func setDownloadSources(_ sources: [DownloadSource]) async
    /// Responses of the download still arriving, for the background task's progress.
    func downloadInFlightProgress() async -> [DownloadInFlight]
    /// A new stream on every call, like `events()`: every `DownloadEvent` after the call
    /// returned, none dropped. It ends only when its reader stops.
    func downloadEvents() async -> AsyncStream<DownloadEvent>
}

extension SynthesisScheduling {
    public func setDownload(_ demand: DownloadDemand?) async {}

    public func setDownloadHolds(_ holds: [DownloadHold]) async {}

    public func setDownloadSources(_ sources: [DownloadSource]) async {
        await setDownloadHolds(sources.map(\.hold))
    }

    public func downloadInFlightProgress() async -> [DownloadInFlight] { [] }

    /// A stream that ends at once: nothing is downloaded.
    public func downloadEvents() async -> AsyncStream<DownloadEvent> {
        AsyncStream { $0.finish() }
    }
}
