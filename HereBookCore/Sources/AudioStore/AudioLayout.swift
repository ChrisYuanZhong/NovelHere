import CoreModel
import Foundation
import TTSPlanning

/// Where a piece's file is, relative to the audio root (PLAN 11):
/// `<book>/<chapter index>/<piece id>.mp3`, and the same name with `.partial` while the
/// response is arriving or was never settled.
///
/// Used by `AudioStore` only. A name is built from ids and numbers and never from anything
/// a book says: a book id that is not a UUID is replaced by a hash of itself.
enum AudioLayout {
    static let partialSuffix = ".partial"

    /// The directory of one book's audio: the book's id in lower case. One spelling, so
    /// that the name a row stores is the name a directory listing returns on a volume that
    /// ignores case, which is what reconciliation compares.
    static func bookDirectory(_ bookID: String) -> String {
        UUID(uuidString: bookID).map { $0.uuidString.lowercased() } ?? "x" + StableHash.sha256Hex(bookID).prefix(32)
    }

    /// `PieceRecord.fileName` of a piece: the final name, with "/" separators.
    static func fileName(for piece: StoredPiece) -> String {
        "\(bookDirectory(piece.bookID))/\(piece.chapterIndex)/\(piece.id.uuidString.lowercased()).mp3"
    }

    static func partialName(_ fileName: String) -> String {
        fileName + partialSuffix
    }

    /// The part of a file name before its last "/".
    static func directory(of fileName: String) -> String {
        fileName.split(separator: "/", omittingEmptySubsequences: false).dropLast().joined(separator: "/")
    }

    /// True when a stored file name stays inside the root: no empty, "." or ".." component.
    /// A row whose name fails this is treated as a row without a file.
    static func isInsideRoot(_ fileName: String) -> Bool {
        let components = fileName.split(separator: "/", omittingEmptySubsequences: false)
        return !components.isEmpty && components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
