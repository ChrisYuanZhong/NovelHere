import Foundation
import Synchronization

/// Permits for one item's pull task: the renderer grants one per chunk it has room for,
/// the task takes one before every `PCMSource.next`. That is what bounds the decode window
/// (PLAN 6.9) without the task holding on to the renderer while it waits.
///
/// Granted and ended by `EngineAudioRenderer`, waited on by the item's pull task (one
/// waiter at a time).
final class PullGate: Sendable {
    private struct State {
        var permits = 0
        var hasEnded = false
        var waiter: CheckedContinuation<Bool, Never>?
    }

    private let state = Mutex(State())

    /// Suspends until a permit is granted, and takes it. False once the gate has ended:
    /// the item is over or gone, and nothing more is to be pulled.
    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            let answer: Bool? = state.withLock { state in
                if state.hasEnded { return false }
                if state.permits > 0 {
                    state.permits -= 1
                    return true
                }
                state.waiter = continuation
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }
    }

    func grant() {
        let waiter: CheckedContinuation<Bool, Never>? = state.withLock { state in
            guard !state.hasEnded else { return nil }
            guard let waiter = state.waiter else {
                state.permits += 1
                return nil
            }
            state.waiter = nil
            return waiter
        }
        waiter?.resume(returning: true)
    }

    /// Wakes the waiter with "no more"; every later `wait` answers the same at once.
    func end() {
        let waiter: CheckedContinuation<Bool, Never>? = state.withLock { state in
            state.hasEnded = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume(returning: false)
    }
}
