import CoreModel
import Foundation
import Testing
@testable import TTSControl

// The state table of PLAN.md §6.7 (draft 6) as seen through the gate, and buffering jobs.

@Suite struct ServerTroubleRow {
    /// 5xx on a text request: the network works. Pieces of at most 80, spaced 15, 30, 60,
    /// 120, 300 s; nothing is lost; the online list is not walked.
    @Test func piecesAreSmallAndSpaced() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        let first = try #require(h.begin())
        let settlement = try #require(h.finish(first.token, .http(503)))
        #expect(settlement.usage == RequestUsage(reserved: 720, received: 0, lost: 0))
        #expect(!settlement.refundLimiterSlot)
        #expect(h.state() == .serverTrouble)
        #expect(h.gate.health(for: "a")?.state == .healthy)

        var gaps: [TimeInterval] = []
        for _ in 0..<6 {
            guard case .sendNothing(.serverBackoff, let wake?) = h.action() else {
                Issue.record("expected the 5xx spacing, got \(h.action())")
                return
            }
            gaps.append(wake - h.now)
            #expect(h.check() == false)   // nothing at all before the time
            h.advance(to: wake)
            #expect(h.send("a", .http(503)) == 80)
        }
        #expect(gaps == [15, 30, 60, 120, 300, 300])
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        // Rule 2 holds here too: each of those pieces followed a passed check.
        #expect(h.checkTimes.count == 1 + 6)
    }

    @Test func aSuccessStartsTheLadderAndForgetsTheSpacing() {
        let h = GateHarness()
        h.warmUp()
        h.send("a", .http(503))
        h.advance(15)
        #expect(h.send("a", .http(502)) == 80)
        h.advance(30)
        #expect(h.send() == 80)
        #expect(h.state() == .recovering)
        #expect(h.send() == 150)
        // The next 5xx starts at 15 s again.
        #expect(h.send("a", .http(503)) == 300)
        #expect(h.action() == .sendNothing(.serverBackoff, wakeAt: h.now + 15))
    }

    /// 5xx on the check: no text is spent on finding out that the server is still down.
    @Test func a5xxOnTheCheckLeadsHereWithoutAnyText() {
        let h = GateHarness()
        var waits: [TimeInterval] = []
        for _ in 0..<5 {
            #expect(h.check("a", .answered(status: 503, roundTripSeconds: 0.1)))
            #expect(h.state() == .serverTrouble)
            guard let wake = h.action().wakeAt else { break }
            waits.append(wake - h.now)
            h.advance(to: wake)
        }
        #expect(waits == [15, 30, 60, 120, 300])
        #expect(h.textTimes.isEmpty)
        // The gateway answers again: one small piece.
        #expect(h.send() == 80)
    }

    @Test func aTransportFailureDuringServerTroubleIsDegraded() {
        let h = GateHarness()
        h.warmUp()
        h.send("a", .http(503))
        h.advance(15)
        #expect(h.send("a", .possiblySent()) == 80)
        #expect(h.state() == .degraded)
    }
}

