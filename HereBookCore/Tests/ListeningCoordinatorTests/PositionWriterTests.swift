import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
@testable import ListeningCoordinator

/// The position writer: the latest position per book, written from a task nobody cancels
/// (a GRDB call from a canceled task does not run at all).
@Suite struct PositionWriterTests {
    /// A store that notes whether the task it was called from was canceled.
    final class WatchingStore: ListeningPositionStore {
        private let state = Mutex<[(bookID: String, offset: Int, canceled: Bool)]>([])
        let failing: Bool

        init(failing: Bool = false) {
            self.failing = failing
        }

        func save(_ position: StoredListeningPosition, bookID: String) async throws {
            state.withLock { $0.append((bookID, position.position.utf16Offset, Task.isCancelled)) }
            if failing { throw CancellationError() }
        }

        func position(bookID: String) async throws -> StoredListeningPosition? { nil }

        func positions(bookID: String) async throws -> StoredBookPositions { StoredBookPositions() }

        /// A clear is noted as offset -1.
        func clear(bookID: String, reading: StopReading?) async throws {
            state.withLock { $0.append((bookID, -1, Task.isCancelled)) }
            if failing { throw CancellationError() }
        }

        var saves: [(bookID: String, offset: Int, canceled: Bool)] { state.withLock { $0 } }
    }

    static func position(_ offset: Int) -> StoredListeningPosition {
        StoredListeningPosition(position: TextPosition(chapterIndex: 0, utf16Offset: offset), chapterTextHash: "h")
    }

    @Test func theLatestPositionOfEachBookIsWritten() async {
        let store = WatchingStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        for offset in 0..<50 { writer.submit(Self.position(offset), bookID: "a") }
        writer.submit(Self.position(7), bookID: "b")
        #expect(writer.latest(bookID: "a") == .position(Self.position(49)))
        await writer.flushed()
        #expect(store.saves.last { $0.bookID == "a" }?.offset == 49)
        #expect(store.saves.last { $0.bookID == "b" }?.offset == 7)
        #expect(store.saves.count <= 51)
    }

    @Test func aWriteHandedInFromACanceledTaskRunsUncanceled() async {
        let store = WatchingStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            writer.submit(Self.position(3), bookID: "a")
        }
        await task.value
        await writer.flushed()
        #expect(store.saves.map(\.offset) == [3])
        #expect(store.saves.allSatisfy { !$0.canceled })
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

    // MARK: - Stop's clear (decision 68)

    /// A store whose next call waits until released.
    final class GatedStore: ListeningPositionStore {
        private let state = Mutex((calls: [String](), holds: false, held: [CheckedContinuation<Void, Never>]()))

        private func note(_ call: String) async {
            let holds = state.withLock { state -> Bool in
                state.calls.append(call)
                return state.holds
            }
            guard holds else { return }
            await withCheckedContinuation { continuation in state.withLock { $0.held.append(continuation) } }
        }

        func save(_ position: StoredListeningPosition, bookID: String) async throws {
            await note("save \(position.position.utf16Offset)")
        }

        func position(bookID: String) async throws -> StoredListeningPosition? { nil }
        func positions(bookID: String) async throws -> StoredBookPositions { StoredBookPositions() }

        func clear(bookID: String, reading: StopReading?) async throws {
            await note("clear \(reading.map { String($0.position.utf16Offset) } ?? "-")")
        }

        func hold() { state.withLock { $0.holds = true } }

        func release() {
            let held = state.withLock { state in
                defer {
                    state.holds = false
                    state.held = []
                }
                return state.held
            }
            for continuation in held { continuation.resume() }
        }

        var calls: [String] { state.withLock { $0.calls } }
        var heldCount: Int { state.withLock { $0.held.count } }
    }

    static let reading = StopReading(position: TextPosition(chapterIndex: 1, utf16Offset: 9), ifUnchangedSince: nil)

    @Test func aClearWaitsForTheWriteInFlightThenDeletes() async {
        let store = GatedStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        store.hold()
        writer.submit(Self.position(5), bookID: "a")
        while store.heldCount == 0 { await Task.yield() }
        writer.clear(bookID: "a", reading: Self.reading)
        #expect(writer.latest(bookID: "a") == .cleared)
        store.release()
        await writer.flushed()
        #expect(store.calls == ["save 5", "clear 9"])
    }

    @Test func writesMergeInOrder() {
        typealias Write = PositionWriter.Write
        let one = Self.position(1)
        let two = Self.position(2)
        #expect(Write.merged(nil, .save(one)) == .save(one))
        #expect(Write.merged(.save(one), .save(two)) == .save(two))
        #expect(Write.merged(.clear(Self.reading), .save(two)) == .clearThenSave(Self.reading, two))
        #expect(Write.merged(.clearThenSave(Self.reading, one), .save(two)) == .clearThenSave(Self.reading, two))
        #expect(Write.merged(.save(one), .clear(nil)) == .clear(nil))
        #expect(Write.merged(.clearThenSave(Self.reading, one), .clear(nil)) == .clear(nil))
        #expect(Write.merged(nil, .clear(Self.reading)) == .clear(Self.reading))
    }

    @Test func aStopThenAPlayBeforeTheWriterRanClearsThenSaves() async {
        let store = GatedStore()
        let writer = PositionWriter(store: store, diagnostics: InMemoryDiagnostics())
        store.hold()
        writer.submit(Self.position(1), bookID: "b")
        while store.heldCount == 0 { await Task.yield() }
        writer.submit(Self.position(5), bookID: "a")
        writer.clear(bookID: "a", reading: nil)
        writer.submit(Self.position(6), bookID: "a")
        store.release()
        await writer.flushed()
        #expect(store.calls == ["save 1", "clear -", "save 6"])
    }

    @Test func latestSaysClearedUntilTheNextSave() async {
        let writer = PositionWriter(store: WatchingStore(), diagnostics: InMemoryDiagnostics())
        #expect(writer.latest(bookID: "a") == nil)
        writer.submit(Self.position(3), bookID: "a")
        writer.clear(bookID: "a", reading: nil)
        await writer.flushed()
        #expect(writer.latest(bookID: "a") == .cleared)
        writer.submit(Self.position(4), bookID: "a")
        #expect(writer.latest(bookID: "a") == .position(Self.position(4)))
    }

    @Test func aFailedClearIsRecordedAndTheNextOneStillGoes() async {
        let store = WatchingStore(failing: true)
        let diagnostics = InMemoryDiagnostics()
        let writer = PositionWriter(store: store, diagnostics: diagnostics)
        writer.clear(bookID: "a", reading: nil)
        await writer.flushed()
        writer.clear(bookID: "a", reading: Self.reading)
        await writer.flushed()
        #expect(store.saves.map(\.offset) == [-1, -1])
        #expect(diagnostics.events.filter { $0.kind == .storage }.count == 2)
        #expect(writer.latest(bookID: "a") == .cleared)
    }
}
