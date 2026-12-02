import CoreModel
import Foundation
import Testing
@testable import TTSControl

// Decision 78 (requests-13, the drive of 2026-12-02): one answer judged "cut" never stalls
// the cloud voice. Times are on the harness clock.

private let onDeviceVoice = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)

@Suite struct CutAudioIsTheContentsVerdict {
    /// A cut verdict counts against the link only where the transport could not see the
    /// body end; a body the transport saw end whole is `cutAudio`.
    @Test func theTransportDecidesWhatACutVerdictMeans() {
        func report(error: Int? = nil, canceled: Bool = false, endedBody: Bool) -> AttemptReport {
            AttemptReport(
                urlErrorCode: error, requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: 80_928,
                canceledByUs: canceled, audioIsCut: true, transportEndedBody: endedBody)
        }
        #expect(AttemptClassifier.classify(report(endedBody: true)) == .cutAudio)
        #expect(AttemptClassifier.classify(report(endedBody: false)) == .startedThenDropped)
        // An error or a cancel of ours is the transport's own word: a drop.
        #expect(AttemptClassifier.classify(report(error: -1005, endedBody: true)) == .startedThenDropped)
        #expect(AttemptClassifier.classify(report(canceled: true, endedBody: true)) == .startedThenDropped)
        // The cut wins over "silent" as before, and nothing else changes.
        var silentAndCut = report(endedBody: true)
        silentAndCut.audioIsSilentOrTooShort = true
        #expect(AttemptClassifier.classify(silentAndCut) == .cutAudio)
        #expect(AttemptClassifier.classify(AttemptReport(
            requestStarted: true, bodyFullySent: true, httpStatus: 200, transportEndedBody: true)) == .complete)
        // Counted and used; the slot is kept; no back-off of its own.
        let cost = AttemptClassifier.cost(of: .cutAudio)
        #expect(cost.characters == .used && !cost.refundsLimiterSlot && cost.backoff == .none)
    }

    /// The drive: one 47-character sentence came back five times as the same whole HTTP/2
    /// answer, judged cut each time, and each was booked as a lost link (degraded, gaps of
    /// 15, 60, 300 and 900 s, the cap shrunk to that one sentence). As the content's verdict
    /// none of that happens.
    @Test func cutAnswersOpenNoGapAndShrinkNothing() throws {
        let h = GateHarness()
        h.warmUp()
        for round in 0..<5 {
            h.advance(2)
            let started = try #require(h.begin(), "round \(round)")
            #expect(started.permit.maxCharacters == 700)
            h.advance(1)
            let settlement = try #require(h.finish(started.token, .cutAudio()))
            #expect(settlement.outcome == .cutAudio)
            // "The characters were received and count as bought": nothing is "已发送未收到音频".
            #expect(settlement.usage == RequestUsage(reserved: counted(700), received: counted(700), lost: 0))
            #expect(settlement.followUp == .requestAgainThroughGate)
            #expect(!settlement.refundLimiterSlot)
            #expect(h.state() == .healthy)
            #expect(h.lossGapEnd() == nil)
            #expect(h.gate.linkMemory(now: h.now).isEmpty)
        }
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        // The next piece is the user's size, at once (no check: bytes arrived just now).
        h.advance(1)
        #expect(try #require(h.action().textPermit).maxCharacters == 700)
    }

    /// In `degraded` a cut answer to the small piece is a successful text request: the link
    /// leaves `degraded` as after a complete one, no gap opens, and the next piece is not cut
    /// down to what the audio confirmed (rule 3's "what the last response delivered").
    @Test func inDegradedACutAnswerCountsAsDelivered() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.check())
        let first = try #require(h.begin())
        #expect(first.permit.maxCharacters == 80)
        h.finish(first.token, .cutAudio())
        #expect(h.state() == .recovering)
        #expect(h.lossGapEnd() == nil)
        h.advance(1)
        let next = try #require(h.action().textPermit)
        #expect(next.maxCharacters == 150)
        #expect(next.planningCaps.lastDeliveredCharacters == nil)
    }

    /// A slow cut answer is a slow success: it climbs nothing, as a slow complete one.
    @Test func aSlowCutAnswerIsASlowSuccess() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.check())
        let first = try #require(h.begin())
        h.finish(first.token, .cutAudio(fasterThanPlayback: false))
        #expect(h.state() == .recovering)
        h.advance(6)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).maxCharacters == 80)
    }
}

@Suite struct SpentLinkMemoryAtLaunch {
    private static let host = GateHarness.host.host

    /// Build 13 launched `degraded` from a memory saved 7 hours before (the 10:02 loss of a
    /// 997-character piece: level 0, a ceiling of 498 for 10 minutes). Aged, nothing is left
    /// in it, and the host starts as a cold start does.
    @Test func aSpentMemoryStartsNothing() throws {
        let saved = LinkMemory(host: Self.host, lossLevel: 0, ceiling: 498, ceilingSecondsLeft: 600)
        let aged = saved.aged(by: 7 * 3600)
        #expect(aged.isSpent)
        let h = GateHarness()
        h.gate.restoreLinkMemory([aged], now: h.now)
        #expect(h.state() == .healthy)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).maxCharacters == 700)
    }

