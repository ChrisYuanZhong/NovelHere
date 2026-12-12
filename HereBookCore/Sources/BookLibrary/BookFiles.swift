import Foundation

/// The files of one book under the library root (`Application Support/Books/<bookID>/`,
/// PLAN 11 and the layout comment in `ListeningContracts/BookCatalog.swift`). The only place
/// that names them.
///
///     source.<ext>    the imported file as it was (`BookRecord.sourceFileName`)
///     text.utf8       every chapter's display text, back to back, written once
///     cover.<ext>     the cover image as stored in the book, when it has one
///     source.sha256   hex SHA-256 of the source file: the duplicate check
///     stalled-rules.json  the text rules left out of the book as too slow, only once one
///                     was (`StalledRulesFile`, decision 121); written later, in place
///
/// A book's files are written into a directory of their own under `importing/` and moved to
/// `<bookID>/` before its rows are inserted; a directory without a book row (a killed
/// import, a failed delete) is removed by `BookLibrary.removeOrphanedDirectories()`.
///
/// A re-import sets the book's directory aside as `importing/<bookID>.previous` while it
/// moves the new one in and replaces the rows; `removeOrphanedDirectories()` puts it back
/// when the process died before the rows were replaced (see `BookLibrary+Repair.swift`).
enum BookFiles {
    static let textFileName = "text.utf8"
    static let sourceHashFileName = "source.sha256"
    static let coverBaseName = "cover"
    static let stalledRulesFileName = "stalled-rules.json"
    /// Where imports in progress live, next to the books.
    static let stagingDirectoryName = "importing"
    /// Appended to a book id: its directory set aside under `importing/` during a re-import.
    static let setAsideSuffix = ".previous"

    static func sourceFileName(for format: String) -> String { "source.\(format)" }

    static func coverFileName(extension fileExtension: String) -> String { "\(coverBaseName).\(fileExtension)" }

    static func textFile(in directory: URL) -> URL {
        directory.appendingPathComponent(textFileName)
    }

    static func sourceHashFile(in directory: URL) -> URL {
        directory.appendingPathComponent(sourceHashFileName)
    }

    /// True for a name that stands for one directory entry under the root: what a book id
    /// must be before anything is removed in its name (an id such as ".." or "a/b" would
    /// reach outside the library).
    static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

/// Where the library's directories are, under its root. Made once by `BookLibrary`.
struct LibraryLayout: Sendable {
    let root: URL

    func directory(ofBook bookID: String) -> URL {
        root.appendingPathComponent(bookID, isDirectory: true)
    }

    var stagingRoot: URL {
        root.appendingPathComponent(BookFiles.stagingDirectoryName, isDirectory: true)
    }

    /// A fresh directory name under `importing/` for one import or re-import.
    func newStagingDirectory() -> URL {
        stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    func setAsideDirectory(ofBook bookID: String) -> URL {
        stagingRoot.appendingPathComponent(bookID + BookFiles.setAsideSuffix, isDirectory: true)
    }
}
