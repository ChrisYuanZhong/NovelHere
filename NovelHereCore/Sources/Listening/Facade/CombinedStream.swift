import Foundation
import Synchronization

/// One stream made of several observations: each source's values change a shared state,
/// and every change yields what the state now reads as.
///
/// The facade's observation streams are built with it (`configs()`: the stored list and
/// the scheduler's link; `settings()`: one row per setting; `usage()`: the configs and one
/// usage row per key). Each source runs in a task of its own until its stream ends; a
/// reader that stops reading cancels all of them.
///
/// Invariants:
/// - `output` nil means "not complete yet" (a source has not delivered its first value):
///   nothing is yielded.
/// - An output equal to the one yielded last is not yielded again.
/// - Only the newest output waits for a slow reader.
enum CombinedStream {
    /// Changes the state; called by a source for every value it reads.
    typealias Update<State> = @Sendable (_ change: @Sendable (inout State) -> Void) -> Void
    typealias Source<State> = @Sendable (_ update: @escaping Update<State>) async -> Void

    static func make<State: Sendable, Output: Sendable & Equatable>(
        _ initial: State, sources: [Source<State>], output: @escaping @Sendable (State) -> Output?
    ) -> AsyncStream<Output> {
        let (stream, continuation) = AsyncStream.makeStream(of: Output.self, bufferingPolicy: .bufferingNewest(1))
        let box = Box<State, Output>(initial)
        let update: Update<State> = { change in
            box.state.withLock { held in
                change(&held.value)
                // Under the lock, so outputs leave in the order of the changes.
                guard let value = output(held.value), value != held.lastOutput else { return }
                held.lastOutput = value
                continuation.yield(value)
            }
        }
        let tasks = sources.map { source in Task { await source(update) } }
        continuation.onTermination = { _ in
            for task in tasks { task.cancel() }
        }
        return stream
    }

    private final class Box<State: Sendable, Output: Sendable>: Sendable {
        struct Held {
            var value: State
            var lastOutput: Output?
        }

        let state: Mutex<Held>

        init(_ initial: State) {
            state = Mutex(Held(value: initial))
        }
    }
}
