import CoreModel
import Foundation
import Synchronization

/// One accounting month: from the reset day (UTC) up to the next reset day.
public struct UsagePeriod: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    /// UTC calendar date on which the period starts.
    public let year: Int
    public let month: Int
    public let day: Int

    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    public static let resetDayRange = 1...28

    /// The period that contains `date`. `resetDay` is clamped to 1...28.
    public static func containing(_ date: Date, resetDay: Int) -> UsagePeriod {
        let reset = min(max(resetDay, resetDayRange.lowerBound), resetDayRange.upperBound)
        let parts = utc.dateComponents([.year, .month, .day], from: date)
        let year = parts.year!, month = parts.month!
        if parts.day! >= reset {
            return UsagePeriod(year: year, month: month, day: reset)
        }
        return month == 1
            ? UsagePeriod(year: year - 1, month: 12, day: reset)
            : UsagePeriod(year: year, month: month - 1, day: reset)
    }

    public var next: UsagePeriod {
        month == 12 ? UsagePeriod(year: year + 1, month: 1, day: day) : UsagePeriod(year: year, month: month + 1, day: day)
    }

    /// First instant of the period (00:00 UTC on its start date).
    public var start: Date {
        Self.utc.date(from: DateComponents(year: year, month: month, day: day))!
    }

    /// First instant of the following period.
    public var end: Date { next.start }

    /// Stable storage key, e.g. "2026-11-15".
    public var id: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public var description: String { id }

    public static func < (lhs: UsagePeriod, rhs: UsagePeriod) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }
}

extension UsagePeriod {
    /// The period whose `id` this is, for rebuilding periods from stored rows (a usage
    /// history). Nil for anything `id` cannot produce: not "YYYY-MM-DD" in ASCII digits, a
    /// month outside 1...12 or a start day outside `resetDayRange`.
    public init?(id: String) {
        let parts = id.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), Self.resetDayRange.contains(day) else { return nil }
        self.init(year: year, month: month, day: day)
    }
}

/// Counted characters for one key and period.
public struct UsageTotals: Sendable, Equatable, Codable {
    /// Received: counted characters of sentences whose audio was kept, or the calibrated
    /// figure plus what was received since.
    public var committed: Int
    /// "已发送未收到音频": counted, but no audio was kept for them.
    public var lost: Int
    /// Sent, outcome not known yet.
    public var pending: Int

    public init(committed: Int = 0, lost: Int = 0, pending: Int = 0) {
        self.committed = committed
        self.lost = lost
        self.pending = pending
    }
}

public struct UsageRecordKey: Hashable, Codable, Sendable {
    /// A non-secret fingerprint of the subscription key (e.g. a hash). Never the key itself.
    public let keyFingerprint: String
    public let period: UsagePeriod

    public init(keyFingerprint: String, period: UsagePeriod) {
        self.keyFingerprint = keyFingerprint
        self.period = period
    }
}

/// One loss as it is persisted: wall-clock time and counted characters. The waste governor
/// (§6.7 rule 6) reads these, and the record survives restarts (§6.6).
public struct RecordedLoss: Sendable, Equatable, Codable {
    public var date: Date
    public var counted: Int

    public init(date: Date, counted: Int) {
        self.date = date
        self.counted = counted
    }
}

/// Persistence for the ledger. Calls are made from the ledger's actor, one at a time.
///
/// An implementation may store a digest of `keyFingerprint` instead of the fingerprint
/// itself (Storage does, so that a key passed in its place by mistake is never written):
/// it must then map the same fingerprint to the same digest every time, and two different
/// ones to different digests, as far as a hash can. A failed save or read is not reported
/// to the caller of the ledger; the ledger tells its owner (`UsageLedger.init`'s
/// `storeFailed`).
public protocol UsageStore: Sendable {
    func loadTotals(for key: UsageRecordKey) throws -> UsageTotals?
    func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) throws
    /// The recent losses of one key, oldest first. An absent record is an empty list.
    func loadLossRecord(keyFingerprint: String) throws -> [RecordedLoss]
    func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) throws
}

