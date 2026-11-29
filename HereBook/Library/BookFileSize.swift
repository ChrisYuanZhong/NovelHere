import BookLibrary
import Foundation
import ListeningContracts

/// The size of the file a book was imported from, for its details: the library's own copy
/// (`BookLibrary.sourceFileURL`). Nil when the file is not there.
enum BookFileSize {
    @concurrent
    nonisolated static func ofSource(of book: BookRecord, in library: BookLibrary) async -> Int64? {
        guard let source = library.sourceFileURL(of: book) else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        return (attributes?[.size] as? NSNumber)?.int64Value
    }
}
