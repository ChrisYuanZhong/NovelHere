import CoreModel
import Foundation
import Testing
@testable import TTSControl

// One test (or a few) per finding of the three reviews of the draft-6 retry code: quota,
// return to the cloud voice, conformance with PLAN 6.7. Each states what the plan asks for
// and failed on the code that was reviewed.

extension GateHarness {
    /// Takes every action the gate offers until `end`: checks are answered with `check`,
    /// text requests take `latency(characters)` and end with `text`. Returns the start
    /// time and size of every text request.
    @discardableResult
    func drive(
        until end: TimeInterval, _ config: String = "a", check: CheckResult = .ok,
        idleStep: TimeInterval = 1,
        latency: (Int) -> TimeInterval = { 0.5 + 0.01 * Double($0) },
        text: (TextPermit<String>) -> TextResult
    ) -> [(time: TimeInterval, characters: Int)] {
        var sent: [(time: TimeInterval, characters: Int)] = []
        while now < end {
            switch action(config) {
            case .runReachabilityCheck(let permit):
                guard let token = beginCheck(permit) else { advance(idleStep); continue }
                checkTimes.append(now)
                finishCheck(token, check)
            case .sendText(let permit):
                guard let token = beginText(permit, characters: permit.maxCharacters, counted: counted(permit.maxCharacters)) else {
                    advance(idleStep)
                    continue
                }
                sent.append((now, permit.maxCharacters))
                textTimes.append(now)
                advance(latency(permit.maxCharacters))
                finish(token, text(permit))
            case .sendNothing(_, let wake):
                if let wake, wake > now { advance(to: min(wake, end)) } else { advance(idleStep) }
            }
        }
        return sent
    }
}

@Suite struct LowerConfigFindings {
    /// PLAN 6.7: the lower config buys at most ~2 minutes ahead; PLAN 9: jobs pause on rate
    /// limiting; PLAN 5.4: fallback is not a way to multiply quota.
    @Test func aBufferingJobWaitsOnTheLowerConfigWhileTheHigherIsOnlyRateLimited() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp("a")
        h.warmUp("b")
        h.send("a", .http(429))
        #expect(h.gate.lowerConfigCap(for: "b") != nil)
        // Playing from "b" with its 2 minutes full; a whole-chapter job exists.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 120, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
        #expect(h.action("b", .buffering) == .sendNothing(.downloadsPaused, wakeAt: nil))
        var sent = 0
        for _ in 0..<60 {
            if let started = h.begin("b", .buffering) {
                sent += 1
                h.finish(started.token, .complete())
            }
            h.advance(1)
        }
        #expect(sent == 0)

        // Playback's own permit on "b" says the same to the planner.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30)
        h.check("b")
        let permit = try #require(h.action("b").textPermit)
        #expect(permit.planningCaps.maxAheadSeconds == 120)
        #expect(permit.planningCaps.allowsDownloads == false)
    }
}

@Suite struct StaleAnswerFindings {
    /// Rule 4: "after losing a piece of size S ... the next piece is <= 80". A request that
    /// was sent before the loss and completes after it is not "the first successful text
    /// request after degraded".
    @Test func aRequestSentBeforeALossThatCompletesAfterItDoesNotSkipTheSmallPiece() throws {
        let h = GateHarness()
        h.warmUp()
        let a = try #require(h.begin())
        let b = try #require(h.begin())
        #expect(a.permit.maxCharacters == 700 && b.permit.maxCharacters == 700)
        h.advance(2)
        h.finish(a.token, .possiblySent())
        #expect(h.state() == .degraded)
        h.advance(1)
        let settlement = try #require(h.finish(b.token, .complete()))
        // The audio is stored and counted as received all the same.
        #expect(settlement.followUp == .stored)
        #expect(settlement.usage.received == counted(700))
        #expect(h.state() == .degraded)
        #expect(h.check())
        let next = try #require(h.action().textPermit)
        #expect(next.maxCharacters <= 80)
        #expect(next.planningCaps.sizeCeiling == 350)
    }

    /// The same for `serverTrouble`: the older request's completion does not clear the
    /// spacing after the 5xx.
    @Test func aRequestSentBeforeA5xxThatCompletesAfterItKeepsTheSpacing() throws {
        let h = GateHarness()
        h.warmUp()
        let a = try #require(h.begin())
        let b = try #require(h.begin())
        h.advance(1)
        h.finish(a.token, .http(503))
        let failedAt = h.now
        #expect(h.state() == .serverTrouble)
        h.advance(1)
        h.finish(b.token, .complete())
        #expect(h.state() == .serverTrouble)
        #expect(h.action() == .sendNothing(.serverBackoff, wakeAt: failedAt + 15))
    }