public final class InMemoryUsageStore: UsageStore {
    private let records = Mutex<[UsageRecordKey: UsageTotals]>([:])
    private let lossRecords = Mutex<[String: [RecordedLoss]]>([:])

    public init() {}

    public func loadTotals(for key: UsageRecordKey) -> UsageTotals? {
        records.withLock { $0[key] }
    }

    public func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) {
        records.withLock { $0[key] = totals }
    }

    public func loadLossRecord(keyFingerprint: String) -> [RecordedLoss] {
        lossRecords.withLock { $0[keyFingerprint] ?? [] }
    }

    public func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) {
        lossRecords.withLock { $0[keyFingerprint] = losses }
    }
}

public struct ReservationID: Hashable, Sendable {
    let rawValue: UInt64
}

/// The three figures every request ends with (§6.6), in counted characters.
public struct RequestUsage: Sendable, Equatable {
    /// Reserved when the request was sent.
    public var reserved: Int
    /// Sentences whose audio was kept.
    public var received: Int
    /// Counted but no audio kept: "已发送未收到音频".
    public var lost: Int

    public init(reserved: Int, received: Int, lost: Int) {
        self.reserved = reserved
        self.received = received
        self.lost = lost
    }
}

/// A loss of the trailing hour, by age. Feeds `WasteGovernor.restore` after a restart.
public struct LossAge: Sendable, Equatable {
    public var secondsAgo: TimeInterval
    public var counted: Int

    public init(secondsAgo: TimeInterval, counted: Int) {
        self.secondsAgo = secondsAgo
        self.counted = counted
    }
}

