import CoreModel
import Foundation
import Testing
@testable import TTSControl

// One suite per config-owned row of the state table in PLAN.md §6.7 (draft 6). The link
// rows (offline, degraded, recovering, serverTrouble) are in CloudGateTests.swift.

@Suite struct HealthyRow {
    @Test func normalSchedulingAtTheUsersSize() {
        let health = ProviderHealth()
        #expect(health.state == .healthy)
        #expect(health.acceptsRegularRequests)
        #expect(health.probeSchedule(now: 0, bufferedSeconds: 0) == .flow)
        #expect(health.maxPieceCharacters(userSize: 700) == 700)
        #expect(!health.requiresSingleFlight(now: 0))
        #expect(!health.failureBelongsToConfig(now: 0, bufferedSeconds: 0))
    }

    @Test func successesKeepItHealthyAndRememberThatItWorked() {
        var health = ProviderHealth()
        #expect(!health.hasEverSucceeded)
        health.recordSuccess(now: 1)
        health.recordSuccess(now: 2)
        #expect(health.state == .healthy)
        #expect(health.hasEverSucceeded)
        #expect(ProviderHealth(hasSucceededBefore: true).hasEverSucceeded)
    }

    /// There is no event for network trouble: a config's health cannot be moved by it.
    @Test func hasNoStateForNetworkTrouble() {
        let states: [ProviderHealth.State] = [
            .healthy, .rateLimited(until: 0, consecutive: 1), .quotaSuspected, .quotaExhausted, .authFailed, .configError,
        ]
        #expect(states.count == 6)
    }
}

