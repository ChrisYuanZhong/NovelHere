import Foundation
import ListeningContracts
import Synchronization

/// Writes listening positions (PLAN 6.11: at every sentence boundary) so that the
/// coordinator never waits for the database, and from a task that is never cancelled: a
/// GRDB call from a cancelled task does not run at all (`ListeningPositionStore`).
///
/// Only the latest position of each book waits to be written; a position handed in while a
/// write runs is written after it. A failed write is recorded as a storage diagnostic and
/// not retried: the next boundary writes again.
final class PositionWriter: Sendable {
    private struct State {
        var pending: [String: StoredListeningPosition] = [:]
        /// Books with a pending position, in the order they were first handed in.
        var order: [String] = []
        /// The last position handed in per book, written or not.
        var latest: [String: StoredListeningPosition] = [:]
        var drain: Task<Void, Never>?
    }

    private let store: any ListeningPositionStore
    private let diagnostics: any DiagnosticsSink
    private let state = Mutex(State())

    init(store: any ListeningPositionStore, diagnostics: any DiagnosticsSink) {
        self.store = store
        self.diagnostics = diagnostics
    }

    func submit(_ position: StoredListeningPosition, bookID: String) {
        state.withLock { state in
            state.latest[bookID] = position
            if state.pending.updateValue(position, forKey: bookID) == nil { state.order.append(bookID) }
            guard state.drain == nil else { return }
            state.drain = Task.detached { [self] in await drainPending() }
        }
    }

    /// The last position handed in for `bookID` in this process: newer than the store's
    /// while its write is still to come.
    func latest(bookID: String) -> StoredListeningPosition? {
        state.withLock { $0.latest[bookID] }
    }

    /// Returns once every position handed in before the call has been written.
    func flushed() async {
        while let drain = state.withLock({ $0.drain }) {
            await drain.value
        }
    }

    private func drainPending() async {
        while let (bookID, position) = takeNext() {
            do {
                try await store.save(position, bookID: bookID)
            } catch {
                diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            }
        }
    }

    private func takeNext() -> (String, StoredListeningPosition)? {
        state.withLock { state in
            while !state.order.isEmpty {
                let bookID = state.order.removeFirst()
                if let position = state.pending.removeValue(forKey: bookID) { return (bookID, position) }
            }
            state.drain = nil
            return nil
        }
    }
}