/// Usage accounting for one subscription key (§6.6). It reports; it never blocks a request.
///
/// Counts are an input: the caller counts a request with `BillableCounter` (Han ideographs
/// twice, everything else inside `<voice>` once) and passes the figure in.
///
/// Counted characters are reserved when a request is sent. Each request ends with three
/// figures: reserved, received and lost (`settle`). A request that was never sent, or was
/// answered with an error status, releases its reservation.
///
/// A reservation is booked to the period in which it was made (when the request was sent),
/// even if its outcome arrives after the month rolls over. The month comes from the wall
/// clock. The loss record that §6.7 rule 6 reads is persisted through the store with
/// wall-clock times, so it survives restarts; within a process it is measured on the
/// monotonic clock.
public actor UsageLedger {
    /// What the ledger's store failed at.
    public enum StoreFailure: Sendable, Equatable {
        /// A write of the totals or the loss record.
        case save
        /// A read of the totals or the loss record.
        case load
    }

    public let keyFingerprint: String
    public private(set) var resetDay: Int
    /// True when the latest write to the store failed. Totals in memory stay correct and
    /// the next change writes them again. `storeFailed` hears of a failed write that
    /// follows one that worked (or the first write), not of every write that fails again.
    public private(set) var lastSaveFailed = false

    /// True while a stored record could not be read. Totals for that period then show only
    /// what was counted since, and nothing is written over the record until a read succeeds;
    /// the read is tried again on every use.
    public var lastLoadFailed: Bool { !unread.isEmpty }

    private let store: any UsageStore
    private let clock: any TimeSource
    private let currentDate: @Sendable () -> Date
    private let storeFailed: (@Sendable (StoreFailure) -> Void)?
    /// The loss record's read failed and that was told.
    private var lossRecordReadFailed = false

    private var cache: [UsagePeriod: UsageTotals] = [:]
    /// Periods whose record could not be read: their cache entry holds only the changes made
    /// since. The value says whether `committed` was set outright (a calibration).
    private var unread: [UsagePeriod: Bool] = [:]
    private var reservations: [ReservationID: (period: UsagePeriod, billable: Int)] = [:]
    private var nextReservation: UInt64 = 0
    /// Losses of the last 24 hours, oldest first: monotonic time for the arithmetic, the
    /// wall-clock date for the store. `orphaned` marks those booked for an earlier
    /// process's pending requests at this launch (`creditSalvagedOrphans`).
    private var lossLog: [(time: TimeInterval, date: Date, billable: Int, orphaned: Bool)] = []
    /// Per period, what this launch booked lost of an earlier process's pending requests
    /// and has not credited back (`creditSalvagedOrphans`).
    private var orphanedLosses: [UsagePeriod: Int] = [:]
    /// False until the persisted loss record has been read. Nothing is written over it
    /// before that, so a failed read cannot wipe it; the read is tried again on every use.
    private var lossRecordLoaded = false

    private static let lossLogRetentionSeconds: TimeInterval = 24 * 3600

    public init(
        keyFingerprint: String,
        resetDay: Int = 1,
        store: any UsageStore,
        clock: any TimeSource = SystemTimeSource(),
        currentDate: @escaping @Sendable () -> Date = { Date() },
        storeFailed: (@Sendable (StoreFailure) -> Void)? = nil
    ) {
        self.keyFingerprint = keyFingerprint
        self.resetDay = Self.clampResetDay(resetDay)
        self.store = store
        self.clock = clock
        self.currentDate = currentDate
        self.storeFailed = storeFailed
    }

    // MARK: - Reservations

    /// Call when a request is sent. Negative amounts count as zero.
    public func reserve(billable: Int) -> ReservationID {
        let period = currentPeriod()
        let amount = max(0, billable)
        nextReservation += 1
        let id = ReservationID(rawValue: nextReservation)
        reservations[id] = (period, amount)
        update(period) { $0.pending += amount }
        return id
    }

    /// Ends a request with its three figures. `received` + `lost` never exceed what was
    /// reserved (`received` is cut first to the reservation, then `lost` to the rest); what
    /// is neither is released, as for a request that was never sent or was answered with an
    /// error status. A loss is added to the persisted loss record, which §6.7 rule 6 reads
    /// again after a restart, unless `recordsLoss` is false: audio the network delivered
    /// and the device's own store could not keep is lost to the user ("已发送未收到音频")
    /// but says nothing about the link.
    ///
    /// Returns nil if the reservation is unknown or already settled.
    @discardableResult
    public func settle(_ id: ReservationID, received: Int, lost: Int, recordsLoss: Bool = true) -> RequestUsage? {
        guard let reservation = reservations.removeValue(forKey: id) else { return nil }
        let received = min(max(0, received), reservation.billable)
        let lost = min(max(0, lost), reservation.billable - received)
        update(reservation.period) { totals in
            totals.pending = max(0, totals.pending - reservation.billable)
            totals.committed += received
            totals.lost += lost
        }
        if lost > 0, recordsLoss { appendLoss(lost) }
        return RequestUsage(reserved: reservation.billable, received: received, lost: lost)
    }

    /// HTTP 200, complete: everything reserved was received. Returns false if the
    /// reservation is unknown or already settled.
    @discardableResult
    public func commit(_ id: ReservationID) -> Bool {
        guard let billable = reservations[id]?.billable else { return false }
        return settle(id, received: billable, lost: 0) != nil
    }

    /// The request was never sent, or an error status answered it: nothing is counted.
    @discardableResult
    public func release(_ id: ReservationID) -> Bool {
        settle(id, received: 0, lost: 0) != nil
    }

    /// The request was sent and no audio was kept: the whole reservation is lost.
    @discardableResult
    public func markLost(_ id: ReservationID) -> Bool {
        guard let billable = reservations[id]?.billable else { return false }
        return settle(id, received: 0, lost: billable) != nil
    }

    /// Audio of requests an earlier process left in flight was kept after all: the next
    /// launch salvaged the leftovers of its responses (`SynthesisScheduler.salvageLeftovers`).
    /// Those requests were booked lost when this launch found them pending; up to `counted`
    /// characters of that move to committed (PLAN 6.6: received is "sentences whose audio
    /// was kept") and leave the persisted loss record, newest first. Returns what moved: 0
    /// when nothing of the kind is booked.
    ///
    /// The waste governor seeded from the record at this launch is left as it is
    /// (`CloudGate.restoreLosses` ran before the salvage): the next relaunch reads the
    /// credited record.
    @discardableResult
    public func creditSalvagedOrphans(_ counted: Int) -> Int {
        var left = max(0, counted)
        var credited = 0
        for period in orphanedLosses.keys.sorted(by: >) where left > 0 {
            let amount = min(left, orphanedLosses[period] ?? 0)
            guard amount > 0 else { continue }
            orphanedLosses[period] = (orphanedLosses[period] ?? 0) - amount
            update(period) { totals in
                totals.lost = max(0, totals.lost - amount)
                totals.committed += amount
            }
            left -= amount
            credited += amount
        }
        guard credited > 0 else { return 0 }
        var unrecorded = credited
        for index in lossLog.indices.reversed() where unrecorded > 0 && lossLog[index].orphaned {
            let amount = min(unrecorded, lossLog[index].billable)
            lossLog[index].billable -= amount
            unrecorded -= amount
        }
        lossLog.removeAll { $0.billable == 0 }
        saveLossRecord()
        return credited
    }

    // MARK: - Reporting

    public func currentPeriod() -> UsagePeriod {
        UsagePeriod.containing(currentDate(), resetDay: resetDay)
    }

    public func totals() -> UsageTotals {
        totals(for: currentPeriod())
    }

    public func totals(for period: UsagePeriod) -> UsageTotals {
        loaded(period)
    }

    /// Characters marked lost in the trailing `seconds` (at most 24 hours), including
    /// losses recorded before a restart.
    public func lostInLast(seconds: TimeInterval) -> Int {
        bookOrphanedRequests()
        loadLossRecordIfNeeded()
        let now = clock.now()
        return lossLog.reduce(0) { now - $1.time <= seconds ? $0 + $1.billable : $0 }
    }

    /// The losses of the trailing `seconds` by age, oldest first. After a restart, pass the
    /// result to `CloudGate.restoreLosses` so the waste governor does not start from zero.
    ///
    /// This may be the first call after launch: a request that was in flight when the app
    /// was killed is booked as lost here, so it is part of the answer (PLAN 6.6: the record
    /// "survives restarts" and is what rule 6 reads).
    public func recentLosses(within seconds: TimeInterval = RetryDefaults.wasteWindowSeconds) -> [LossAge] {
        bookOrphanedRequests()
        loadLossRecordIfNeeded()
        let now = clock.now()
        return lossLog
            .filter { now - $0.time <= seconds }
            .map { LossAge(secondsAgo: now - $0.time, counted: $0.billable) }
    }

    /// True while the persisted loss record could not be read. Losses since launch are
    /// still counted; the stored record is left alone until a read succeeds.
    var lossRecordUnread: Bool { !lossRecordLoaded }

    // MARK: - Settings

    /// Manual calibration: the figure the provider's portal shows for the current period.
    public func setCommitted(_ value: Int) {
        let period = currentPeriod()
        update(period) { $0.committed = max(0, value) }
        if unread[period] != nil { unread[period] = true }
    }

    /// Changes the reset day (clamped to 1...28). If that starts a period with no record,
    /// the usage so far is carried into it rather than shown as zero.
    public func setResetDay(_ day: Int) {
        let old = currentPeriod()
        resetDay = Self.clampResetDay(day)
        let new = currentPeriod()
        guard new != old, loaded(new) == UsageTotals() else { return }
        let carried = loaded(old)
        // Without both records there is nothing safe to move.
        guard unread[old] == nil, unread[new] == nil else { return }
        for id in reservations.keys where reservations[id]?.period == old {
            reservations[id]?.period = new
        }
        update(old) { $0 = UsageTotals() }
        update(new) { $0 = carried }
    }

    // MARK: - Internals

    private static func clampResetDay(_ day: Int) -> Int {
        min(max(day, UsagePeriod.resetDayRange.lowerBound), UsagePeriod.resetDayRange.upperBound)
    }

    /// Loads the totals of the current period and of the one before it, which is where a
    /// request of an earlier process that never ended is found (`loaded`) and added to the
    /// loss record. The previous period matters when the month rolled over between the
    /// kill and the launch.
    private func bookOrphanedRequests() {
        let current = currentPeriod()
        _ = loaded(current)
        _ = loaded(UsagePeriod.containing(current.start.addingTimeInterval(-1), resetDay: resetDay))
    }

    private func appendLoss(_ billable: Int, orphaned: Bool = false) {
        loadLossRecordIfNeeded()
        lossLog.append((clock.now(), currentDate(), billable, orphaned))
        saveLossRecord()
    }

    /// Reads the persisted record once and puts it in front of what was counted since.
    /// A date in the future (the wall clock moved) counts as "just now".
    private func loadLossRecordIfNeeded() {
        guard !lossRecordLoaded else { return }
        let stored: [RecordedLoss]
        do {
            stored = try store.loadLossRecord(keyFingerprint: keyFingerprint)
        } catch {
            if !lossRecordReadFailed { storeFailed?(.load) }
            lossRecordReadFailed = true
            return
        }
        let now = clock.now()
        let today = currentDate()
        let restored = stored.map { loss in
            (
                time: now - max(0, today.timeIntervalSince(loss.date)), date: loss.date, billable: max(0, loss.counted),
                orphaned: false
            )
        }
        lossLog = (restored + lossLog).sorted { $0.time < $1.time }
        lossRecordLoaded = true
        if !lossLog.isEmpty, lossLog.count != stored.count { saveLossRecord() }
    }

    private func saveLossRecord() {
        let now = clock.now()
        lossLog.removeAll { now - $0.time > Self.lossLogRetentionSeconds }
        // An unread record would be replaced by a partial one.
        guard lossRecordLoaded else { return }
        do {
            try store.saveLossRecord(
                lossLog.map { RecordedLoss(date: $0.date, counted: $0.billable) }, keyFingerprint: keyFingerprint)
            noteSave(failed: false)
        } catch {
            noteSave(failed: true)
        }
    }

    private func loaded(_ period: UsagePeriod) -> UsageTotals {
        if let cached = cache[period], unread[period] == nil { return cached }
        let key = UsageRecordKey(keyFingerprint: keyFingerprint, period: period)
        var totals: UsageTotals
        do {
            totals = try store.loadTotals(for: key) ?? UsageTotals()
        } catch {
            // Not an empty month: keep counting in memory and leave the record alone.
            if unread[period] == nil {
                unread[period] = false
                storeFailed?(.load)
            }
            let changes = cache[period] ?? UsageTotals()
            cache[period] = changes
            return changes
        }
        // Pending left by an earlier process: those requests were sent and never settled.
        // They join the loss record at the time they are found, which is the latest they
        // can have been lost.
        if totals.pending > 0 {
            let orphaned = totals.pending
            totals.lost += orphaned
            totals.pending = 0
            if unread[period] == nil {
                cache[period] = totals
                save(period)
            }
            orphanedLosses[period, default: 0] += orphaned
            appendLoss(orphaned, orphaned: true)
        }
        if let committedWasSet = unread.removeValue(forKey: period), let changes = cache[period] {
            totals.committed = committedWasSet ? changes.committed : totals.committed + changes.committed
            totals.lost += changes.lost
            totals.pending = changes.pending
            cache[period] = totals
            save(period)
        }
        cache[period] = totals
        return totals
    }

    private func update(_ period: UsagePeriod, _ change: (inout UsageTotals) -> Void) {
        var totals = loaded(period)
        change(&totals)
        cache[period] = totals
        save(period)
    }

    private func save(_ period: UsagePeriod) {
        // An unread record would be replaced by a partial figure.
        guard unread[period] == nil, let totals = cache[period] else { return }
        do {
            try store.saveTotals(totals, for: UsageRecordKey(keyFingerprint: keyFingerprint, period: period))
            noteSave(failed: false)
        } catch {
            noteSave(failed: true)
        }
    }

    private func noteSave(failed: Bool) {
        if failed, !lastSaveFailed { storeFailed?(.save) }
        lastSaveFailed = failed
    }
}
