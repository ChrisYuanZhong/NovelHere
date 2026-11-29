import Foundation
import Synchronization

/// Counts the scheduler's work that is under way outside a call of its own: provider events
/// received and not yet handled, checks running. `SynthesisScheduler.idle()` waits on it,
/// which is how a test (or the facade before it reads a figure) knows that everything the
/// scripted network delivered has been dealt with. It does not count work that waits for
/// the outside world: a check is counted from its start to its settlement, and a check
/// answered by a slow network keeps it busy for that long.
final class WorkTracker: Sendable {
    private struct State {
        var count = 0
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    func begin() {
        state.withLock { $0.count += 1 }
    }

    func end() {
        let ready = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.count = max(0, state.count - 1)
            guard state.count == 0 else { return [] }
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in ready { waiter.resume() }
    }

    /// Returns once nothing is counted.
    func idle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let isIdle = state.withLock { state -> Bool in
                guard state.count > 0 else { return true }
                state.waiters.append(continuation)
                return false
            }
            if isIdle { continuation.resume() }
        }
    }
}