    /// Rule 6: strict mode's 5 minutes run from each loss; only a clean success of a
    /// request sent after that loss ends them.
    @Test func anOlderRequestsCompletionDoesNotCancelStrictModesGap() throws {
        let h = GateHarness()
        h.userSize = 1000
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 1000, counted: 1_495)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.state() == .healthy)
        let a = try #require(h.begin())
        let b = try #require(h.begin())
        let c = try #require(h.begin())
        h.advance(2)
        h.finish(a.token, .possiblySent())
        h.finish(c.token, .possiblySent())
        let lossAt = h.now
        #expect(h.gate.governor.mode(now: h.now) == .strict)
        h.advance(1)
        h.finish(b.token, .complete())
        #expect(h.action() == .sendNothing(.governor, wakeAt: lossAt + 300))
    }

    /// Rule 2c: a check is owed after a resume from suspension. A check begun before the
    /// suspension does not pay it, even when its answer is processed afterward.
    @Test func aCheckBegunBeforeSuspensionDoesNotSatisfyTheCheckOwedAfterResume() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(120)
        let permit = try #require(h.action().checkPermit)
        let token = try #require(h.beginCheck(permit))
        h.advance(6 * 3600)
        h.gate.resumedFromSuspension(now: h.now)
        #expect(h.action().hold == .checkInFlight)
        #expect(h.finishCheck(token, .ok) != nil)
        #expect(h.action().textPermit == nil)
        #expect(h.action().checkPermit != nil)
        // The check that is run after the resume does.
        #expect(h.check())
        #expect(h.action().textPermit != nil)
    }

    /// Rule 2: the check and the text after it run on the same new session. A check begun
    /// on the old network proves nothing about the new one.
    @Test func aCheckBegunOnTheOldNetworkDoesNotSatisfyTheCheckOwedOnTheNewOne() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(120)
        let permit = try #require(h.action().checkPermit)
        let token = try #require(h.beginCheck(permit))
        h.advance(0.05)
        h.pathChanged(.cellular)
        h.advance(0.05)
        #expect(h.finishCheck(token, .ok) != nil)
        #expect(h.action().textPermit == nil)
        let fresh = try #require(h.action().checkPermit)
        #expect(fresh.session != token.session)
        // A failed answer of the old check says nothing about the new network either.
        let other = GateHarness()
        other.warmUp()
        other.advance(120)
        let oldPermit = try #require(other.action().checkPermit)
        let old = try #require(other.beginCheck(oldPermit))
        other.pathChanged(.cellular)
        other.finishCheck(old, .noAnswer)
        #expect(other.state() == .healthy)
        #expect(other.action().checkPermit != nil)
    }
}

@Suite struct OldSessionFindings {
    /// Rule 2b: "no byte has arrived from the host in the last 10 s". A byte proves the
    /// session it arrived on. After a change of network, bytes that came (or still come)
    /// over the old one do not stand in for a check on the new one. Found by
    /// `RetryInvariantFuzz` (4 of 300 seeds before the fix).
    @Test func bytesOnTheOldSessionDoNotStandInForACheck() throws {
        let h = GateHarness()
        h.warmUp()                                         // bytes at t = 0, on Wi-Fi
        let old = try #require(h.begin())
        h.advance(1)
        h.pathChanged(.cellular)                           // a new session, a check owed
        #expect(h.check())
        #expect(h.action().textPermit != nil)              // for the check's 5 s
        h.advance(6)
        // The bytes of t = 0 are under 10 s old, but they belong to the Wi-Fi session.
        #expect(h.action().checkPermit != nil)
        // The Wi-Fi response is still arriving and then completes: the same.
        h.gate.noteBytesReceived(old.token, now: h.now)
        #expect(h.action().checkPermit != nil)
        h.finish(old.token, .complete())
        #expect(h.action().checkPermit != nil)
        // Bytes on the new session count as before.
        #expect(h.send() == 700)
        h.advance(9)
        #expect(h.action().textPermit != nil)
    }
}

@Suite struct UnknownPathFindings {
    /// `NetworkPath.unknown` "proves nothing: a reachability check comes first", and a
    /// network change first seen through a re-created monitor is still a network change.
    @Test func aNetworkChangeSeenThroughUnknownOwesACheckOnANewSession() throws {
        let h = GateHarness()
        h.warmUp()
        let before = try #require(h.action().textPermit)
        h.advance(2)
        h.pathChanged(.unknown)
        // Not reported yet: nothing is known, so a check comes first.
        #expect(h.action().checkPermit != nil)
        h.pathChanged(.cellular)
        let check = try #require(h.action().checkPermit)
        #expect(check.session != before.session)
    }

    /// The same network after a re-created monitor: a check, on the same session.
    @Test func theSameNetworkSeenThroughUnknownOwesACheckOnly() throws {
        let h = GateHarness()
        h.warmUp()
        let before = try #require(h.action().textPermit)
        h.advance(2)
        h.pathChanged(.unknown)
        h.pathChanged(.wifi)
        let check = try #require(h.action().checkPermit)
        #expect(check.session == before.session)
        #expect(h.check())
        #expect(h.action().textPermit?.maxCharacters == 700)
        #expect(h.state() == .healthy)
    }

    /// Inside a loss gap the change grants the early attempt, as the direct change does.
    @Test func aNetworkChangeSeenThroughUnknownGrantsTheEarlyAttempt() {
        func gapThenChange(_ steps: [NetworkPath]) -> GateAction<String> {
            let h = GateHarness()
            h.startDegraded()
            _ = h.loseSmallPieces(5)
            h.advance(100)
            for step in steps { h.pathChanged(step) }
            return h.action()
        }
        #expect(gapThenChange([.cellular]).checkPermit != nil)
        #expect(gapThenChange([.unknown, .cellular]).checkPermit != nil)
        // The same network again is not one of rule 4's events.
        #expect(gapThenChange([.unknown, .wifi]).hold == .lossBackoff)
    }
}

