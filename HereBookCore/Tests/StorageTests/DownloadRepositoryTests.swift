import CoreModel
import Foundation
import GRDB
import ListeningContracts
import Testing
import TTSConfig
import TTSPlanning
@testable import Storage

/// design-3 §4.1: downloads and their voices, schema v4, and the audio a download holds.
@Suite struct DownloadRepositoryTests {
    static let synthesis = AzureVoiceConfig(
        region: "eastasia", voice: "zh-CN-XiaoxiaoMultilingualNeural", style: "chat", speakingLanguage: "zh-CN",
        pitch: "+2st", serverRate: "1.25", maxRequestCharacters: 1000)
    static let failover = AzureVoiceConfig(region: "westus", voice: "zh-CN-YunxiNeural", serverRate: "1.25")

    private func makeLibrary() throws -> (database: StorageDatabase, dates: ManualDateSource) {
        let (database, dates) = try makeDatabase()
        for id in ["book-1", "book-2"] {
            let sample = Sample.book(id: id)
            try database.books.insert(sample.book, chapters: sample.chapters)
        }
        return (database, dates)
    }

    static func download(
        bookID: String = "book-1", start: TextPosition = TextPosition(chapterIndex: 0, utf16Offset: 4),
        end: TextPosition = TextPosition(chapterIndex: 2, utf16Offset: 30), startTextHash: String? = nil,
        requestedSeconds: TimeInterval? = 15 * 3600
    ) -> StoredDownload {
        StoredDownload(
            bookID: bookID, requestedSeconds: requestedSeconds, speed: 1.25, allowsCellular: false,
            speaksChapterTitles: true, skipsFrontMatter: false, start: start, startTextHash: startTextHash, end: end,
            totalCharacters: 90, countedRatio: 2.04)
    }

    static func voice(_ synthesis: AzureVoiceConfig = synthesis, configID: String = "config-a") -> StoredDownloadVoice {
        StoredDownloadVoice(
            configID: configID, displayName: "Xiaoxiao", synthesis: synthesis,
            from: TextPosition(chapterIndex: 0, utf16Offset: 4), reason: .start)
    }

    // MARK: - The step

