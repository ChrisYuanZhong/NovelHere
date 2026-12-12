import CoreModel
import Foundation
import ListeningContracts
import Testing
import TTSConfig
import TTSControl
@testable import Storage

@Suite struct UsageTests {
    /// What the app uses as a key's name: the fingerprint of a made-up key.
    static let fingerprint = ConfigSecrets(primary: "made-up-key-for-tests").keyFingerprint!

    static func utc(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    @Test func totalsRoundTripPerKeyAndPeriod() throws {
        let (database, _) = try makeDatabase()
        let november = UsageRecordKey(
            keyFingerprint: Self.fingerprint, period: .containing(Self.utc(2026, 11, 20), resetDay: 1))
        let december = UsageRecordKey(keyFingerprint: Self.fingerprint, period: november.period.next)
        let otherKey = UsageRecordKey(keyFingerprint: "another-key", period: november.period)

        #expect(try database.usage.loadTotals(for: november) == nil)
        try database.usage.saveTotals(UsageTotals(committed: 1_200, lost: 80, pending: 40), for: november)
        try database.usage.saveTotals(UsageTotals(committed: 5), for: december)
        try database.usage.saveTotals(UsageTotals(lost: 9), for: otherKey)
        // Saving again replaces.
        try database.usage.saveTotals(UsageTotals(committed: 1_240, lost: 80, pending: 0), for: november)

        #expect(try database.usage.loadTotals(for: november) == UsageTotals(committed: 1_240, lost: 80, pending: 0))
        #expect(try database.usage.loadTotals(for: december) == UsageTotals(committed: 5))
        #expect(try database.usage.loadTotals(for: otherKey) == UsageTotals(lost: 9))
        #expect(try database.rowCount("usage") == 3)
    }

    @Test func theLossRecordIsReplacedWholeAndKeptInOrderPerKey() throws {
        let (database, _) = try makeDatabase()
        #expect(try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint).isEmpty)

        // Not in date order: the order is the caller's and is kept.
        let losses = [
            RecordedLoss(date: Sample.now, counted: 200),
            RecordedLoss(date: Sample.now.addingTimeInterval(-50), counted: 1_440),
            RecordedLoss(date: Sample.now.addingTimeInterval(90), counted: 7),
        ]
        try database.usage.saveLossRecord(losses, keyFingerprint: Self.fingerprint)
        try database.usage.saveLossRecord([RecordedLoss(date: Sample.now, counted: 1)], keyFingerprint: "another-key")
        #expect(try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint) == losses)

        try database.usage.saveLossRecord(Array(losses.dropFirst()), keyFingerprint: Self.fingerprint)
        #expect(try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint) == Array(losses.dropFirst()))
        #expect(try database.usage.loadLossRecord(keyFingerprint: "another-key").map(\.counted) == [1])

        try database.usage.saveLossRecord([], keyFingerprint: Self.fingerprint)
        #expect(try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint).isEmpty)
    }

    @Test func aLossRecordThatCannotBeWrittenWholeLeavesTheOldOne() throws {
        let (database, _) = try makeDatabase()
        let old = [RecordedLoss(date: Sample.now, counted: 200), RecordedLoss(date: Sample.now, counted: 300)]
        try database.usage.saveLossRecord(old, keyFingerprint: Self.fingerprint)
        try database.execute(
            """
            CREATE TRIGGER failOnThirdLoss BEFORE INSERT ON usageLoss WHEN NEW.counted = 3
            BEGIN SELECT RAISE(ABORT, 'test'); END
            """)
        let new = [1, 2, 3].map { RecordedLoss(date: Sample.now, counted: $0) }
        #expect(throws: (any Error).self) {
            try database.usage.saveLossRecord(new, keyFingerprint: Self.fingerprint)
        }
        #expect(try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint) == old)
    }

