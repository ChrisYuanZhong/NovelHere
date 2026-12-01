import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSControl
@testable import ListeningScheduler

// PLAN 6.7 `quotaSuspected`: a quota state is probed on its schedule "plus once a day and on
// the reset day". A process that lives across the key's reset day (the app left playing, a
// download in the background) tells the gate when the key's usage month moves on, so the
// probe comes at the reset instead of at the schedule's next step (5 minutes here, a day
// once the state is old).

@Suite struct QuotaResetDayTests {
    /// The usage month of `fp-a` (reset day 1, UTC) that ends at 2027-02-01 00:00.
    static let reset = Date(timeIntervalSince1970: 1_801_440_000)

    @Test func aQuotaStateIsProbedWhenTheResetDayBegins() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        harness.dates.set(Self.reset.addingTimeInterval(-120))
        await harness.start()
        await harness.listen(.playing, at: 0, stayed: 60)
        harness.dates.advance(by: 1)
        await harness.advance(by: 1)
        try #require(!harness.requests.isEmpty)
        for index in harness.requests.indices { harness.provider.deliver(SameVoiceTests.quota(), to: index) }
        await harness.settle()
        try #require(await harness.scheduler.gate.health(for: "a")?.state == .quotaExhausted)
        let sent = harness.requests.count
        let refusedAt = harness.clock.now()
        // The scheduler's timer wakes at the end of the month at the latest.
        let resetOnClock = refusedAt + Self.reset.timeIntervalSince(harness.dates.now())
        let monthEnds = try #require(await harness.scheduler.usagePeriodsEndAt)
        #expect(abs(monthEnds - resetOnClock) < 1e-6)
        let deadline = try #require(await harness.scheduler.timerDeadline)
        #expect(deadline <= resetOnClock + 1e-6)

        while harness.requests.count == sent, harness.clock.now() < refusedAt + 280 {
            harness.dates.advance(by: 5)
            await harness.advance(by: 5)
        }
        // One probe, just after the reset, well before the schedule's 5 minutes.
        #expect(harness.requests.count == sent + 1)
        #expect(harness.dates.now() >= Self.reset)
        #expect(harness.clock.now() < resetOnClock + 10)
        #expect(harness.requests.last.map { $0.request.text.count <= RequestSize.smallPieceCharacters } == true)
    }

    /// A month that moved on because the reset day was edited is no reset day: nothing is
    /// probed before the schedule says so.
    @Test func aMonthThatMovedBecauseTheResetDayChangedIsNoResetDay() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.playing, at: 0, stayed: 60)
        await harness.advance(by: 1)
        try #require(!harness.requests.isEmpty)
        for index in harness.requests.indices { harness.provider.deliver(SameVoiceTests.quota(), to: index) }
        await harness.settle()
        try #require(await harness.scheduler.gate.health(for: "a")?.state == .quotaExhausted)
        let sent = harness.requests.count
        let refusedAt = harness.clock.now()
        // 15 January: a reset day of 10 starts the period of 10 January, not of 1 January.
        var edited = Configs.a
        edited.usageResetDay = 10
        await harness.scheduler.setConfigs([edited])
        await harness.settle()
        await harness.advance(by: 60)
        #expect(harness.requests.count == sent)
        while harness.requests.count == sent, harness.clock.now() < refusedAt + 400 {
            await harness.advance(by: 5)
        }
        #expect(harness.clock.now() >= refusedAt + 300)
    }
}
