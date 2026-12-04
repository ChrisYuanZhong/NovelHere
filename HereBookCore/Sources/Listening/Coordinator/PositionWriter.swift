import Foundation
import ListeningContracts
import Synchronization

/// Writes listening positions (PLAN 6.11: at every sentence boundary), Stop's clears of
/// them (decision 68) and which book is the active listening progress (decision 91) so that
/// the coordinator never waits for the database, and from a task that is never canceled: a
/// GRDB call from a canceled task does not run at all (`ListeningPositionStore`).
///
/// What waits for each book is one write (`Write`), merged with what is handed in after it
/// in order (`Write.merged`): the latest position only, a clear superseding an unwritten
/// save, and a save after a clear written after it. A write handed in while another runs is
/// written after it. A failed write of either kind is recorded as a storage diagnostic and
/// not retried: the next boundary writes again, and Stop can be pressed again.
///
/// The active book waits apart, the latest value only, and is written after the books'
/// writes waiting with it: the coordinator's own value is the truth in this process, and a
/// relaunch checks that the book named still has a listening position.
final class PositionWriter: Sendable {
    /// The last thing handed in for a book in this process, written or not.
    enum Latest: Equatable {
        case position(StoredListeningPosition)
        /// Stop cleared the listening position, and nothing was saved since.
        case cleared
    }

    /// What waits to be written for one book.
    enum Write: Equatable {
        case save(StoredListeningPosition)
        case clear(StopReading?)
        /// A clear, then a save made after it (Stop, then Play before the writer ran).
        case clearThenSave(StopReading?, StoredListeningPosition)

        /// What waits for a book after `new` is handed in over `pending`: a save over a save
        /// is the new save; a save over a clear keeps the clear before it; a clear supersedes
        /// anything unwritten.
        static func merged(_ pending: Write?, _ new: Write) -> Write {
            guard case .save(let position) = new else { return new }
            switch pending {
            case .clear(let reading)?, .clearThenSave(let reading, _)?: return .clearThenSave(reading, position)
            case .save?, nil: return new
            }
        }
    }

    private struct State {
        var pending: [String: Write] = [:]
        /// Books with a pending write, in the order they were first handed in.
        var order: [String] = []
        /// The last thing handed in per book, written or not.
        var latest: [String: Latest] = [:]
        /// The active listening progress's book to write (`.some(nil)`: none); nil when
        /// nothing waits.
        var active: String??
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
        hand(.save(position), latest: .position(position), bookID: bookID)
    }

    /// Stop (decision 68): the book's listening position goes, and with `reading` its reading
    /// position is written in the same transaction.
    func clear(bookID: String, reading: StopReading?) {
        hand(.clear(reading), latest: .cleared, bookID: bookID)
    }

    /// Names the active listening progress's book, or none (decision 91).
    func setActive(bookID: String?) {
        state.withLock { state in
            state.active = .some(bookID)
            startDrain(&state)
        }
    }

    /// The last thing handed in for `bookID` in this process: newer than the store's while
    /// its write is still to come.
    func latest(bookID: String) -> Latest? {
        state.withLock { $0.latest[bookID] }
    }

    /// Returns once every write handed in before the call has been carried out.
    func flushed() async {
        while let drain = state.withLock({ $0.drain }) {
            await drain.value
        }
    }

    private func hand(_ write: Write, latest: Latest, bookID: String) {
        state.withLock { state in
            state.latest[bookID] = latest
            let pending = state.pending[bookID]
            if pending == nil { state.order.append(bookID) }
            state.pending[bookID] = Write.merged(pending, write)
            startDrain(&state)
        }
    }

    private func startDrain(_ state: inout State) {
        guard state.drain == nil else { return }
        state.drain = Task.detached { [self] in await drainPending() }
    }

    /// One thing to write: a book's, or the active book.
    private enum Next {
        case book(String, Write)
        case active(String?)
    }

    private func drainPending() async {
        while let next = takeNext() {
            switch next {
            case .book(let bookID, .save(let position)):
                await save(position, bookID: bookID)
            case .book(let bookID, .clear(let reading)):
                await clear(bookID: bookID, reading: reading)
            case .book(let bookID, .clearThenSave(let reading, let position)):
                await clear(bookID: bookID, reading: reading)
                await save(position, bookID: bookID)
            case .active(let bookID):
                do {
                    try await store.setActive(bookID: bookID)
                } catch {
                    diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
                }
            }
        }
    }

    private func save(_ position: StoredListeningPosition, bookID: String) async {
        do {
            try await store.save(position, bookID: bookID)
        } catch {
            diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
        }
    }

    private func clear(bookID: String, reading: StopReading?) async {
        do {
            try await store.clear(bookID: bookID, reading: reading)
        } catch {
            diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
        }
    }

    private func takeNext() -> Next? {
        state.withLock { state in
            while !state.order.isEmpty {
                let bookID = state.order.removeFirst()
                if let write = state.pending.removeValue(forKey: bookID) { return .book(bookID, write) }
            }
            if let active = state.active {
                state.active = nil
                return .active(active)
            }
            state.drain = nil
            return nil
        }
    }
}