@Suite struct EarlyAttemptFindings {
    /// Rule 4: "one early attempt, at most once per 60 s" - between attempts, not grants.
    @Test func twoEarlyAttemptsAreSixtySecondsApart() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(5) == [15, 60, 300, 900, 1800])
        let fifthLoss = h.now
        h.advance(5)
        h.gate.playbackCommand(now: h.now)                 // grant 1
        #expect(h.check("a", .noAnswer))                   // the link is down: nothing is sent
        h.advance(600)
        h.gate.foreground(now: h.now)                      // grant 2, ten minutes later
        #expect(h.check())
        let first = try #require(h.begin())
        let firstAt = h.now
        #expect(firstAt < fifthLoss + 1800)                // inside the gap: an early attempt
        h.finish(first.token, .possiblySent())
        h.advance(1)
        h.gate.userRetry(now: h.now)                       // one second after the attempt
        #expect(h.action().hold == .lossBackoff)
        #expect(h.begin() == nil)
        h.advance(60)
        h.gate.userRetry(now: h.now)
        #expect(h.check())
        #expect(h.begin() != nil)
    }

    /// Rule 2: "if rule 4 forbids one, checks stop and exactly one check is scheduled for
    /// the moment the gate opens"; rule 4: "passed checks do not shorten it". An early
    /// attempt whose check fails is over.
    @Test func anEarlyAttemptWhoseCheckFailsIsOver() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(1)
        _ = h.send("a", .possiblySent())                   // 700 lost: ceiling, no gap
        #expect(h.loseSmallPieces(4) == [15, 60, 300, 900])
        let gateOpens = try #require(h.action().wakeAt)
        h.advance(10)
        h.gate.playbackCommand(now: h.now, startsPlayback: false)
        #expect(h.check("a", .noAnswer))                   // the early attempt's check fails
        // The gap stands: no check, no text, one wake time.
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: gateOpens))
        let checksBefore = h.checkTimes.count
        let sent = h.drive(until: gateOpens - 1) { _ in .complete() }
        #expect(sent.isEmpty)
        #expect(h.checkTimes.count == checksBefore)
        // At the moment the gate opens: one check, then the piece.
        h.advance(to: gateOpens)
        #expect(h.check())
        #expect(h.begin() != nil)
    }

    /// Rule 4: "One early attempt (the ladder position is kept)". A lost early attempt
    /// neither steps the ladder nor shortens the wait.
    @Test func aLostEarlyAttemptKeepsTheLadderPosition() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        h.warmUp()
        h.advance(60)
        _ = h.send("a", .possiblySent())
        #expect(h.loseSmallPieces(4) == [15, 60, 300, 900])
        let fourthLoss = h.now
        h.advance(800)
        h.gate.playbackCommand(now: h.now)
        #expect(h.send("a", .possiblySent()) != nil)       // the early attempt is lost
        // Still level 4: 900 s from this loss, not 1,800, and never sooner than before.
        // (With the on-device voice standing in the gate asks for free checks inside the
        // gap, decision 80, so the gap is read from the link's memory.)
        #expect(h.lossGapEnd() == h.now + 900)
        #expect(h.now + 900 >= fourthLoss + 900)
        // The next loss at the gate is the fifth of the ladder.
        h.advance(900)
        #expect(h.send("a", .possiblySent()) != nil)
        #expect(h.lossGapEnd() == h.now + 1800)
    }

    /// Rule 4: "It steps back one level per clean success"; rule 6: "a link that has become
    /// good is not held back". A clean early attempt cut to the last delivered size opens
    /// the gap; only the level waits for a full small piece.
    @Test func aCleanEarlyAttemptCutToTheLastDeliveredSizeOpensTheGap() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        h.warmUp()
        h.advance(60)
        _ = h.send("a", .possiblySent())
        for step in 0..<5 {
            if let end = h.lossGapEnd(), end > h.now { h.advance(to: end) }
            _ = h.send("a", step == 4 ? .dropped(deliveredCharacters: 40) : .possiblySent())
        }
        let lossAt = h.now
        #expect(h.lossGapEnd() == lossAt + 1800)
        h.advance(100)
        h.gate.userRetry(now: h.now)
        #expect(h.check())
        let started = try #require(h.begin())
        #expect(started.permit.maxCharacters == 40)
        h.advance(1)
        h.finish(started.token, .complete())
        #expect(h.action().hold != .lossBackoff)
        // The next piece is the small one. Lost, it is still the top of the ladder: a
        // piece under 80 characters has not stepped it back.
        h.check()
        let next = try #require(h.begin())
        #expect(next.permit.maxCharacters == 80)
        h.finish(next.token, .possiblySent())
        #expect(h.lossGapEnd() == h.now + 1800)
    }
}

@Suite struct SmallPieceFindings {
    /// Rule 3: "no larger than what the last response actually delivered". A response that
    /// delivered nothing leaves one sentence.
    @Test func afterAResponseThatDeliveredNothingThePlannerIsToldOneSentence() throws {
        let h = GateHarness()
        h.warmUp()
        h.send("a", .possiblySent())                       // nothing at all came back
        h.check()
        let first = try #require(h.action().textPermit)
        #expect(first.planningCaps.lastDeliveredCharacters == 0)
        #expect(first.planningCaps.pieceLimit(700) == 1)   // one sentence
        let started = try #require(h.begin())
        h.finish(started.token, .dropped(deliveredCharacters: 0))
        if let wake = h.action().wakeAt { h.advance(to: wake) }
        h.check()
        let second = try #require(h.action().textPermit)
        #expect(second.planningCaps.lastDeliveredCharacters == 0)
        // A clean success forgets it: the small piece follows.
        let third = try #require(h.begin())
        h.finish(third.token, .complete())
        h.check()
        #expect(h.action().textPermit?.maxCharacters == 80)
        #expect(h.action().textPermit?.planningCaps.lastDeliveredCharacters == nil)
    }

