import Foundation
import ListeningContracts
import TTSPlanning

/// The stored pieces a download's hold holds, summed: what its record, its bar, its card
/// and the Download sheet's "Already Downloaded" count.
struct HeldAudio: Sendable {
    /// The pieces held, in the order they were given.
    var pieces: [PieceSummary] = []
    /// Their listening seconds.
    var seconds: TimeInterval = 0
    var bytes: Int64 = 0
    /// Their text, in UTF-16 units of the display text.
    var displayUnits = 0
}

extension DownloadHold {
    /// What this hold holds of `pieces` (`holds(_:)`: same book, one of its fingerprints,
    /// overlapping its range).
    func held(in pieces: [PieceSummary]) -> HeldAudio {
        var held = HeldAudio()
        for piece in pieces where holds(
            bookID: piece.bookID, chapterIndex: piece.chapterIndex, utf16Range: piece.utf16Range,
            fingerprint: piece.fingerprint) {
            held.pieces.append(piece)
            held.seconds += piece.duration
            held.bytes += Int64(piece.byteCount)
            held.displayUnits += piece.utf16Range.count
        }
        return held
    }
}
