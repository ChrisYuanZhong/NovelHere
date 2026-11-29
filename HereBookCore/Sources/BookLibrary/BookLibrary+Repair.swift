import Foundation
import ListeningContracts

// Launch repair of what a killed import or re-import left under `importing/`
// (`removeOrphanedDirectories`).

extension BookLibrary {
    /// Empties `importing/` and removes it. A book's directory set aside by a re-import
    /// (`commitReplacement`) is put back first when the process died before the rows were
    /// replaced: then `<bookID>/` is missing or holds the new files, which the old rows do
    /// not describe, while the set-aside directory does. After the rows were replaced the
    /// new directory matches them and the set-aside one is removed. Returns how many staged
    /// directories were removed.
    func repairInterruptedReplacements(of bookIDs: Set<String>) -> Int {
        var removed = 0
        for name in LibraryFiles.subdirectories(of: layout.stagingRoot) {
            let staged = layout.stagingRoot.appendingPathComponent(name)
            if name.hasSuffix(BookFiles.setAsideSuffix) {
                let bookID = String(name.dropLast(BookFiles.setAsideSuffix.count))
                if bookIDs.contains(bookID), restoreIfDescribed(staged, bookID: bookID) { continue }
            }
            LibraryFiles.remove(staged)
            removed += 1
        }
        LibraryFiles.remove(layout.stagingRoot)
        return removed
    }

    /// Moves a set-aside directory back to `<bookID>/` when it, and not the directory
    /// there, holds what the book's rows describe. True when it did.
    private func restoreIfDescribed(_ setAside: URL, bookID: String) -> Bool {
        guard let book = try? catalog.book(id: bookID), let chapters = try? catalog.chapters(bookID: bookID) else {
            return false
        }
        let current = layout.directory(ofBook: bookID)
        guard !Self.directory(current, holds: book, chapters: chapters),
              Self.directory(setAside, holds: book, chapters: chapters)
        else { return false }
        LibraryFiles.remove(current)
        guard (try? LibraryFiles.move(setAside, to: current)) != nil else { return false }
        LibraryFiles.syncDirectory(root)
        return true
    }

    /// True when the directory holds the rows' source file and a text file with exactly
    /// every chapter's bytes.
    static func directory(_ directory: URL, holds book: BookRecord, chapters: [ChapterRecord]) -> Bool {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(book.sourceFileName).path),
              let text = try? Data(contentsOf: BookFiles.textFile(in: directory), options: .alwaysMapped),
              text.count == chapters.last?.textByteRange.upperBound ?? 0
        else { return false }
        return chapters.allSatisfy { $0.content(inTextFile: text) != nil }
    }
}
