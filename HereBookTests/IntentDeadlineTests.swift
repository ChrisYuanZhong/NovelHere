import ListeningCoordinator
import Testing
@testable import HereBook

/// PLAN 8's 5 s deadline (`IntentDeadline`), with the expiry under the test's control.
@MainActor
struct IntentDeadlineTests {
    @Test func workThatFinishesFirstGivesItsValue() async {
        let expiry = Gate()
        let outcome = await IntentDeadline.run(expiry: { await expiry.wait() }) { () async throws(IntentFailure) -> Int in 7 }
        guard case .done(7) = outcome else {
            Issue.record("expected .done(7), got \(outcome)")
            return
        }
        expiry.open()
    }

    @Test func aFailureIsReportedAsItIs() async {
        let expiry = Gate()
        let outcome = await IntentDeadline.run(expiry: { await expiry.wait() }) { () async throws(IntentFailure) -> Int in
            throw .playback(.noBookOpen)
        }
        guard case .failed(.playback(.noBookOpen)) = outcome else {
            Issue.record("expected the failure, got \(outcome)")
            return
        }
        #expect(throws: IntentFailure.playback(.noBookOpen)) { try outcome.value() }
        expiry.open()
    }

    /// The deadline wins over work that hangs, and the work is not cut short: it still
    /// finishes afterwards (a slow play still starts).
    @Test func theDeadlineReportsOverdueAndLetsTheWorkFinish() async {
        let work = Gate()
        var finished = false
        let outcome = await IntentDeadline.run(expiry: {}) { () async throws(IntentFailure) -> Int in
            await work.wait()
            finished = true
            return 1
        }
        guard case .overdue = outcome else {
            Issue.record("expected .overdue, got \(outcome)")
            return
        }
        #expect(throws: IntentFailure.overdue) { try outcome.value() }
        #expect(!finished)
        work.open()
        await work.settle()
        #expect(finished)
    }

    @Test func theDeadlineIsFiveSeconds() {
        #expect(IntentDeadline.duration == .seconds(5))
    }
}

/// Suspends waiters until `open()`; the test decides when an expiry or a piece of work ends.
@MainActor
final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }

    /// Lets the tasks resumed by `open()` run to their end.
    func settle() async {
        for _ in 0..<10 { await Task.yield() }
    }
}
