import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import ListeningTestSupport
import Synchronization
import Testing
import TTSConfig
@testable import ListeningScheduler

/// The book read through `base`, with chapter reads held while `holds` is set: a planning
/// pass suspended in the middle of loading its chapters.
final class HeldBookText: BookTextSource {
    private struct State {
        var holds = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var watchers: [CheckedContinuation<Void, Never>] = []
    }

    let base: InMemoryBookText
    /// The chapter is read before the read is held, not after: what comes back at `release`
    /// is the chapter as it was when it was asked for.
    let readsBeforeHolding: Bool
    private let state = Mutex(State())

    init(_ base: InMemoryBookText, readsBeforeHolding: Bool = false) {
        self.base = base
        self.readsBeforeHolding = readsBeforeHolding
    }

    /// Holds every chapter read from now on, until `release`.
    func hold() {
        state.withLock { $0.holds = true }
    }

    func release() {
        let waiting = state.withLock { state in
            state.holds = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    /// Reads waiting for `release`.
    var held: Int { state.withLock { $0.waiting.count } }

    /// Returns once a read waits for `release`.
    func waitForHeldRead() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = state.withLock { state in
                guard state.waiting.isEmpty else { return true }
                state.watchers.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func outline(bookID: String) async throws(BookTextError) -> BookOutline {
        try await base.outline(bookID: bookID)
    }

    func chapter(bookID: String, index: Int) async throws(BookTextError) -> PreparedChapter {
        let early: PreparedChapter? = readsBeforeHolding ? try await base.chapter(bookID: bookID, index: index) : nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let (resumeNow, watchers) = state.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
                guard state.holds else { return (true, []) }
                state.waiting.append(continuation)
                defer { state.watchers = [] }
                return (false, state.watchers)
            }
            if resumeNow { continuation.resume() }
            for watcher in watchers { watcher.resume() }
        }
        if let early { return early }
        return try await base.chapter(bookID: bookID, index: index)
    }

    func changes() async -> AsyncStream<BookTextChange> {
        await base.changes()
    }
}

/// A speed change that lands while a planning pass waits for a chapter to load: the chapters
/// it loaded hold the old speed's audio, so the pass must not plan on them with the new
/// speed's voice (a verifier's crash: `ChapterView.excluded(forVoiceAt:)` out of range); the
/// next round loads them again and buys at the new speed.
@Suite struct SpeedChangeWhileLoadingTests {
    @Test func aSpeedChangeWhileAChapterLoadsIsPlannedOnTheChapterLoadedAgain() async throws {
        let held = Mutex<HeldBookText?>(nil)
        let harness = try SchedulerHarness(bookText: { text in
            let wrapped = HeldBookText(text)
            held.withLock { $0 = wrapped }
            return wrapped
        })
        defer { harness.removeFiles() }
        let text = try #require(held.withLock { $0 })
        await harness.start()

        text.hold()
        let first = Task {
            await harness.scheduler.update(ListeningDemand(
                bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0),
                activity: .playing, rate: 1, seekGeneration: 1))
        }
        // The pass Play started waits in the chapter read.
        for _ in 0..<10_000 where text.held == 0 { await Task.yield() }
        #expect(text.held > 0)

        await harness.scheduler.update(ListeningDemand(
            bookID: TestBook.id, playhead: SentencePosition(chapterIndex: 0, sentenceIndex: 0),
            activity: .playing, rate: 2, seekGeneration: 1, ramp: .retune(anchor: SentencePosition(chapterIndex: 0, sentenceIndex: 0))))
        text.release()
        await first.value
        await harness.settle()

        let request = try #require(harness.requests.last?.request)
        #expect(request.config.serverRate == Configs.atRate(2, Configs.azureA).serverRate)
        #expect(harness.requests.allSatisfy { $0.request.config.serverRate == request.config.serverRate })
    }
}
