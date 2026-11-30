import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Synchronization
import Testing
import TTSConfig
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// Review probes (robustness lens) of the facade: overlapping calls, kills and relaunches.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct ReviewRobustServicesTests {
    static func book(in directory: URL, _ text: String = TestContent.book) throws -> URL {
        let file = directory.appendingPathComponent("hb-review-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: file)
        return file
    }

    /// The audio store cannot write (a full disk: every write fails the same way). Each
    /// response is bought before its sink is opened, so every request sent from then on is
    /// lost. The scheduler holds text for 60 s after a failure and then buys again: over
    /// ten minutes of listening the store never recovers, and the requests keep coming.
    @Test func aStoreThatCannotWriteDoesNotKeepBuyingAudio() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let audio = rig.directory.appendingPathComponent("Audio")
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: audio.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: audio.path) }

        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 600, step: 0.5)

        let secrets = rig.secrets.secrets(for: SecretReference(configID: TestContent.configID))
        let fingerprint = try #require(secrets?.keyFingerprint)
        let ledger = try #require(await rig.services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        print("review-robust: store unwritable for 600 s: \(rig.cloud.requests.count) requests, counted \(rig.cloud.requests.map(\.counted).reduce(0, +)), ledger \(totals), state \(rig.snapshot.state), link \(String(describing: rig.snapshot.link.state)), lastError \(String(describing: rig.snapshot.lastError))")
        print("review-robust: request times \(rig.cloud.requests.map { $0.at - 1_000 }), on-device voice heard: \(rig.states.contains(.onDeviceVoice)), rows \(try rig.pieceRows().count)")
        // Nothing of what was bought could be kept.
        #expect(try rig.pieceRows().isEmpty)
        #expect(rig.cloud.requests.count <= 1, "kept buying audio the store cannot keep")
        // PLAN 6.6: received is "sentences whose audio was kept"; the rest is lost, and the
        // loss is what 6.7's cap reads.
        #expect(totals.committed == 0)
        // The listener is told why the cloud voice is not heard: the link is fine, the
        // store is not (`CloudUnavailableReason.audioStoreUnavailable`).
        #expect(rig.snapshot.link.outlook == .unavailable(.audioStoreUnavailable))
    }

    /// Killed with the whole answer received but before the stream ended (the last bytes
    /// arrived, `.finished` did not). The relaunch salvages the piece; PLAN 6.6 counts as
    /// lost only "the sentences not recovered", and the loss record is what the gate's
    /// back-off reads at the next start.
    @Test func aKillAfterTheLastByteSalvagesAndCountsNothingRecoveredAsLost() async throws {
        let rig = ServicesRig()
        try await rig.launch()
        let configs = try await rig.importConfig()
        // With a first request size of 80 (design-2 §2.1) the first piece is the 1x fixture
        // audio's two sentences.
        try await rig.services.update(ListeningSettings.speaksChapterTitles, to: false)
        for id in configs { try await rig.services.setConfigFirstRequestSize(80, id: id) }
        let book = try await rig.importBook()
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2)
        let sent = try #require(rig.cloud.requests.first)
        #expect(sent.request.text == AzureAudio.text)
        rig.cloud.deliverPart(of: 0, share: 1.0)
        await rig.settle()
        // Killed here.

        let next = rig.relaunched()
        defer { next.removeFiles() }
        try await next.launch()
        let report = await next.services.salvage.value
        #expect(report == LeftoverSalvageReport(kept: 1))
        let row = try #require(try next.pieceRows(bookID: book.id).first)
        let kept = try #require(try next.database.audioPieces.record(id: row.id))
        let chapter = try await next.chapter(0, of: book.id)
        print("review-robust: salvaged sentences \(kept.piece.sentences.map(\.utf16Range)) of \(chapter.sentences.prefix(3).map(\.sentence.range))")
        let secrets = next.secrets.secrets(for: SecretReference(configID: TestContent.configID))
        let fingerprint = try #require(secrets?.keyFingerprint)
        let ledger = try #require(await next.services.scheduler.ledger(forKey: fingerprint))
        let totals = await ledger.totals()
        print("review-robust: ledger after the salvage \(totals), counted \(sent.counted)")
        #expect(totals.lost < sent.counted, "the whole request is counted lost although its audio was kept")
    }

    /// PLAN 2: "re-import of an updated file keeps position and audio". The updated file
    /// has a preface in front, so every chapter moves up one index. The position (chapter
    /// index + offset) and the stored pieces (keyed by chapter index) both stay with the
    /// old indices.
    @Test func aReimportThatAddsAChapterInFrontKeepsPositionAndAudio() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 30)
        await rig.services.coordinator.pause()
        await rig.settle()
        let heard = try #require(rig.snapshot.sentence)
        let heardText = try await rig.chapter(heard.chapterIndex, of: book.id).sentences[heard.sentenceIndex].ttsText
        let bought = rig.cloud.requests.count

        let updated = try Self.book(in: FileManager.default.temporaryDirectory, "序章\n" + TestContent.paragraphs[0] + "\n" + TestContent.book)
        defer { try? FileManager.default.removeItem(at: updated) }
        let replaced = try await rig.services.library.reimport(bookID: book.id, from: updated)
        #expect(replaced.chapterCount == book.chapterCount + 1)
        await rig.settle()
        try await rig.services.coordinator.open(bookID: book.id, at: .resume)
        await rig.settle()
        let resumed = try #require(rig.snapshot.sentence)
        let resumedText = try await rig.chapter(resumed.chapterIndex, of: book.id).sentences[resumed.sentenceIndex].ttsText
        print("review-robust: heard \(heard.chapterIndex)/\(heard.sentenceIndex), resumed at \(resumed.chapterIndex)/\(resumed.sentenceIndex)")
        #expect(resumedText == heardText, "the position does not follow its text")

        // From the first sentence of the old first chapter, all of it stored before.
        try await rig.services.coordinator.seek(to: TextPosition(chapterIndex: 1, utf16Offset: 0))
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 5)
        #expect(rig.cloud.requests.count == bought, "stored audio of the moved chapter is bought again")
        let moved = try await rig.chapter(1, of: book.id)
        let first = rig.cloud.requests.dropFirst(bought).first?.request.text
        #expect(first?.hasPrefix(moved.sentences[0].ttsText) != true, "bought again: \(first?.prefix(20) ?? "")")
    }

    /// A long book (2.8 million characters in 140 chapters) listened through chapter after
    /// chapter in one process: what the scheduler keeps of the chapters it has planned in.
    /// The library bounds its cache (`cacheBudgetBytes`), the coordinator keeps only the
    /// chapters around the playhead; the scheduler's `ChapterPlans` drops nothing until the
    /// book's text changes.
    @Test func theSchedulerKeepsABoundedPartOfALongBook() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let body = TestContent.paragraphs.dropFirst().joined(separator: "\n")
        var chapters: [String] = []
        var length = 0
        while length < 2_800_000 {
            var chapter = "第\(chapters.count + 1)章\n"
            while chapter.count < 19_000 { chapter += body + "\n" }
            chapters.append(chapter)
            length += chapter.count
        }
        let clock = ContinuousClock()
        var book: BookRecord?
        let importing = try await clock.measure { book = try await rig.importBook(chapters.joined()) }
        let imported = try #require(book)
        try await rig.services.coordinator.open(bookID: imported.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 2)
        for index in 0..<imported.chapterCount {
            try await rig.services.coordinator.seek(to: TextPosition(chapterIndex: index, utf16Offset: 0))
            await rig.settle()
        }
        let plans = await rig.services.scheduler.plans
        let keptChapters = plans.sentences.count
        let keptBytes = plans.sentences.values.reduce(0) { total, sentences in
            total + sentences.reduce(0) { $0 + $1.ttsText.utf8.count + MemoryLayout<TTSSentence>.stride }
        }
        print("review-robust: \(length) characters, \(imported.chapterCount) chapters, import \(importing); scheduler keeps sentences of \(keptChapters) chapters, at least \(keptBytes) bytes, coverage of \(plans.audio.count)")
        #expect(keptChapters <= 2 * SchedulerTuning.chaptersAhead)
    }

    /// Opening a book from a task that is canceled meanwhile (a SwiftUI `.task` whose view
    /// went away, a second tap): the stored-position read throws `StorageError.canceled`,
    /// `storedPosition` turns that into "no position", and the book opens at its first
    /// chapter as if it had never been listened to. The next play writes over the stored
    /// position.
    @Test func anOpenFromACanceledTaskDoesNotLoseThePosition() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let first = try await rig.importBook()
        let second = try await rig.importBook(TestContent.paragraphs[3])
        try await rig.services.coordinator.open(bookID: first.id, at: .chapter(2))
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 4)
        await rig.services.coordinator.pause()
        await rig.settle()
        let stored = try #require(try await rig.storedPosition(bookID: first.id))
        #expect(stored.position.chapterIndex == 2)
        try await rig.services.coordinator.open(bookID: second.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 2)
        await rig.services.coordinator.pause()
        await rig.settle()

        // The next process reopens the second book; the first one's position is only in
        // the database. Control: opened from a task that runs to its end, it resumes there.
        let control = rig.relaunched()
        try await control.launch()
        try await control.services.coordinator.open(bookID: first.id, at: .resume)
        #expect(control.snapshot.sentence?.chapterIndex == 2)

        let next = control.relaunched()
        try await next.launch()
        #expect(next.snapshot.book?.bookID == second.id)
        let services = try #require(next.services)
        let open = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            try await services.coordinator.open(bookID: first.id, at: .resume)
        }
        let result = await open.result
        await next.settle()
        print("review-robust: canceled open \(result), now at \(String(describing: next.snapshot.sentence.map { ($0.chapterIndex, $0.sentenceIndex) }))")
        guard case .success = result else { return }
        #expect(next.snapshot.sentence?.chapterIndex == stored.position.chapterIndex, "opened at the first chapter")
        // Play: the position of chapter 2 is written over.
        _ = try await next.services.coordinator.play()
        await next.run(for: 2)
        await next.services.coordinator.pause()
        let after = try await next.storedPosition(bookID: first.id)
        #expect(after?.position.chapterIndex == stored.position.chapterIndex, "the stored position is lost")
    }
}