    /// The size limits of rules 3, 4 and 6 are the gate's: a piece far over the permit's
    /// cap is refused. (One sentence may be longer than the cap; the splitter's longest
    /// sentence is 150 characters.)
    @Test func aPieceFarOverThePermitsCapIsRefused() throws {
        let h = GateHarness()
        h.startDegraded()
        h.check()
        let permit = try #require(h.action().textPermit)
        #expect(permit.maxCharacters == 80)
        #expect(h.beginText(permit, characters: 700, counted: 720) == nil)
        #expect(h.beginText(permit, characters: 151, counted: 171) == nil)
        #expect(h.gate.textsInFlight.isEmpty)
        // The refusal changed nothing: the permit is still good for a piece that fits.
        #expect(h.beginText(permit, characters: 150, counted: 170) != nil)

        // At the user's size the cap is the limit.
        let healthy = GateHarness()
        healthy.warmUp()
        let full = try #require(healthy.action().textPermit)
        #expect(healthy.beginText(full, characters: 701, counted: 721) == nil)
        #expect(healthy.beginText(full, characters: 700, counted: 720) != nil)
    }

    /// Rule 4: "a loss at the smallest size" is about the piece that was sent. A 60-character
    /// first piece lost under a full-size permit opens the 15 s gap.
    @Test func aSmallPieceLostUnderAFullSizePermitOpensTheGap() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(1)
        let permit = try #require(h.action().textPermit)
        #expect(permit.maxCharacters == 700)
        let token = try #require(h.beginText(permit, characters: 60, counted: counted(60)))
        h.advance(10)
        h.finish(token, .possiblySent())
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: h.now + 15))
    }
}

@Suite struct CeilingHoldFindings {
    /// Rule 4 says "the ceiling is max(80, S/2) for 10 minutes" and "the ceiling rises one
    /// step per three clean successes at it". After a first loss the ceiling rises. When
    /// the size it rose to is lost again, the link carries the small sizes and cuts the
    /// larger ones: the ceiling then stays for its 10 minutes.
    @Test func aCeilingThatWasLoweredAgainAboveTheLastOneStaysForTenMinutes() throws {
        let h = GateHarness()
        h.warmUp()
        #expect(h.send("a", .possiblySent()) == 700)       // ceiling 350
        #expect(h.send() == 1)
        #expect(h.send() == 80)
        // 150 is lost: not above the ceiling the last loss set, so nothing is held yet.
        #expect(h.send("a", .possiblySent()) == 150)
        var sizes: [Int] = []
        for _ in 0..<4 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 80, 80])                  // three clean at the ceiling of 80
        // The ceiling rose to 150, and 150 is lost again: above the last ceiling.
        #expect(h.send("a", .possiblySent()) == 150)
        let heldFrom = h.now
        sizes = []
        for _ in 0..<12 {
            sizes.append(h.send() ?? -1)
            h.advance(45)
        }
        #expect(sizes == [1] + Array(repeating: 80, count: 11))
        #expect(h.action().textPermit?.planningCaps.sizeCeiling == 80 || h.action().checkPermit != nil)
        // After its 10 minutes the larger size gets one try; lost, the hold starts again.
        h.advance(to: heldFrom + 600)
        #expect(h.send("a", .possiblySent()) == 150)
        sizes = []
        for _ in 0..<6 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 80, 80, 80, 80])
    }

    /// A link that has become good is not held: when the larger size goes through, the
    /// ladder goes on to the user's size.
    @Test func theHoldEndsWithTheLadderWhenTheLinkIsGoodAgain() {
        let h = GateHarness()
        h.warmUp()
        h.send("a", .possiblySent())
        h.send(); h.send()
        h.send("a", .possiblySent())                       // 150 lost
        for _ in 0..<4 { h.send() }
        #expect(h.send("a", .possiblySent()) == 150)       // lost again: held
        h.advance(600)
        var sizes: [Int] = []
        for _ in 0..<6 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 150, 300, 600, 700])
        #expect(h.state() == .healthy)
        // Healthy again: the next loss is a first loss, and its ceiling rises as before.
        // (An hour later, so that rule 6 has forgotten the losses above.)
        h.advance(3600)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.send("a", .possiblySent()) == 700)
        sizes = []
        for _ in 0..<8 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 150, 300, 350, 350, 350, 600])
    }

    /// Two requests in flight when the link dies are one event: the second loss holds nothing.
    @Test func aRequestAlreadyInFlightAtTheFirstLossHoldsNothing() throws {
        let h = GateHarness()
        h.warmUp()
        let one = try #require(h.begin())
        let two = try #require(h.begin())
        h.finish(one.token, .possiblySent())
        h.finish(two.token, .possiblySent())
        var sizes: [Int] = []
        for _ in 0..<8 { sizes.append(h.send() ?? -1) }
        #expect(sizes == [1, 80, 150, 300, 350, 350, 350, 600])
    }

    /// The outcome on a link that carries 80 characters and loses anything larger, with
    /// requests back to back: about one loss per ten minutes instead of one every few
    /// pieces (measured before: 17 to 23 losses and 5,780 to 8,920 counted an hour).
    @Test func aLinkThatCarriesEightyButNotOneFiftyLosesAboutSixPiecesAnHour() {
        let h = GateHarness()
        h.warmUp()
        var losses: [(time: TimeInterval, counted: Int)] = []
        _ = h.drive(until: 4 * 3600, latency: { $0 > 80 ? 10 : 0.5 + 0.01 * Double($0) }) { permit in
            guard permit.maxCharacters > 80 else { return .complete() }
            losses.append((h.now, counted(permit.maxCharacters)))
            return .possiblySent()
        }
        for hour in 0..<4 {
            let inHour = losses.filter { $0.time >= Double(hour) * 3600 && $0.time < Double(hour + 1) * 3600 }
            #expect(inHour.count <= (hour == 0 ? 8 : 6), "hour \(hour + 1): \(inHour.count) losses")
            #expect(inHour.reduce(0) { $0 + $1.counted } <= (hour == 0 ? 3_900 : 2_100))
        }
        #expect(h.gate.governor.mode(now: h.now) == .normal)
    }
}

