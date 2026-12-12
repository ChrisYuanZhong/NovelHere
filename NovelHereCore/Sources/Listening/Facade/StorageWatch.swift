import Foundation
import ListeningContracts
import ListeningShared
import Synchronization

/// Whether the facade's observations of the database read (`NovelHereServices.storageState`).
public enum StorageState: Sendable, Equatable {
    case readable
    /// An observation ended on a read failure and waits to be taken up again: what the
    /// screens show and what the facade last pushed may be out of date until it reads again.
    case unreadable
}

/// Keeps the facade's observations of the database alive. Storage ends an observation when
/// a read fails (`DatabaseCore.observe`: an I/O error, a damaged file, a row that does not
/// decode), and nothing would subscribe again: the pushes to the scheduler, the coordinator
/// and the library would stop, and the screens' streams would freeze.
///
/// An observation made with `lasting` that ends while it is still read records one
/// `.storage(.readFailed)` line (PLAN §11) and waits for `retake()`: the app returning to
/// the foreground or protected data becoming available, the moments a read that failed
/// may work again. No timer tries it again. Its first value then is the rows as they
/// are, so nothing written meanwhile is missed; a value equal to the last one is not
/// handed on again. `states()` says whether every lasting observation reads.
///
/// One per facade, made at launch; every database observation of the facade goes through it.
final class StorageWatch: Sendable {
    private struct State {
        var lastID: UInt64 = 0
        /// The observations that ended and have not read since.
        var failing: Set<UInt64> = []
    }

    private let diagnostics: any DiagnosticsSink
    private let state = Mutex(State())
    private let broadcaster = StreamBroadcaster<StorageState>(replay: .latest, buffering: .newest)
    private let retakes = StreamBroadcaster<Void>(buffering: .newest)

    init(diagnostics: any DiagnosticsSink) {
        self.diagnostics = diagnostics
        broadcaster.yield(.readable)
    }

    /// The current state first, then every change.
    func states() -> AsyncStream<StorageState> {
        broadcaster.subscribe()
    }

    /// Takes up again every observation a read failure ended (`NovelHereServices.handle`:
    /// the foreground, protected data available; `sceneBecameActive`).
    func retake() {
        retakes.yield(())
    }

    /// The values of `subscribe()`'s stream, subscribed to again at the next `retake()`
    /// whenever a read failure ends it, until the returned stream's reader stops.
    func lasting<Value: Sendable & Equatable>(
        _ subscribe: @escaping @Sendable () -> AsyncStream<Value>
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let id = state.withLock { state in
            state.lastID += 1
            return state.lastID
        }
        let task = Task { [weak self] in
            var last: Value?
            while true {
                for await value in subscribe() {
                    self?.mark(id, failing: false)
                    guard value != last else { continue }
                    last = value
                    continuation.yield(value)
                }
                guard !Task.isCancelled, let retakes = self?.failed(id) else { break }
                // Ends with nil when the reader stops (the task is canceled).
                var next = retakes.makeAsyncIterator()
                guard await next.next() != nil, !Task.isCancelled else { break }
            }
            self?.mark(id, failing: false)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Observation `id` ended on a read failure: recorded, and the stream of retakes it waits on.
    private func failed(_ id: UInt64) -> AsyncStream<Void> {
        let retakes = retakes.subscribe()
        mark(id, failing: true)
        diagnostics.record(.storage(StorageDiagnostic(.readFailed)))
        return retakes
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
