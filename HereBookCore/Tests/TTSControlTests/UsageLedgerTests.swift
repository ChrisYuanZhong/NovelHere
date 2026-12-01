import CoreModel
import Foundation
import Synchronization
import Testing
@testable import TTSControl

private struct StoreDown: Error {}

/// A store whose writes can be made to fail.
private final class FlakyStore: UsageStore {
    private let inner = InMemoryUsageStore()
    private let failing = Mutex(false)

    func setFailing(_ value: Bool) { failing.withLock { $0 = value } }

    func loadTotals(for key: UsageRecordKey) throws -> UsageTotals? {
        inner.loadTotals(for: key)
    }

    func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) throws {
        if failing.withLock({ $0 }) { throw StoreDown() }
        inner.saveTotals(totals, for: key)
    }

    func loadLossRecord(keyFingerprint: String) throws -> [RecordedLoss] {
        if failing.withLock({ $0 }) { throw StoreDown() }
        return inner.loadLossRecord(keyFingerprint: keyFingerprint)
    }

    func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) throws {
        if failing.withLock({ $0 }) { throw StoreDown() }
        inner.saveLossRecord(losses, keyFingerprint: keyFingerprint)
    }
}

private func makeLedger(
    key: String = "key-a",
    resetDay: Int = 1,
    store: any UsageStore = InMemoryUsageStore(),
    clock: ManualTimeSource = ManualTimeSource(),
    date: ManualDate = ManualDate(utcDate(2026, 11, 28, 12))
) -> UsageLedger {
    UsageLedger(keyFingerprint: key, resetDay: resetDay, store: store, clock: clock, currentDate: { date.now })
}

@Suite struct UsagePeriodTests {
    @Test func monthStartsOnTheResetDayInUTC() {
        #expect(UsagePeriod.containing(utcDate(2026, 11, 28), resetDay: 1).id == "2026-11-01")
        #expect(UsagePeriod.containing(utcDate(2026, 11, 28), resetDay: 15).id == "2026-11-15")
        #expect(UsagePeriod.containing(utcDate(2026, 11, 10), resetDay: 15).id == "2026-10-15")
        #expect(UsagePeriod.containing(utcDate(2026, 11, 15), resetDay: 15).id == "2026-11-15")
        #expect(UsagePeriod.containing(utcDate(2026, 11, 14, 23, 59, 59), resetDay: 15).id == "2026-10-15")
    }

    @Test func periodBeforeTheResetDayInJanuaryBelongsToDecember() {
        let period = UsagePeriod.containing(utcDate(2027, 1, 5), resetDay: 15)
        #expect(period == UsagePeriod(year: 2026, month: 12, day: 15))
        #expect(period.next == UsagePeriod(year: 2027, month: 1, day: 15))
        #expect(period.start == utcDate(2026, 12, 15))
        #expect(period.end == utcDate(2027, 1, 15))
    }

    @Test func boundaryIsMidnightUTCNotLocalMidnight() {
        // 00:30 on 1 December in UTC+8 is still 30 November in UTC.
        let lateNovember = utcDate(2026, 11, 30, 16, 30)
        #expect(UsagePeriod.containing(lateNovember, resetDay: 1).id == "2026-11-01")
        #expect(UsagePeriod.containing(utcDate(2026, 11, 30, 23, 59, 59), resetDay: 1).id == "2026-11-01")
        #expect(UsagePeriod.containing(utcDate(2026, 12, 1), resetDay: 1).id == "2026-12-01")
    }

    @Test func resetDayIsClampedTo1Through28() {
        #expect(UsagePeriod.containing(utcDate(2026, 3, 30), resetDay: 31).id == "2026-03-28")
        #expect(UsagePeriod.containing(utcDate(2026, 3, 27), resetDay: 31).id == "2026-02-28")
        #expect(UsagePeriod.containing(utcDate(2026, 3, 30), resetDay: 0).id == "2026-03-01")
        #expect(UsagePeriod.containing(utcDate(2026, 3, 30), resetDay: -4).id == "2026-03-01")
    }