@Suite struct RestartFindings {
    /// A relaunch on a link that is still bad does not start the gap ladder over.
    @Test func aRestartKeepsTheGapLadderAndTheCeiling() throws {
        func lossesInTheNext(_ seconds: TimeInterval, _ h: GateHarness) -> (count: Int, counted: Int) {
            let end = h.now + seconds
            var count = 0, total = 0
            while h.now < end {
                h.check()
                if let started = h.begin() {
                    count += 1
                    total += h.finish(started.token, .possiblySent())?.usage.lost ?? 0
                }
                h.advance(1)
            }
            return (count, total)
        }
        // Five small losses: the gap is 1,800 s.
        let kept = GateHarness()
        kept.startDegraded()
        #expect(kept.loseSmallPieces(5).last == 1800)
        let memory = kept.gate.linkMemory(now: kept.now)
        let losses = (0..<5).map { LossAge(secondsAgo: TimeInterval($0) * 60, counted: 100) }
        #expect(lossesInTheNext(1500, kept).count == 0)

        // A new process 20 s later, with what the app persisted.
        let fresh = GateHarness()
        fresh.gate.restoreLosses(losses, now: fresh.now)
        fresh.gate.restoreLinkMemory(memory.map { $0.aged(by: 20) }, now: fresh.now)
        #expect(fresh.state() == .degraded)
        #expect(fresh.action() == .sendNothing(.lossBackoff, wakeAt: fresh.now + 1780))
        #expect(lossesInTheNext(1500, fresh).count == 0)

        // Without the link memory the loss record alone still holds the first pieces to the
        // small size while the latest loss is under 10 minutes old.
        let bare = GateHarness()
        bare.gate.restoreLosses(losses, now: bare.now)
        #expect(bare.state() == .degraded)
        #expect(bare.check())
        let first = try #require(bare.begin())
        #expect(first.permit.maxCharacters <= 80)
        #expect(first.permit.planningCaps.sizeCeiling == 80)
        bare.finish(first.token, .complete())
        // Losses older than the ceiling's 10 minutes change nothing.
        let old = GateHarness()
        old.gate.restoreLosses([LossAge(secondsAgo: 700, counted: 100)], now: old.now)
        #expect(old.state() == .healthy)
    }
}

@Suite struct LinkMemoryFindings {
    /// What the app persists: plain values that age on the wall clock.
    @Test func linkMemoryAgesAndRoundTripsThroughJSON() throws {
        let h = GateHarness()
        #expect(h.gate.linkMemory(now: h.now).isEmpty)     // nothing to remember at rest
        h.startDegraded()
        #expect(h.loseSmallPieces(3) == [15, 60, 300])
        let memory = try #require(h.gate.linkMemory(now: h.now).first)
        #expect(memory == LinkMemory(
            host: GateHarness.host.host, lossLevel: 3, gateOpensInSeconds: 300, ceiling: 80, ceilingSecondsLeft: 600))
        let decoded = try JSONDecoder().decode(LinkMemory.self, from: JSONEncoder().encode(memory))
        #expect(decoded == memory)

        let later = memory.aged(by: 200)
        #expect(later.gateOpensInSeconds == 100 && later.ceiling == 80 && later.ceilingSecondsLeft == 400)
        // The gap and the ceiling run out; the ladder position does not.
        let muchLater = memory.aged(by: 3600)
        #expect(muchLater == LinkMemory(host: GateHarness.host.host, lossLevel: 3))
        #expect(memory.aged(by: -5) == memory)

        // Restored after the gap ran out: a check, one small piece, and its loss is the
        // fourth step of the ladder, not the first.
        let fresh = GateHarness()
        fresh.gate.restoreLinkMemory([muchLater], now: fresh.now)
        #expect(fresh.state() == .degraded)
        #expect(fresh.loseSmallPieces(1) == [900])
        #expect(fresh.gate.linkMemory(now: fresh.now).first?.lossLevel == 4)
        // A clean success of a small piece steps it back as always.
        fresh.advance(900)
        #expect(fresh.send() == 1)
        #expect(fresh.gate.linkMemory(now: fresh.now).first?.lossLevel == 4)
        #expect(fresh.send() == 80)
        #expect(fresh.gate.linkMemory(now: fresh.now).first?.lossLevel == 3)
    }

    /// The record is older evidence than what a host showed since launch, and it applies
    /// to hosts that are registered after it was restored.
    @Test func restoredLossesStartOnlyUnheardHostsUnproven() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 30, counted: 100)], now: h.now)
        #expect(h.state() == .healthy)
        #expect(h.action().textPermit?.maxCharacters == 700)
        // A host registered afterward has not been heard from.
        h.gate.register("b", host: HostKey("eastasia.tts.speech.microsoft.com"))
        #expect(h.state("b") == .degraded)
        #expect(h.check("b"))
        let first = try #require(h.action("b").textPermit)
        #expect(first.maxCharacters == 80 && first.planningCaps.sizeCeiling == 80)
        // Ten minutes after the loss the ceiling is gone.
        h.advance(571)
        h.check("b")
        #expect(h.action("b").textPermit?.planningCaps.sizeCeiling == nil)
        // A host registered once that loss is ten minutes old starts as any new host does.
        h.gate.register("c", host: HostKey("westeurope.tts.speech.microsoft.com"), now: h.now)
        #expect(h.state("c") == .healthy)
    }
}

