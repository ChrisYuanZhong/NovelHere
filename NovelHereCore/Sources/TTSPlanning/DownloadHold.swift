import CoreModel
import Foundation

// The persisted words of a download (design-3 §4.1), shared by the database rows
// (`Storage`), the pure state machine (`ListeningShared.DownloadMachine`), the scheduler and
// the facade. Raw values are the strings the schema's CHECK constraints allow.

/// A download's id: the `download.id` column (a UUID string).
public struct DownloadID: RawRepresentable, Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// A new id.
    public init() {
        self.rawValue = UUID().uuidString
    }

    public static func < (lhs: DownloadID, rhs: DownloadID) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String { rawValue }
}

/// `download.state`. "Active" always means running in this process: a launch turns every
/// active download into `paused(appClosed)` (design-3 §4.3).
public enum DownloadState: String, Sendable, Hashable, Codable, CaseIterable {
    case active, paused, finished
}

/// `download.pauseReason`.
public enum DownloadPauseReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// The person paused it. Stays paused until Resume.
    case user
    /// NovelHere was closed or killed while it ran. Continues when NovelHere next comes to
    /// the foreground.
    case appClosed
    /// iOS stopped it in the background (task expiry, the card's Cancel, a background
    /// limit, the grace end). Continues when NovelHere next comes to the foreground.
    case stoppedInBackground
    /// A checkpoint could not be written for a full disk. Stays paused until Resume.
    case storage
    /// A checkpoint could not be written for another reason. Stays paused until Resume.
    case failed

    /// It continues by itself when NovelHere comes to the foreground (design-3 §5.1).
    public var continuesOnOpen: Bool {
        switch self {
        case .appClosed, .stoppedInBackground: true
        case .user, .storage, .failed: false
        }
    }
}

/// `downloadVoice.reason`: why a voice of a download made its part.
public enum DownloadVoiceReason: String, Sendable, Hashable, Codable, CaseIterable {
    /// The starting voice.
    case start
    /// The previous voice's quota ran out (`quotaSuspected`, `quotaExhausted`).
    case quota
    /// The previous voice's key or region was rejected (`authFailed`, `configError`).
    case rejected
    /// In the background, the previous voice was busy (a long 429) and this one has
    /// another key (owner question 6).
    case busy
    /// The person chose "Continue with %@" after the previous voice's config was removed
    /// or turned off.
    case manual
}

/// The audio one download holds (design-3 §7.1): every stored piece of its book whose
/// fingerprint is one of its voices' frozen fingerprints and whose text range overlaps
/// `start..<end`. Holds are derived, never written per piece: an unfinished download holds
/// its whole target range, so audio playback buys there is held too, and a voice edit of a
/// config can't move a download's audio outside its hold (its fingerprints are frozen).
///
/// Who supplies them: the facade, to the scheduler on every change of a download
/// (`SynthesisScheduling.setDownloadHolds`), and the launch, from the database before
/// retention runs (design-3 §5.5). Retention exempts held pieces from the behind rule and
/// the size cap (`BufferPolicy.evictionPlan(holds:)`).
public struct DownloadHold: Sendable, Hashable, Codable {
    public var bookID: String
    /// The frozen fingerprints of every voice of the download: the starting voice and any
    /// it moved to (each at the download's one speed).
    public var fingerprints: Set<VoiceFingerprint>
    /// The first character of the range, in the stored text (decision 121), as the pieces'
    /// ranges are: a text replacement moves neither, so a hold keeps its pieces.
    public var start: TextPosition
    /// One past the last character of the range (exclusive).
    public var end: TextPosition

    public init(bookID: String, fingerprints: Set<VoiceFingerprint>, start: TextPosition, end: TextPosition) {
        self.bookID = bookID
        self.fingerprints = fingerprints
        self.start = start
        self.end = end
    }

    /// True when the piece of `bookID` with this fingerprint over `utf16Range` of chapter
    /// `chapterIndex` is held: same book, one of the fingerprints (speed included), and an
    /// overlap with `start..<end`. A piece that only touches an end of the range is not held.
    public func holds(
        bookID: String, chapterIndex: Int, utf16Range: Range<Int>, fingerprint: VoiceFingerprint
    ) -> Bool {
        guard bookID == self.bookID, fingerprints.contains(fingerprint), start < end else { return false }
        let pieceStart = TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Range.lowerBound)
        let pieceEnd = TextPosition(chapterIndex: chapterIndex, utf16Offset: utf16Range.upperBound)
        if pieceStart == pieceEnd { return start <= pieceStart && pieceStart < end }
        return pieceStart < end && pieceEnd > start
    }

    public func holds(_ piece: StoredPiece) -> Bool {
        holds(bookID: piece.bookID, chapterIndex: piece.chapterIndex, utf16Range: piece.utf16Range, fingerprint: piece.fingerprint)
    }

    /// The ids of `pieces` any of `holds` holds. O(pieces × holds), which is a few thousand
    /// pieces and a handful of downloads.
    public static func heldIDs(of pieces: [StoredPiece], by holds: [DownloadHold]) -> Set<StoredPiece.ID> {
        guard !holds.isEmpty else { return [] }
        var held: Set<StoredPiece.ID> = []
        for piece in pieces where holds.contains(where: { $0.holds(piece) }) {
            held.insert(piece.id)
        }
        return held
    }
}

/// What deleting one download removes (design-3 §7.5): the pieces it holds that no other
/// download holds, that Keep Everything has not pinned, and that are not reserved for
/// listening (each book's resume reserve and the playing book's wanted ahead window,
/// `BufferPolicy.reservedPieces`). Those exceptions stay as ordinary audio under
/// retention. Responses still in flight when the download's rows go settle as ordinary
/// audio too, since no hold covers them any more.
public enum DownloadRelease {
    /// The ids to remove at once, in the order of `pieces`.
    /// - `download`: the hold of the download being deleted.
    /// - `others`: the holds of every other download (of any book).
    /// - `reserved`: pieces retention spares whatever the cap.
    public static func removable(
        _ download: DownloadHold, others: [DownloadHold], pieces: [StoredPiece], reserved: Set<StoredPiece.ID>
    ) -> [StoredPiece.ID] {
        pieces.compactMap { piece in
            guard download.holds(piece), !piece.isPinned, !reserved.contains(piece.id),
                  !others.contains(where: { $0.holds(piece) }) else { return nil }
            return piece.id
        }
    }
}
