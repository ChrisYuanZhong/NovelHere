import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSControl
import TTSPlanning
@testable import Listening
@testable import ListeningScheduler

/// Review probe: deleting a book while a response for it is arriving. The response arrives
/// whole (200, every byte, no error): PLAN 6.7 "200, complete -> used". It must not be
/// booked as a loss, must not put the link into trouble, and must not stop text for the
/// next book.
@MainActor @Suite(.serialized) struct ReviewDeletionCostTests {
    /// A second book with text of its own (one chapter of 故乡).
    static let otherBook = (["第一章"] + Array(TestContent.paragraphs[7...12])).joined(separator: "\n")

    @Test func aWholeResponseForADeletedBookIsNoLossAndBlocksNothing() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let other = try await rig.importBook(Self.otherBook)
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        let sent = try #require(rig.cloud.requests.first)
        let audio = AzureAudio.answer(forCharacters: sent.request.text.count)
        let firstPart = audio.count / 3
        rig.cloud.deliverPart(of: 0, share: Double(firstPart) / Double(audio.count))
        await rig.settle()

        try await rig.services.deleteBook(id: book.id)
        await rig.settle()
        // The rest of the response arrives, whole and without error.
        sent.receiver.receive(.bytes(audio.subdata(in: firstPart..<audio.count)))
        sent.receiver.receive(.finished(SynthesisCompletion(
            report: AttemptReport(requestStarted: true, bodyFullySent: true, httpStatus: 200, bytesReceived: audio.count),
            timing: SynthesisTiming(startedAt: sent.at, responseStartedAt: sent.at, firstByteAt: sent.at, finishedAt: rig.clock.now()))))
        await rig.settle()
        rig.cloud.holdAnswers(false)

        let fingerprint = try #require(rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))?.keyFingerprint)
        let ledger = try #require(await rig.services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        #expect(totals.lost == 0, "ledger \(totals)")
        let link = await rig.services.scheduler.linkStatus()
        #expect(link.lostInLastHour == 0, "lost in the last hour \(link.lostInLastHour)")
        #expect(link.state == .healthy, "state \(String(describing: link.state))")

        // The next book plays from the cloud: its first piece goes after the debounce.
        let before = rig.cloud.requests.count
        try await rig.services.coordinator.open(bookID: other.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        let asked = await rig.run(until: { rig.cloud.requests.count > before }, limit: 10)
        let blocked = await rig.services.scheduler.storeBlockedUntil.map { $0 - rig.clock.now() }
        #expect(asked, "no request for the next book within 10 s; state \(rig.snapshot.state); text held for \(String(describing: blocked)) s more")
    }

    /// The same with the response not yet started at the deletion: its sink cannot be
    /// opened for a deleted book. Nothing for the next book may wait on that.
    @Test func aResponseStartingAfterTheDeletionBlocksNothing() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let other = try await rig.importBook(Self.otherBook)
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        try await rig.services.deleteBook(id: book.id)
        await rig.settle()
        rig.cloud.holdAnswers(false)
        await rig.answerDue()
        await rig.settle()

        let before = rig.cloud.requests.count
        try await rig.services.coordinator.open(bookID: other.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        let asked = await rig.run(until: { rig.cloud.requests.count > before }, limit: 10)
        // The held answer starts during the run; its sink is refused for the deleted book.
        let blocked = await rig.services.scheduler.storeBlockedUntil.map { $0 - rig.clock.now() }
        #expect(asked, "no request for the next book within 10 s; state \(rig.snapshot.state); text held for \(String(describing: blocked)) s more")
    }
}