    /// What is still in force comes back as before: a ceiling with time left, or a level of
    /// the gap ladder.
    @Test func whatIsLeftStillStartsDegraded() throws {
        let ceiling = LinkMemory(host: Self.host, lossLevel: 0, ceiling: 498, ceilingSecondsLeft: 600).aged(by: 300)
        #expect(!ceiling.isSpent)
        let withCeiling = GateHarness()
        withCeiling.gate.restoreLinkMemory([ceiling], now: withCeiling.now)
        #expect(withCeiling.state() == .degraded)

        let level = LinkMemory(host: Self.host, lossLevel: 2).aged(by: 7 * 3600)
        #expect(!level.isSpent)
        let withLevel = GateHarness()
        withLevel.gate.restoreLinkMemory([level], now: withLevel.now)
        #expect(withLevel.state() == .degraded)
        #expect(withLevel.check())
        #expect(try #require(withLevel.action().textPermit).maxCharacters == 80)

        let gap = LinkMemory(host: Self.host, lossLevel: 1, gateOpensInSeconds: 15)
        #expect(!gap.isSpent)
        #expect(LinkMemory(host: Self.host, lossLevel: 0).isSpent)
    }
}

@Suite struct ChecksInsideTheGapWhileTheOnDeviceVoiceStandsIn {
    /// Runs what the gate asks for until `end` (checks answered with `result`), and returns
    /// the times of the checks and of the text requests.
    private func drive(_ h: GateHarness, until end: TimeInterval, result: (TimeInterval) -> CheckResult = { _ in .ok })
        -> (checks: [TimeInterval], texts: [TimeInterval]) {
        var checks: [TimeInterval] = []
        var texts: [TimeInterval] = []
        while h.now < end {
            switch h.action() {
            case .runReachabilityCheck(let permit):
                guard let token = h.beginCheck(permit) else { return (checks, texts) }
                checks.append(h.now)
                h.finishCheck(token, result(h.now))
            case .sendText:
                guard let started = h.begin() else { return (checks, texts) }
                texts.append(h.now)
                h.finish(started.token, .possiblySent())
            case .sendNothing(_, let wake):
                h.advance(to: min(wake ?? end, end))
            }
        }
        return (checks, texts)
    }

    /// The check is free, so it runs inside the gap: at the loss, then once a minute (the
    /// owner was told: during a long outage, once a minute, not the 5 s fast start). On a
    /// link whose checks pass and whose audio does not arrive, passes say nothing new: no
    /// text before the gap ends.
    @Test func passingChecksRunOnceAMinuteAndSendNoText() throws {
        let h = GateHarness()
        h.demand = onDeviceVoice
        h.startDegraded()
        #expect(h.loseSmallPieces(4) == [15, 60, 300, 900])
        let gapEnd = try #require(h.lossGapEnd())
        let lostAt = h.now
        let inside = drive(h, until: lostAt + 830)
        #expect(inside.texts.isEmpty)
        #expect(inside.checks.first == lostAt)
        #expect(inside.checks.count == 14)
        #expect(zip(inside.checks, inside.checks.dropFirst()).allSatisfy { $1 - $0 == 60 })
        // A trigger that grants nothing (here a keyed answer from the host) checks at once.
        h.gate.hostAnswered(GateHarness.host, now: h.now)
        #expect(h.action().checkPermit != nil)
        // The gap ends as the ladder says, and the piece goes then.
        let atEnd = drive(h, until: gapEnd + 1)
        #expect(atEnd.checks.prefix(2) == [lostAt + 830, lostAt + 890])
        #expect(atEnd.texts == [gapEnd])
    }

    /// Three fast checks after a failed one: the link came back, and the early attempt
    /// goes. The two that confirm the first pass follow 5 s apart, so the cloud voice is
    /// asked for about 10 s after the first check that passes, at most about 70 s after the
    /// network works.
    @Test func threeFastChecksAfterAFailureGrantTheEarlyAttempt() throws {
        let h = GateHarness()
        h.demand = onDeviceVoice
        h.startDegraded()
        #expect(h.loseSmallPieces(4) == [15, 60, 300, 900])
        let gapEnd = try #require(h.lossGapEnd())
        let lostAt = h.now
        // Down for 4 min 50 s (the checks get no answer), then back.
        let back = lostAt + 290
        let run = drive(h, until: back + 90) { $0 < back ? .noAnswer : .ok }
        let firstPass = try #require(run.checks.first { $0 >= back })
        #expect(firstPass == lostAt + 300)
        let attempt = try #require(run.texts.first)
        #expect(attempt - firstPass == 10)
        #expect(attempt - back <= 70)
        #expect(run.texts.count == 1)
        // That attempt was lost: the gap of the level starts again from it, and the checks,
        // which have granted this rung's attempt, stop until it ends.
        #expect(h.lossGapEnd() == attempt + 900)
        let after = drive(h, until: attempt + 899)
        #expect(after.texts.isEmpty)
        #expect(after.checks.isEmpty)
        #expect(gapEnd < attempt + 900)
    }

