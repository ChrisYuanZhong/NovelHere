import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Testing
@testable import NovelHere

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
    /// finishes afterward (a slow play still starts).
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

/// The diagnostics log's line for an intent's outcome (requests-9).
struct IntentDiagnosticLineTests {
    @Test func eachOutcomeHasItsLine() {
        let done = IntentDeadline.Outcome<Int>.done(1).diagnostic(.navigate, option: .lastParagraph, milliseconds: 40, inForeground: false)
        #expect(done == IntentDiagnostic(.navigate, option: .lastParagraph, outcome: .done, milliseconds: 40))
        let overdue = IntentDeadline.Outcome<Int>.overdue.diagnostic(.continueListening, option: nil, milliseconds: 5_001, inForeground: false)
        #expect(overdue.outcome == .overdue)
        #expect(overdue.failure == nil)
        let refused = IntentDeadline.Outcome<Int>.failed(.playback(.sessionActivationFailed(code: 561_015_905)))
            .diagnostic(.playBook, option: nil, milliseconds: 300, inForeground: true)
        #expect(refused == IntentDiagnostic(
            .playBook, outcome: .failed, failure: .sessionActivationFailed, code: 561_015_905, milliseconds: 300,
            inForeground: true))
        let late = IntentDeadline.Outcome<Int>.failed(.overdue).diagnostic(.seek, option: nil, milliseconds: 5_000, inForeground: false)
        #expect(late.outcome == .overdue)
    }

    @Test func eachFailureHasItsName() {
        let failures: [(IntentFailure, IntentDiagnostic.Failure, Int?)] = [
            (.launch(.fileSystem(code: 13)), .launch, nil),
            (.chapterNotFound, .chapterNotFound, nil),
            (.playback(.noBookOpen), .noBookOpen, nil),
            (.playback(.bookUnavailable(.unknownBook)), .unknownBook, nil),
            (.playback(.bookUnavailable(.chapterOutOfRange(3))), .chapterOutOfRange, nil),
            (.playback(.bookUnavailable(.textUnavailable)), .textUnavailable, nil),
            (.playback(.bookUnavailable(.storage)), .storage, nil),
            (.playback(.bookUnavailable(.resourceNotFound)), .resourceNotFound, nil),
            (.playback(.bookUnavailable(.replacementsUnfinished)), .replacementsUnfinished, nil),
            (.playback(.sessionActivationFailed(code: 7)), .sessionActivationFailed, 7),
            (.playback(.renderer(.graphUnavailable(code: 8))), .graphUnavailable, 8),
            (.playback(.renderer(.engineStartFailed(code: 9))), .engineStartFailed, 9),
            (.playback(.noVoiceAvailable), .noVoiceAvailable, nil),
            (.playback(.gaveWay), .gaveWay, nil),
        ]
        for (failure, name, code) in failures {
            let reason = failure.diagnosticReason
            #expect(reason?.0 == name)
            #expect(reason?.code == code)
        }
        #expect(IntentFailure.overdue.diagnosticReason == nil)
        #expect(Set(failures.map(\.1)) == Set(IntentDiagnostic.Failure.allCases))
    }

    /// A command that waited for its chapter and gave way to a later command of the
    /// listener's (a Stop tapped in the app while Siri's play still waited) is no failure:
    /// the intent ends as done and says nothing. Every other failure is still thrown.
    @Test func anIntentWhoseCommandGaveWayEndsQuietly() async throws {
        let gaveWay = try await IntentFailure.quietlyIfGaveWay { () async throws -> Int in
            throw IntentFailure.playback(.gaveWay)
        }
        #expect(gaveWay == nil)
        let done = try await IntentFailure.quietlyIfGaveWay { 7 }
        #expect(done == 7)
        await #expect(throws: IntentFailure.playback(.bookUnavailable(.replacementsUnfinished))) {
            _ = try await IntentFailure.quietlyIfGaveWay { () async throws -> Int in
                throw IntentFailure.playback(.bookUnavailable(.replacementsUnfinished))
            }
        }
        await #expect(throws: IntentFailure.overdue) {
            _ = try await IntentFailure.quietlyIfGaveWay { () async throws -> Int in throw IntentFailure.overdue }
        }
    }
}
