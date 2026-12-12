import CoreModel
import Foundation

/// The three kinds of NovelHere's stored audio, as Settings → Storage lists them
/// (design-3 §7.6), so what iPhone Storage shows as Documents & Data can be accounted for.
/// Every stored piece is exactly one kind, decided in this order.
public enum StoredAudioKind: String, Sendable, Hashable, Codable, CaseIterable {
    /// Held by any download (`DownloadHold`). Deleted one download at a time, in the list.
    case downloads
    /// Pinned by Keep Everything and held by no download. Exempt from the size cap, so it
    /// grows without limit.
    case kept
    /// Everything else: the short-term ahead buffer and the audio Keep Behind keeps.
    case other

    /// The kind of `piece`, given whether a download holds it.
    public static func of(_ piece: StoredPiece, isHeld: Bool) -> StoredAudioKind {
        if isHeld { return .downloads }
        return piece.isPinned ? .kept : .other
    }
}

/// Bytes, pieces and audio seconds of one kind of stored audio.
public struct StoredAudioTotal: Sendable, Hashable {
    public var pieceCount: Int
    public var byteCount: Int64
    /// Audio seconds, which are listening seconds since speed is a synthesis setting.
    public var seconds: TimeInterval

    public init(pieceCount: Int = 0, byteCount: Int64 = 0, seconds: TimeInterval = 0) {
        self.pieceCount = pieceCount
        self.byteCount = byteCount
        self.seconds = seconds
    }

    public static let zero = StoredAudioTotal()

    mutating func add(_ piece: StoredPiece) {
        pieceCount += 1
        byteCount += Int64(piece.byteCount)
        seconds += piece.duration
    }
}

/// What a confirmed Delete… of kept or other stored audio does (design-3 §7.6). Holds are
/// always respected: held audio is never of these kinds. Each book's resume reserve and the
/// playing book's wanted ahead window (`BufferPolicy.reservedPieces`) stay; a kept piece
/// that stays loses its pin, so it becomes ordinary audio under retention.
public struct StorageRelease: Sendable, Hashable {
    /// Removed at once, in the order of the pieces given.
    public var remove: [StoredPiece.ID]
    /// Stay stored and lose their Keep Everything pin (kept pieces inside a reserve).
    public var unpin: [StoredPiece.ID]

    public init(remove: [StoredPiece.ID] = [], unpin: [StoredPiece.ID] = []) {
        self.remove = remove
        self.unpin = unpin
    }

    /// For `.kept` and `.other`. `.downloads` removes nothing here: each download is
    /// deleted from the Downloads list (`DownloadRelease`).
    public static func removable(
        kind: StoredAudioKind, pieces: [StoredPiece], holds: [DownloadHold], reserved: Set<StoredPiece.ID>
    ) -> StorageRelease {
        guard kind != .downloads else { return StorageRelease() }
        let held = DownloadHold.heldIDs(of: pieces, by: holds)
        var release = StorageRelease()
        for piece in pieces where StoredAudioKind.of(piece, isHeld: held.contains(piece.id)) == kind {
            if reserved.contains(piece.id) {
                if kind == .kept { release.unpin.append(piece.id) }
            } else {
                release.remove.append(piece.id)
            }
        }
        return release
    }

    /// The total of each kind. A piece two downloads share counts once, in `.downloads`.
    public static func totals(pieces: [StoredPiece], holds: [DownloadHold]) -> [StoredAudioKind: StoredAudioTotal] {
        let held = DownloadHold.heldIDs(of: pieces, by: holds)
        var totals = Dictionary(uniqueKeysWithValues: StoredAudioKind.allCases.map { ($0, StoredAudioTotal.zero) })
        for piece in pieces {
            totals[StoredAudioKind.of(piece, isHeld: held.contains(piece.id)), default: .zero].add(piece)
        }
        return totals
    }
}
