import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import Storage
import Testing
import TTSPlanning
@testable import Listening

/// What a download counts as done when part of its range was stored before it ran (review
/// finding: playback's ahead buffer, playback buying while it runs, or an earlier download
/// of the same text at the same voice and speed). The pass skips that text, so the
/// download's own requests alone undercount it: a covered range is all done, and a new
/// download starts from what is already held.
@MainActor
@Suite(.serialized)
struct DownloadDoneCountTests {
    private func ready() async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        await rig.services.sceneBecameActive()
        await rig.settle()
        return (rig, book)
    }

    private func record(_ id: DownloadID, in rig: ServicesRig) async throws -> DownloadRecord {
        let records = await rig.services.makeDownloadRecords(
            try await rig.services.database.downloads.all(), machine: await rig.services.downloadRunner.current)
        return try #require(records.first { $0.id == id })
    }

    /// A second download over a range the first one bought buys nothing and finishes
    /// complete: no missing parts, the whole range done, the ring full.
    @Test func aRangeAlreadyStoredFinishesComplete() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let end = TextPosition(chapterIndex: 2, utf16Offset: 0)
        let first = try await rig.startDownload(book, end: end)
        #expect(await rig.runUntilFinished(first, limit: 400))
        let requests = rig.cloud.requests.count

        let second = try await rig.startDownload(book, start: TextPosition(chapterIndex: 1, utf16Offset: 0), end: end)
        #expect(await rig.runUntilFinished(second, limit: 60))
        #expect(rig.cloud.requests.count == requests)
        let row = try #require(try await rig.download(second))
        #expect(row.totalCharacters > 0)
        #expect(row.doneCharacters == row.totalCharacters)
        let shown = try await record(second, in: rig)
        #expect(shown.holes == nil)
        #expect(shown.doneFraction == 1)
        #expect(shown.listeningSeconds > 0)
    }

    /// The common case: listening filled the ahead buffer, then a download starts at the
    /// listening place with the same voice and speed. It finishes complete, and the text
    /// the buffer held is not bought again.
    @Test func aDownloadAfterListeningFinishesComplete() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 40)
        await rig.services.coordinator.pause()
        await rig.run(for: 5)
        let buffered = try rig.pieceRows(bookID: book.id).filter { $0.state == .complete }.count
        #expect(buffered > 0)

        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 400))
        let row = try #require(try await rig.download(id))
        #expect(row.doneCharacters == row.totalCharacters)
        let shown = try await record(id, in: rig)
        #expect(shown.holes == nil)
        #expect(shown.doneFraction == 1)
        #expect(try rig.storeProblems().isEmpty)
    }

    /// A download starts from what its voice already holds in its range: the count begins
    /// there, below the whole until the range is covered.
    @Test func aNewDownloadStartsFromWhatIsAlreadyHeld() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let first = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(first, limit: 400))
        let requests = rig.cloud.requests.count

        let end = TextPosition(chapterIndex: 2, utf16Offset: 0)
        let second = try await rig.startDownload(book, end: end)
        let started = try #require(try await rig.download(second))
        #expect(started.doneCharacters > 0)
        #expect(started.doneCharacters < started.totalCharacters)
        #expect(await rig.runUntilFinished(second, limit: 400))
        #expect(rig.cloud.requests.count > requests)
        let finished = try #require(try await rig.download(second))
        #expect(finished.doneCharacters == finished.totalCharacters)
        #expect(try await record(second, in: rig).holes == nil)
        #expect(try rig.storeProblems().isEmpty)
    }

    @Test func heldCharactersScaleTheTotalAndStayBelowIt() {
        #expect(DownloadRunner.heldCharacters(totalCharacters: 1_000, heldUnits: 250, rangeUnits: 1_000) == 250)
        // Never the whole: only a covered range is all done.
        #expect(DownloadRunner.heldCharacters(totalCharacters: 1_000, heldUnits: 1_200, rangeUnits: 1_000) == 999)
        #expect(DownloadRunner.heldCharacters(totalCharacters: 1_000, heldUnits: 0, rangeUnits: 1_000) == 0)
        #expect(DownloadRunner.heldCharacters(totalCharacters: 1_000, heldUnits: 10, rangeUnits: 0) == 0)
        #expect(DownloadRunner.heldCharacters(totalCharacters: 1, heldUnits: 10, rangeUnits: 10) == 0)
    }

    @Test func heldTextCountsInsideTheRangeOnly() {
        let fingerprint = VoiceFingerprint(serviceFamily: "azure", voice: "v", outputFormat: "f", serverRate: "1")
        let other = VoiceFingerprint(serviceFamily: "azure", voice: "w", outputFormat: "f", serverRate: "1")
        let hold = DownloadHold(
            bookID: "b", fingerprints: [fingerprint], start: TextPosition(chapterIndex: 1, utf16Offset: 100),
            end: TextPosition(chapterIndex: 3, utf16Offset: 50))
        func piece(_ chapter: Int, _ range: Range<Int>, _ voice: VoiceFingerprint = fingerprint, book: String = "b") -> PieceSummary {
            PieceSummary(
                id: UUID(), bookID: book, chapterIndex: chapter, utf16Range: range, fingerprint: voice, duration: 1,
                byteCount: 1, isPinned: false, createdAt: Date(timeIntervalSince1970: 0), lastPlayed: nil, fileName: "x",
                state: .complete)
        }
        let pieces = [
            piece(0, 0..<80),  // before the range
            piece(1, 60..<140),  // crosses the start: 40 inside
            piece(2, 0..<300),  // inside
            piece(3, 30..<90),  // crosses the end: 20 inside
            piece(2, 300..<400, other),  // another voice
            piece(2, 300..<400, book: "c"),  // another book
        ]
        let text = DownloadPlanner.heldText(pieces, in: hold, chapterLengths: [0: 500, 1: 400, 2: 600, 3: 200, 4: 900])
        #expect(text.heldUnits == 40 + 300 + 20)
        #expect(text.rangeUnits == 300 + 600 + 50)
    }

    /// A finished download whose record says parts are missing although its range is all
    /// stored (made before this fix): Download Missing Parts buys nothing and clears it.
    @Test func downloadMissingPartsClearsACoveredRange() async throws {
        let (rig, book) = try await ready()
        defer { rig.removeFiles() }
        let id = try await rig.startDownload(book, end: TextPosition(chapterIndex: 1, utf16Offset: 0))
        #expect(await rig.runUntilFinished(id, limit: 400))
        let row = try #require(try await rig.download(id))
        // The count an earlier build left: nothing counted.
        try await rig.services.database.downloads.checkpoint(id: id, cursor: row.start, doneCharacters: 0, countedDelta: 0)
        #expect(try await record(id, in: rig).holes == .missing)
        let requests = rig.cloud.requests.count

        await rig.services.downloadMissingParts(id)
        #expect(await rig.runUntilFinished(id, limit: 60))
        #expect(rig.cloud.requests.count == requests)
        let after = try #require(try await rig.download(id))
        #expect(after.doneCharacters == after.totalCharacters)
        #expect(try await record(id, in: rig).holes == nil)
    }
}
