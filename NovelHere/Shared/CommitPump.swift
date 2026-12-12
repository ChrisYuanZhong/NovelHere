import Foundation
import Observation
import OSLog

/// Applies a value that a slider, steppers or VoiceOver move, once per intent (design-2
/// §1.10): the playback speed, and Advanced's pitch and style strength (design-2 §7.6, into
/// the setup's options or the voice editor's draft, decision 46). A speed commit costs
/// requests (a new speed buys audio from the ladder 20 → first → later), so a run of
/// changes must be one commit, and a change must never be lost.
///
/// - During a drag (from `beginEditing` to `endEditing`) nothing is scheduled; only `shown`
///   moves, for the labels.
/// - The release (`endEditing`) commits at once, or, with `releaseSettle`, once the value
///   has been still that long (the momentum rule: a slider that keeps moving after the
///   finger lifts still makes one commit).
/// - A change without a drag (VoiceOver's adjustable action, Full Keyboard Access
///   arrows) commits `idleDelay` (0.8 s) after the last such change.
/// - `flush` commits a pending value at once: the popover or page closing.
/// - `commitNow`: Normal Speed, Default.
/// - A value equal to the last one committed is never committed again.
@Observable
@MainActor
final class CommitPump<Value: Equatable> {
    /// Starts `fire` after `delay`; the result cancels it. Tests pass a manual clock.
    typealias StartTimer = @MainActor (_ delay: Duration, _ fire: @escaping @MainActor () -> Void) -> any CommitTimer

    /// How long after the last change made without a drag the value is committed.
    static var defaultIdleDelay: Duration { .milliseconds(800) }

    /// The value last committed (or adopted from outside, `adopt`).
    private(set) var committed: Value
    /// A value waiting to be committed; nil when there is none.
    private(set) var pending: Value?
    /// A drag is under way.
    private(set) var isEditing = false

    @ObservationIgnored private let idleDelay: Duration
    @ObservationIgnored private let releaseSettle: Duration?
    @ObservationIgnored private let startTimer: StartTimer
    @ObservationIgnored private let label: String
    @ObservationIgnored private let commit: (Value) -> Void
    @ObservationIgnored private var timer: (any CommitTimer)?
    /// After a release with `releaseSettle`: changes restart the settle wait, not the idle one.
    @ObservationIgnored private var isSettling = false

    /// - Parameters:
    ///   - committed: the value as stored now.
    ///   - releaseSettle: nil commits at the release; a duration waits until the value has
    ///     been still that long after it.
    ///   - label: names the pump in DEBUG logs ("speed", "pitch").
    ///   - commit: applies a value; called on the main actor, once per intent.
    init(
        committed: Value, idleDelay: Duration = CommitPump.defaultIdleDelay, releaseSettle: Duration? = nil,
        label: String, startTimer: @escaping StartTimer = SleepingCommitTimer.start, commit: @escaping (Value) -> Void
    ) {
        self.committed = committed
        self.idleDelay = idleDelay
        self.releaseSettle = releaseSettle
        self.label = label
        self.startTimer = startTimer
        self.commit = commit
    }

    /// What the control shows: the pending value, else the committed one.
    var shown: Value { pending ?? committed }

    /// The drag began (`onEditingChanged(true)`): nothing is scheduled until it ends.
    func beginEditing() {
        isEditing = true
        isSettling = false
        cancelTimer()
    }

    /// The value moved: by the drag, or by VoiceOver (which schedules the commit).
    func change(_ value: Value) {
        pending = value
        if isEditing { return }
        restartTimer(after: isSettling ? (releaseSettle ?? idleDelay) : idleDelay)
    }

    /// The drag ended (`onEditingChanged(false)`) at `value`.
    func endEditing(_ value: Value) {
        isEditing = false
        pending = value
        if let releaseSettle {
            isSettling = true
            restartTimer(after: releaseSettle)
        } else {
            commitPending(because: "release")
        }
    }

    /// Commits a pending value at once (the control is going away).
    func flush() {
        isEditing = false
        commitPending(because: "flush")
    }

    /// Commits `value` at once (Normal Speed, Default).
    func commitNow(_ value: Value) {
        isEditing = false
        pending = value
        commitPending(because: "now")
    }

    /// The stored value changed elsewhere (Siri, the lock screen, another screen): shown
    /// from now on unless a change of the user's is pending or being dragged.
    func adopt(_ stored: Value) {
        guard pending == nil, !isEditing else { return }
        committed = stored
    }

    private func restartTimer(after delay: Duration) {
        cancelTimer()
        timer = startTimer(delay) { [weak self] in
            guard let self else { return }
            commitPending(because: isSettling ? "settled" : "idle")
        }
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    private func commitPending(because reason: String) {
        cancelTimer()
        isSettling = false
        guard let value = pending else { return }
        pending = nil
        guard value != committed else { return }
        committed = value
        #if DEBUG
            CommitPumpLog.logger.info("CommitPump \(self.label, privacy: .public): commit (\(reason, privacy: .public))")
        #endif
        commit(value)
    }
}

/// A scheduled commit that can be called off.
@MainActor
protocol CommitTimer: AnyObject {
    func cancel()
}

/// The app's timer: a task that sleeps, then fires unless canceled.
@MainActor
final class SleepingCommitTimer: CommitTimer {
    private let task: Task<Void, Never>

    private init(_ task: Task<Void, Never>) {
        self.task = task
    }

    static func start(after delay: Duration, fire: @escaping @MainActor () -> Void) -> any CommitTimer {
        SleepingCommitTimer(Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            // A sleep that ended before `cancel()` does not throw: the task may wait for the
            // main actor while a newer change cancels it, so the flag is read here too.
            guard !Task.isCancelled else { return }
            fire()
        })
    }

    func cancel() {
        task.cancel()
    }
}

#if DEBUG
    enum CommitPumpLog {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "CommitPump")
    }
#endif