@Suite struct RateLimitedThroughTheGate {
    @Test func a429CostsNoCharactersAndProbesAreSmallPiecesAfterACheck() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp()
        let first = try #require(h.begin())
        let settlement = try #require(h.finish(first.token, .http(429)))
        #expect(settlement.usage.lost == 0 && settlement.usage.received == 0)
        #expect(settlement.wasRateLimited && !settlement.refundLimiterSlot)
        #expect(h.state() == .rateLimited(until: 30, consecutive: 1))
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 30))

        h.advance(to: 30)
        #expect(h.begin() == nil)                      // the link is unproven after 30 s of silence
        #expect(h.check())
        let probe = try #require(h.begin())
        #expect(probe.permit.isProbe && probe.permit.maxCharacters == 80)
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(probe.token, .complete())
        #expect(h.state() == .healthy)
        let next = try #require(h.action().textPermit)
        #expect(!next.isProbe && next.maxCharacters == 700)
    }

    /// Case (a): more than one request was in flight.
    @Test func severalInFlightMeansOneInFlightForTenMinutesAndARetryAfterTwoSeconds() throws {
        let h = GateHarness()
        h.warmUp()
        let one = try #require(h.begin())
        let two = try #require(h.begin())
        h.advance(to: 0.5)
        h.finish(one.token, .http(429))
        #expect(h.state() == .rateLimited(until: 2.5, consecutive: 1))
        h.advance(to: 0.75)
        h.finish(two.token, .http(429))   // the same burst: no further step
        #expect(h.state() == .rateLimited(until: 2.5, consecutive: 1))
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 2.5))

        h.advance(to: 2.5)
        #expect(h.send() == 80)
        #expect(h.state() == .healthy)
        // Healthy again, but one in flight until ten minutes after the 429.
        #expect(h.begin() != nil)
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        #expect(h.action("a", .interactive) == .sendNothing(.textInFlight, wakeAt: nil))
        h.advance(to: 600.5)
        h.check()
        #expect(h.begin() != nil)
    }

    /// Case (b): the limiter's own log shows the per-minute limit was reachable.
    @Test func whenTheLimitWasReachableTheWaitRunsFromTheOldestSend() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp()
        h.advance(to: 100)
        h.check()
        let started = try #require(h.begin())
        let usage = RateLimiterUsage(
            startsInWindow: 12, downloadStartsInWindow: 8, inFlight: [.playback: 1], downloadSpacingSeconds: nil,
            oldestStartInWindow: 70, maxStartsPerWindow: 18)
        _ = h.gate.finishText(started.token, result: .http(429), limiterUsage: usage, now: h.now, using: &h.generator)
        #expect(h.state() == .rateLimited(until: 132, consecutive: 1))   // 70 + 60 + 2
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 132))
    }

    @Test func probingIsDeadlineAwareButNeverUnderThirtySeconds() throws {
        let h = GateHarness()
        h.gate.setTier(.s0, for: "a")
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp()
        h.send("a", .http(429))          // until 30
        h.advance(to: 30)
        h.send("a", .http(429))          // until 90
        h.advance(to: 90)
        h.send("a", .http(429))          // until 210
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 210))
        // 50 s of audio left: probe 30 s before it runs out.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 50)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 120))
        // Nearly empty: the 30 s floor after the 429.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 5)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 120))
        h.advance(to: 100)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 120))
    }

    /// While the on-device voice audibly plays because of the rate limit, the top usable
    /// config - and only that one - is probed once per 60 s.
    @Test func whileTheLocalVoicePlaysTheTopUsableConfigIsProbedOncePerSixtySeconds() {
        let h = GateHarness(configs: [])
        var slow = ProviderHealth.Configuration()
        slow.cooldownJitterFraction = 0
        slow.cooldownLadder = [240]
        for config in ["a", "b", "c"] { h.gate.register(config, host: GateHarness.host, healthConfiguration: slow) }
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp("a")
        h.send("a", .http(401))          // the first config's key is rejected
        h.send("b", .http(429))
        h.send("c", .http(429))
        #expect(h.action("b") == .sendNothing(.cooldown, wakeAt: 240))

        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        #expect(h.action("a") == .sendNothing(.waitingForUser, wakeAt: nil))
        #expect(h.action("b") == .sendNothing(.cooldown, wakeAt: 60))    // the top usable config
        #expect(h.action("c") == .sendNothing(.cooldown, wakeAt: 240))   // not the top one
        h.advance(to: 60)
        #expect(h.send("b", .http(429)) == 80)
        #expect(h.action("b") == .sendNothing(.cooldown, wakeAt: 120))
    }

    @Test(arguments: [(ConfigTier.f0, true), (.unknown, true), (.s0, false)])
    func persistent429BecomesQuotaSuspectedOnlyWhereAMonthlyQuotaCanExist(tier: ConfigTier, suspects: Bool) {
        let h = GateHarness()
        h.gate.setTier(tier, for: "a")
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp()
        for second in 1...900 {
            h.advance(to: TimeInterval(second))
            h.check()
            if let started = h.begin() {
                if h.textTimes.count > 2 { #expect(started.permit.isProbe && started.permit.maxCharacters == 80) }
                h.finish(started.token, .http(429))
            }
        }
        if suspects {
            #expect(h.state() == .quotaSuspected)
            #expect(h.action().hold == .quotaSchedule)
            #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 3600) == .noneUsable)
        } else if case .rateLimited = h.state() {
            #expect(h.action().hold == .cooldown)
        } else {
            Issue.record("an S0 config must stay rateLimited, got \(String(describing: h.state()))")
        }
        #expect(h.gate.lostInWindow(now: h.now) == 0)
    }
}

