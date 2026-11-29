import CoreModel
import Foundation
import Synchronization
import Testing
@testable import TTSControl

/// Waits that belong to the config (the wait after a 429, Retry-After, the quota schedule)
/// are not cut short by signs that the network is fine, and a probe of such a config still
/// needs a proven link.
@Suite struct ConfigOwnedWaits {
    enum NetworkTrigger: CaseIterable {
        case pathChanged, foreground, otherSuccessOnHost, resumed

        func fire(_ h: GateHarness, round: Int) {
            switch self {
            case .pathChanged: h.gate.pathChanged(to: round % 2 == 0 ? .cellular : .wifi, now: h.now)
            case .foreground: h.gate.foreground(now: h.now)
            case .otherSuccessOnHost: h.gate.hostAnswered(GateHarness.host, now: h.now)
            case .resumed: h.gate.resumedFromSuspension(now: h.now)
            }
        }
    }

    private func rateLimitedHarness(retryAfter: TimeInterval?) throws -> GateHarness {
        let h = GateHarness(configs: ["a", "b"])
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 600)
        h.warmUp()
        h.advance(to: 100)
        h.check()
        let started = try #require(h.begin())
        let settlement = try #require(h.finish(started.token, .http(429, hints: ServerHints(retryAfter: retryAfter))))
        #expect(settlement.wasRateLimited && !settlement.refundLimiterSlot && settlement.usage.lost == 0)
        return h
    }

    @Test(arguments: NetworkTrigger.allCases)
    func aNetworkTriggerLeavesTheWaitAfterA429Alone(trigger: NetworkTrigger) throws {
        let h = try rateLimitedHarness(retryAfter: 200)
        #expect(h.state() == .rateLimited(until: 300, consecutive: 1))
        for round in 0..<20 {
            h.advance(to: 110 + TimeInterval(round) * 9)
            trigger.fire(h, round: round)
            #expect(h.action() == .sendNothing(.cooldown, wakeAt: 300))
            #expect(h.check() == false)
        }
    }

    @Test(arguments: NetworkTrigger.allCases)
    func aNetworkTriggerLeavesTheQuotaScheduleAlone(trigger: NetworkTrigger) throws {
        let h = GateHarness()
        h.warmUp()
        h.advance(to: 100)
        h.check()
        let started = try #require(h.begin())
        h.finish(started.token, .http(403, hints: ServerHints(bodyMentionsQuota: true)))
        #expect(h.state() == .quotaExhausted)
        for round in 0..<30 {
            h.advance(to: 110 + TimeInterval(round) * 9)
            trigger.fire(h, round: round)
            #expect(h.action() == .sendNothing(.quotaSchedule, wakeAt: 400))
        }
    }

    /// Probes whenever the gate allows one, answering each with 429 plus a quota body,
    /// while a network trigger fires every `every` seconds. Returns the probe times.
    private func quotaProbeTimes(trigger: NetworkTrigger?, every: Int) throws -> [TimeInterval] {
        let h = GateHarness()
        h.demand = AudioDemand(isPlaying: true, localVoiceActive: true, bufferedSeconds: 0)
        h.warmUp()
        let quota = TextResult.http(403, hints: ServerHints(bodyMentionsQuota: true))
        let first = try #require(h.begin())
        h.finish(first.token, quota)
        var times: [TimeInterval] = []
        for second in 1...3600 {
            h.advance(to: TimeInterval(second))
            if let trigger, second % every == 0 { trigger.fire(h, round: second / every) }
            h.check()
            if let probe = h.begin() {
                #expect(probe.permit.isProbe && probe.permit.maxCharacters == 80)
                times.append(h.now)
                h.finish(probe.token, quota)
            }
        }
        return times
    }

    @Test func aSecondaryKeyInTheSameRegionDoesNotMakeTheExhaustedPrimaryBeProbed() throws {
        let reference = try quotaProbeTimes(trigger: nil, every: 5)
        #expect(reference == (1...12).map { TimeInterval($0) * 300 })   // every 5 minutes for the first hour
        for trigger in NetworkTrigger.allCases {
            #expect(try quotaProbeTimes(trigger: trigger, every: 5) == reference)
            // A link that flaps every 25 s.
            #expect(try quotaProbeTimes(trigger: trigger, every: 25) == reference)
        }
    }

    @Test func theServersRetryAfterIsWaitedOutEvenWithAnEmptyBuffer() throws {
        let h = try rateLimitedHarness(retryAfter: 900)
        h.demand = AudioDemand(isPlaying: true, bufferedSeconds: 0)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 1000))
        h.gate.userRetry(now: h.now)
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 1000))
        // The buffer will not last: playback moves down the online list instead (PLAN 5.4).
        #expect(h.gate.selection(current: "a", now: h.now, bufferedSeconds: 0) == .use("b"))
    }

    @Test func theUserCanStillAskForAProbe() throws {
        let h = try rateLimitedHarness(retryAfter: nil)   // capacity: 30 s
        h.gate.setTier(.s0, for: "a")
        h.advance(to: 130)
        #expect(h.send("a", .http(429)) == 80)            // 60 s
        h.advance(to: 190)
        #expect(h.send("a", .http(429)) == 80)            // 120 s: until 310
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 310))
        h.advance(to: 200)
        h.gate.userRetry(now: h.now)
        // One probe, but never inside the 30 s after the 429.
        #expect(h.action() == .sendNothing(.cooldown, wakeAt: 220))
        h.advance(to: 220)
        #expect(h.check())
        #expect(try #require(h.action().textPermit).isProbe)
    }

    /// A probe is text: with the link unproven a check comes first, and a failed check
    /// means no probe is sent.
    @Test func aProbeOfARateLimitedConfigWaitsForAPassedCheck() throws {
        let h = try rateLimitedHarness(retryAfter: 60)
        h.advance(to: 160)
        #expect(h.action().checkPermit != nil)
        #expect(h.begin() == nil)
        h.check("a", .noAnswer)
        #expect(h.state() == .rateLimited(until: 160, consecutive: 1))   // the config's own state is unchanged
        for _ in 0..<60 {
            h.advance(1)
            h.check("a", .noAnswer)
            #expect(h.begin() == nil)
        }
        #expect(h.textTimes.count == 2)   // the warm-up piece and the one that got the 429
        // With no path the wait is frozen like everything else.
        h.gate.pathChanged(to: .none, now: h.now)
        #expect(h.action() == .sendNothing(.offline, wakeAt: nil))
    }
}