    /// A usage history is rebuilt from stored rows, which hold the period's id.
    @Test func aPeriodIsRebuiltFromItsID() {
        for period in [UsagePeriod(year: 2026, month: 12, day: 15), UsagePeriod(year: 2027, month: 1, day: 1),
                       UsagePeriod.containing(utcDate(2026, 3, 30), resetDay: 28)] {
            #expect(UsagePeriod(id: period.id) == period)
        }
        #expect(UsagePeriod(id: "2026-11-15")?.start == utcDate(2026, 11, 15))
        for text in ["", "2026-11", "2026-11-15-1", "2026-13-01", "2026-00-01", "2026-11-29", "2026-11-00",
                     "26-11-15", "2026-1-15", "2026-11-5", "２０２６-11-15", "2026-11-1x", "+026-11-15", "2026/11/15"] {
            #expect(UsagePeriod(id: text) == nil, "\(text)")
        }
    }

    @Test func periodsOrderChronologically() {
        let first = UsagePeriod(year: 2026, month: 12, day: 15)
        #expect(first < first.next)
        #expect(UsagePeriod(year: 2026, month: 2, day: 28) < UsagePeriod(year: 2026, month: 11, day: 1))
    }
}

@Suite struct UsageLedgerTests {
    @Test func reserveAtSendThenCommitReleaseOrLose() async {
        let ledger = makeLedger()
        let ok = await ledger.reserve(billable: 1400)
        let offline = await ledger.reserve(billable: 160)
        let timedOut = await ledger.reserve(billable: 600)
        #expect(await ledger.totals() == UsageTotals(committed: 0, lost: 0, pending: 2160))

        #expect(await ledger.commit(ok))
        #expect(await ledger.totals() == UsageTotals(committed: 1400, lost: 0, pending: 760))
        #expect(await ledger.release(offline))
        #expect(await ledger.totals() == UsageTotals(committed: 1400, lost: 0, pending: 600))
        #expect(await ledger.markLost(timedOut))
        #expect(await ledger.totals() == UsageTotals(committed: 1400, lost: 600, pending: 0))
    }

    @Test func aReservationSettlesOnlyOnce() async {
        let ledger = makeLedger()
        let id = await ledger.reserve(billable: 500)
        #expect(await ledger.commit(id))
        #expect(await ledger.commit(id) == false)
        #expect(await ledger.markLost(id) == false)
        #expect(await ledger.release(id) == false)
        #expect(await ledger.totals() == UsageTotals(committed: 500))
        #expect(await ledger.lostInLast(seconds: 3600) == 0)
    }

    @Test func negativeAmountsCountAsZero() async {
        let ledger = makeLedger()
        let id = await ledger.reserve(billable: -50)
        await ledger.commit(id)
        #expect(await ledger.totals() == UsageTotals())
    }

    @Test func lostInLastUsesTheMonotonicClock() async {
        let clock = ManualTimeSource()
        let ledger = makeLedger(clock: clock)
        await ledger.markLost(await ledger.reserve(billable: 300))
        clock.advance(by: 1800)
        await ledger.markLost(await ledger.reserve(billable: 200))
        await ledger.commit(await ledger.reserve(billable: 5000))

        #expect(await ledger.lostInLast(seconds: 3600) == 500)
        #expect(await ledger.lostInLast(seconds: 60) == 200)
        clock.advance(by: 1800.5)   // the first loss is now older than an hour
        #expect(await ledger.lostInLast(seconds: 3600) == 200)
        clock.advance(by: 1800)
        #expect(await ledger.lostInLast(seconds: 3600) == 0)
        #expect(await ledger.totals().lost == 500)   // the monthly total keeps it
    }

    @Test func monthRollsOverAtMidnightUTC() async {
        let date = ManualDate(utcDate(2026, 11, 30, 23, 59))
        let ledger = makeLedger(date: date)
        await ledger.commit(await ledger.reserve(billable: 1000))
        let november = await ledger.currentPeriod()
        #expect(november.id == "2026-11-01")

        date.set(utcDate(2026, 12, 1, 0, 0, 1))
        #expect(await ledger.currentPeriod().id == "2026-12-01")
        #expect(await ledger.totals() == UsageTotals())
        await ledger.commit(await ledger.reserve(billable: 70))
        #expect(await ledger.totals() == UsageTotals(committed: 70))
        #expect(await ledger.totals(for: november) == UsageTotals(committed: 1000))
    }

    @Test func monthRollsOverOnTheResetDay() async {
        let date = ManualDate(utcDate(2026, 11, 28))
        let ledger = makeLedger(resetDay: 20, date: date)
        await ledger.commit(await ledger.reserve(billable: 1000))
        #expect(await ledger.currentPeriod().id == "2026-11-20")

        date.set(utcDate(2026, 12, 19, 23, 59, 59))
        #expect(await ledger.totals() == UsageTotals(committed: 1000))
        date.set(utcDate(2026, 12, 20))
        #expect(await ledger.currentPeriod().id == "2026-12-20")
        #expect(await ledger.totals() == UsageTotals())
    }