@Suite struct GovernorHoldFindings {
    /// `GateAction.sendNothing`: a nil wake time means only an event can change the answer.
    /// A governor mode also ends when its losses leave the hour.
    @Test func aBufferingHoldInCarefulModeCarriesTheTimeTheModeEnds() {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 700, counted: 1750)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .careful)
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 3000, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: h.now + 2900))
        h.advance(2899)
        #expect(h.action("a", .buffering).hold == .downloadsPaused)
        h.advance(1)                                       // nothing happened; only time passed
        #expect(h.action("a", .buffering).hold != .downloadsPaused)
    }

    /// Rule 6: careful mode pauses far-ahead buffering and buffering jobs - also with
    /// nothing playing. The mode ends by itself when the losses leave the rolling hour.
    @Test func aBufferingJobWaitsInCarefulModeWithNothingPlaying() {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 700, counted: 1_750)], now: h.now)
        h.demand = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        h.purpose = .buffering
        #expect(h.action() == .sendNothing(.downloadsPaused, wakeAt: h.now + 2900))
        let sent = h.drive(until: h.now + 2899) { _ in .complete() }
        #expect(sent.isEmpty)
        #expect(h.checkTimes.count == 1)                   // the warm-up's only
        h.advance(to: h.now + 1)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        #expect(h.action().hold != .downloadsPaused)
    }

    /// The times the governor itself reports.
    @Test func theGovernorSaysWhenItsModeEndsByTheWindow() {
        var governor = WasteGovernor()
        #expect(governor.modeEndsByWindowAt(now: 0) == nil)
        governor.recordLoss(counted: 1_000, now: 0)
        governor.recordLoss(counted: 1_000, now: 100)      // 2,000: careful
        governor.recordLoss(counted: 1_500, now: 200)      // 3,500: strict
        #expect(governor.mode(now: 200) == .strict)
        // Strict ends when the sum is 3,000 or less: the first loss leaves at 3,600.
        #expect(governor.modeEndsByWindowAt(now: 200) == 3600)
        #expect(governor.mode(now: 3599) == .strict)
        #expect(governor.mode(now: 3600) == .careful)
        // Careful ends when the sum is 1,500 or less: the second leaves at 3,700.
        #expect(governor.modeEndsByWindowAt(now: 3600) == 3700)
        #expect(governor.mode(now: 3700) == .normal)
        #expect(governor.modeEndsByWindowAt(now: 3700) == nil)
    }
}

@Suite struct SlowCheckFindings {
    /// Rule 2: a slow check starts the next text "at the small-piece ladder instead of the
    /// full size". On a link whose checks are always slow and that loses nothing, the
    /// ladder still climbs to the user's size and the link is `healthy` again.
    @Test func aLinkWithSlowChecksStillReachesTheUsersSize() {
        let h = GateHarness()
        let slow = CheckResult.answered(status: 401, roundTripSeconds: 0.6)
        let sent = h.drive(until: 600, check: slow, idleStep: 0.25) { _ in .complete() }
        #expect(sent.map(\.characters).max() == 700)
        #expect(h.state() == .healthy)
        // After the ladder was climbed once, every piece is the user's size.
        let late = sent.filter { $0.time >= 300 }
        #expect(!late.isEmpty && late.allSatisfy { $0.characters == 700 })
    }