    /// Review finding voice-code-2: on a link whose text is always lost and whose first check
    /// after each loss fails (patchy cellular, a fresh session each time), the early attempt
    /// that checks grant came back every 70 s or so: fail, then three fast passes 5 s apart a
    /// minute later. Checks grant it once per rung of the ladder, so a paid piece never
    /// follows the check schedule, and with every text lost the steady state stays rule 6's
    /// 2 requests an hour.
    @Test func checksGrantTheEarlyAttemptOncePerRung() throws {
        let h = GateHarness()
        h.demand = onDeviceVoice
        h.startDegraded()
        #expect(h.loseSmallPieces(4) == [15, 60, 300, 900])
        let start = h.now
        var texts: [TimeInterval] = []
        var failNext = true
        while h.now < start + 4 * 3600 {
            switch h.action() {
            case .runReachabilityCheck(let permit):
                let token = try #require(h.beginCheck(permit))
                h.finishCheck(token, failNext ? .noAnswer : .ok)
                failNext = false
            case .sendText:
                let started = try #require(h.begin())
                texts.append(h.now - start)
                h.finish(started.token, .possiblySent())
                failNext = true
            case .sendNothing(_, let wake):
                h.advance(to: min(wake ?? start + 4 * 3600, start + 4 * 3600))
            }
        }
        // The rung of 900 s: one attempt from checks, then the gap's own end; the rung of
        // 1,800 s: one from checks, then only the gap's ends.
        #expect(texts.count { $0 < 3600 } == 4)
        #expect(texts.prefix(4).map { $0.rounded() } == [70, 975, 1045, 2850])
        for hour in 1..<4 {
            let from = TimeInterval(hour) * 3600
            #expect(texts.count { $0 >= from && $0 < from + 3600 } <= 2, "hour \(hour + 1)")
        }
        #expect(zip(texts.dropFirst(3), texts.dropFirst(4)).allSatisfy { $1 - $0 >= 1800 })
    }

    /// While the buffer plays, nothing changes: no check inside the gap (rule 2).
    @Test func playingFromTheBufferNoCheckRunsInsideTheGap() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.loseSmallPieces(2) == [15, 60])
        let gapEnd = try #require(h.lossGapEnd())
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: gapEnd))
        h.demand = onDeviceVoice
        #expect(h.action().checkPermit != nil)
        // Buffering never runs a check inside the gap.
        h.demand = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .buffering).hold == .lossBackoff)
    }

    /// The early attempt needs a failed check inside the same gap: one before it opened, or
    /// one followed by a lost attempt, does not count.
    @Test func aFailureMustBeSeenInsideTheGap() {
        var link = HostLink()
        link.roundTrips = [0.085, 0.085, 0.085]
        link.stepLossLadder(now: 0, ladder: RetryDefaults.lossGapLadder)
        link.stepLossLadder(now: 0, ladder: RetryDefaults.lossGapLadder)
        link.stepLossLadder(now: 0, ladder: RetryDefaults.lossGapLadder)
        for second in [10.0, 15, 20] {
            link.fastCheckStreak += 1
            link.noteFastCheckInGap(now: second, needed: 3, spacing: 60)
        }
        #expect(!link.earlyAttemptCredit)
        link.gapCheckFailed = true
        link.fastCheckStreak = 0
        link.lastGapCheckEndedAt = 25
        #expect(link.nextGapCheckTime(now: 25, interval: 60, confirming: 5) == 85)
        for second in [30.0, 35, 40] {
            link.lastGapCheckEndedAt = second
            link.fastCheckStreak += 1
            link.noteFastCheckInGap(now: second, needed: 3, spacing: 60)
            // Confirming: 5 s apart; once granted, a minute again.
            #expect(link.nextGapCheckTime(now: second, interval: 60, confirming: 5) == second + (second < 40 ? 5 : 60))
        }
        #expect(link.earlyAttemptCredit)
        #expect(!link.gapCheckFailed && link.fastCheckStreak == 0)
        #expect(link.hasSpentGapAttempt)
        // The attempt is lost: the gap starts again and forgets the checks inside it, and
        // checks grant nothing more at this rung, a new failure or not.
        link.restartLossGap(now: 41, ladder: RetryDefaults.lossGapLadder)
        #expect(!link.earlyAttemptCredit && !link.gapCheckFailed && link.lastGapCheckEndedAt == nil)
        #expect(link.nextGapCheckTime(now: 41, interval: 60, confirming: 5) == 41)
        #expect(link.hasSpentGapAttempt)
        link.gapCheckFailed = true
        for second in [110.0, 115, 120] {
            link.fastCheckStreak += 1
            link.noteFastCheckInGap(now: second, needed: 3, spacing: 60)
        }
        #expect(!link.earlyAttemptCredit)
        // The next rung, or a gap opened by a clean success, starts over.
        link.stepLossLadder(now: 200, ladder: RetryDefaults.lossGapLadder)
        #expect(!link.hasSpentGapAttempt)
        link.gapAttemptGrantedAtLevel = link.lossLevel
        link.openLossGate()
        #expect(link.gapAttemptGrantedAtLevel == nil)
    }
}
