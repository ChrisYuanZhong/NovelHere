import Foundation
import ListeningContracts
import ListeningShared
import Synchronization
import Testing
@testable import Listening

/// `StorageWatch` on its own, over scripted observations: an observation that ends is
/// recorded and subscribed to again at the next retake (never on its own), nothing is
/// handed on twice, the state says when a read failed, and a reader that stops ends it all.
@Suite(.timeLimit(.minutes(1))) struct StorageWatchTests {
    /// Each subscription plays the next script: its values, then the end (a read failed)
    /// or, for the last script, nothing more while it is read.
    final class ScriptedObservation: Sendable {
        private let state: Mutex<(scripts: [[Int]], subscriptions: Int, endedByReader: Int)>

        init(_ scripts: [[Int]]) {
            state = Mutex((scripts, 0, 0))
        }

        var subscriptions: Int { state.withLock { $0.subscriptions } }
        var endedByReader: Int { state.withLock { $0.endedByReader } }

        func subscribe() -> AsyncStream<Int> {
            let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
            let script = state.withLock { state -> (values: [Int], isLast: Bool) in
                state.subscriptions += 1
                guard !state.scripts.isEmpty else { return ([], true) }
                return (state.scripts.removeFirst(), state.scripts.isEmpty)
            }
            for value in script.values { continuation.yield(value) }
            if script.isLast {
                continuation.onTermination = { [weak self] termination in
                    if case .cancelled = termination { self?.state.withLock { $0.endedByReader += 1 } }
                }
            } else {
                continuation.finish()
            }
            return stream
        }
    }

    @Test func anEndedObservationIsTakenUpAgainAtEachRetakeAndRecorded() async {
        let diagnostics = InMemoryDiagnostics()
        let watch = StorageWatch(diagnostics: diagnostics)
        // Two failed reads in a row, one value and a failure, then the value again and a
        // new one.
        let observation = ScriptedObservation([[], [], [1], [1, 2]])
        let seen = Mutex<[Int]>([])
        let reader = Task {
            for await value in watch.lasting(observation.subscribe) {
                seen.withLock { $0.append(value) }
            }
        }
        for failures in 1...3 {
            await Self.waitFor { diagnostics.events.count == failures }
            // Nothing is tried again on its own: only a retake subscribes again.
            for _ in 0..<100 { await Task.yield() }
            #expect(observation.subscriptions == failures)
            watch.retake()
        }
        await Self.waitFor { seen.withLock { $0 } == [1, 2] }

        #expect(observation.subscriptions == 4)
        #expect(diagnostics.events == Array(repeating: .storage(StorageDiagnostic(.readFailed)), count: 3))
        // The first value of the last subscription was handed on already.
        #expect(seen.withLock { $0 } == [1, 2])
        reader.cancel()
        await reader.value
    }

    @Test func theStateSaysWhileAnObservationCannotRead() async {
        let watch = StorageWatch(diagnostics: InMemoryDiagnostics())
        #expect(await Self.state(of: watch) == .readable)
        let observation = ScriptedObservation([[], [5]])
        let seen = Mutex<[Int]>([])
        let reader = Task {
            for await value in watch.lasting(observation.subscribe) {
                seen.withLock { $0.append(value) }
            }
        }
        var states = watch.states().makeAsyncIterator()
        while await states.next() == .readable {}
        watch.retake()
        await Self.waitFor { !seen.withLock { $0 }.isEmpty }
        #expect(seen.withLock { $0 } == [5])
        #expect(await Self.state(of: watch) == .readable)
        reader.cancel()
        await reader.value
    }

    /// A reader that stops ends the subscription it reads, and one waiting to subscribe
    /// again subscribes no more.
    @Test func aReaderThatStopsEndsItAll() async {
        let diagnostics = InMemoryDiagnostics()
        let watch = StorageWatch(diagnostics: diagnostics)
        let open = ScriptedObservation([[1]])
        let reader = Task {
            for await _ in watch.lasting(open.subscribe) { return }
        }
        await reader.value
        await Self.waitFor { open.endedByReader == 1 }
        #expect(open.endedByReader == 1)

        let failing = ScriptedObservation([[], []])
        let waiting = Task {
            for await _ in watch.lasting(failing.subscribe) {}
        }
        await Self.waitFor { diagnostics.events.count == 1 }
        waiting.cancel()
        await waiting.value
        await Self.waitFor { await Self.state(of: watch) == .readable }
        watch.retake()
        for _ in 0..<100 { await Task.yield() }
        #expect(failing.subscriptions == 1)
        #expect(await Self.state(of: watch) == .readable)
    }

    static func waitFor(_ condition: () async -> Bool) async {
        for _ in 0..<10_000 where await !condition() { await Task.yield() }
    }

    /// What a new reader of `states()` gets first: the state now.
    static func state(of watch: StorageWatch) async -> StorageState? {
        var states = watch.states().makeAsyncIterator()
        return await states.next()
    }
}
