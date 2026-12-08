import AudioStore
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import Storage
import Testing
import TTSConfig
import TTSPlanning
@testable import Listening

/// The facade's adapters forward to the concrete stores and change nothing on the way.
@Suite struct StorageAdapterTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let voice = VoiceFingerprint(serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", outputFormat: "mp3")

    /// A database with one book of one chapter, and an audio store over a fresh directory.
    struct Stores {
        let database: StorageDatabase
        let audio: AudioStore
        let root: URL

        init() throws {
            database = try StorageDatabase(inMemoryWith: ManualDateSource(StorageAdapterTests.now))
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("hb-listening-tests-\(UUID().uuidString)", isDirectory: true)
            audio = AudioStore(
                root: root, index: database.audioPieces, diagnostics: InMemoryDiagnostics(),
                dates: ManualDateSource(StorageAdapterTests.now))
            let content = ChapterContent(title: "一", text: "天色渐渐暗了下来。")
            try database.books.insert(
                BookRecord(
                    id: "book", metadata: BookMetadata(title: "t"), format: .txt, sourceFileName: "source.txt", toc: [],
                    chapterCount: 1, importedAt: StorageAdapterTests.now),
                chapters: [ChapterRecord(bookID: "book", index: 0, content: content, byteOffset: 0)])
        }

        /// A row without a file, of the one book.
        func unusablePiece() async throws -> UUID {
            let text = "天色渐渐暗了下来。"
            let piece = StoredPiece(
                bookID: "book", chapterIndex: 0, utf16Range: 0..<9,
                sentences: [StoredPiece.SentenceEntry(utf16Range: 0..<9, hash: SentenceHash(ttsText: text))],
                fingerprint: StorageAdapterTests.voice, duration: 0, byteCount: 0, createdAt: StorageAdapterTests.now)
            try await audio.recordUnusable(piece)
            return piece.id
        }
    }

    @Test func listeningPositionsGoToTheListeningRow() async throws {
        let stores = try Stores()
        let store = StoragePositionStore(positions: stores.database.positions, books: stores.database.books)
        #expect(try await store.position(bookID: "book") == nil)
        let saved = StoredListeningPosition(position: TextPosition(chapterIndex: 0, utf16Offset: 4), chapterTextHash: "h")
        try await store.save(saved, bookID: "book")
        #expect(try await store.position(bookID: "book") == saved)
        let rows = try await stores.database.positions.positions(bookID: "book")
        #expect(rows.reading == nil)
        #expect(rows.listening?.position == saved.position)
    }

    @Test func replacementRulesComeFromTheirTable() async throws {
        let stores = try Stores()
        let rule = ReplacementRule(pattern: "行", replacement: "航", bookID: "book")
        try await stores.database.replacementRules.save(rule)
        #expect(try await StoredRuleSource(rules: stores.database.replacementRules).replacementRules() == [rule])
    }

    @Test func piecesAreReadAndRemovedThroughTheAudioStore() async throws {
        let stores = try Stores()
        let id = try await stores.unusablePiece()
        let pieces = StoredPieceAudio(store: stores.audio)
        #expect(await pieces.record(of: id)?.state == .unusable)
        #expect(await pieces.record(of: UUID()) == nil)
        await #expect(throws: PieceReadError.removed) { _ = try await pieces.bytes(for: id) }
        await pieces.markPlayed([UUID()], behind: .keepAll)

        try await StoreAudioRemover(store: stores.audio).removeAudio(ofBook: "book")
        #expect(await pieces.record(of: id) == nil)
    }

    @Test func aConfigsFirstSuccessIsRecorded() async throws {
        let stores = try Stores()
        let config = StoredCloudConfig(id: "config", name: "voice", storedJSON: .object(["_TTSName": .string("voice")]))
        try await stores.database.cloudConfigs.insert(config)
        let diagnostics = InMemoryDiagnostics()
        await StoredConfigSuccess(configs: stores.database.cloudConfigs, diagnostics: diagnostics)
            .markSucceeded(configID: "config")
        #expect(try await stores.database.cloudConfigs.config(id: "config")?.hasSucceededBefore == true)
        #expect(diagnostics.events.isEmpty)
    }
}
