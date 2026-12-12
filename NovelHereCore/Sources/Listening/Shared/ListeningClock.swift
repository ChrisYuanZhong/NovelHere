import CoreModel
import Foundation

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
/// Made once by the app (`SystemListeningClock`) and passed to `NovelHereServices`; tests
/// pass a `ManualListeningClock` (`ListeningTestSupport`).
///
/// Invariants:
/// - `now()` never decreases.
/// - `sleep(until:)` returns once `now() >= deadline`, at once when that is already so. It
///   throws `CancellationError` as soon as the waiting task is canceled, without waiting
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
