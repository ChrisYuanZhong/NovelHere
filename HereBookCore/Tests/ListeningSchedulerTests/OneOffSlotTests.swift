import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
@testable import ListeningScheduler

// design-2 §7.4 step 3: a call outside playback (the voice list, Play Sample) takes a
// `.voiceList` slot of its key's limiter, waiting at most 5 s, and the key's ledger.

@Suite struct OneOffSlotTests {
    /// A free slot comes at once, without waiting on the clock; it counts in the key's
    /// window and spacing, shared with a config on the same key.
    @Test func aFreeSlotComesAtOnceAndSharesTheKeysLimiter() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let slot = try #require(await harness.scheduler.oneOffSlot(keyFingerprint: "fp-a"))
        let limiter = try #require(await harness.scheduler.keys["fp-a"]?.limiter)
        #expect(limiter.usage().startsInWindow == 1)
        #expect(limiter.usage().inFlight[.voiceList] == 1)
        // Playback on the same key waits for the 1 s spacing after it.
        guard case .refused(let retry) = limiter.tryAcquire(.interactive, isPlaying: true) else {
            Issue.record("granted inside the spacing after the one-off call")
            return
        }
        #expect(retry == harness.clock.now() + 1)
        slot.settle(refund: false)
        #expect(limiter.usage().inFlight[.voiceList, default: 0] == 0)
        #expect(limiter.usage().startsInWindow == 1)
    }

    /// Nothing sent: the start goes back.
    @Test func aRefundGivesTheStartBack() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let slot = try #require(await harness.scheduler.oneOffSlot(keyFingerprint: "fp-a"))
        slot.settle(refund: true)
        let limiter = try #require(await harness.scheduler.keys["fp-a"]?.limiter)
        #expect(limiter.usage().startsInWindow == 0)
    }

    /// A key no config has yet (the setup's unsaved key) gets its resources, kept for the
    /// process: the config added later on that key shares the limiter and the ledger.
    @Test func anUnseenKeyGetsResourcesThatTheConfigAddedLaterShares() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([])
        let slot = try #require(await harness.scheduler.oneOffSlot(
            keyFingerprint: "fp-new", terms: KeyTerms(requestsPerMinute: 10, resetDay: 5)))
        let reservation = await slot.ledger.reserve(billable: 120)
        _ = await slot.ledger.settle(reservation, received: 120, lost: 0)
        slot.settle(refund: false)
        let config = SchedulerConfig(id: "n", azure: Configs.azureA, tier: .f0, requestsPerMinute: 10, keyFingerprint: "fp-new")
        await harness.scheduler.setConfigs([config])
        let resources = try #require(await harness.scheduler.keys["fp-new"])
        #expect(resources.ledger === slot.ledger)
        #expect(resources.limiter.usage().startsInWindow == 1)
        #expect(await slot.ledger.resetDay == 5)
    }

    /// The class allows one call in flight: a second waits on the clock and gets the slot
    /// when the first ends within 5 s; otherwise nil ("Azure is busy").
    @Test func aSecondCallWaitsAtMostFiveSeconds() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        let first = try #require(await harness.scheduler.oneOffSlot(keyFingerprint: "fp-a"))
        let scheduler = harness.scheduler
        let waiting = Task { await scheduler.oneOffSlot(keyFingerprint: "fp-a") }
        for _ in 0..<20 where harness.clock.sleeperCount == 0 { await Task.yield() }
        harness.clock.advance(by: 2)
        first.settle(refund: false)
        harness.clock.advance(by: 0.5)
        let second = try #require(await waiting.value)
        second.settle(refund: false)

        // Nobody ends the first call: after 5 s, nil. (Past the spacing first, so the held
        // slot comes at once.)
        harness.clock.advance(by: 1.5)
        let held = try #require(await harness.scheduler.oneOffSlot(keyFingerprint: "fp-a", waitSeconds: 5))
        let busy = Task { await scheduler.oneOffSlot(keyFingerprint: "fp-a") }
        for step in 0..<30 {
            for _ in 0..<20 { await Task.yield() }
            harness.clock.advance(by: 0.25)
            if step > 25 { break }
        }
        #expect(await busy.value == nil)
        held.settle(refund: false)
    }

    /// Owner question 28: a key whose limiter lets one request at a time be in flight
    /// (Requests at Once 1) says so, so a call that got no slot is worded "answering another
    /// request" rather than "busy". A key with no such cap, or one not seen yet, does not.
    @Test func aOneAtATimeKeySaysSo() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start([])
        #expect(await !harness.scheduler.answersOneAtATime(keyFingerprint: "fp-one"))
        let one = try #require(await harness.scheduler.oneOffSlot(
            keyFingerprint: "fp-one", terms: KeyTerms(maxRequestsAtOnce: 1)))
        one.settle(refund: true)
        #expect(await harness.scheduler.answersOneAtATime(keyFingerprint: "fp-one"))
        let any = try #require(await harness.scheduler.oneOffSlot(keyFingerprint: "fp-any"))
        any.settle(refund: true)
        #expect(await !harness.scheduler.answersOneAtATime(keyFingerprint: "fp-any"))
        let two = try #require(await harness.scheduler.oneOffSlot(
            keyFingerprint: "fp-two", terms: KeyTerms(maxRequestsAtOnce: 2)))
        two.settle(refund: true)
        #expect(await !harness.scheduler.answersOneAtATime(keyFingerprint: "fp-two"))
    }
}