    /// The same at steady state: each request is wanted when the audio of the last one has
    /// played, so a check precedes every one of them.
    @Test func anHourOfSlowChecksCostsNoMoreRequestsThanFastOnes() {
        func requests(roundTrip: TimeInterval) -> (count: Int, largest: Int, lateSmallest: Int, state: CloudState?) {
            let h = GateHarness()
            h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 200)
            var sizes: [(TimeInterval, Int)] = []
            while h.now < 3600 {
                switch h.action() {
                case .runReachabilityCheck(let permit):
                    guard let token = h.beginCheck(permit) else { h.advance(1); continue }
                    h.advance(roundTrip)
                    h.finishCheck(token, .answered(status: 401, roundTripSeconds: roundTrip))
                case .sendText(let permit):
                    guard let token = h.beginText(permit, characters: permit.maxCharacters, counted: counted(permit.maxCharacters)) else {
                        h.advance(1)
                        continue
                    }
                    let latency = 0.5 + 0.01 * Double(permit.maxCharacters)
                    h.advance(latency)
                    h.finish(token, .complete())
                    sizes.append((h.now, permit.maxCharacters))
                    h.advance(Double(permit.maxCharacters) * 0.2 - latency)
                case .sendNothing(_, let wake):
                    if let wake, wake > h.now { h.advance(to: wake) } else { h.advance(1) }
                }
            }
            return (sizes.count, sizes.map(\.1).max() ?? 0, sizes.filter { $0.0 >= 900 }.map(\.1).min() ?? 0, h.state())
        }
        let fast = requests(roundTrip: 0.1)
        let slow = requests(roundTrip: 0.6)
        #expect(slow.largest == 700)
        #expect(slow.lateSmallest == 700)
        #expect(slow.state == .healthy)
        #expect(slow.count <= fast.count + 6)              // the ladder, climbed once or twice
    }

    /// "Over 500 ms" is the test while the link has no median of its own (fewer than three
    /// round trips); afterward "three times the running median" is.
    @Test func theAbsoluteThresholdAppliesUntilThereIsAMedian() {
        #expect(ReachabilityCheck.isSlow(roundTrip: 0.6, median: nil))
        #expect(!ReachabilityCheck.isSlow(roundTrip: 0.6, median: 0.55))
        #expect(!ReachabilityCheck.isSlow(roundTrip: 1.6, median: 0.55))
        #expect(ReachabilityCheck.isSlow(roundTrip: 1.7, median: 0.55))
        #expect(ReachabilityCheck.median(of: [0.6, 0.6]) == nil)
        #expect(ReachabilityCheck.median(of: [0.6, 0.5, 0.7]) == 0.6)
    }

    /// The warning itself stays: a check three times slower than the link's own median
    /// restarts the ladder of a link at full size.
    @Test func aCheckFarSlowerThanTheMedianStillRestartsTheLadder() throws {
        let h = GateHarness()
        h.warmUp()
        for _ in 0..<3 {
            h.advance(20)
            #expect(h.send() == 700)
        }
        h.advance(20)
        #expect(h.check("a", .answered(status: 401, roundTripSeconds: 0.4)))   // median 0.085
        #expect(h.state() == .recovering)
        #expect(h.action().textPermit?.maxCharacters == 80)
        // While the ladder is being climbed a slow check does not take rungs back.
        #expect(h.send() == 80)
        h.advance(20)
        #expect(h.check("a", .answered(status: 401, roundTripSeconds: 0.4)))
        #expect(h.action().textPermit?.maxCharacters == 150)
    }
}

@Suite struct ConfigEditFindings {
    /// PLAN 6.7 `authFailed`: "with a link to the config". Saving the corrected config
    /// lets it be tried again without a retry tap.
    @Test func editingARejectedConfigLetsItBeTriedAgain() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        h.check()
        let started = try #require(h.begin())
        h.finish(started.token, .http(401))
        #expect(h.state() == .authFailed)
        #expect(h.action().hold == .waitingForUser)
        // The user follows the link to the config, corrects the region and saves.
        h.gate.register("a", host: HostKey("eastasia.tts.speech.microsoft.com"))
        #expect(h.action().checkPermit != nil)
        #expect(h.gate.health(for: "a")?.hasEverSucceeded == false)

        // A corrected key on the same host: the caller says the credentials changed.
        let key = GateHarness()
        key.warmUp()
        key.send("a", .http(401))
        #expect(key.state() == .authFailed)
        key.gate.register("a", host: GateHarness.host)
        #expect(key.state() == .authFailed)                // nothing changed: nothing is retried
        key.gate.register("a", host: GateHarness.host, credentialsChanged: true)
        #expect(key.state() != .authFailed)
        #expect(key.gate.health(for: "a")?.hasEverSucceeded == true)
        // A check is owed before the corrected key is tried.
        key.advance(11)
        #expect(key.action().checkPermit != nil)
    }

    /// PLAN 6.7 `quotaSuspected`: "Never entered for a config marked S0 (no monthly quota:
    /// persistent 429 stays `rateLimited`)".
    @Test func markingAKeyS0TurnsQuotaSuspectedIntoRateLimited() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        h.warmUp()
        var rounds = 0
        var lastRejection: TimeInterval = 0
        while h.state() != .quotaSuspected, rounds < 4000 {
            rounds += 1
            if let wake = h.action().wakeAt, wake > h.now { h.advance(to: wake) }
            if h.action().checkPermit != nil { h.check() }
            if let started = h.begin() {
                h.finish(started.token, .http(429))
                lastRejection = h.now
            }
        }
        #expect(h.state() == .quotaSuspected)
        h.gate.setTier(.s0, for: "a")
        // The last step of the capacity ladder, counted from the latest 429.
        #expect(h.state() == .rateLimited(until: lastRejection + 240, consecutive: 5))
        // The other direction changes nothing.
        h.gate.setTier(.f0, for: "a")
        #expect(h.state() == .rateLimited(until: lastRejection + 240, consecutive: 5))
    }
}

@Suite struct ConfigErrorFindings {
    static let otherHost = HostKey("eastasia.tts.speech.microsoft.com")

    /// PLAN 6.7 `configError`: "a TLS failure on a config that has never succeeded". On a
    /// cold start the check comes first, so it is the check that meets the certificate.
    @Test func aCertificateFailureOnTheCheckOfAConfigThatNeverWorkedIsAConfigError() throws {
        let h = GateHarness(configs: ["a"])
        h.gate.register("b", host: Self.otherHost)
        var sawText = false
        var checks = 0
        for _ in 0..<200 {
            switch h.action() {
            case .runReachabilityCheck(let permit):
                let token = try #require(h.beginCheck(permit))
                checks += 1
                h.finishCheck(token, .certificateFailure)
            case .sendText:
                sawText = true
            case .sendNothing(_, let wake):
                if let wake, wake > h.now { h.advance(to: wake) } else { h.advance(5) }
            }
        }
        #expect(!sawText)
        #expect(h.state() == .configError)
        #expect(checks == 1)                                // nothing is retried until the user acts
        #expect(h.action().hold == .waitingForUser)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))
    }

