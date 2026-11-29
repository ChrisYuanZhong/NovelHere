import CoreModel
import Foundation
import ListeningContracts
import Storage
import Synchronization

/// Where the reader's positions are written: one `.reading` row per book, stored with the
/// hash of its chapter's text as the database has it at that moment (PLAN 4.1).
protocol ReadingPositionStore: Sendable {
    func save(_ position: TextPosition, bookID: String) async throws(StorageError)
}

/// `ReadingPositionStore` over `BookRepository` (the chapter's hash) and `PositionRepository`.
struct StorageReadingPositions: ReadingPositionStore {
    let books: BookRepository
    let positions: PositionRepository

    /// A book or chapter that is gone (deleted while the write waited) is not an error:
    /// nothing is left to resume.
    func save(_ position: TextPosition, bookID: String) async throws(StorageError) {
        guard let chapter = try books.chapter(bookID: bookID, index: position.chapterIndex) else { return }
        try await positions.save(position, kind: .reading, bookID: bookID, chapterTextHash: chapter.textHash)
    }
}

/// Writes reading positions so that the reader can hand one in at every scroll or page turn
/// without waiting for the database, from a task that is never cancelled (a GRDB call from a
/// cancelled task does not run at all).
///
/// Only the latest position of each book waits to be written: positions handed in while a
/// write runs replace each other, and the last one is written after it. A failed write is
/// recorded as a storage diagnostic and not retried; the reader's next position writes again.
final class ReadingPositionWriter: Sendable {
    private struct State {
        var pending: [String: TextPosition] = [:]
        /// Books with a pending position, in the order they were first handed in.
        var order: [String] = []
        var drain: Task<Void, Never>?
    }

    private let store: any ReadingPositionStore
    private let diagnostics: any DiagnosticsSink
    private let state = Mutex(State())

    init(store: any ReadingPositionStore, diagnostics: any DiagnosticsSink) {
        self.store = store
        self.diagnostics = diagnostics
    }

    func submit(_ position: TextPosition, bookID: String) {
        state.withLock { state in
            if state.pending.updateValue(position, forKey: bookID) == nil { state.order.append(bookID) }
            guard state.drain == nil else { return }
            state.drain = Task.detached { [self] in await drainPending() }
        }
    }

    /// Returns once every position handed in before the call has been written.
    func flushed() async {
        while let drain = state.withLock({ $0.drain }) {
            await drain.value
        }
    }

    private func drainPending() async {
        while let (bookID, position) = takeNext() {
            do throws(StorageError) {
                try await store.save(position, bookID: bookID)
            } catch {
                diagnostics.record(.storage(StorageDiagnostic(.writeFailed)))
            }
        }
    }

    private func takeNext() -> (String, TextPosition)? {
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
