import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
@testable import ListeningCoordinator

/// The position writer: the latest position per book, written from a task nobody cancels
/// (a GRDB call from a cancelled task does not run at all).
@Suite struct PositionWriterTests {
    /// A store that notes whether the task it was called from was cancelled.
    final class WatchingStore: ListeningPositionStore {
        private let state = Mutex<[(bookID: String, offset: Int, cancelled: Bool)]>([])
        let failing: Bool

        init(failing: Bool = false) {
            self.failing = failing
        }

        func save(_ position: StoredListeningPosition, bookID: String) async throws {
            state.withLock { $0.append((bookID, position.position.utf16Offset, Task.isCancelled)) }
            if failing { throw CancellationError() }
        }

        func position(bookID: String) async throws -> StoredListeningPosition? { nil }

        var saves: [(bookID: String, offset: Int, cancelled: Bool)] { state.withLock { $0 } }
    }

    static func position(_ offset: Int) -> StoredListeningPosition {
        StoredListeningPosition(position: TextPosition(chapterIndex: 0, utf16Offset: offset), chapterTextHash: "h")
    }

    @Test func theLatestPositionOfEachBookIsWritten() async {
        let store = WatchingStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        for offset in 0..<50 { writer.submit(Self.position(offset), bookID: "a") }
        writer.submit(Self.position(7), bookID: "b")
        #expect(writer.latest(bookID: "a") == Self.position(49))
        await writer.flushed()
        #expect(store.saves.last { $0.bookID == "a" }?.offset == 49)
        #expect(store.saves.last { $0.bookID == "b" }?.offset == 7)
        #expect(store.saves.count <= 51)
    }

    @Test func aWriteHandedInFromACancelledTaskRunsUncancelled() async {
        let store = WatchingStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            writer.submit(Self.position(3), bookID: "a")
        }
        await task.value
        await writer.flushed()
        #expect(store.saves.map(\.offset) == [3])
        #expect(store.saves.allSatisfy { !$0.cancelled })
    }

    @Test func aFailedWriteIsRecordedAndTheNextOneStillGoes() async {
        let store = WatchingStore(failing: true)
        let diagnostics = InMemoryDiagnostics()
        let writer = PositionWriter(store: store, diagnostics: diagnostics)
        writer.submit(Self.position(1), bookID: "a")
        await writer.flushed()
        writer.submit(Self.position(2), bookID: "a")
        await writer.flushed()
        #expect(store.saves.map(\.offset) == [1, 2])
        #expect(diagnostics.events.filter { $0.kind == .storage }.count == 2)
    }
}