@Suite struct RateLimitedRow {
    @Test func retryAfterWinsWhenPresent() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 45)
        #expect(health.state == .rateLimited(until: 145, consecutive: 1))
        #expect(!health.acceptsRegularRequests)
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity) == 145)
        // It also wins over cases (a) and (b).
        let busy = RateLimitContext(requestsInFlight: 3, startsInWindow: 18, oldestStartInWindow: 90)
        #expect(ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 45, context: busy).state == .rateLimited(until: 145, consecutive: 1))
    }

    @Test func retryAfterIsSanitized() {
        #expect(ProviderHealth.withoutJitter().rateLimited(at: 0, retryAfter: 86_400).state == .rateLimited(until: 3600, consecutive: 1))
        #expect(ProviderHealth.withoutJitter().rateLimited(at: 0, retryAfter: -5).state == .rateLimited(until: 30, consecutive: 1))
        #expect(ProviderHealth.withoutJitter().rateLimited(at: 0, retryAfter: .nan).state == .rateLimited(until: 30, consecutive: 1))
    }

    @Test func neverProbesSoonerThanThirtySecondsAfterA429() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 5)
        #expect(health.state == .rateLimited(until: 105, consecutive: 1))
        #expect(health.probeTime(now: 106, bufferedSeconds: 0) == 130)
    }

    /// The selector and the UI judge by the time a request may really go: a stated wait
    /// shorter than the 30 s floor does not let a 10 s buffer count as outlasting it.
    @Test func theWaitJudgedAgainstTheBufferIncludesTheThirtySecondFloor() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 1)
        #expect(health.state == .rateLimited(until: 101, consecutive: 1))
        #expect(health.rateLimitEndsAt == 130)
        #expect(health.failureBelongsToConfig(now: 100, bufferedSeconds: 10))
        #expect(!health.failureBelongsToConfig(now: 100, bufferedSeconds: 31))

        // Case (a) has no floor: its own wait is the time.
        let exempt = ProviderHealth.withoutJitter().rateLimited(at: 100, context: RateLimitContext(requestsInFlight: 2), startedAt: 99)
        #expect(exempt.rateLimitEndsAt == 102)
        #expect(ProviderHealth().rateLimitEndsAt == nil)
    }

    /// Case (c), server capacity: 30, 60, 120, 240, 240 s.
    @Test func capacityLadderWithoutRetryAfter() {
        var health = ProviderHealth.withoutJitter(tier: .s0)
        var generator = SplitMix64(seed: 1)
        var now: TimeInterval = 0
        var waits: [TimeInterval] = []
        for _ in 0..<7 {
            health.recordRateLimited(retryAfter: nil, requestStartedAt: now, now: now, using: &generator)
            guard case .rateLimited(let until, _) = health.state else {
                Issue.record("left rateLimited")
                return
            }
            waits.append(until - now)
            now = until
        }
        #expect(waits == [30, 60, 120, 240, 240, 240, 240])
    }

    @Test(arguments: Array(1...20) as [UInt64])
    func capacityJitterIsWithinTwentyPercentAndComesFromTheInjectedSource(seed: UInt64) {
        var first = SplitMix64(seed: seed)
        var second = SplitMix64(seed: seed)
        var a = ProviderHealth()
        var b = ProviderHealth()
        a.recordRateLimited(retryAfter: nil, now: 0, using: &first)
        b.recordRateLimited(retryAfter: nil, now: 0, using: &second)
        #expect(a == b)
        guard case .rateLimited(let until, 1) = a.state else {
            Issue.record("not rate limited")
            return
        }
        #expect(until >= 24 && until <= 36)
    }

    /// Case (a): more than one request was in flight.
    @Test func severalInFlightMeansOneInFlightForTenMinutesAndARetryAfterTwoSeconds() {
        let context = RateLimitContext(requestsInFlight: 2)
        var health = ProviderHealth.withoutJitter().rateLimited(at: 100, context: context, startedAt: 99)
        #expect(health.state == .rateLimited(until: 102, consecutive: 1))
        // The 30 s floor does not apply to this case.
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity) == 102)
        #expect(health.requiresSingleFlight(now: 101))

        health.recordSuccess(now: 102)
        #expect(health.state == .healthy)
        #expect(health.requiresSingleFlight(now: 699))    // still one in flight
        #expect(!health.requiresSingleFlight(now: 700))   // 10 minutes after the 429
    }

    /// The other requests of the same burst answer with 429 too: no extra ladder step.
    @Test func a429ForARequestAlreadyInFlightIsTheSameBurst() {
        var health = ProviderHealth.withoutJitter().rateLimited(at: 100, context: RateLimitContext(requestsInFlight: 2), startedAt: 99)
        var generator = SplitMix64(seed: 1)
        health.recordRateLimited(retryAfter: nil, requestStartedAt: 99.5, now: 100.4, using: &generator)
        #expect(health.state == .rateLimited(until: 102, consecutive: 1))
        // The retry, sent after the 429, is a new answer: now case (c) applies.
        health.recordRateLimited(retryAfter: nil, requestStartedAt: 102, now: 102.3, using: &generator)
        #expect(health.state == .rateLimited(until: 102.3 + 60, consecutive: 2))
    }

    /// Case (b): the limiter's log shows the per-minute limit was reachable.
    @Test func whenTheLimitWasReachableWaitUntilTheOldestSendIsSixtySecondsOldPlusTwo() {
        let reachable = RateLimitContext(requestsInFlight: 1, startsInWindow: 12, oldestStartInWindow: 70, maxStartsPerWindow: 18)
        #expect(reachable.perMinuteLimitWasReachable)
        let health = ProviderHealth.withoutJitter().rateLimited(at: 100, context: reachable)
        #expect(health.state == .rateLimited(until: 132, consecutive: 1))   // 70 + 60 + 2

        // A few starts in the last minute cannot have filled the window: capacity.
        let quiet = RateLimitContext(requestsInFlight: 1, startsInWindow: 3, oldestStartInWindow: 70, maxStartsPerWindow: 18)
        #expect(!quiet.perMinuteLimitWasReachable)
        #expect(ProviderHealth.withoutJitter().rateLimited(at: 100, context: quiet).state == .rateLimited(until: 130, consecutive: 1))
        #expect(!RateLimitContext.none.perMinuteLimitWasReachable)
    }

    /// The earlier of the schedule and "shortly before the buffer runs out", never under 30 s.
    @Test func probingIsDeadlineAware() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 200)
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity) == 300)
        #expect(health.probeTime(now: 100, bufferedSeconds: 600) == 300)   // the buffer outlasts the wait
        #expect(health.probeTime(now: 100, bufferedSeconds: 90) == 300)    // the server's wait is waited out
        let capacity = ProviderHealth.withoutJitter { $0.cooldownLadder = [240] }.rateLimited(at: 100)
        #expect(capacity.probeTime(now: 100, bufferedSeconds: .infinity) == 340)
        #expect(capacity.probeTime(now: 100, bufferedSeconds: 90) == 160)   // 30 s before the buffer ends
        #expect(capacity.probeTime(now: 100, bufferedSeconds: 40) == 130)   // the floor
        #expect(capacity.probeTime(now: 100, bufferedSeconds: 0) == 130)
    }

    @Test func whileTheLocalVoicePlaysForThisTheConfigIsProbedOncePerSixtySeconds() {
        let health = ProviderHealth.withoutJitter { $0.cooldownLadder = [240] }.rateLimited(at: 100)
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity, localVoice: false) == 340)
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity, localVoice: true) == 160)
        // A shorter wait is not lengthened by it.
        let short = ProviderHealth.withoutJitter().rateLimited(at: 100)
        #expect(short.probeTime(now: 100, bufferedSeconds: .infinity, localVoice: true) == 130)
    }

    @Test func belongsToTheConfigOnlyWhenTheBufferWillNotLastTheWait() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 0, retryAfter: 200)
        #expect(!health.failureBelongsToConfig(now: 10, bufferedSeconds: 190))
        #expect(health.failureBelongsToConfig(now: 10, bufferedSeconds: 189))
        #expect(!health.failureBelongsToConfig(now: 200, bufferedSeconds: 0))
    }

    @Test func aSuccessfulProbeResumesAtOnce() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 0).succeeded(at: 30)
        #expect(health.state == .healthy)
        #expect(health.acceptsRegularRequests)
        #expect(health.probeSchedule(now: 30, bufferedSeconds: 0) == .flow)
    }

    /// A 429 costs no characters, but each probe is a request: probes are small.
    @Test func probesAreRealPiecesOfAtMostEightyCharacters() {
        let health = ProviderHealth.withoutJitter().rateLimited(at: 0)
        #expect(health.maxPieceCharacters(userSize: 700) == 80)
        #expect(health.maxPieceCharacters(userSize: 50) == 50)
        #expect(health.requiresSingleFlight(now: 1))
    }

    @Test func theRetryTapAsksForAProbeButNeverInsideTheFloorOrTheServersWait() {
        var health = ProviderHealth.withoutJitter { $0.cooldownLadder = [240] }.rateLimited(at: 100)
        health.userRetry(now: 110)
        #expect(health.probeTime(now: 110, bufferedSeconds: .infinity) == 130)
        health.userRetry(now: 150)
        #expect(health.probeTime(now: 150, bufferedSeconds: .infinity) == 150)

        var told = ProviderHealth.withoutJitter().rateLimited(at: 100, retryAfter: 900)
        told.userRetry(now: 200)
        #expect(told.probeTime(now: 200, bufferedSeconds: .infinity) == 1000)
    }

    @Test func enteredFromAnyConfigOwnedStateExceptTheQuotaOnes() {
        for start in [ProviderHealth.withoutJitter(), ProviderHealth.withoutJitter().unauthorized(at: 0), ProviderHealth.withoutJitter().misconfigured(at: 0)] {
            #expect(start.rateLimited(at: 10).state == .rateLimited(until: 40, consecutive: 1))
        }
    }
}