    @Test func aRequestSentBeforeRolloverIsBookedToTheMonthItWasSentIn() async {
        let date = ManualDate(utcDate(2026, 11, 30, 23, 59, 58))
        let ledger = makeLedger(date: date)
        let sentInNovember = await ledger.reserve(billable: 1400)
        let lostInNovember = await ledger.reserve(billable: 300)
        let november = await ledger.currentPeriod()

        date.set(utcDate(2026, 12, 1, 0, 0, 3))
        #expect(await ledger.totals() == UsageTotals())
        await ledger.commit(sentInNovember)
        await ledger.markLost(lostInNovember)
        #expect(await ledger.totals() == UsageTotals())
        #expect(await ledger.totals(for: november) == UsageTotals(committed: 1400, lost: 300, pending: 0))
    }

    @Test func calibrationReplacesCommittedForTheCurrentMonth() async {
        let ledger = makeLedger()
        await ledger.commit(await ledger.reserve(billable: 1000))
        await ledger.markLost(await ledger.reserve(billable: 200))
        let pending = await ledger.reserve(billable: 50)

        await ledger.setCommitted(123_456)
        #expect(await ledger.totals() == UsageTotals(committed: 123_456, lost: 200, pending: 50))
        await ledger.commit(pending)
        #expect(await ledger.totals() == UsageTotals(committed: 123_506, lost: 200, pending: 0))
        await ledger.setCommitted(-1)
        #expect(await ledger.totals().committed == 0)
    }

    @Test func totalsPersistAndUnsettledRequestsOfADeadProcessBecomeLost() async {
        let store = InMemoryUsageStore()
        let first = makeLedger(store: store)
        await first.commit(await first.reserve(billable: 1000))
        await first.markLost(await first.reserve(billable: 100))
        _ = await first.reserve(billable: 700)   // never settled: the app was killed

        let second = makeLedger(store: store)
        #expect(await second.totals() == UsageTotals(committed: 1000, lost: 800, pending: 0))
        // The loss record survives the restart (PLAN 6.6); the orphaned request joins it
        // when it is found.
        #expect(await second.lostInLast(seconds: 3600) == 800)
        // Found once: a third process does not count it again.
        let third = makeLedger(store: store)
        #expect(await third.totals() == UsageTotals(committed: 1000, lost: 800, pending: 0))
        #expect(await third.lostInLast(seconds: 3600) == 800)
    }

    /// The next launch salvaged part of what the killed process was receiving: that much
    /// of the orphaned request is received after all, in the totals and the loss record.
    @Test func whatASalvageKeptOfAnOrphanedRequestIsCreditedBack() async {
        let store = InMemoryUsageStore()
        let first = makeLedger(store: store)
        await first.markLost(await first.reserve(billable: 100))
        _ = await first.reserve(billable: 700)   // never settled: the app was killed

        let second = makeLedger(store: store)
        #expect(await second.totals() == UsageTotals(committed: 0, lost: 800, pending: 0))
        #expect(await second.creditSalvagedOrphans(300) == 300)
        #expect(await second.totals() == UsageTotals(committed: 300, lost: 500, pending: 0))
        #expect(await second.lostInLast(seconds: 3600) == 500)
        // Never more than was orphaned, and never the loss of a request that ended.
        #expect(await second.creditSalvagedOrphans(1_000) == 400)
        #expect(await second.creditSalvagedOrphans(50) == 0)
        #expect(await second.totals() == UsageTotals(committed: 700, lost: 100, pending: 0))
        #expect(store.loadLossRecord(keyFingerprint: "key-a").map(\.counted) == [100])

        // A launch that found nothing orphaned credits nothing.
        let third = makeLedger(store: store)
        #expect(await third.creditSalvagedOrphans(100) == 0)
        #expect(await third.totals() == UsageTotals(committed: 700, lost: 100, pending: 0))
    }

