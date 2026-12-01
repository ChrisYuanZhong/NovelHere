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
/// reserved, received - "sentences whose audio was kept" - and lost). The relaunch salvages
/// the first sentence of the cut response and keeps it; the ledger must count that sentence
/// as received, as the same cut settled in one process would (`TextResult.dropped(keptCounted:)`).
@MainActor @Suite(.serialized) struct ReviewRelaunchLedgerTests {
    @Test func whatTheSalvageKeptIsReceivedNotLost() async throws {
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
        #expect(await next.services.salvage.value == LeftoverSalvageReport(kept: 1))
        let chapter = try await next.chapter(0, of: book.id)
        let config = sent.request.config
        let keptCounted = BillableCounter.count(text: chapter.sentences[1].ttsText, config: config)

        let fingerprint = try #require(next.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.keyFingerprint)
        let ledger = try #require(await next.services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        #expect(totals.committed + totals.lost + totals.pending == sent.counted, "ledger \(totals), reserved \(sent.counted)")
        #expect(totals.committed >= keptCounted, "ledger \(totals); the kept sentence counts \(keptCounted)")
    }
}
