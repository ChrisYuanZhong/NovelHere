import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSControl
@testable import ListeningScheduler

/// A usage store whose reads and writes can be made to fail.
private final class RefusingUsageStore: UsageStore {
    struct Refused: Error {}
    let refusesReads = Mutex(false)
    let refusesWrites = Mutex(false)
    private let base = InMemoryUsageStore()

    func loadTotals(for key: UsageRecordKey) throws -> UsageTotals? {
        if refusesReads.withLock({ $0 }) { throw Refused() }
        return base.loadTotals(for: key)
    }

    func saveTotals(_ totals: UsageTotals, for key: UsageRecordKey) throws {
        if refusesWrites.withLock({ $0 }) { throw Refused() }
        base.saveTotals(totals, for: key)
    }

    func loadLossRecord(keyFingerprint: String) throws -> [RecordedLoss] {
        if refusesReads.withLock({ $0 }) { throw Refused() }
        return base.loadLossRecord(keyFingerprint: keyFingerprint)
    }

    func saveLossRecord(_ losses: [RecordedLoss], keyFingerprint: String) throws {
        if refusesWrites.withLock({ $0 }) { throw Refused() }
        base.saveLossRecord(losses, keyFingerprint: keyFingerprint)
    }
}

/// A usage record that can't be read or written (a full disk, a locked database) leaves the
/// meter, the loss record and the next launch's governor seed behind: the diagnostics log
/// says so, once per failure, not on every use.
@Suite struct UsageStoreFailureTests {
    private static func resources(_ store: RefusingUsageStore, _ diagnostics: InMemoryDiagnostics) -> KeyResources {
        KeyResources(
            fingerprint: "fp-a", terms: KeyTerms(), usageStore: store, clock: ManualTimeSource(),
            dates: ManualDateSource(Date(timeIntervalSince1970: 1_800_000_000)), diagnostics: diagnostics)
    }

    @Test func aFailedUsageWriteReachesTheDiagnosticsLog() async {
        let store = RefusingUsageStore()
        let diagnostics = InMemoryDiagnostics()
        let ledger = Self.resources(store, diagnostics).ledger
        store.refusesWrites.withLock { $0 = true }
        await ledger.commit(await ledger.reserve(billable: 100))
        await ledger.commit(await ledger.reserve(billable: 100))
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.writeFailed))])
        // Working again, then failing again: told again.
        store.refusesWrites.withLock { $0 = false }
        await ledger.commit(await ledger.reserve(billable: 100))
        store.refusesWrites.withLock { $0 = true }
        await ledger.commit(await ledger.reserve(billable: 100))
        #expect(diagnostics.events == Array(repeating: .storage(StorageDiagnostic(.writeFailed)), count: 2))
    }

    @Test func aFailedUsageReadReachesTheDiagnosticsLog() async {
        let store = RefusingUsageStore()
        let diagnostics = InMemoryDiagnostics()
        let ledger = Self.resources(store, diagnostics).ledger
        store.refusesReads.withLock { $0 = true }
        await ledger.commit(await ledger.reserve(billable: 100))
        await ledger.commit(await ledger.reserve(billable: 100))
        #expect(diagnostics.events == [.storage(StorageDiagnostic(.readFailed))])
    }
}
