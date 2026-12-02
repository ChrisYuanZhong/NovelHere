import CoreModel
import Foundation

/// Reading a whole single-file book into memory, within the importer's own limit.
enum SourceFile {
    /// The file's bytes. Throws `.unreadable` when it cannot be read and `.malformed` when it
    /// is larger than `limit` (the library is expected to refuse such files as too large
    /// before it opens them; this is the importer's own guard).
    static func read(_ url: URL, limit: Int) throws -> Data {
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw BookImportError.unreadable }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit {
            throw BookImportError.malformed("larger than \(limit >> 20) MB")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw BookImportError.unreadable
        }
        guard data.count <= limit else { throw BookImportError.malformed("larger than \(limit >> 20) MB") }
        return data
    }

    /// The title a book without one of its own gets: the file's name without its extension.
    static func title(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.isEmpty ? url.lastPathComponent : name
    }
}
