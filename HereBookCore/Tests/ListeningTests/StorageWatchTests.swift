import Foundation
import ListeningShared
import ListeningTestSupport
import Synchronization
import Testing
@testable import Listening

/// `StorageWatch` on its own, over scripted observations and a manual clock: an observation
/// that ends is subscribed to again after a pause that doubles while it keeps failing,
/// nothing is handed on twice, the state says when a read failed, and a reader that stops
/// ends it all.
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

    @Test func anEndedObservationIsTakenUpAgainAfterADoublingPause() async {
        let clock = ManualListeningClock(start: 0)
        let watch = StorageWatch(clock: clock)
        // Eight failed reads in a row, one value and a failure, then the value again and a
        // new one.
        let observation = ScriptedObservation(Array(repeating: [], count: 8) + [[1], [1, 2]])
        let seen = Mutex<[Int]>([])
        let reader = Task {
            for await value in watch.lasting(observation.subscribe) {
                seen.withLock { $0.append(value) }
            }
        }
        var deadlines: [TimeInterval] = []
        for _ in 0..<9 {
            await clock.waitForSleepers(1)
            guard let deadline = clock.nextDeadline else { break }
            deadlines.append(deadline)
            clock.advance(to: deadline)
        }
        for _ in 0..<1_000 where seen.withLock({ $0 }) != [1, 2] { await Task.yield() }

        #expect(zip(deadlines, [0] + deadlines).map { $0 - $1 } == [1, 2, 4, 8, 16, 32, 60, 60, 1])
        #expect(observation.subscriptions == 10)
        // The first value of the last subscription was handed on already.
        #expect(seen.withLock { $0 } == [1, 2])
        reader.cancel()
        await reader.value
    }

    @Test func theStateSaysWhileAnObservationCannotRead() async {
        let clock = ManualListeningClock(start: 0)
        let watch = StorageWatch(clock: clock)
        #expect(await Self.state(of: watch) == .readable)
        let observation = ScriptedObservation([[], [5]])
        let seen = Mutex<[Int]>([])
        let reader = Task {
            for await value in watch.lasting(observation.subscribe) {
                seen.withLock { $0.append(value) }
            }
        }
        await clock.waitForSleepers(1)
        #expect(await Self.state(of: watch) == .unreadable)
        clock.advance(by: StorageWatch.firstPause)
        for _ in 0..<1_000 where seen.withLock({ $0 }).isEmpty { await Task.yield() }
        #expect(seen.withLock { $0 } == [5])
        #expect(await Self.state(of: watch) == .readable)
        reader.cancel()
        await reader.value
    }

    /// A reader that stops ends the subscription it reads, and one waiting to subscribe
    /// again subscribes no more.
    @Test func aReaderThatStopsEndsItAll() async {
        let clock = ManualListeningClock(start: 0)
        let watch = StorageWatch(clock: clock)
        let open = ScriptedObservation([[1]])
        let reader = Task {
            for await _ in watch.lasting(open.subscribe) { return }
        }
        await reader.value
        for _ in 0..<1_000 where open.endedByReader == 0 { await Task.yield() }
        #expect(open.endedByReader == 1)

        let failing = ScriptedObservation([[], []])
        let waiting = Task {
            for await _ in watch.lasting(failing.subscribe) {}
        }
        await clock.waitForSleepers(1)
        waiting.cancel()
        await waiting.value
        for _ in 0..<1_000 where clock.sleeperCount > 0 { await Task.yield() }
        #expect(clock.sleeperCount == 0)
        clock.advance(by: StorageWatch.longestPause)
        for _ in 0..<100 { await Task.yield() }
        #expect(failing.subscriptions == 1)
        #expect(await Self.state(of: watch) == .readable)
    }

    /// What a new reader of `states()` gets first: the state now.
    static func state(of watch: StorageWatch) async -> StorageState? {
        var states = watch.states().makeAsyncIterator()
        return await states.next()
    }
}
