import AudioStore
import BookLibrary
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage
import TTSPlanning

// The protocols the three layer modules take, over the concrete stores the facade owns.
// One adapter per protocol, forwarding and nothing else, so the modules depend on no
// concrete store they do not need.

/// `ListeningPositionStore` over the `.listening` rows of `PositionRepository`.
struct StoragePositionStore: ListeningPositionStore {
    let positions: PositionRepository

    func save(_ position: StoredListeningPosition, bookID: String) async throws {
        try await positions.save(
            position.position, kind: .listening, bookID: bookID, chapterTextHash: position.chapterTextHash)
    }

    func position(bookID: String) async throws -> StoredListeningPosition? {
        try await positions.position(bookID: bookID, kind: .listening).map {
            StoredListeningPosition(position: $0.position, chapterTextHash: $0.chapterTextHash)
        }
    }
}

/// `ReplacementRuleSource` over `ReplacementRuleRepository`.
struct StoredRuleSource: ReplacementRuleSource {
    let rules: ReplacementRuleRepository

    func replacementRules() async throws -> [ReplacementRule] {
        try await rules.all()
    }
}

/// `BookAudioRemoving` over `AudioStore.removeBook`.
struct StoreAudioRemover: BookAudioRemoving {
    let store: AudioStore

    func removeAudio(ofBook bookID: String) async throws {
        try await store.removeBook(bookID)
    }
}

/// `PieceAudioSource` over `AudioStore`.
struct StoredPieceAudio: PieceAudioSource {
    let store: AudioStore

    func bytes(for pieceID: UUID) async throws(PieceReadError) -> any PieceByteSource {
        try await store.bytes(for: pieceID)
    }

    func record(of pieceID: UUID) async -> PieceRecord? {
        (try? await store.record(of: pieceID)) ?? nil
    }

    func markPlayed(_ pieceIDs: [UUID], behind: BufferSettings.Behind) async {
        try? await store.markPlayed(pieceIDs, behind: behind)
    }
}

/// `ConfigSuccessRecording` over `CloudConfigRepository.markSucceeded`.
struct StoredConfigSuccess: ConfigSuccessRecording {
    let configs: CloudConfigRepository

    func markSucceeded(configID: String) async {
        try? await configs.markSucceeded(id: configID)
    }
}

/// What the download runner reads and writes of the `download` and `downloadVoice` tables
/// (design-3 §4.1): `DownloadRepository`, behind a protocol so tests can refuse writes
/// (design-3 §4.4 rule 6).
protocol DownloadStoring: Sendable {
    func all() async throws(StorageError) -> [StoredDownload]
    func observe() -> AsyncStream<[StoredDownload]>
    @discardableResult
    func create(download: StoredDownload, startingVoice: StoredDownloadVoice) async throws(StorageError) -> StoredDownload
    func checkpoint(id: DownloadID, cursor: TextPosition, doneCharacters: Int, countedDelta: Int) async throws(StorageError)
    @discardableResult
    func addVoice(_ voice: StoredDownloadVoice, to id: DownloadID) async throws(StorageError) -> StoredDownloadVoice
    func setState(id: DownloadID, state: DownloadState, reason: DownloadPauseReason?, detail: String?) async throws(StorageError)
    func setEnd(id: DownloadID, end: TextPosition, totalCharacters: Int, isTopUp: Bool) async throws(StorageError)
    func moveToBack(id: DownloadID) async throws(StorageError)
    func moveNext(id: DownloadID, after running: DownloadID?) async throws(StorageError)
    func remove(id: DownloadID) async throws(StorageError)
}

extension DownloadStoring {
    func setState(id: DownloadID, state: DownloadState) async throws(StorageError) {
        try await setState(id: id, state: state, reason: nil, detail: nil)
    }
}

extension DownloadRepository: DownloadStoring {}