/// A link that was failing before a rejection is still unproven after it.
@Suite struct DoubtfulLinkSurvivesARejection {
    @Test func aSuccessAfterDegradedThen429StartsTheRecoveryLadder() throws {
        let h = GateHarness()
        h.startDegraded()
        #expect(h.send("a", .http(429)) == 80)
        #expect(h.state() == .rateLimited(until: 35, consecutive: 1))
        h.advance(to: 35)
        // The probe is answered: the config is fine again, the link still has to prove itself.
        #expect(h.send() == 80)
        #expect(h.gate.health(for: "a")?.state == .healthy)
        #expect(h.state() == .recovering)
        #expect(h.send() == 150)
    }

    @Test func alsoThroughQuotaAndKeyRejections() throws {
        for rejection in [TextResult.http(403, hints: ServerHints(bodyMentionsQuota: true)), .http(401)] {
            let h = GateHarness()
            h.startDegraded()
            #expect(h.send("a", rejection) == 80)
            h.advance(400)
            h.gate.userRetry(now: h.now)
            #expect(h.send() == 80)
            #expect(h.state() == .recovering)
        }
    }

    @Test func aProbeLostInTransportMakesTheLinkDegradedAndKeepsTheConfigsState() throws {
        let h = GateHarness()
        h.warmUp()
        #expect(h.send("a", .http(429)) == 700)
        h.advance(to: 30)
        #expect(h.send("a", .possiblySent()) == 80)
        #expect(h.state() == .rateLimited(until: 30, consecutive: 1))
        #expect(h.gate.lostInWindow(now: h.now) == 200)
        // The probe was at the smallest size: rule 4's gap applies before the next one.
        #expect(h.action() == .sendNothing(.lossBackoff, wakeAt: 45))
        h.advance(to: 45)
        #expect(h.send() == 1)          // one sentence: the lost probe delivered nothing
        #expect(h.state() == .recovering)
    }
}

