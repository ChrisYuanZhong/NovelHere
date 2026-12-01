import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
import TTSPlanning
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// requests-6 decision 52 through the facade: two configs with the same Azure voice (and
/// the same speed) are one voice. A download made with the first plays under the second
/// as Current, and its range sends no text request.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct SameVoiceEndToEndTests {
    static let twinID = "hb-test-azure-xiaoxiao-twin"

    /// The test config and a second config with the same voice and options under another id
    /// and name.
    static func twinned() async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let twin = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: Self.twinID)
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(twin.utf8)))
        await rig.settle()
        let book = try await rig.importBook()
        return (rig, book)
    }

    @Test func aDownloadMadeWithOneTwinPlaysUnderTheOtherWithNoRequest() async throws {
        let (rig, book) = try await Self.twinned()
        defer { rig.removeFiles() }
        let configs = try await rig.database.cloudConfigs.all()
        #expect(configs.map(\.id) == [TestContent.configID, Self.twinID])
        let shapes = configs.compactMap { StoredConfigShape($0).azure?.fingerprint }
        #expect(shapes.count == 2 && shapes[0] == shapes[1], "one fingerprint")

        // The first chapter downloaded with the first config.
        let end = TextPosition(chapterIndex: 1, utf16Offset: 0)
        let id = try await rig.startDownload(book, end: end)
        #expect(await rig.runUntilFinished(id, limit: 400))
        let held = try await rig.heldPieces(id)
        #expect(!held.isEmpty)

        // The first config turned off: the twin is the one left.
        try await rig.services.setConfigEnabled(false, id: TestContent.configID)
        await rig.settle()
        let before = rig.cloud.requests.count
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 20)
        #expect(rig.snapshot.state == .playing)
        #expect(rig.snapshot.link.activeConfigID == Self.twinID)
        // Played as Current: no status line names a download.
        #expect(rig.snapshot.source == nil)
        let chapter = try await rig.chapter(0, of: book.id)
        let sent = rig.cloud.requests.dropFirst(before)
        #expect(
            sent.allSatisfy { sent in !chapter.sentences.contains { !$0.ttsText.isEmpty && sent.request.text.contains($0.ttsText) } },
            "nothing of the downloaded chapter is asked for: \(sent.map { $0.request.text.prefix(10) })")
        #expect(try rig.storeProblems() == [])
    }
}

