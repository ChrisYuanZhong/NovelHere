import Foundation
import ListeningShared
import Synchronization

/// Whether the facade's observations of the database read (`HereBookServices.storageState`).
public enum StorageState: Sendable, Equatable {
    case readable
    /// An observation ended on a read failure and is being tried again: what the screens
    /// show and what the facade last pushed may be out of date until it reads again.
    case unreadable
}

/// Keeps the facade's observations of the database alive. Storage ends an observation when
/// a read fails (`DatabaseCore.observe`), and nothing would subscribe again: the pushes to
/// the scheduler, the coordinator and the library would stop, and the screens' streams
/// would freeze.
///
/// An observation made with `lasting` that ends while it is still read is subscribed to
/// again after a pause on the listening clock, `firstPause` and doubling up to
/// `longestPause` while it keeps failing. Its first value then is the rows as they are,
/// so nothing written meanwhile is missed; a value equal to the last one is not handed on
/// again. `states()` says whether every lasting observation reads.
///
/// One per facade, made at launch; every database observation of the facade goes through it.
final class StorageWatch: Sendable {
    static let firstPause: TimeInterval = 1
    static let longestPause: TimeInterval = 60

    private struct State {
        var lastID: UInt64 = 0
        /// The observations that ended and have not read since.
        var failing: Set<UInt64> = []
    }

    private let clock: any ListeningClock
    private let state = Mutex(State())
    private let broadcaster = StreamBroadcaster<StorageState>(replay: .latest, buffering: .newest)

    init(clock: any ListeningClock) {
        self.clock = clock
        broadcaster.yield(.readable)
    }

    /// The current state first, then every change.
    func states() -> AsyncStream<StorageState> {
        broadcaster.subscribe()
    }

    /// The values of `subscribe()`'s stream, subscribed to again whenever it ends, until
    /// the returned stream's reader stops.
    func lasting<Value: Sendable & Equatable>(
        _ subscribe: @escaping @Sendable () -> AsyncStream<Value>
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        let clock = clock
        let task = Task { [weak self] in
            var last: Value?
            var pause = Self.firstPause
            while true {
                for await value in subscribe() {
                    self?.mark(id, failing: false)
                    pause = Self.firstPause
                    guard value != last else { continue }
                    last = value
                    continuation.yield(value)
                }
                guard !Task.isCancelled else { break }
                self?.mark(id, failing: true)
                do {
                    try await clock.sleep(until: clock.now() + pause)
                } catch {
                    break
                }
                pause = min(pause * 2, Self.longestPause)
            }
            self?.mark(id, failing: false)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func mark(_ id: UInt64, failing: Bool) {
        state.withLock { state in
            let wasReadable = state.failing.isEmpty
            if failing {
                state.failing.insert(id)
            } else {
                state.failing.remove(id)
            }
            // Under the lock, so the states leave in the order of the changes.
            if wasReadable != state.failing.isEmpty {
                broadcaster.yield(state.failing.isEmpty ? .readable : .unreadable)
            }
        }
    }
}
