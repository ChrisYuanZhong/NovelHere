import CoreModel
import Foundation
import Synchronization

/// The monotonic clock the listening layer runs on, with the one thing `TimeSource` lacks:
/// waiting for a moment.
///
/// Every timer of the scheduler (gate wake times, the failed-check schedule, the seek
/// debounce, rule 5's cancellation re-checks) and of the coordinator (the wait before the
/// on-device voice, the grace window after a pause, the sleep timer, the next sentence
/// boundary) is a `sleep(until:)` on it, so tests drive all of them with
/// `ManualListeningClock`. The same instance is handed, as a `TimeSource`, to
/// `SlidingWindowRateLimiter`, `UsageLedger` and `AzureSpeechClient`: the gate, the
/// limiter, the ledger and `SynthesisTiming` then agree on what "now" is.
///
/// Made once by the app (`SystemListeningClock`) and passed to `HereBookServices`; tests
/// pass a `ManualListeningClock`.
///
/// Invariants:
/// - `now()` never decreases.
/// - `sleep(until:)` returns once `now() >= deadline`, at once when that is already so. It
///   throws `CancellationError` as soon as the waiting task is cancelled, without waiting
///   for the deadline.
public protocol ListeningClock: TimeSource {
    func sleep(until deadline: TimeInterval) async throws
}

/// The system's monotonic clock (`SystemTimeSource`), sleeping on the continuous clock and
/// checking the monotonic one when it wakes, so a deadline is never reported early.
public struct SystemListeningClock: ListeningClock {
    private let source = SystemTimeSource()

    public init() {}

    public func now() -> TimeInterval { source.now() }

    public func sleep(until deadline: TimeInterval) async throws {
        while true {
            let remaining = deadline - now()
            guard remaining > 0 else { return }
            try await Task.sleep(for: .seconds(remaining))
        }
    }
}

/// A clock that only moves when a test moves it. Every `sleep(until:)` waits until
/// `advance` passes its deadline (or its task is cancelled), so timers fire exactly when the
/// test says and never by themselves.
///
/// Determinism: `advance` resumes the sleepers it passes in deadline order, but the woken
/// tasks then run concurrently. A test that needs one timer at a time advances to
/// `nextDeadline` only, and waits for the code under test to arm its next timer with
/// `waitForSleepers(_:)` before advancing again.
public final class ManualListeningClock: ListeningClock {
    private struct Sleeper {
        let id: UInt64
        let deadline: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct Watcher {
        let count: Int
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        var now: TimeInterval
        var sleepers: [Sleeper] = []
        var watchers: [Watcher] = []
        var lastID: UInt64 = 0

        /// The watchers whose count of sleepers has been reached, taken out of the list.
        mutating func satisfiedWatchers() -> [CheckedContinuation<Void, Never>] {
            let count = sleepers.count
            let ready = watchers.filter { $0.count <= count }.map(\.continuation)
            watchers.removeAll { $0.count <= count }
            return ready
        }
    }

    private let state: Mutex<State>

    public init(start: TimeInterval = 0) {
        state = Mutex(State(now: start))
    }

    public func now() -> TimeInterval {
        state.withLock { $0.now }
    }

    public func sleep(until deadline: TimeInterval) async throws {
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let (answer, watchers) = state.withLock { state -> (Result<Void, any Error>?, [CheckedContinuation<Void, Never>]) in
                    if deadline <= state.now { return (.success(()), []) }
                    // Checked under the lock: the handler below either ran before this point
                    // (then the task is marked cancelled) or will find the sleeper.
                    if Task.isCancelled { return (.failure(CancellationError()), []) }
                    state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return (nil, state.satisfiedWatchers())
                }
                if let answer { continuation.resume(with: answer) }
                for watcher in watchers { watcher.resume() }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the clock forward by `seconds` and wakes every sleeper whose deadline it
    /// reaches. Zero and negative values change nothing: the clock is monotonic.
    public func advance(by seconds: TimeInterval) {
        guard seconds > 0 else { return }
        move { $0 + seconds }
    }

    /// Moves the clock to `time` (nothing happens when it is not later than now).
    public func advance(to time: TimeInterval) {
        move { max($0, time) }
    }

    /// Moves the clock to the earliest deadline anyone sleeps until; false when nobody sleeps.
    @discardableResult
    public func advanceToNextDeadline() -> Bool {
        guard let deadline = nextDeadline else { return false }
        advance(to: deadline)
        return true
    }

    /// The earliest deadline of a waiting sleeper.
    public var nextDeadline: TimeInterval? {
        state.withLock { $0.sleepers.map(\.deadline).min() }
    }

    /// How many tasks are waiting in `sleep(until:)`.
    public var sleeperCount: Int {
        state.withLock { $0.sleepers.count }
    }

    /// Returns once at least `count` tasks are waiting in `sleep(until:)`: the code under
    /// test has armed its timers and gone quiet.
    public func waitForSleepers(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.sleepers.count < count else { return true }
                state.watchers.append(Watcher(count: count, continuation: continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }

    private func move(_ newTime: (TimeInterval) -> TimeInterval) {
        let due = state.withLock { state -> [Sleeper] in
            let time = newTime(state.now)
            guard time > state.now else { return [] }
            state.now = time
            let due = state.sleepers
                .filter { $0.deadline <= time }
                .sorted { ($0.deadline, $0.id) < ($1.deadline, $1.id) }
            state.sleepers.removeAll { $0.deadline <= time }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }
}