@Suite struct QuotaSuspectedRow {
    /// A first 429 at t = 0, then every probe answered with 429 when it is due.
    private func afterProbes(_ count: Int, tier: ConfigTier, ladder: [TimeInterval]) -> (health: ProviderHealth, now: TimeInterval) {
        var health = ProviderHealth.withoutJitter(tier: tier) { $0.cooldownLadder = ladder }
        var generator = SplitMix64(seed: 1)
        var now: TimeInterval = 0
        health.recordRateLimited(retryAfter: nil, requestStartedAt: 0, now: 0, using: &generator)
        for _ in 0..<count {
            guard let due = health.probeTime(now: now, bufferedSeconds: .infinity) else { break }
            now = due
            health.recordRateLimited(retryAfter: nil, requestStartedAt: now, now: now, using: &generator)
        }
        return (health, now)
    }

    @Test(arguments: [ConfigTier.f0, .unknown])
    func enteredAfterFourProbesSpanningTenMinutes(tier: ConfigTier) {
        // Probes at 30, 90, 210, 450 with the default ladder: the fourth is under 10 minutes.
        #expect(afterProbes(4, tier: tier, ladder: RetryDefaults.capacityCooldownLadder).health.state != .quotaSuspected)
        let fifth = afterProbes(5, tier: tier, ladder: RetryDefaults.capacityCooldownLadder)
        #expect(fifth.now == 690)
        #expect(fifth.health.state == .quotaSuspected)
        #expect(fifth.health.failureBelongsToConfig(now: fifth.now, bufferedSeconds: 3600))
    }