    /// The contract allows any string that names the key ("e.g. a hash"), and a ledger
    /// cannot report a refused save, so nothing is refused: the tables hold a digest of
    /// the name. A caller that passes the key itself by mistake keeps its books and still
    /// puts no key in the database.
    @Test func whateverNamesTheKeyIsStoredAsADigestOnly() throws {
        let directory = try TemporaryDirectory()
        let names = [Sample.keyShapedText, StableHash.sha256Hex("a made-up key"), "another-key", "", "名字 with spaces"]
        do {
            let database = try directory.open()
            for (index, name) in names.enumerated() {
                let key = UsageRecordKey(keyFingerprint: name, period: .containing(Sample.now, resetDay: 1))
                try database.usage.saveTotals(UsageTotals(committed: index + 1), for: key)
                try database.usage.saveLossRecord([RecordedLoss(date: Sample.now, counted: index + 1)], keyFingerprint: name)
            }
            // Each name has books of its own.
            for (index, name) in names.enumerated() {
                let key = UsageRecordKey(keyFingerprint: name, period: .containing(Sample.now, resetDay: 1))
                #expect(try database.usage.loadTotals(for: key) == UsageTotals(committed: index + 1))
                #expect(try database.usage.loadLossRecord(keyFingerprint: name).map(\.counted) == [index + 1])
            }
            let stored = try database.strings("SELECT keyFingerprint FROM usage UNION SELECT keyFingerprint FROM usageLoss")
            #expect(Set(stored) == Set(names.map { UsageRepository.storedName(of: $0) }))
            #expect(stored.allSatisfy { $0?.count == 16 })
            database.diagnostics.flush()
        }
        // Not in the file, the log or the index beside it either.
        let folder = directory.databaseURL.deletingLastPathComponent()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            #expect(try Data(contentsOf: file).range(of: Data(Sample.keyShapedText.utf8)) == nil)
        }
    }

    /// The digest is what finds a key's rows again after an update of the app: it must
    /// not change. (SHA-256 of "novelhere.usage-key.v1", a newline and the name; 16 digits.)
    @Test func theStoredNameOfAKeyNeverChanges() {
        #expect(UsageRepository.storedName(of: "0123456789abcdef") == "5c06e01730a7c035")
    }

    /// `UsageLedger` on this store, with the month starting on the 15th: a request sent
    /// before the boundary and settled after it, a new month, and a restart with a
    /// request still in flight. The rules are the ledger's; the rows are what is checked.
    @Test func aLedgerOnThisStoreKeepsItsBooksAcrossAMonthBoundaryAndARestart() async throws {
        let (database, dates) = try makeDatabase(now: Self.utc(2026, 11, 14, hour: 22))
        let clock = ManualTimeSource()
        func makeLedger() -> UsageLedger {
            UsageLedger(
                keyFingerprint: Self.fingerprint, resetDay: 15, store: database.usage, clock: clock,
                currentDate: { dates.now() })
        }
        let october = UsageRecordKey(
            keyFingerprint: Self.fingerprint, period: .containing(Self.utc(2026, 11, 14), resetDay: 15))
        let november = UsageRecordKey(
            keyFingerprint: Self.fingerprint, period: .containing(Self.utc(2026, 11, 15), resetDay: 15))
        #expect(october.period.id == "2026-10-15")
        #expect(november.period.id == "2026-11-15")
        // The stored text of a period gives the period back (a usage history reads rows).
        #expect(UsagePeriod(id: "2026-10-15") == october.period)

        let ledger = makeLedger()
        // 14 November, 22:00 UTC: one request ends with a part lost, another is sent.
        let first = await ledger.reserve(billable: 1_000)
        #expect(await ledger.settle(first, received: 600, lost: 100) == RequestUsage(reserved: 1_000, received: 600, lost: 100))
        let acrossTheBoundary = await ledger.reserve(billable: 500)
        #expect(try database.usage.loadTotals(for: october) == UsageTotals(committed: 600, lost: 100, pending: 500))
        #expect(try database.usage.loadTotals(for: november) == nil)

        // 15 November, 01:00 UTC: the new month has begun.
        dates.advance(by: 3 * 3_600)
        clock.advance(by: 3 * 3_600)
        let inNovember = await ledger.reserve(billable: 300)
        #expect(await ledger.commit(acrossTheBoundary))
        // The request sent in October is booked to October, the new one to November.
        #expect(try database.usage.loadTotals(for: october) == UsageTotals(committed: 1_100, lost: 100, pending: 0))
        #expect(try database.usage.loadTotals(for: november) == UsageTotals(pending: 300))
        #expect(await ledger.totals() == UsageTotals(pending: 300))

        // The app is killed with `inNovember` in flight and starts again an hour later.
        _ = inNovember
        dates.advance(by: 3_600)
        clock.advance(by: 3_600)
        let relaunched = makeLedger()
        // The ledger books what was pending as lost when it finds it.
        #expect(await relaunched.totals() == UsageTotals(lost: 300))
        #expect(try database.usage.loadTotals(for: november) == UsageTotals(lost: 300))
        #expect(await relaunched.totals(for: october.period) == UsageTotals(committed: 1_100, lost: 100))
        #expect(await relaunched.lastSaveFailed == false)

        // Both losses are in the stored record, oldest first, with the dates of the wall clock.
        let record = try database.usage.loadLossRecord(keyFingerprint: Self.fingerprint)
        #expect(record == [
            RecordedLoss(date: Self.utc(2026, 11, 14, hour: 22), counted: 100),
            RecordedLoss(date: Self.utc(2026, 11, 15, hour: 2), counted: 300),
        ])
        // And the ledger reads them back for the waste governor: both within the last 5 hours.
        #expect(await relaunched.lostInLast(seconds: 5 * 3_600) == 400)
        #expect(await relaunched.lostInLast(seconds: 1_800) == 300)
    }

    @Test func movingTheResetDayCarriesTheMonthIntoTheNewPeriodsRow() async throws {
        let (database, dates) = try makeDatabase(now: Self.utc(2026, 11, 20))
        let ledger = UsageLedger(
            keyFingerprint: Self.fingerprint, resetDay: 1, store: database.usage, clock: ManualTimeSource(),
            currentDate: { dates.now() })
        let request = await ledger.reserve(billable: 800)
        await ledger.commit(request)
        await ledger.setResetDay(10)

        let from1st = UsageRecordKey(keyFingerprint: Self.fingerprint, period: .containing(dates.now(), resetDay: 1))
        let from10th = UsageRecordKey(keyFingerprint: Self.fingerprint, period: .containing(dates.now(), resetDay: 10))
        #expect(try database.usage.loadTotals(for: from1st) == UsageTotals())
        #expect(try database.usage.loadTotals(for: from10th) == UsageTotals(committed: 800))
    }

    @Test(arguments: Backing.allCases)
    func theCurrentTotalsAreObservedAndMoveOnWithTheMonth(_ backing: Backing) async throws {
        try await withDatabase(backing, now: Self.utc(2026, 11, 14, hour: 22)) { database, dates in
            let october = UsageRecordKey(
                keyFingerprint: Self.fingerprint, period: .containing(dates.now(), resetDay: 15))
            let observed = Observed(database.usage.observeCurrentTotals(keyFingerprint: Self.fingerprint, resetDay: 15))
            #expect(await observed.settles { $0 == UsageTotals() })

            try database.usage.saveTotals(UsageTotals(committed: 700, pending: 200), for: october)
            #expect(await observed.settles { $0 == UsageTotals(committed: 700, pending: 200) })

            // Another key's figures are not this key's.
            try database.usage.saveTotals(
                UsageTotals(lost: 5), for: UsageRecordKey(keyFingerprint: "another-key", period: october.period))
            // The month turns; the first write of the new period moves the stream on.
            dates.set(Self.utc(2026, 11, 15, hour: 1))
            let november = UsageRecordKey(keyFingerprint: Self.fingerprint, period: october.period.next)
            try database.usage.saveTotals(UsageTotals(pending: 300), for: november)
            #expect(await observed.settles { $0 == UsageTotals(pending: 300) })
            #expect(!observed.all.contains(UsageTotals(lost: 5)))
        }
    }
}
