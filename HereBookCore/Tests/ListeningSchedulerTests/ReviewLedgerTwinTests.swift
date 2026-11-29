import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Testing
import TTSConfig
import TTSControl
@testable import ListeningScheduler

/// Review probe: PLAN 6.6, one ledger per key. A config removed while its request was in
/// flight and added again (the same key) got a second `UsageLedger` for the same stored
/// record while the first still held the reservation. The second one read the first's
/// pending reservation as one "left by an earlier process" and booked it lost; the two then
/// overwrote each other's totals. Both requests arrive whole: nothing may be lost.
@Suite struct ReviewLedgerTwinTests {
    @Test func aConfigRemovedAndAddedBackWhileItsRequestIsInFlightCountsBothRequests() async throws {
        let harness = try SchedulerHarness()
        defer { harness.removeFiles() }
        await harness.start()
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 0, rate: 1.5)
        await harness.advance(by: 0.6)
        try #require(harness.requests.count == 1)
        let first = BillableCounter.count(text: harness.requests[0].request.text, config: harness.requests[0].request.config)

        await harness.scheduler.setConfigs([])
        await harness.scheduler.setConfigs([Configs.a])
        await harness.settle()
        let ledger = try #require(await harness.scheduler.ledger(forKey: "fp-a"))
        // The request in flight is still pending, not "left by an earlier process".
        #expect(await ledger.totals() == UsageTotals(pending: first))

        await harness.answer(0, with: Responses.whole(Fixture.audio))
        // A seek elsewhere: the config buys a first piece there, on the same key.
        await harness.listen(.waitingForNetwork(since: harness.clock.now()), at: 60, generation: 2, rate: 1.5)
        await harness.advance(by: 5)
        try #require(harness.requests.count == 2)
        await harness.answer(1, with: Responses.whole(Fixture.audio(copies: 2)))
        await harness.advance(by: 1)
        #expect(harness.requestDiagnostics().prefix(2).map(\.outcome) == [.complete, .complete])

        let counted = harness.requests.prefix(2).map { BillableCounter.count(text: $0.request.text, config: $0.request.config) }
        let totals = await ledger.totals()
        #expect(totals.lost == 0, "ledger \(totals), counted \(counted)")
        #expect(totals.committed == counted.reduce(0, +), "ledger \(totals), counted \(counted)")
        #expect(await harness.scheduler.ledger(forKey: "fp-a") === ledger)
    }
}