@Suite struct KeyAndConfigRows {
    /// 401 on a text request, never the check's 401.
    @Test func authFailedIsEnteredByATextRequestOnlyAndWaitsForTheUser() throws {
        let h = GateHarness(configs: ["a", "b"])
        #expect(h.check("a", .answered(status: 401, roundTripSeconds: 0.085)))
        #expect(h.state() == .healthy)
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .http(401)))
        #expect(settlement.usage.lost == 0)
        #expect(h.state() == .authFailed)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 3600) == .use("b"))
        for _ in 0..<100 {
            h.advance(60)
            h.gate.foreground(now: h.now)
            #expect(h.action() == .sendNothing(.waitingForUser, wakeAt: nil))
        }
        // The retry tap: one probe, a small piece, after a check.
        h.gate.userRetry(now: h.now)
        #expect(h.check())
        let probe = try #require(h.begin())
        #expect(probe.permit.isProbe && probe.permit.maxCharacters == 80)
        h.finish(probe.token, .http(401))
        #expect(h.action() == .sendNothing(.waitingForUser, wakeAt: nil))
    }

    @Test func aPlain403IsTreatedAsARejectedKeyAndOneWithAQuotaBodyAsQuota() {
        let plain = GateHarness()
        plain.warmUp()
        plain.send("a", .http(403))
        #expect(plain.state() == .authFailed)

        let quota = GateHarness()
        quota.warmUp()
        quota.send("a", .http(403, hints: ServerHints(bodyMentionsQuota: true)))
        #expect(quota.state() == .quotaExhausted)

        // A stated replenish time sets the next probe; a 429 with a quota body counts too.
        let stated = GateHarness()
        stated.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        stated.warmUp()
        stated.send("a", .http(429, hints: ServerHints(replenishAfter: 7200)))
        #expect(stated.state() == .quotaExhausted)
        #expect(stated.action() == .sendNothing(.quotaSchedule, wakeAt: 7200))
    }

    /// In a quota state a probe is a small piece on the schedule, or at once when the user
    /// starts playback or taps retry, and on the reset day.
    @Test func quotaProbesFollowTheScheduleOrTheUser() throws {
        func exhausted() -> GateHarness {
            let h = GateHarness()
            h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
            h.warmUp()
            h.send("a", .http(429, hints: ServerHints(bodyMentionsQuota: true)))
            h.advance(to: 100)
            return h
        }
        #expect(exhausted().action() == .sendNothing(.quotaSchedule, wakeAt: 300))

        let asks: [(GateHarness) -> Void] = [
            { $0.gate.playbackCommand(now: $0.now) },
            { $0.gate.userRetry(now: $0.now) },
            { $0.gate.quotaResetDayBegan(for: "a", now: $0.now) },
        ]
        for ask in asks {
            let h = exhausted()
            ask(h)
            #expect(h.check())
            let probe = try #require(h.begin())
            #expect(probe.permit.isProbe && probe.permit.maxCharacters == 80)
            h.finish(probe.token, .http(429))
            #expect(h.state() == .quotaExhausted)
            #expect(h.action() == .sendNothing(.quotaSchedule, wakeAt: 400))   // back on the schedule
        }
        // A skip or seek while playing is not "the user starts playback".
        let seeking = exhausted()
        seeking.gate.playbackCommand(now: seeking.now, startsPlayback: false)
        #expect(seeking.action() == .sendNothing(.quotaSchedule, wakeAt: 300))
    }

    /// A TLS failure is a config error only on a config that has never succeeded; otherwise
    /// it is network trouble (captive portal, interception, wrong clock).
    ///
    /// Rewritten: on a config that has never worked the check comes first (rule 2c) and
    /// goes to the same host, so it is the check that meets the certificate. The test used
    /// to pass the check and fail the text request, which cannot happen.
    @Test func tlsFailureIsAConfigErrorOnlyOnAConfigThatNeverWorked() {
        let fresh = GateHarness(configs: ["a"])
        fresh.gate.register("b", host: HostKey("eastasia.tts.speech.microsoft.com"))
        #expect(fresh.check("a", .certificateFailure))
        #expect(fresh.state() == .configError)
        #expect(fresh.gate.selection(current: "a", now: 0, bufferedSeconds: 3600) == .use("b"))
        #expect(fresh.action() == .sendNothing(.waitingForUser, wakeAt: nil))
        // Should a text request ever meet it first, the answer is the same.
        let text = GateHarness(configs: ["a", "b"])
        text.send("a", .neverSent(.tls))
        #expect(text.state() == .configError)

        let worked = GateHarness(configs: ["a", "b"])
        worked.warmUp()
        worked.send("a", .neverSent(.tls))
        #expect(worked.state() == .degraded)
        #expect(worked.gate.selection(current: "a", now: 0, bufferedSeconds: 0) == .use("a"))

        // "Has worked" survives restarts when the app says so at registration.
        let restored = GateHarness(configs: [])
        restored.gate.register("a", host: GateHarness.host, hasSucceededBefore: true)
        restored.send("a", .neverSent(.tls))
        #expect(restored.state() == .degraded)

        // The check's certificate failure on a config that has worked is network trouble too.
        let checked = GateHarness()
        checked.warmUp()
        checked.advance(60)
        #expect(checked.check("a", .certificateFailure))
        #expect(checked.state() == .degraded)
        #expect(checked.gate.selection(current: "a", now: checked.now, bufferedSeconds: 0) == .use("a"))
    }

    @Test func aMalformedURLOrAnATSRefusalIsAlwaysAConfigError() throws {
        let h = GateHarness()
        h.warmUp()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .neverSent(.policy)))
        #expect(settlement.refundLimiterSlot && settlement.usage.lost == 0)
        #expect(h.state() == .configError)
        // An undocumented status (a wrong path) on a config that never worked, too.
        let wrongPath = GateHarness()
        wrongPath.send("a", .http(404))
        #expect(wrongPath.state() == .configError)
    }

    /// 400 / 415 (owner, 2026-12-08): the server rejects the voice or the model, so the
    /// voice's settings are wrong. "Voice settings error" at the first one, also on a config
    /// that has worked; the identical request is never sent again (no piece error, no
    /// retry), it costs nothing, and the selector moves to the next server voice.
    @Test(arguments: [400, 415])
    func a400Or415IsAConfigErrorAtTheFirstOne(status: Int) throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .http(status)))
        #expect(settlement.followUp == .requestAgainThroughGate)
        #expect(settlement.usage == RequestUsage(reserved: 720, received: 0, lost: 0))
        #expect(!settlement.refundLimiterSlot)
        #expect(h.state() == .configError)
        #expect(h.gate.lostInWindow(now: h.now) == 0)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))
        // Nothing more goes to "a" until the user edits it or taps retry.
        #expect(h.action() == .sendNothing(.waitingForUser, wakeAt: nil))
    }

    /// Owner, 2026-12-08: a TLS handshake that did not complete (-1200, which a weak signal
    /// causes) is network trouble even on a config that has never worked: `degraded`, never
    /// the next voice. A certificate failure there is still a `configError` (a wrong host).
    @Test func anUnfinishedHandshakeOnAConfigThatNeverWorkedIsNetworkTrouble() {
        let h = GateHarness(configs: ["a", "b"])
        let handshake = AttemptClassifier.classify(AttemptReport(
            urlErrorCode: URLError.Code.secureConnectionFailed.rawValue, requestStarted: false, bodyFullySent: false))
        h.send("a", TextResult(outcome: handshake))
        #expect(h.state() == .degraded)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
        let certificate = GateHarness(configs: ["a", "b"])
        certificate.send("a", .neverSent(.tls))
        #expect(certificate.state() == .configError)
    }

    /// A 2xx page that is not audio (a captive portal, a proxy) is network trouble on every
    /// config, one that has never worked included: `degraded`, never the next voice.
    @Test func aPageThatIsNotAudioIsNetworkTroubleEvenOnAConfigThatNeverWorked() {
        let h = GateHarness(configs: ["a", "b"])
        h.send("a", .neverSent(.intercepted))
        #expect(h.state() == .degraded)
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("a"))
    }

    /// Decision 81: a 200 whose transfer ended clean and whose body is not audio is the
    /// provider's error, handled as an answer the service does not document: a piece error
    /// (asked once more, then read by the on-device voice) on a config that has worked. Its characters count
    /// and bought nothing (rule 6), but the link delivered: no loss for rule 4, no gap, no
    /// ceiling, no check.
    @Test func a200ThatIsNotAudioIsAPieceErrorAndNoLinkLoss() throws {
        let h = GateHarness()
        h.warmUp()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .invalidAudio))
        #expect(settlement.usage == RequestUsage(reserved: 720, received: 0, lost: 720))
        #expect(settlement.followUp == .retryOnceThenOnDeviceVoice)
        #expect(!settlement.refundLimiterSlot)
        #expect(h.gate.lostInWindow(now: h.now) == 720)
        #expect(h.state() == .healthy)
        #expect(h.action().textPermit?.maxCharacters == 700)   // no gap, no ceiling, no check
        // Three of them reach careful mode like any other waste (rule 6).
        for _ in 0..<2 { h.send("a", .invalidAudio) }
        #expect(h.gate.governor.mode(now: h.now) == .careful)
    }

    /// On a config that has never worked, as an undocumented status: `configError`, shown
    /// on the config and tried again after an edit or a retry tap (a format HereBook cannot
    /// play is a setting to fix, not a piece to hand on).
    @Test func a200ThatIsNotAudioOnAConfigThatNeverWorkedIsAConfigError() throws {
        let h = GateHarness()
        h.check()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .invalidAudio))
        #expect(settlement.followUp == .requestAgainThroughGate)
        #expect(h.state() == .configError)
    }

    /// While a lower config plays because a higher one is only rate-limited, it buys at
    /// most ~2 minutes ahead in pieces of at most 300 characters.
    @Test func aLowerConfigIsCappedWhileTheHigherOneIsOnlyRateLimited() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp("a")
        h.warmUp("b")
        #expect(h.gate.lowerConfigCap(for: "b") == nil)
        let free = try #require(h.action("b").textPermit)
        #expect(free.maxCharacters == 700 && free.aheadCapSeconds == nil)

        h.send("a", .http(429))
        #expect(h.gate.lowerConfigCap(for: "b") == LowerConfigBuyCap())
        let capped = try #require(h.action("b").textPermit)
        #expect(capped.maxCharacters == 300 && capped.aheadCapSeconds == 120)
        #expect(h.state("b") == .healthy)

        // Once "a" answers a probe the cap is gone.
        h.advance(30)
        #expect(h.send("a") == 80)
        #expect(h.gate.lowerConfigCap(for: "b") == nil)

        // A higher config that is out for longer (key, quota) does not cap the lower one.
        h.send("a", .http(401))
        h.check("b")
        #expect(h.action("b").textPermit?.maxCharacters == 700)
    }

    @Test func aDisabledOrUnknownConfigGetsNothing() {
        let h = GateHarness(configs: ["a", "b"])
        h.gate.setEnabled(false, for: "a")
        #expect(h.action("a") == .sendNothing(.notRegistered, wakeAt: nil))
        #expect(h.action("zzz") == .sendNothing(.notRegistered, wakeAt: nil))
        #expect(h.gate.selection(current: "a", now: 0, bufferedSeconds: 600) == .use("b"))
        h.gate.setOrder(["b", "a"])
        h.gate.setEnabled(true, for: "a")
        #expect(h.gate.selectorEntries().map(\.id) == ["b", "a"])
        h.gate.remove("b")
        #expect(h.gate.selectorEntries().map(\.id) == ["a"])
        #expect(h.state("b") == nil)
    }
}