@Suite struct RefundOnlyWhatIsInFlight {
    private func granted(_ limiter: SlidingWindowRateLimiter) -> RateLimitTicket? {
        if case .granted(let ticket) = limiter.tryAcquire(.playback, isPlaying: true) { ticket } else { nil }
    }

    @Test func aCompletedRequestCannotBeRefunded() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(clock: clock)
        var tickets: [RateLimitTicket] = []
        for _ in 0..<18 {
            let ticket = try #require(granted(limiter))
            limiter.completed(ticket)
            tickets.append(ticket)
            clock.advance(by: 1)
        }
        #expect(limiter.usage().startsInWindow == 18)
        tickets.forEach(limiter.refund)
        #expect(limiter.usage().startsInWindow == 18)
        #expect(granted(limiter) == nil)
    }

    @Test func aSecondRefundChangesNothing() throws {
        let clock = ManualTimeSource()
        let limiter = SlidingWindowRateLimiter(clock: clock)
        let first = try #require(granted(limiter))
        limiter.refund(first)
        #expect(limiter.usage().startsInWindow == 0)
        clock.advance(by: 1)
        let second = try #require(granted(limiter))
        // A stale copy of the first ticket, refunded again by a racing callback.
        limiter.refund(first)
        limiter.refund(RateLimitTicket(id: second.id, requestClass: .download, startedAt: 0))
        #expect(limiter.usage().startsInWindow == 0)   // that one was in flight: refunded once
        limiter.refund(second)
        #expect(limiter.usage().startsInWindow == 0)
    }

    @Test(arguments: 0...6)
    func downloadsAreNeverShutOutByASmallRequestsPerMinute(requestsPerMinute: Int) {
        let configuration = RateLimiterConfiguration(requestsPerMinute: requestsPerMinute)
        #expect(configuration.downloadMaxStartsPerWindow >= 1)
        #expect(configuration.downloadMaxStartsPerWindow <= configuration.maxStartsPerWindow)
        let limiter = SlidingWindowRateLimiter(configuration: configuration, clock: ManualTimeSource())
        guard case .granted = limiter.tryAcquire(.download, isPlaying: false) else {
            Issue.record("a download must be possible at \(requestsPerMinute) requests per minute")
            return
        }
    }
}

private struct StoreBusy: Error {}

/// A store whose reads and writes can be made to fail.
private final class BusyStore: UsageStore {
    private let inner = InMemoryUsageStore()
    private let failingReads = Mutex(0)
    private let saves = Mutex(0)

    var saveCount: Int { saves.withLock { $0 } }

    func failNextReads(_ count: Int) { failingReads.withLock { $0 = count } }

    func put(_ totals: UsageTotals, for key: UsageRecordKey) { inner.saveTotals(totals, for: key) }

    func stored(_ key: UsageRecordKey) -> UsageTotals? { inner.loadTotals(for: key) }

    func loadTotals(for key: UsageRecordKey) throws -> UsageTotals? {
        let fail = failingReads.withLock { remaining -> Bool in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if fail { throw StoreBusy() }
        return inner.loadTotals(for: key)
    }

    func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) throws {
        saves.withLock { $0 += 1 }
        inner.saveTotals(totals, for: key)
    }