    /// Audio the device's store could not keep is lost to the user, not to the link.
    @Test func aLossThatIsNotTheLinksStaysOutOfTheLossRecord() async {
        let store = InMemoryUsageStore()
        let ledger = makeLedger(store: store)
        let reservation = await ledger.reserve(billable: 500)
        #expect(await ledger.settle(reservation, received: 0, lost: 500, recordsLoss: false)
            == RequestUsage(reserved: 500, received: 0, lost: 500))
        #expect(await ledger.totals() == UsageTotals(committed: 0, lost: 500, pending: 0))
        #expect(await ledger.lostInLast(seconds: 3600) == 0)
        #expect(await ledger.recentLosses().isEmpty)
        #expect(store.loadLossRecord(keyFingerprint: "key-a").isEmpty)
    }

    /// Each request ends with three figures: reserved, received, lost (PLAN 6.6).
    @Test func everyRequestEndsWithReservedReceivedAndLost() async {
        let ledger = makeLedger()
        // Complete.
        let complete = await ledger.reserve(billable: 1440)
        #expect(await ledger.totals().pending == 1440)
        #expect(await ledger.settle(complete, received: 1440, lost: 0) == RequestUsage(reserved: 1440, received: 1440, lost: 0))
        // Dropped mid-transfer: the kept sentences are received, the rest is lost.
        let dropped = await ledger.reserve(billable: 1440)
        #expect(await ledger.settle(dropped, received: 90, lost: 1350) == RequestUsage(reserved: 1440, received: 90, lost: 1350))
        // Never sent, or an error status: the reservation is released.
        let neverSent = await ledger.reserve(billable: 1440)
        #expect(await ledger.settle(neverSent, received: 0, lost: 0) == RequestUsage(reserved: 1440, received: 0, lost: 0))
        #expect(await ledger.totals() == UsageTotals(committed: 1530, lost: 1350, pending: 0))
        #expect(await ledger.lostInLast(seconds: 3600) == 1350)

        // The figures can never exceed what was reserved, and settle only once.
        let odd = await ledger.reserve(billable: 100)
        #expect(await ledger.settle(odd, received: 80, lost: 500) == RequestUsage(reserved: 100, received: 80, lost: 20))
        #expect(await ledger.settle(odd, received: 80, lost: 20) == nil)
        let negative = await ledger.reserve(billable: 100)
        #expect(await ledger.settle(negative, received: -5, lost: -5) == RequestUsage(reserved: 100, received: 0, lost: 0))
    }

    /// The gate's settlement carries exactly the figures the ledger takes.
    @Test func settlesWithTheGatesFigures() async throws {
        let h = GateHarness()
        h.warmUp()
        let ledger = makeLedger()
        let started = try #require(h.begin())
        let reservation = await ledger.reserve(billable: started.token.counted)
        let settlement = try #require(h.finish(started.token, .dropped(keptCounted: 200, deliveredCharacters: 80)))
        #expect(await ledger.settle(reservation, received: settlement.usage.received, lost: settlement.usage.lost) == settlement.usage)
        #expect(await ledger.totals() == UsageTotals(committed: 200, lost: 1240, pending: 0))
        // Rule 6 read the same loss.
        #expect(h.gate.lostInWindow(now: h.now) == 1240)
    }

    /// The loss record that rule 6 reads survives restarts, with wall-clock ages.
    @Test func theLossRecordSurvivesARestartAndSeedsTheWasteGovernor() async {
        let store = InMemoryUsageStore()
        let date = ManualDate(utcDate(2026, 11, 28, 12))
        let firstClock = ManualTimeSource(start: 50_000)
        let first = makeLedger(store: store, clock: firstClock, date: date)
        await first.markLost(await first.reserve(billable: 2500))
        firstClock.advance(by: 600)
        date.set(utcDate(2026, 11, 28, 12, 10))
        await first.markLost(await first.reserve(billable: 1000))
        #expect(store.loadLossRecord(keyFingerprint: "key-a") == [
            RecordedLoss(date: utcDate(2026, 11, 28, 12), counted: 2500),
            RecordedLoss(date: utcDate(2026, 11, 28, 12, 10), counted: 1000),
        ])

        // A new process, five minutes later, with a monotonic clock that started over.
        date.set(utcDate(2026, 11, 28, 12, 15))
        let secondClock = ManualTimeSource(start: 7)
        let second = makeLedger(store: store, clock: secondClock, date: date)
        #expect(await second.lostInLast(seconds: 3600) == 3500)
        #expect(await second.recentLosses() == [LossAge(secondsAgo: 900, counted: 2500), LossAge(secondsAgo: 300, counted: 1000)])

        var gate = CloudGate<String>()
        gate.restoreLosses(await second.recentLosses(), now: 7)
        #expect(gate.lostInWindow(now: 7) == 3500)
        #expect(gate.governor.mode(now: 7) == .careful)

        // It ages on the new clock from there.
        secondClock.advance(by: 2701)
        #expect(await second.lostInLast(seconds: 3600) == 1000)
        #expect(await second.recentLosses() == [LossAge(secondsAgo: 3001, counted: 1000)])
        // Other keys have their own record.
        let other = makeLedger(key: "key-b", store: store, date: date)
        #expect(await other.lostInLast(seconds: 3600) == 0)
    }

    @Test func aLossRecordThatCannotBeReadIsNotOverwritten() async {
        let store = FlakyStore()
        let first = makeLedger(store: store)
        await first.markLost(await first.reserve(billable: 700))

        store.setFailing(true)
        let second = makeLedger(store: store)
        await second.markLost(await second.reserve(billable: 300))
        #expect(await second.lossRecordUnread)
        #expect(await second.lostInLast(seconds: 3600) == 300)   // what this run saw
        store.setFailing(false)
        // The next use reads the record and merges what was counted meanwhile.
        #expect(await second.lostInLast(seconds: 3600) == 1000)
        #expect(await !second.lossRecordUnread)
        let third = makeLedger(store: store)
        #expect(await third.lostInLast(seconds: 3600) == 1000)
    }

    @Test func keysAreAccountedSeparately() async {
        let store = InMemoryUsageStore()
        let ledgerA = makeLedger(key: "key-a", store: store)
        let ledgerB = makeLedger(key: "key-b", store: store)
        await ledgerA.commit(await ledgerA.reserve(billable: 900))
        await ledgerB.markLost(await ledgerB.reserve(billable: 40))
        #expect(await ledgerA.totals() == UsageTotals(committed: 900))
        #expect(await ledgerB.totals() == UsageTotals(lost: 40))
        let period = await ledgerA.currentPeriod()
        #expect(store.loadTotals(for: UsageRecordKey(keyFingerprint: "key-a", period: period)) == UsageTotals(committed: 900))
    }

    @Test func aFailingStoreNeverBlocksAccounting() async throws {
        let store = FlakyStore()
        let ledger = makeLedger(store: store)
        store.setFailing(true)
        let id = await ledger.reserve(billable: 800)
        #expect(await ledger.lastSaveFailed)
        await ledger.commit(id)
        #expect(await ledger.totals() == UsageTotals(committed: 800))

        // The next change after the store comes back writes the full totals.
        store.setFailing(false)
        await ledger.commit(await ledger.reserve(billable: 1))
        #expect(await ledger.lastSaveFailed == false)
        let period = await ledger.currentPeriod()
        #expect(try store.loadTotals(for: UsageRecordKey(keyFingerprint: "key-a", period: period)) == UsageTotals(committed: 801))
    }

    /// A failed write or read is told to the ledger's owner once per failure, so it can
    /// reach the diagnostics log: not again while writes keep failing, again after one
    /// worked.
    @Test func storeFailuresAreToldToTheOwnerOncePerFailure() async {
        let store = FlakyStore()
        let told = Mutex<[UsageLedger.StoreFailure]>([])
        let ledger = UsageLedger(
            keyFingerprint: "key-a", store: store, clock: ManualTimeSource(),
            currentDate: { utcDate(2026, 11, 28, 12) }, storeFailed: { failure in told.withLock { $0.append(failure) } })
        store.setFailing(true)
        await ledger.commit(await ledger.reserve(billable: 800))
        await ledger.markLost(await ledger.reserve(billable: 10))
        #expect(told.withLock { $0 } == [.save, .load])
        store.setFailing(false)
        await ledger.commit(await ledger.reserve(billable: 1))
        store.setFailing(true)
        await ledger.commit(await ledger.reserve(billable: 1))
        #expect(told.withLock { $0 } == [.save, .load, .save])
    }

    @Test func changingTheResetDayCarriesTheCurrentUsageAlong() async {
        let ledger = makeLedger(resetDay: 1)   // 28 November -> period 2026-11-01
        await ledger.commit(await ledger.reserve(billable: 1000))
        let pending = await ledger.reserve(billable: 60)

        await ledger.setResetDay(15)
        #expect(await ledger.resetDay == 15)
        #expect(await ledger.currentPeriod().id == "2026-11-15")
        #expect(await ledger.totals() == UsageTotals(committed: 1000, lost: 0, pending: 60))
        await ledger.commit(pending)
        #expect(await ledger.totals() == UsageTotals(committed: 1060))
        #expect(await ledger.totals(for: UsagePeriod(year: 2026, month: 11, day: 1)) == UsageTotals())

        await ledger.setResetDay(99)
        #expect(await ledger.resetDay == 28)
    }
}