@Suite struct BufferingJobs {
    private static let jobOnly = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
    private static let jobWhilePlaying = AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true, hasUnfinishedBufferingJob: true)

    /// At most 2 requests in flight at any time, 1 while audio is playing.
    @Test func atMostTwoInFlightAndOneWhileAudioPlays() throws {
        let idle = GateHarness()
        idle.demand = Self.jobOnly
        idle.purpose = .buffering
        idle.warmUp()
        let first = try #require(idle.begin())
        #expect(first.permit.maxCharacters == 700)
        #expect(idle.begin() != nil)
        #expect(idle.action() == .sendNothing(.textInFlight, wakeAt: nil))
        idle.finish(first.token, .complete())
        #expect(idle.begin() != nil)

        let playing = GateHarness()
        playing.demand = Self.jobWhilePlaying
        playing.purpose = .buffering
        playing.warmUp()
        #expect(playing.begin() != nil)
        #expect(playing.action() == .sendNothing(.textInFlight, wakeAt: nil))
        // Playback itself wants nothing: its buffer is at the target.
        #expect(playing.action("a", .playback) == .sendNothing(.notNeeded, wakeAt: nil))
    }

    /// They stop on the first loss and restart through the same path as playback: a
    /// check, one small piece, then the ladder under the ceiling.
    @Test func stopOnTheFirstLossAndRestartThroughCheckSmallPieceLadder() throws {
        let h = GateHarness()
        h.demand = Self.jobOnly
        h.purpose = .buffering
        h.warmUp()
        let one = try #require(h.begin())
        let two = try #require(h.begin())
        h.finish(one.token, .possiblySent())
        // Stopped: nothing more while the other is still out, and then a check first.
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(two.token, .possiblySent())
        #expect(h.state() == .degraded)
        #expect(h.begin() == nil)
        #expect(h.action().checkPermit != nil)
        var sizes: [Int] = []
        for _ in 0..<6 {
            sizes.append(h.send() ?? -1)
            #expect(h.gate.textsInFlight.isEmpty)
        }
        // One sentence (nothing came back), then the ladder under the ceiling after losing 700.
        #expect(sizes == [1, 80, 150, 300, 350, 350])
        // One at a time until healthy.
        let small = try #require(h.begin())
        #expect(h.action() == .sendNothing(.textInFlight, wakeAt: nil))
        h.finish(small.token, .complete())
    }

    @Test func nothingIsSentWhileOffline() {
        let h = GateHarness()
        h.demand = Self.jobOnly
        h.purpose = .buffering
        h.warmUp()
        h.gate.pathChanged(to: .none, now: h.now)
        for _ in 0..<300 {
            h.advance(1)
            #expect(h.action() == .sendNothing(.offline, wakeAt: nil))
        }
    }

    /// Outside healthy the link carries one request; playback's comes first.
    @Test func waitsWhilePlaybackNeedsTheLinkOutsideHealthy() throws {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30, hasUnfinishedBufferingJob: true)
        h.startDegraded()
        #expect(h.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: nil))
        #expect(h.action("a", .playback).checkPermit != nil)
        // Rate-limited counts as "not healthy" too (PLAN 9).
        let limited = GateHarness()
        limited.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30, hasUnfinishedBufferingJob: true)
        limited.warmUp()
        limited.send("a", .http(429))
        #expect(limited.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: nil))
        // In healthy both go: the limiter orders them.
        let healthy = GateHarness()
        healthy.demand = AudioDemand(isPlaying: true, bufferedSeconds: 30, hasUnfinishedBufferingJob: true)
        healthy.warmUp()
        #expect(healthy.action("a", .buffering).textPermit != nil)
        #expect(healthy.action("a", .playback).textPermit != nil)
    }

    /// With nothing playing, the job is what probes a rate-limited config.
    @Test func aJobAloneDrivesTheProbeOfARateLimitedConfig() throws {
        let h = GateHarness()
        h.demand = Self.jobOnly
        h.purpose = .buffering
        h.warmUp()
        h.send("a", .http(429))
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 30))
        h.advance(to: 30)
        #expect(h.check())
        let probe = try #require(h.begin())
        #expect(probe.permit.isProbe && probe.permit.maxCharacters == 80)
        h.finish(probe.token, .complete())
        #expect(h.action().textPermit?.maxCharacters == 700)
    }
}