    /// "... a TLS failure on a config that has worked before (captive portal, interception,
    /// wrong clock)" is `degraded`, and never walks the list.
    @Test func aCertificateFailureOnTheCheckOfAConfigThatHasWorkedIsDegraded() throws {
        let h = GateHarness(configs: ["a", "b"])            // the same host
        h.warmUp("a")
        h.advance(60)
        #expect(h.check("a", .certificateFailure))
        #expect(h.state("a") == .degraded)
        // "b" shares the host and has never worked: for it the same failure is a config error.
        #expect(h.state("b") == .configError)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
    }

    /// ATS or an unsupported URL refuses the check locally: a config error whatever the
    /// config's history, and nothing is learned about the link.
    @Test func aCheckRefusedByPolicyIsAConfigError() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(60)
        #expect(h.check("a", .refusedByPolicy))
        #expect(h.state() == .configError)
        #expect(ReachabilityCheck.verdict(for: .refusedByPolicy) == .failed)
        // The retry tap asks for one more try, which starts with the check again.
        h.gate.userRetry(now: h.now)
        #expect(h.action().checkPermit != nil)
    }
}

@Suite struct UnsentTextFindings {
    /// A text request that fails before it is sent costs nothing, but each round is a new
    /// attempt: it follows the failed-check schedule, which decays.
    @Test(arguments: [TextResult.neverSent(.connection), .notFullySent])
    func textThatIsNeverSentFollowsTheDecayingSchedule(result: TextResult) {
        let h = GateHarness()
        let first = h.gate.nextAction(for: "a", now: 0, demand: h.demand, userSize: 700).checkPermit?.session
        let sent = h.drive(until: 1200, latency: { _ in 0 }) { _ in result }
        let times = sent.map(\.time)
        // Every 5 s for 30 s, every 10 s until 2 min, every 30 s until 10 min, then 60 s.
        #expect(times.filter { $0 < 30 }.count <= 7)
        #expect(times.filter { $0 >= 120 && $0 < 600 }.count <= 17)
        #expect(times.filter { $0 >= 600 }.count <= 11)
        let lateGaps = zip(times.dropFirst(), times).map { $0 - $1 }.suffix(5)
        #expect(lateGaps.allSatisfy { $0 == 60 })
        // The link was already unproven: no new session for every round.
        let last = h.action().checkPermit?.session ?? h.action().textPermit?.session
        #expect(first != nil && last != nil)
        #expect((last?.rawValue ?? 0) - (first?.rawValue ?? 0) <= 1)
        #expect(h.lostNothing)
    }

    /// A trigger restarts the schedule, and a request that really was sent ends it.
    @Test func aTriggerRestartsTheUnsentSchedule() throws {
        let h = GateHarness()
        _ = h.drive(until: 665, latency: { _ in 0 }) { _ in .neverSent(.connection) }
        let wake = try #require(h.action().wakeAt)
        #expect(wake - h.now > 30)
        h.gate.foreground(now: h.now)
        #expect(h.check())
        let started = try #require(h.begin())
        h.finish(started.token, .complete())
        // Sent and answered: the next failure before sending starts at 5 s again.
        h.check()
        let next = try #require(h.begin())
        h.finish(next.token, .neverSent(.connection))
        #expect(h.action() == .sendNothing(.waitingForCheck, wakeAt: h.now + 5))
    }
}

extension GateHarness {
    var lostNothing: Bool { gate.lostInWindow(now: now) == 0 }
}

@Suite struct LedgerLaunchOrderFindings {
    /// PLAN 6.6: the loss record survives restarts and is what rule 6 reads. A request that
    /// was in flight when the app was killed is in it when the governor is restored at
    /// launch, before anything else touches the ledger.
    @Test func aRequestInFlightAtTheKillIsInTheLossesReadAtLaunch() async {
        let store = InMemoryUsageStore()
        let clock = ManualTimeSource()
        let date = ManualDate(utcDate(2026, 11, 20, 12))
        let first = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        _ = await first.reserve(billable: 1_440)           // sent; the app is killed before it ends

        let second = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        let atLaunch = await second.recentLosses()
        #expect(atLaunch.map(\.counted) == [1_440])
        _ = await second.totals()
        let afterFirstUse = await second.recentLosses()
        #expect(atLaunch.map(\.counted) == afterFirstUse.map(\.counted))
        #expect(await second.totals().lost == 1_440)

        let third = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        _ = await third.reserve(billable: 600)
        let fourth = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        #expect(await fourth.lostInLast(seconds: 3600) == 2_040)
    }

    /// The month rolled over between the kill and the launch: the orphan is in the previous
    /// period's record.
    @Test func anOrphanOfThePreviousMonthIsFoundToo() async {
        let store = InMemoryUsageStore()
        let clock = ManualTimeSource()
        let date = ManualDate(utcDate(2026, 11, 30, 23, 59))
        let first = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        _ = await first.reserve(billable: 1_440)
        date.set(utcDate(2026, 12, 1, 0, 5))
        let second = UsageLedger(keyFingerprint: "k", store: store, clock: clock, currentDate: { date.now })
        #expect(await second.recentLosses().map(\.counted) == [1_440])
        #expect(await second.totals().lost == 0)           // the new month has lost nothing
    }
}