/// requests-6 decision 50: the speed popover's question clears this book's short-term audio
/// of the voice at speeds other than the new one, ahead and behind; downloads, other books,
/// other voices and a twin config's current speed are kept, and the scheduler is told.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct ClearOtherSpeedsTests {
    /// A stored piece of `book` with `fingerprint`, in the index and on disk.
    static func store(_ rig: ServicesRig, book: String, chapter: Int, range: Range<Int>, fingerprint: VoiceFingerprint) async throws -> StoredPiece {
        let piece = StoredPiece(
            bookID: book, chapterIndex: chapter, utf16Range: range, sentences: [], fingerprint: fingerprint, duration: 2,
            byteCount: 4, createdAt: rig.dates.now())
        let sink = try await rig.services.audioStore.openSink(for: piece)
        try await sink.append(Data([1, 2, 3, 4]))
        return try await sink.finish(PieceTiming(duration: 2, sentenceOffsets: nil))
    }

    @Test func onlyThisBooksOtherSpeedsOfThisVoiceAreCleared() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        // A twin config with the same voice at 1.25.
        let twin = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: "twin")
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(twin.utf8)))
        try await rig.database.cloudConfigs.setSpeed(1.25, id: "twin")
        let book = try await rig.importBook()
        let other = try await rig.importBook(TestContent.book + "又一本。")
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        let azure = try #require(StoredConfigShape(row).azure)
        func voice(_ speed: Double) -> VoiceFingerprint { azure.atSpeed(speed).fingerprint }
        var yunxi = azure
        yunxi.voice = "zh-CN-YunxiNeural"

        // This book: the voice at 1× (old), 1.5× (new), 0.8× (old, behind), 1.25× (the twin's
        // own speed), another voice at 1×; and a download holding a 1× piece.
        let old = try await Self.store(rig, book: book.id, chapter: 0, range: 0..<10, fingerprint: voice(1))
        let behind = try await Self.store(rig, book: book.id, chapter: 1, range: 0..<10, fingerprint: voice(0.8))
        let new = try await Self.store(rig, book: book.id, chapter: 0, range: 10..<20, fingerprint: voice(1.5))
        let twins = try await Self.store(rig, book: book.id, chapter: 0, range: 20..<30, fingerprint: voice(1.25))
        let otherVoice = try await Self.store(rig, book: book.id, chapter: 0, range: 30..<40, fingerprint: yunxi.fingerprint)
        let elsewhere = try await Self.store(rig, book: other.id, chapter: 0, range: 0..<10, fingerprint: voice(1))
        let downloaded = try await Self.store(rig, book: book.id, chapter: 2, range: 0..<10, fingerprint: voice(1))
        let download = StoredDownload(
            bookID: book.id, requestedSeconds: nil, speed: 1, allowsCellular: true, speaksChapterTitles: true,
            skipsFrontMatter: true, start: TextPosition(chapterIndex: 2, utf16Offset: 0), startTextHash: nil,
            end: TextPosition(chapterIndex: 2, utf16Offset: 10), totalCharacters: 10, countedRatio: 2)
        _ = try await rig.database.downloads.create(
            download: download,
            startingVoice: StoredDownloadVoice(
                configID: TestContent.configID, displayName: "晓晓", synthesis: azure,
                from: TextPosition(chapterIndex: 2, utf16Offset: 0), reason: .start))

        let amount = await rig.services.bufferedAudioAtOtherSpeeds(
            bookID: book.id, configID: TestContent.configID, newSpeed: 1.5)
        #expect(Set(amount.pieceIDs) == [old.id, behind.id])
        #expect(amount.byteCount == 8)

        let removed = await rig.services.clearBufferedAudioAtOtherSpeeds(
            bookID: book.id, configID: TestContent.configID, newSpeed: 1.5)
        #expect(Set(removed.pieceIDs) == [old.id, behind.id])
        let left = Set(try rig.pieceRows().map(\.id))
        #expect(!left.contains(old.id) && !left.contains(behind.id))
        #expect(left.isSuperset(of: [new.id, twins.id, otherVoice.id, elsewhere.id, downloaded.id]))
        #expect(await rig.services.bufferedAudioAtOtherSpeeds(bookID: book.id, configID: TestContent.configID, newSpeed: 1.5)
            == .nothing)
        #expect(try rig.storeProblems() == [])
    }

    /// A rig with the test config and two books; the config's voice at a speed, another
    /// voice, and a download of `book` holding chapter 2's first ten characters at 1.5×.
    private static func speedSessionRig() async throws -> (
        rig: ServicesRig, book: BookRecord, other: BookRecord, voice: (Double) -> VoiceFingerprint, yunxi: VoiceFingerprint
    ) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        let other = try await rig.importBook(TestContent.book + "又一本。")
        let row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        let azure = try #require(StoredConfigShape(row).azure)
        var yunxi = azure
        yunxi.voice = "zh-CN-YunxiNeural"
        let download = StoredDownload(
            bookID: book.id, requestedSeconds: nil, speed: 1.5, allowsCellular: true, speaksChapterTitles: true,
            skipsFrontMatter: true, start: TextPosition(chapterIndex: 2, utf16Offset: 0), startTextHash: nil,
            end: TextPosition(chapterIndex: 2, utf16Offset: 10), totalCharacters: 10, countedRatio: 2)
        _ = try await rig.database.downloads.create(
            download: download,
            startingVoice: StoredDownloadVoice(
                configID: TestContent.configID, displayName: "晓晓", synthesis: azure.atSpeed(1.5),
                from: TextPosition(chapterIndex: 2, utf16Offset: 0), reason: .start))
        return (rig, book, other, { azure.atSpeed($0).fingerprint }, yunxi.atSpeed(1.5).fingerprint)
    }

    /// Decision 57: 1× → 1.5× → 1× in one popover session clears, without a question, only
    /// this book's 1.5× audio of the voice bought during the session; older 1.5× audio, the
    /// 1× audio, another book's, another voice's and a download's stay.
    @Test func aSessionBackAtItsSpeedClearsOnlyTheTriedSpeedsAudio() async throws {
        let (rig, book, other, voice, yunxi) = try await Self.speedSessionRig()
        defer { rig.removeFiles() }
        let olderTried = try await Self.store(rig, book: book.id, chapter: 1, range: 0..<10, fingerprint: voice(1.5))
        let olderCurrent = try await Self.store(rig, book: book.id, chapter: 1, range: 10..<20, fingerprint: voice(1))
        rig.dates.advance(by: 60)
        let opened = rig.dates.now()
        rig.dates.advance(by: 1)
        let tried = try await Self.store(rig, book: book.id, chapter: 0, range: 0..<10, fingerprint: voice(1.5))
        let triedAhead = try await Self.store(rig, book: book.id, chapter: 3, range: 0..<10, fingerprint: voice(1.5))
        let current = try await Self.store(rig, book: book.id, chapter: 0, range: 10..<20, fingerprint: voice(1))
        let downloaded = try await Self.store(rig, book: book.id, chapter: 2, range: 0..<10, fingerprint: voice(1.5))
        let otherBook = try await Self.store(rig, book: other.id, chapter: 0, range: 0..<10, fingerprint: voice(1.5))
        let otherVoice = try await Self.store(rig, book: book.id, chapter: 0, range: 20..<30, fingerprint: yunxi)

        let removed = await rig.services.clearTriedSpeedsAudio(
            bookID: book.id, configID: TestContent.configID, triedSpeeds: [1.5, 1], currentSpeed: 1, since: opened)
        #expect(Set(removed.pieceIDs) == [tried.id, triedAhead.id])
        let left = Set(try rig.pieceRows().map(\.id))
        #expect(left.isDisjoint(with: [tried.id, triedAhead.id]))
        #expect(left.isSuperset(of: [
            olderTried.id, olderCurrent.id, current.id, downloaded.id, otherBook.id, otherVoice.id,
        ]))
        #expect(try rig.storeProblems() == [])
    }

    /// Decision 57: 1× → 1.5× → 1.2× asks, and the question covers the session's 1.5× audio
    /// as well as the older 1×: Clear removes both; the 1.2× audio and what a download holds
    /// stay.
    @Test func aSessionEndingElsewhereOffersTheTriedSpeedsToo() async throws {
        let (rig, book, _, voice, _) = try await Self.speedSessionRig()
        defer { rig.removeFiles() }
        let older = try await Self.store(rig, book: book.id, chapter: 1, range: 0..<10, fingerprint: voice(1))
        rig.dates.advance(by: 60)
        let tried = try await Self.store(rig, book: book.id, chapter: 0, range: 0..<10, fingerprint: voice(1.5))
        let final = try await Self.store(rig, book: book.id, chapter: 0, range: 10..<20, fingerprint: voice(1.2))
        let downloaded = try await Self.store(rig, book: book.id, chapter: 2, range: 0..<10, fingerprint: voice(1.5))

        let amount = await rig.services.bufferedAudioAtOtherSpeeds(
            bookID: book.id, configID: TestContent.configID, newSpeed: 1.2)
        #expect(Set(amount.pieceIDs) == [older.id, tried.id])
        let removed = await rig.services.clearBufferedAudioAtOtherSpeeds(
            bookID: book.id, configID: TestContent.configID, newSpeed: 1.2)
        #expect(Set(removed.pieceIDs) == [older.id, tried.id])
        let left = Set(try rig.pieceRows().map(\.id))
        #expect(left.isDisjoint(with: [older.id, tried.id]))
        #expect(left.isSuperset(of: [final.id, downloaded.id]))
        #expect(try rig.storeProblems() == [])
    }

    /// Nothing tried, or only the speed it closed at: nothing is removed.
    @Test func aSessionWithNothingTriedClearsNothing() async throws {
        let (rig, book, _, voice, _) = try await Self.speedSessionRig()
        defer { rig.removeFiles() }
        let opened = rig.dates.now()
        let current = try await Self.store(rig, book: book.id, chapter: 0, range: 0..<10, fingerprint: voice(1))
        #expect(await rig.services.clearTriedSpeedsAudio(
            bookID: book.id, configID: TestContent.configID, triedSpeeds: [], currentSpeed: 1, since: opened) == .nothing)
        #expect(await rig.services.clearTriedSpeedsAudio(
            bookID: book.id, configID: TestContent.configID, triedSpeeds: [1], currentSpeed: 1, since: opened) == .nothing)
        #expect(Set(try rig.pieceRows().map(\.id)).contains(current.id))
    }

    /// The scheduler hears of the removal: playback's view of the chapter no longer lists
    /// what was cleared.
    @Test func theSchedulerForgetsWhatWasCleared() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 15)
        // Stopped: nothing queued, so nothing is spared as playback's.
        await rig.services.coordinator.stop()
        await rig.settle()
        #expect(rig.services.coordinator.queuedPieceIDs.isEmpty)
        let key = ChapterKey(bookID: book.id, chapterIndex: 0)
        let before = try #require(await rig.services.scheduler.chapterAudio(for: key))
        try #require(!(before.voices.first?.coverage.pieces.isEmpty ?? true))
        // The speed set to 1.5×: the 1× audio is the buffer now.
        try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 1.5))
        await rig.settle()
        let amount = await rig.services.bufferedAudioAtOtherSpeeds(
            bookID: book.id, configID: TestContent.configID, newSpeed: 1.5)
        #expect(!amount.pieceIDs.isEmpty)
        let buffered = try #require(await rig.services.scheduler.chapterAudio(for: key))
        #expect(buffered.fallbacks.contains { $0.origin == .buffer })
        await rig.services.clearBufferedAudioAtOtherSpeeds(bookID: book.id, configID: TestContent.configID, newSpeed: 1.5)
        await rig.settle()
        let after = try #require(await rig.services.scheduler.chapterAudio(for: key))
        let cleared = Set(amount.pieceIDs)
        let stillListed = after.fallbacks.flatMap { fallback in fallback.coverage.pieces.map(\.id) }
        #expect(cleared.isDisjoint(with: stillListed))
        #expect(after.revision > buffered.revision)
        #expect(try rig.storeProblems() == [])
    }
}