/// `TextPermit.planningCaps` is what the planner is told (PLAN 6.7). Every number in it is
/// one the gate applies itself, so the caller hands it over unchanged.
@Suite struct PermitPlanningCaps {
    @Test func aHealthyPermitCarriesTheUsersSizeAndNothingElse() throws {
        let h = GateHarness()
        h.warmUp()
        let permit = try #require(h.action().textPermit)
        #expect(permit.planningCaps == PlanningCaps(maxPieceCharacters: 700))
        #expect(permit.planningCaps == PlanningCaps(
            maxPieceCharacters: permit.maxCharacters, sizeCeiling: nil, maxRequestsInFlight: nil,
            allowsDownloads: true, maxAheadSeconds: permit.aheadCapSeconds, lastDeliveredCharacters: nil))
    }

    /// After a dropped response: 80 at most and no larger than what it delivered (rule 3),
    /// one in flight, no far-ahead downloads, the ceiling of rule 4; then the ladder.
    @Test func afterALossTheCapsAreThoseOfRulesThreeAndFour() throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(2)
        #expect(h.send("a", .dropped(deliveredCharacters: 40)) == 700)
        #expect(h.state() == .degraded)
        h.check()
        let first = try #require(h.action().textPermit)
        #expect(first.maxCharacters == 40)
        #expect(first.planningCaps == PlanningCaps(
            maxPieceCharacters: 40, sizeCeiling: 350, maxRequestsInFlight: 1, allowsDownloads: false,
            lastDeliveredCharacters: 40))

        var caps: [PlanningCaps] = []
        for _ in 0..<5 {
            h.check()
            guard let started = h.begin() else { break }
            caps.append(started.permit.planningCaps)
            #expect(started.permit.planningCaps.maxPieceCharacters == started.permit.maxCharacters)
            h.finish(started.token, .complete())
        }
        #expect(caps.map(\.maxPieceCharacters) == [40, 80, 150, 300, 350])
        // The delivered size limits the first text after trouble only.
        #expect(caps.map(\.lastDeliveredCharacters) == [40, nil, nil, nil, nil])
        #expect(caps.allSatisfy { $0.sizeCeiling == 350 && $0.maxRequestsInFlight == 1 && !$0.allowsDownloads })
    }

    /// Rule 6. Careful mode: pieces of at most 150, one in flight, and far-ahead buffering
    /// and buffering jobs paused - while audio plays and with nothing playing (rewritten:
    /// a job with nothing playing used to go on, one size-capped request at a time). The
    /// hold carries the time the mode ends by the rolling hour.
    @Test func carefulModeCapsPiecesAndPausesDownloadsWhileAudioPlays() throws {
        let h = GateHarness()
        h.warmUp()
        h.gate.restoreLosses([LossAge(secondsAgo: 100, counted: 1_750)], now: h.now)
        #expect(h.gate.governor.mode(now: h.now) == .careful)

        let playback = try #require(h.action("a", .playback).textPermit)
        #expect(playback.planningCaps == PlanningCaps(maxPieceCharacters: 150, maxRequestsInFlight: 1, allowsDownloads: false))

        // The buffer playback needs is full; only the far part or a job is wanted.
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: h.now + 3500))
        #expect(h.action("a", .playback) == .sendNothing(.notNeeded, wakeAt: nil))

        h.demand = AudioDemand(isPlaying: false, bufferedSeconds: 0, hasUnfinishedBufferingJob: true)
        #expect(h.action("a", .buffering) == .sendNothing(.downloadsPaused, wakeAt: h.now + 3500))
        // When the losses have left the hour the job goes on, at the user's size.
        h.advance(3500)
        let check = try #require(h.action("a", .buffering).checkPermit)
        h.finishCheck(try #require(h.beginCheck(check)), .ok)
        #expect(h.gate.governor.mode(now: h.now) == .normal)
        let job = try #require(h.action("a", .buffering).textPermit)
        #expect(job.planningCaps == PlanningCaps(maxPieceCharacters: 700))
        let token = try #require(h.beginText(job, characters: 700, counted: counted(700)))
        h.finish(token, .complete())

        // In normal mode the same far-ahead request goes while audio plays.
        let normal = GateHarness()
        normal.warmUp()
        normal.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600, bufferAtTarget: true, hasUnfinishedBufferingJob: true)
        #expect(normal.action("a", .buffering).textPermit?.planningCaps == PlanningCaps(maxPieceCharacters: 700))
    }

    /// A lower config standing in for one that is only rate-limited: 300 characters, 2 minutes.
    @Test func aLowerConfigsPermitCarriesTheBuyCap() throws {
        let h = GateHarness(configs: ["a", "b"])
        h.warmUp("a")
        h.send("a", .http(429))
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 5)
        h.check("b")
        let permit = try #require(h.action("b").textPermit)
        #expect(permit.planningCaps.maxPieceCharacters == 300)
        #expect(permit.planningCaps.maxAheadSeconds == 120)
        #expect(permit.planningCaps.maxAheadSeconds == permit.aheadCapSeconds)
        #expect(permit.planningCaps.maxPieceCharacters == RetryDefaults.lowerConfigPieceCharacters)
        #expect(permit.planningCaps.maxAheadSeconds == RetryDefaults.lowerConfigAheadSeconds)
    }
}