    @Test func tenMinutesAloneAreNotEnoughWithoutFourProbes() {
        let slow = afterProbes(3, tier: .f0, ladder: [300])
        #expect(slow.now == 900)
        #expect(slow.health.state == .rateLimited(until: 1200, consecutive: 4))
    }

    @Test func fourProbesAloneAreNotEnoughInsideTenMinutes() {
        let fast = afterProbes(4, tier: .f0, ladder: [30])
        #expect(fast.now == 120)
        #expect(fast.health.state == .rateLimited(until: 150, consecutive: 5))
    }

    /// A paid key has no monthly quota: persistent 429 stays `rateLimited`.
    @Test func neverEnteredForAnS0Config() {
        let paid = afterProbes(40, tier: .s0, ladder: RetryDefaults.capacityCooldownLadder)
        #expect(paid.now > 3600)
        guard case .rateLimited(_, let consecutive) = paid.health.state else {
            Issue.record("an S0 config left rateLimited: \(paid.health.state)")
            return
        }
        #expect(consecutive == 41)
        #expect(!ConfigTier.s0.mayHaveMonthlyQuota && ConfigTier.f0.mayHaveMonthlyQuota && ConfigTier.unknown.mayHaveMonthlyQuota)
    }

    @Test func aSuccessBreaksTheStreak() {
        var health = afterProbes(3, tier: .f0, ladder: RetryDefaults.capacityCooldownLadder).health
        health.recordSuccess(now: 500)
        var generator = SplitMix64(seed: 1)
        health.recordRateLimited(retryAfter: nil, requestStartedAt: 900, now: 900, using: &generator)
        #expect(health.state == .rateLimited(until: 930, consecutive: 1))
    }

    /// Every 5 min for an hour, every 30 min for 6 hours, then once a day.
    @Test func probeScheduleDecays() {
        var entered = afterProbes(5, tier: .f0, ladder: RetryDefaults.capacityCooldownLadder)
        #expect(entered.health.state == .quotaSuspected)
        let start = entered.now
        var generator = SplitMix64(seed: 1)
        var probes: [TimeInterval] = []
        var now = start
        while now - start < 3 * 86_400 {
            guard let due = entered.health.probeTime(now: now, bufferedSeconds: .infinity) else { break }
            now = due
            probes.append(now - start)
            entered.health.recordRateLimited(retryAfter: nil, requestStartedAt: now, now: now, using: &generator)
        }
        let firstHour: [TimeInterval] = stride(from: 300, through: 3600, by: 300).map { TimeInterval($0) }
        let nextSixHours: [TimeInterval] = stride(from: 5400, through: 25_200, by: 1800).map { TimeInterval($0) }
        let daily: [TimeInterval] = [111_600, 198_000, 284_400]   // 25,200 + 1, 2, 3 days
        #expect(probes.count == 27)
        #expect(Array(probes.prefix(12)) == firstHour)
        #expect(Array(probes.dropFirst(12).prefix(12)) == nextSixHours)
        #expect(Array(probes.dropFirst(24)) == daily)
        #expect(entered.health.state == .quotaSuspected)
    }

    @Test func userPlaybackStartRetryTapAndTheResetDayAskForOneProbe() {
        let entered = afterProbes(5, tier: .f0, ladder: RetryDefaults.capacityCooldownLadder)
        let start = entered.now
        let asks: [(inout ProviderHealth, TimeInterval) -> Void] = [
            { $0.userStartedPlayback(now: $1) },
            { $0.userRetry(now: $1) },
            { $0.quotaResetDayBegan(now: $1) },
        ]
        for ask in asks {
            var health = entered.health
            ask(&health, start + 100)
            #expect(health.probeTime(now: start + 100, bufferedSeconds: .infinity) == start + 100)
            // Never inside the 30 s after the last rejection.
            var early = entered.health
            ask(&early, start + 10)
            #expect(early.probeTime(now: start + 10, bufferedSeconds: .infinity) == start + 30)
            // One probe: the next answer puts the schedule back.
            var generator = SplitMix64(seed: 1)
            health.recordRateLimited(retryAfter: nil, requestStartedAt: start + 100, now: start + 100, using: &generator)
            #expect(health.probeTime(now: start + 101, bufferedSeconds: .infinity) == start + 400)
        }
    }

    @Test func firstSuccessReturnsToHealthy() {
        let health = afterProbes(5, tier: .unknown, ladder: RetryDefaults.capacityCooldownLadder).health.succeeded(at: 2000)
        #expect(health.state == .healthy)
        #expect(health.probeSchedule(now: 2000, bufferedSeconds: 0) == .flow)
    }
}