    /// A database as the build before downloads left it (v2) loses `offlineJob` and gains
    /// the two tables, `configHealth` and the first request size, keeping its rows.
    @Test func theMigrationFromV2DropsOfflineJobAndCreatesTheTables() throws {
        let directory = try TemporaryDirectory()
        do {
            try FileManager.default.createDirectory(
                at: directory.databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let queue = try DatabaseQueue(path: directory.databaseURL.path)
            try Schema.migrator.migrate(queue, upTo: "v2")
            try queue.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO book (id, title, format, sourceFileName, toc, chapterCount, importedAt)
                        VALUES ('book-1', 'T', 'txt', 'a.txt', '[]', 0, 0);
                        INSERT INTO offlineJob (id, bookID, firstChapter, endChapter, state, totalCharacters,
                            completedCharacters, createdAt, updatedAt)
                        VALUES ('J', 'book-1', 0, 1, 'waiting', 1, 0, 0, 0);
                        INSERT INTO ttsConfig (id, sortOrder, name, json, isEnabled, tier, hasSucceededBefore, requestSize)
                        VALUES ('c', 0, 'Mine', '{}', 1, 'f0', 1, 700);
                        """)
            }
        }
        let database = try directory.open()
        let tables = try database.strings(
            "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('offlineJob', 'download', 'downloadVoice', 'configHealth') ORDER BY name")
        #expect(tables == ["configHealth", "download", "downloadVoice"])
        #expect(try database.strings("SELECT identifier FROM grdb_migrations") == ["v1", "v2", "v3", "v4", "v5"])
        #expect(try database.strings("SELECT requestSize || '/' || IFNULL(firstRequestSize, 'NULL') FROM ttsConfig") == ["700/NULL"])
        #expect(try database.rowCount("book") == 1)
    }

    // MARK: - Writing

    @Test func aDownloadIsCreatedWithItsStartingVoiceInOneTransaction() async throws {
        let (database, _) = try makeLibrary()
        var voice = Self.voice()
        voice.position = 7
        voice.reason = .quota
        let created = try await database.downloads.create(download: Self.download(), startingVoice: voice)
        #expect(created.state == .active)
        #expect(created.sortOrder == 0)
        #expect(created.createdAt == Sample.now)
        #expect(created.updatedAt == Sample.now)
        #expect(created.cursor == created.start)
        #expect(created.voices.count == 1)
        #expect(created.voices[0].position == 0)
        #expect(created.voices[0].reason == .start)
        #expect(created.voices[0].fingerprint == Self.synthesis.fingerprint)
        #expect(try await database.downloads.all() == [created])
        #expect(try await database.downloads.download(id: created.id) == created)

        // The starting voice can't be written: neither is the download.
        var broken = Self.download()
        broken.id = DownloadID(rawValue: "broken")
        try database.execute("""
            CREATE TRIGGER refuseVoice BEFORE INSERT ON downloadVoice
            BEGIN SELECT RAISE(ABORT, 'no'); END
            """)
        await #expect(throws: StorageError.self) {
            try await database.downloads.create(download: broken, startingVoice: Self.voice())
        }
        #expect(try await database.downloads.download(id: broken.id) == nil)
        #expect(try database.rowCount("download") == 1)
    }

    @Test func aDownloadThatIsWrongIsRefused() async throws {
        let (database, _) = try makeLibrary()
        await #expect(throws: StorageError.unknownBook) {
            try await database.downloads.create(download: Self.download(bookID: "nope"), startingVoice: Self.voice())
        }
        await #expect(throws: StorageError.invalidValue) {
            try await database.downloads.create(
                download: Self.download(start: TextPosition(chapterIndex: 2), end: TextPosition(chapterIndex: 1)),
                startingVoice: Self.voice())
        }
        await #expect(throws: StorageError.invalidValue) {
            try await database.downloads.create(download: Self.download(requestedSeconds: .infinity), startingVoice: Self.voice())
        }
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        await #expect(throws: StorageError.duplicate) {
            try await database.downloads.create(download: created, startingVoice: Self.voice())
        }
        // A user agent holding a key-shaped text: a download's row never holds a secret.
        var leaky = Self.synthesis
        leaky.userAgent = "HereBook \(Sample.keyShapedText)"
        await #expect(throws: StorageError.unredactedSecret) {
            try await database.downloads.create(download: Self.download(), startingVoice: Self.voice(leaky))
        }
        #expect(try await database.downloads.all().count == 1)
    }

    /// The frozen settings come back as they were written, with no key in the row.
    @Test func theFrozenSynthesisRoundTripsWithNoKey() async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.voices[0].synthesis == Self.synthesis)
        #expect(read.voices[0].synthesis.speakingLanguage == "zh-CN")
        #expect(read.voices[0].fingerprint.serverRate == "1.25")
        let text = try #require(try database.strings("SELECT synthesis FROM downloadVoice").first ?? nil)
        #expect(!text.lowercased().contains("key"))
        #expect(!text.lowercased().contains("subscription"))
        #expect(try database.strings("SELECT voiceFormat FROM downloadVoice") == [Self.synthesis.outputFormat])
    }

    @Test func aCheckpointMovesTheCursorAndAddsTheCountedCharacters() async throws {
        let (database, dates) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        dates.advance(by: 30)
        try await database.downloads.checkpoint(
            id: created.id, cursor: TextPosition(chapterIndex: 1, utf16Offset: 12), doneCharacters: 40, countedDelta: 120)
        try await database.downloads.checkpoint(
            id: created.id, cursor: TextPosition(chapterIndex: 2, utf16Offset: 3), doneCharacters: 60, countedDelta: 50)
        let read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.cursor == TextPosition(chapterIndex: 2, utf16Offset: 3))
        #expect(read.doneCharacters == 60)
        #expect(read.countedCharacters == 170)
        #expect(read.updatedAt == Sample.now.addingTimeInterval(30))
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.checkpoint(
                id: DownloadID(rawValue: "gone"), cursor: TextPosition(chapterIndex: 0), doneCharacters: 0, countedDelta: 0)
        }
    }

    @Test func voicesAreAddedInOrder() async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let quota = StoredDownloadVoice(
            configID: "config-b", displayName: "Yunxi", synthesis: Self.failover,
            from: TextPosition(chapterIndex: 1, utf16Offset: 12), reason: .quota)
        let added = try await database.downloads.addVoice(quota, to: created.id)
        #expect(added.position == 1)
        let manual = try await database.downloads.addVoice(
            StoredDownloadVoice(
                configID: "config-c", displayName: "Xiaoxiao 2", synthesis: Self.synthesis,
                from: TextPosition(chapterIndex: 2), reason: .manual),
            to: created.id)
        #expect(manual.position == 2)
        let read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.voices.map(\.reason) == [.start, .quota, .manual])
        #expect(read.voices.map(\.position) == [0, 1, 2])
        #expect(read.voices[1].from == TextPosition(chapterIndex: 1, utf16Offset: 12))
        #expect(read.hold == DownloadHold(
            bookID: "book-1", fingerprints: [Self.synthesis.fingerprint, Self.failover.fingerprint],
            start: read.start, end: read.end))
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.addVoice(quota, to: DownloadID(rawValue: "gone"))
        }
    }

    @Test(arguments: DownloadState.allCases)
    func everyStateCanBeStored(_ state: DownloadState) async throws {
        let (database, dates) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        dates.advance(by: 5)
        try await database.downloads.setState(id: created.id, state: state, reason: .user, detail: "offline")
        let read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.state == state)
        #expect(read.pauseReason == (state == .paused ? .user : nil))
        #expect(read.pauseDetail == (state == .paused ? "offline" : nil))
        #expect(read.finishedAt == (state == .finished ? Sample.now.addingTimeInterval(5) : nil))
    }

    @Test(arguments: DownloadPauseReason.allCases)
    func everyPauseReasonPassesTheCheck(_ reason: DownloadPauseReason) async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        try await database.downloads.setState(id: created.id, state: .paused, reason: reason)
        #expect(try await database.downloads.download(id: created.id)?.pauseReason == reason)
    }

    @Test(arguments: DownloadVoiceReason.allCases)
    func everyVoiceReasonPassesTheCheck(_ reason: DownloadVoiceReason) async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        var voice = Self.voice(Self.failover)
        voice.reason = reason
        _ = try await database.downloads.addVoice(voice, to: created.id)
        #expect(try await database.downloads.download(id: created.id)?.voices.last?.reason == reason)
    }

    /// The CHECK constraints refuse what no version writes.
    @Test func unknownStatesAndReasonsFailTheChecks() async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let id = created.id.rawValue
        #expect(throws: (any Error).self) { try database.execute("UPDATE download SET state = 'running' WHERE id = '\(id)'") }
        #expect(throws: (any Error).self) {
            try database.execute("UPDATE download SET pauseReason = 'tired' WHERE id = '\(id)'")
        }
        #expect(throws: (any Error).self) {
            try database.execute("UPDATE downloadVoice SET reason = 'whim' WHERE downloadID = '\(id)'")
        }
        #expect(try await database.downloads.download(id: created.id) == created)
    }

    /// A paused download that finished again leaves the paused reason; one that leaves
    /// `finished` (Download Missing Parts) loses its finish time.
    @Test func finishingAndContinuingSetTheFinishTime() async throws {
        let (database, dates) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        try await database.downloads.setState(id: created.id, state: .finished)
        dates.advance(by: 60)
        try await database.downloads.setState(id: created.id, state: .finished)
        #expect(try await database.downloads.download(id: created.id)?.finishedAt == Sample.now)
        try await database.downloads.setState(id: created.id, state: .active)
        #expect(try await database.downloads.download(id: created.id)?.finishedAt == nil)
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.setState(id: DownloadID(rawValue: "gone"), state: .active)
        }
    }

    @Test func theEndMovesForATopUpOrAKeptPart() async throws {
        let (database, _) = try makeLibrary()
        let created = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        try await database.downloads.setEnd(
            id: created.id, end: TextPosition(chapterIndex: 2, utf16Offset: 34), totalCharacters: 120, isTopUp: true)
        var read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.end == TextPosition(chapterIndex: 2, utf16Offset: 34))
        #expect(read.totalCharacters == 120)
        #expect(read.topUps == 1)
        try await database.downloads.setEnd(
            id: created.id, end: TextPosition(chapterIndex: 1, utf16Offset: 24), totalCharacters: 50, isTopUp: false)
        read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.end == TextPosition(chapterIndex: 1, utf16Offset: 24))
        #expect(read.topUps == 1)
        await #expect(throws: StorageError.invalidValue) {
            try await database.downloads.setEnd(
                id: created.id, end: TextPosition(chapterIndex: 0), totalCharacters: 0, isTopUp: false)
        }
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.setEnd(
                id: DownloadID(rawValue: "gone"), end: TextPosition(chapterIndex: 9), totalCharacters: 0, isTopUp: false)
        }
    }

    // MARK: - The queue and the order

    /// Unfinished downloads in queue order, then finished ones newest first.
    @Test func downloadsAreListedInQueueOrderThenFinishedNewestFirst() async throws {
        let (database, dates) = try makeLibrary()
        var made: [StoredDownload] = []
        for index in 0..<5 {
            made.append(try await database.downloads.create(
                download: Self.download(bookID: index == 1 ? "book-2" : "book-1"), startingVoice: Self.voice()))
            dates.advance(by: 1)
        }
        #expect(made.map(\.sortOrder) == [0, 1, 2, 3, 4])
        try await database.downloads.setState(id: made[0].id, state: .finished)
        dates.advance(by: 1)
        try await database.downloads.setState(id: made[3].id, state: .finished)
        try await database.downloads.setState(id: made[2].id, state: .paused, reason: .user)
        let ids = try await database.downloads.all().map(\.id)
        #expect(ids == [made[1].id, made[2].id, made[4].id, made[3].id, made[0].id])
        #expect(try await database.downloads.downloads(bookID: "book-2").map(\.id) == [made[1].id])
        #expect(try await database.downloads.downloads(bookID: "book-1").map(\.id)
            == [made[2].id, made[4].id, made[3].id, made[0].id])

        // Resume: to the back, no preemption.
        try await database.downloads.moveToBack(id: made[2].id)
        #expect(try await database.downloads.all().map(\.id).prefix(3) == [made[1].id, made[4].id, made[2].id])
        // Download Next: just behind the running one.
        try await database.downloads.moveNext(id: made[2].id, after: made[1].id)
        #expect(try await database.downloads.all().map(\.id).prefix(3) == [made[1].id, made[2].id, made[4].id])
        // Nothing running: to the front.
        try await database.downloads.moveNext(id: made[4].id, after: nil)
        #expect(try await database.downloads.all().map(\.id).prefix(3) == [made[4].id, made[1].id, made[2].id])
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.moveToBack(id: DownloadID(rawValue: "gone"))
        }
        await #expect(throws: StorageError.notFound) {
            try await database.downloads.moveNext(id: DownloadID(rawValue: "gone"), after: nil)
        }
    }

    /// The launch pauses every active download as `appClosed` (design-3 §4.3).
    @Test func theLaunchPausesEveryActiveDownload() async throws {
        let (database, _) = try makeLibrary()
        let first = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let second = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let user = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        try await database.downloads.setState(id: user.id, state: .paused, reason: .user)
        #expect(try await database.downloads.pauseActive(reason: .appClosed) == [first.id, second.id])
        let all = try await database.downloads.all()
        #expect(all.map(\.state) == [.paused, .paused, .paused])
        #expect(all.map(\.pauseReason) == [.appClosed, .appClosed, .user])
        #expect(try await database.downloads.pauseActive(reason: .appClosed) == [])
    }

    @Test func removingADownloadTakesItsVoices() async throws {
        let (database, _) = try makeLibrary()
        let first = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        _ = try await database.downloads.addVoice(Self.voice(Self.failover), to: first.id)
        let other = try await database.downloads.create(download: Self.download(bookID: "book-2"), startingVoice: Self.voice())
        try await database.downloads.remove(id: first.id)
        try await database.downloads.remove(id: DownloadID(rawValue: "gone"))
        #expect(try await database.downloads.all().map(\.id) == [other.id])
        #expect(try database.rowCount("downloadVoice") == 1)
        try await database.downloads.removeAll(bookID: "book-2")
        #expect(try database.rowCount("download") == 0)
        #expect(try database.rowCount("downloadVoice") == 0)
    }

    @Test func deletingTheBookRemovesItsDownloads() async throws {
        let (database, _) = try makeLibrary()
        _ = try await database.downloads.create(download: Self.download(), startingVoice: Self.voice())
        let kept = try await database.downloads.create(download: Self.download(bookID: "book-2"), startingVoice: Self.voice())
        try database.books.deleteBook(id: "book-1")
        #expect(try await database.downloads.all().map(\.id) == [kept.id])
        #expect(try database.rowCount("downloadVoice") == 1)
    }

    /// A re-import moves the chapter of the start, end and cursor and of each voice's
    /// takeover (design-3 §4.1); a start whose chapter text changed goes to its top.
    @Test func aReimportMovesTheDownloadsPlaces() async throws {
        let (database, _) = try makeLibrary()
        let (book, chapters) = Sample.book(id: "book-1", chapterCount: 3)
        let created = try await database.downloads.create(
            download: Self.download(
                start: TextPosition(chapterIndex: 1, utf16Offset: 4), end: TextPosition(chapterIndex: 2, utf16Offset: 9),
                startTextHash: chapters[1].textHash),
            startingVoice: StoredDownloadVoice(
                configID: "config-a", displayName: "Xiaoxiao", synthesis: Self.synthesis,
                from: TextPosition(chapterIndex: 1, utf16Offset: 4), reason: .start))
        try await database.downloads.checkpoint(
            id: created.id, cursor: TextPosition(chapterIndex: 1, utf16Offset: 20), doneCharacters: 1, countedDelta: 0)
        var voice = Self.voice(Self.failover)
        voice.from = TextPosition(chapterIndex: 2, utf16Offset: 0)
        _ = try await database.downloads.addVoice(voice, to: created.id)

        // A new first chapter: 0 → 1, 1 → 2, 2 → 3. The texts stay.
        var moved = book
        moved.chapterCount = 4
        let newChapters = Sample.book(id: "book-1", chapterCount: 4).chapters
        var rebuilt: [ChapterRecord] = []
        var offset = 0
        for index in 0..<4 {
            let source = index == 0 ? newChapters[0] : chapters[index - 1]
            var chapter = ChapterRecord(
                bookID: "book-1", index: index,
                content: ChapterContent(title: source.title, text: "x", styleRuns: [], attachments: [], isFrontMatter: false),
                byteOffset: offset)
            chapter.textHash = index == 0 ? "new" : source.textHash
            offset = chapter.textByteRange.upperBound
            rebuilt.append(chapter)
        }
        try database.books.replaceContents(of: moved, chapters: rebuilt, movingChapters: [0: 1, 1: 2, 2: 3])
        var read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.start == TextPosition(chapterIndex: 2, utf16Offset: 4))
        #expect(read.end == TextPosition(chapterIndex: 3, utf16Offset: 9))
        #expect(read.cursor == TextPosition(chapterIndex: 2, utf16Offset: 20))
        #expect(read.voices.map(\.from.chapterIndex) == [2, 3])
        #expect(read.startTextHash == chapters[1].textHash)

        // The start chapter's text changes: the start goes to its top, with the new hash.
        rebuilt[2].textHash = "changed"
        try database.books.replaceContents(of: moved, chapters: rebuilt)
        read = try #require(try await database.downloads.download(id: created.id))
        #expect(read.start == TextPosition(chapterIndex: 2, utf16Offset: 0))
        #expect(read.startTextHash == "changed")
        #expect(read.cursor == TextPosition(chapterIndex: 2, utf16Offset: 20))
    }

    // MARK: - The audio a download holds

    @Test func summariesOfABookAreFilteredByFingerprint() async throws {
        let (database, _) = try makeLibrary()
        let mine = Sample.piece(state: .complete, voice: Sample.voice)
        let other = Sample.piece(chapter: 1, state: .complete, voice: Sample.otherVoice)
        let partial = Sample.piece(chapter: 2, state: .partial, voice: Sample.otherVoice)
        let elsewhere = Sample.piece(bookID: "book-2", state: .complete, voice: Sample.otherVoice)
        let styled = Sample.piece(chapter: 2, start: 40, state: .complete, voice: VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-YunxiNeural", style: "chat", pitch: "+2st",
            outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: nil))
        for piece in [mine, other, partial, elsewhere, styled] { try database.audioPieces.insert(piece) }

        let found = try database.audioPieces.summaries(bookID: "book-1", fingerprints: [Sample.otherVoice])
        #expect(found.map(\.id) == [other.id, partial.id])
        let both = try database.audioPieces.summaries(bookID: "book-1", fingerprints: [Sample.voice, Sample.otherVoice])
        #expect(Set(both.map(\.id)) == [mine.id, other.id, partial.id])
        #expect(try database.audioPieces.summaries(bookID: "book-1", fingerprints: []).isEmpty)
    }

    /// Complete pieces only, each counted once: held ones are downloads, pinned ones kept,
    /// the rest other.
    @Test func storedAudioIsTotaledByKind() async throws {
        let (database, _) = try makeLibrary()
        let held = Sample.piece(chapter: 1, state: .complete, voice: Self.synthesis.fingerprint)
        let heldAndPinned = Sample.piece(chapter: 2, state: .complete, voice: Self.synthesis.fingerprint, isPinned: true)
        let pinned = Sample.piece(chapter: 1, state: .complete, voice: Sample.voice, isPinned: true)
        let other = Sample.piece(chapter: 0, state: .complete, voice: Sample.voice)
        let partial = Sample.piece(chapter: 0, start: 50, state: .partial, voice: Sample.voice)
        for piece in [held, heldAndPinned, pinned, other, partial] { try database.audioPieces.insert(piece) }
        let created = try await database.downloads.create(
            download: Self.download(start: TextPosition(chapterIndex: 1), end: TextPosition(chapterIndex: 3)),
            startingVoice: Self.voice())
        // A second download over the same audio: counted once.
        let twin = try await database.downloads.create(
            download: Self.download(start: TextPosition(chapterIndex: 2), end: TextPosition(chapterIndex: 3)),
            startingVoice: Self.voice())
        let totals = try database.audioPieces.storedAudioTotals(holds: [created.hold, twin.hold])
        let piece = Sample.timing.duration
        #expect(totals[.downloads] == StoredAudioTotal(pieceCount: 2, byteCount: 2 * 28_944, seconds: 2 * piece))
        #expect(totals[.kept] == StoredAudioTotal(pieceCount: 1, byteCount: 28_944, seconds: piece))
        #expect(totals[.other] == StoredAudioTotal(pieceCount: 1, byteCount: 28_944, seconds: piece))
        let none = try database.audioPieces.storedAudioTotals { _ in false }
        #expect(none[.downloads] == .zero)
        #expect(none[.kept]?.pieceCount == 2)
        #expect(try await database.downloads.holds() == [created.hold, twin.hold])
    }
}
