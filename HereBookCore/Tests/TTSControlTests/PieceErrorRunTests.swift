import CoreModel
import Foundation
import Testing
@testable import TTSControl

// Owner, 2026-12-08: a server voice that has worked and then answers about three pieces in
// a row with an unexpected answer (an undocumented status, or a 200 whose body is not
// audio) is a "Voice settings error" (`configError`), and playback moves to the next
// server voice. Fewer stay piece errors (asked once more, then the on-device voice reads).

@Suite struct PieceErrorRun {
    /// The third piece error in a row, of any kind, is a `configError`; the two before it
    /// are piece errors that leave the voice in use.
    @Test func theThirdPieceErrorInARowIsAConfigError() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for result in [TextResult.http(404), .invalidAudio] {
            let started = try #require(h.begin())
            let settlement = try #require(h.finish(started.token, result))
            #expect(settlement.followUp == .retryOnceThenOnDeviceVoice)
            #expect(h.state() == .healthy)
            #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        }
        let third = try #require(h.begin())
        let settlement = try #require(h.finish(third.token, .http(301)))
        // The range goes on through the gate, now to the next server voice.
        #expect(settlement.followUp == .requestAgainThroughGate)
        #expect(h.state() == .configError)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))
        #expect(h.action() == .sendNothing(.waitingForUser, wakeAt: nil))
    }

    /// A success in between starts the count over.
    @Test func aSuccessResetsTheCount() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for _ in 0..<2 { try #require(h.send("a", .http(404)) != nil) }
        try #require(h.send("a", .complete()) != nil)
        for _ in 0..<2 { try #require(h.send("a", .http(404)) != nil) }
        #expect(h.state() == .healthy)
        #expect(h.gate.health(for: "a")?.pieceErrorsInARow == 2)
        try #require(h.send("a", .http(404)) != nil)
        #expect(h.state() == .configError)
    }

    /// Network trouble (a request never sent, a loss, a failed check, a 5xx) is not
    /// counted, and it does not reset the count either: only a success does.
    @Test func networkTroubleIsNotCounted() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for _ in 0..<2 { try #require(h.send("a", .http(404)) != nil) }
        let troubles: [TextResult] = [.neverSent(.connection), .notFullySent, .possiblySent(), .dropped(deliveredCharacters: 0), .http(503)]
        for trouble in troubles {
            h.advance(3600)
            #expect(h.check("a", .noAnswer))
            h.advance(3600)
            try #require(h.send("a", trouble) != nil)
            #expect(h.gate.health(for: "a")?.state == .healthy)
            #expect(h.gate.health(for: "a")?.pieceErrorsInARow == 2)
            #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        }
        h.advance(3600)
        try #require(h.send("a", .http(404)) != nil)
        #expect(h.gate.health(for: "a")?.state == .configError)
    }

    /// A 400 or 415 is still the voice's settings at the first one, with no piece error
    /// before it, and after one or two.
    @Test(arguments: [400, 415], [0, 1, 2])
    func a400Or415IsStillImmediate(status: Int, pieceErrorsBefore: Int) throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for _ in 0..<pieceErrorsBefore { try #require(h.send("a", .http(404)) != nil) }
        #expect(h.state() == .healthy)
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .http(status)))
        #expect(settlement.followUp == .requestAgainThroughGate)
        #expect(h.state() == .configError)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))
    }

    /// A piece already in flight when the third piece error arrived does not undo it when
    /// it completes (as after a 400): its audio is kept, the voice stays out. The retry
    /// tap's probe counts as any success.
    @Test func aSuccessStartedBeforeTheThirdDoesNotUndoIt() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for _ in 0..<2 { try #require(h.send("a", .invalidAudio) != nil) }
        let third = try #require(h.begin())
        let alongside = try #require(h.begin())
        h.finish(third.token, .http(404))
        #expect(h.state() == .configError)
        let settlement = try #require(h.finish(alongside.token, .complete()))
        #expect(settlement.followUp == .stored)
        #expect(h.state() == .configError)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))

        h.advance(30)
        h.gate.userRetry(now: h.now)
        h.check()
        let probe = try #require(h.begin())
        h.finish(probe.token, .complete())
        #expect(h.state() == .healthy)
        #expect(h.gate.health(for: "a")?.pieceErrorsInARow == 0)
    }

    /// An edit of the config starts the count over.
    @Test func anEditResetsTheCount() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        for _ in 0..<2 { try #require(h.send("a", .http(404)) != nil) }
        h.gate.register("a", host: GateHarness.host, hasSucceededBefore: true, credentialsChanged: true)
        #expect(h.gate.health(for: "a")?.pieceErrorsInARow == 0)
    }
}

@Suite struct PieceErrorCount {
    @Test func countsToThreeAndResetsOnSuccess() {
        var health = ProviderHealth(hasSucceededBefore: true)
        let firstRun = [health.recordPieceError(), health.recordPieceError()]
        #expect(firstRun == [false, false])
        #expect(health.state == .healthy)
        health.recordSuccess(now: 10)
        #expect(health.pieceErrorsInARow == 0)
        let secondRun = [health.recordPieceError(), health.recordPieceError(), health.recordPieceError()]
        #expect(secondRun == [false, false, true])
        #expect(health.state == .configError)
        #expect(health.probeSchedule(now: 20, bufferedSeconds: 0) == .waitForUser)
    }

    /// A 429 neither counts nor resets the run; its own behavior is unchanged.
    @Test func a429DoesNotTouchTheCount() {
        var health = ProviderHealth(hasSucceededBefore: true)
        health.recordPieceError()
        health.recordPieceError()
        health.recordRateLimited(retryAfter: nil, now: 0)
        #expect(health.pieceErrorsInARow == 2)
        guard case .rateLimited(_, let consecutive) = health.state else {
            Issue.record("a 429 is no longer rate limiting")
            return
        }
        #expect(consecutive == 1)
    }
}