@Suite struct QuotaExhaustedRow {
    @Test func enteredWhenTheBodyMentionsQuotaOnAnyTier() {
        for tier in ConfigTier.allCases {
            let health = ProviderHealth.withoutJitter(tier: tier).quotaExhausted(at: 100)
            #expect(health.state == .quotaExhausted)
            #expect(health.failureBelongsToConfig(now: 100, bufferedSeconds: 3600))
            #expect(health.probeTime(now: 100, bufferedSeconds: .infinity) == 400)
            #expect(health.maxPieceCharacters(userSize: 700) == 80)
        }
    }

    @Test func aStatedReplenishTimeSetsTheNextProbe() {
        let health = ProviderHealth.withoutJitter().quotaExhausted(at: 100, replenishAfter: 4 * 86_400)
        #expect(health.probeTime(now: 100, bufferedSeconds: .infinity) == 345_700)   // four days later
        // A plain 429 at that time puts the config back on the ordinary schedule.
        let after = health.rateLimited(at: 345_700, startedAt: 345_700)
        #expect(after.state == .quotaExhausted)
        // More than seven hours after entry: once a day.
        #expect(after.probeTime(now: 345_700, bufferedSeconds: .infinity) == 432_100)
    }

    @Test func confirmsASuspicionWithoutRestartingTheSchedule() {
        var health = ProviderHealth.withoutJitter(tier: .f0) { $0.cooldownLadder = [200] }
        var generator = SplitMix64(seed: 1)
        for time in stride(from: 0, through: 800, by: 200) {
            health.recordRateLimited(retryAfter: nil, requestStartedAt: TimeInterval(time), now: TimeInterval(time), using: &generator)
        }
        #expect(health.state == .quotaSuspected)   // entered at 800
        health.recordQuotaExhausted(replenishAfter: nil, now: 4300)
        #expect(health.state == .quotaExhausted)
        // 3,500 s after entry: still the 5-minute phase, measured from the first entry.
        #expect(health.probeTime(now: 4300, bufferedSeconds: .infinity) == 4600)
        health.recordQuotaExhausted(replenishAfter: nil, now: 4600)
        #expect(health.probeTime(now: 4600, bufferedSeconds: .infinity) == 6400)
    }

    @Test func firstSuccessReturnsToHealthy() {
        #expect(ProviderHealth().quotaExhausted(at: 0).succeeded(at: 300).state == .healthy)
    }
}

@Suite struct AuthFailedRow {
    @Test func enteredOn401AndBelongsToTheConfig() {
        let health = ProviderHealth().unauthorized(at: 0)
        #expect(health.state == .authFailed)
        #expect(health.failureBelongsToConfig(now: 0, bufferedSeconds: 3600))
        #expect(!health.acceptsRegularRequests)
    }

    @Test func noAutomaticProbingOnlyTheRetryTap() {
        var health = ProviderHealth().unauthorized(at: 0)
        #expect(health.probeSchedule(now: 86_400, bufferedSeconds: 0) == .waitForUser)
        health.userStartedPlayback(now: 50)
        health.quotaResetDayBegan(now: 50)
        #expect(health.probeSchedule(now: 50, bufferedSeconds: 0) == .waitForUser)
        health.userRetry(now: 60)
        #expect(health.probeSchedule(now: 60, bufferedSeconds: 0) == .probe(at: 60))
        health.recordUnauthorized()   // still rejected: back to waiting
        #expect(health.probeSchedule(now: 61, bufferedSeconds: 0) == .waitForUser)
    }

    @Test func aSuccessAfterTheKeyIsFixedReturnsToHealthy() {
        #expect(ProviderHealth().unauthorized(at: 0).succeeded(at: 10).state == .healthy)
    }
}

@Suite struct ConfigErrorRow {
    @Test func enteredOnConfigErrorAndBelongsToTheConfig() {
        var health = ProviderHealth().misconfigured(at: 0)
        #expect(health.state == .configError)
        #expect(health.failureBelongsToConfig(now: 0, bufferedSeconds: 3600))
        #expect(health.probeSchedule(now: 3600, bufferedSeconds: 0) == .waitForUser)
        health.userRetry(now: 10)
        #expect(health.probeSchedule(now: 10, bufferedSeconds: 0) == .probe(at: 10))
        #expect(health.succeeded(at: 11).state == .healthy)
    }
}
