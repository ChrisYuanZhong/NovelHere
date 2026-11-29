import Foundation

/// How much cloud audio lies ahead of the playhead, for the buffer bar (PLAN 10: played /
/// buffered / target) and the coordinator's view of the buffer. Listening seconds at the
/// current speed (`AheadPlanner.Levels`, `BufferPolicy`).
public struct BufferLevel: Sendable, Equatable {
    /// Contiguous stored audio from the playhead on, ranges handed to the on-device voice
    /// counted with their estimated length (`AheadPlanner.Levels.storedAheadSeconds`).
    public var storedAheadSeconds: TimeInterval
    /// Stored plus requested and still arriving (`plannedAheadSeconds`).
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
///   dropped (`StreamBroadcaster`, `.unbounded`). It ends only when its reader stops.
/// - `chapterAudio(for:)` answers from what is stored and arriving at the moment of the
///   call (it may read `AudioStore`); nil when the book or chapter is unknown. A chapter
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
}