    func loadLossRecord(keyFingerprint: String) throws -> [RecordedLoss] {
        inner.loadLossRecord(keyFingerprint: keyFingerprint)
    }

    func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) throws {
        inner.saveLossRecord(losses, keyFingerprint: keyFingerprint)
    }
}

@Suite struct LedgerReadFailures {
    private let period = UsagePeriod(year: 2026, month: 11, day: 1)
    private var key: UsageRecordKey { UsageRecordKey(keyFingerprint: "key-a", period: period) }

    private func makeLedger(_ store: BusyStore) -> UsageLedger {
        let date = utcDate(2026, 11, 28, 12)
        return UsageLedger(keyFingerprint: "key-a", store: store, clock: ManualTimeSource(), currentDate: { date })
    }

    @Test func aFailedReadDoesNotWipeTheMonth() async {
        let store = BusyStore()
        store.put(UsageTotals(committed: 400_000, lost: 7), for: key)
        store.failNextReads(1)
        let ledger = makeLedger(store)

        let reservation = await ledger.reserve(billable: 100)
        // The record could not be read: nothing was written over it.
        #expect(store.stored(key) == UsageTotals(committed: 400_000, lost: 7))
        #expect(await ledger.lastLoadFailed)

        // The next change reads it and adds what happened meanwhile.
        await ledger.commit(reservation)
        #expect(await !ledger.lastLoadFailed)
        #expect(await ledger.totals() == UsageTotals(committed: 400_100, lost: 7))
        #expect(store.stored(key) == UsageTotals(committed: 400_100, lost: 7))
    }

    @Test func changesMadeWhileTheStoreCannotBeReadAreKeptAndMerged() async {
        let store = BusyStore()
        store.put(UsageTotals(committed: 1000, lost: 10, pending: 5), for: key)
        store.failNextReads(5)
        let ledger = makeLedger(store)

        let first = await ledger.reserve(billable: 100)    // read 1 fails
        let second = await ledger.reserve(billable: 30)    // read 2 fails
        let third = await ledger.reserve(billable: 8)      // read 3 fails
        await ledger.commit(first)                          // read 4 fails
        await ledger.markLost(second)                       // read 5 fails
        #expect(store.saveCount == 0)
        #expect(await ledger.lastLoadFailed)
        #expect(store.stored(key) == UsageTotals(committed: 1000, lost: 10, pending: 5))

        // Readable again: stored figures plus the changes; the old process's pending is lost.
        #expect(await ledger.totals() == UsageTotals(committed: 1100, lost: 45, pending: 8))
        #expect(await !ledger.lastLoadFailed)
        #expect(store.stored(key) == UsageTotals(committed: 1100, lost: 45, pending: 8))
        await ledger.commit(third)
        #expect(store.stored(key) == UsageTotals(committed: 1108, lost: 45, pending: 0))
    }

    @Test func aCalibrationMadeWhileUnreadableWinsOverTheStoredFigure() async {
        let store = BusyStore()
        store.put(UsageTotals(committed: 1000, lost: 10), for: key)
        store.failNextReads(2)
        let ledger = makeLedger(store)
        await ledger.setCommitted(250_000)                  // read 1 fails
        let reservation = await ledger.reserve(billable: 40) // read 2 fails
        await ledger.commit(reservation)
        #expect(await ledger.totals() == UsageTotals(committed: 250_040, lost: 10))
        #expect(store.stored(key) == UsageTotals(committed: 250_040, lost: 10))
    }

    @Test func aMissingRecordIsNotAFailure() async {
        let store = BusyStore()
        let ledger = makeLedger(store)
        let reservation = await ledger.reserve(billable: 12)
        #expect(await !ledger.lastLoadFailed)
        #expect(store.stored(key) == UsageTotals(pending: 12))
        await ledger.commit(reservation)
        #expect(store.stored(key) == UsageTotals(committed: 12))
    }
}
