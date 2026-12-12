import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// Review probe: the ledger after a killed process (PLAN 6.6: each request ends with
/// reserved, received - "sentences whose audio was kept" - and lost). The relaunch keeps
/// nothing of the cut response (decision 81), so its whole request stays lost, as the same
/// cut settled in one process would be.
@MainActor @Suite(.serialized) struct ReviewRelaunchLedgerTests {
    @Test func aLeftoverKeepsNothingAndItsRequestStaysLost() async throws {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        try await rig.services.update(ListeningSettings.speaksChapterTitles, to: false)
        try await rig.database.cloudConfigs.setSpeed(1.5, id: TestContent.configID)
        await rig.services.pushConfigs()
        let book = try await rig.importBook()
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        let sent = try #require(rig.cloud.requests.first)
        rig.cloud.deliverPart(of: 0, share: 0.93)
        await rig.settle()
        // Killed here.

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        #expect(await next.services.leftoverEnding.value == LeftoverReport(discarded: 1))

        let fingerprint = try #require(next.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.keyFingerprint)
        let ledger = try #require(await next.services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        #expect(totals == UsageTotals(committed: 0, lost: sent.counted, pending: 0), "ledger \(totals), reserved \(sent.counted)")
    }
}
